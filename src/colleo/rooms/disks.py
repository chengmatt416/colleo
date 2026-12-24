"""Disk images for virtual machines: fetched once from their makers, checked,
and made into the plain form (raw) the engine starts from.

An image is data nobody here vouches for. It is never mounted or opened on
this computer, only copied; a qcow2 file that names other files is refused.
"""

from __future__ import annotations

import asyncio
import contextlib
import hashlib
import os
import re
import shutil
import socket
import struct
import tarfile
import tempfile
import zlib
from collections.abc import Callable
from pathlib import Path
from urllib.parse import urljoin, urlsplit

from .door import public
from .engine import RoomError

# name -> image, and the maker's own list of checksums
KNOWN = {
    "debian": (
        "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-arm64.tar.xz",
        "https://cloud.debian.org/images/cloud/trixie/latest/SHA512SUMS",
    ),
    "ubuntu": (
        "https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-arm64.img",
        "https://cloud-images.ubuntu.com/releases/26.04/release/SHA256SUMS",
    ),
}
IMAGE = KNOWN["debian"][0]
MOST = 16 << 30  # a download; what it unpacks to is limited by the disk
_ADDRESS = re.compile(r"https://[^\s\"'\\]{4,500}$")
_making: dict[str, asyncio.Lock] = {}


def address(text: str) -> str:
    """The full address for `debian`, `ubuntu` or an https address."""
    text = text.strip()
    if not text:
        return IMAGE
    if text in KNOWN:
        return KNOWN[text][0]
    if not _ADDRESS.match(text) or not urlsplit(text).hostname:
        raise RoomError(
            f"image is one of {', '.join(KNOWN)}, or the https address of a disk image (raw, qcow2, tar.xz)"
        )
    return text


def place(images: Path, url: str) -> Path:
    return images / f"vm-{hashlib.sha256(url.encode()).hexdigest()[:20]}.raw"


async def ready(images: Path, url: str, says: Callable[[str], None] = lambda _: None) -> Path:
    """The raw image, made now if it is not there yet."""
    raw = place(images, url)
    async with _making.setdefault(str(raw), asyncio.Lock()):
        if not raw.exists():
            images.mkdir(mode=0o700, parents=True, exist_ok=True)
            says("fetching")
            with tempfile.TemporaryDirectory(prefix=".vm-", dir=images) as tmp:
                got, out = Path(tmp) / "download", Path(tmp) / "raw"
                await _fetch(url, got)
                says("unpacking")
                await asyncio.to_thread(unpack, got, out)
                os.replace(out, raw)
        return raw


async def _outside(url: str) -> None:
    """Only the public internet, as in the rooms: not this computer, not the home network."""
    parts = urlsplit(url)
    if parts.scheme != "https" or not parts.hostname:
        raise RoomError("an image comes from an https address")
    try:
        found = await asyncio.get_running_loop().getaddrinfo(
            parts.hostname, parts.port or 443, family=socket.AF_INET, type=socket.SOCK_STREAM
        )
    except OSError:
        raise RoomError(f"{parts.hostname} was not found") from None
    if not found or not all(public(f[4][0]) for f in found):
        raise RoomError(f"{parts.hostname} is not on the public internet")


async def _get(client, url: str):
    """The answer after redirects, each checked like the first address."""
    for _ in range(6):
        await _outside(url)
        answer = await client.send(client.build_request("GET", url), stream=True)
        if not answer.is_redirect:
            if answer.status_code != 200:
                await answer.aclose()
                raise RoomError(f"the image could not be fetched ({answer.status_code})")
            return answer
        url = urljoin(url, answer.headers.get("location", ""))
        await answer.aclose()
    raise RoomError("the image's address leads nowhere")


async def _fetch(url: str, to: Path) -> None:
    import httpx

    sums = next((s for u, s in KNOWN.values() if u == url), None)
    try:
        async with httpx.AsyncClient(timeout=60, follow_redirects=False, trust_env=False) as client:
            wanted = None
            if sums:
                answer = await _get(client, sums)
                wanted = _wanted((await answer.aread()).decode("utf-8", "replace"), url.rpartition("/")[2])
                await answer.aclose()
            check = hashlib.sha512() if wanted and len(wanted) == 128 else hashlib.sha256()
            answer, size = await _get(client, url), 0
            try:
                with to.open("wb") as f:
                    async for part in answer.aiter_bytes(1 << 20):
                        size += len(part)
                        if size > MOST or shutil.disk_usage(to.parent).free < 3 << 30:
                            raise RoomError("the image is too large for this computer's free disk space")
                        check.update(part)
                        await asyncio.to_thread(f.write, part)
            finally:
                await answer.aclose()
    except httpx.HTTPError as exc:
        raise RoomError(f"the image could not be fetched ({type(exc).__name__})") from None
    if wanted and check.hexdigest() != wanted:
        raise RoomError("the image is not what its maker published; it was thrown away")


def _wanted(sums: str, name: str) -> str:
    for line in sums.splitlines():
        value, _, file = line.partition(" ")
        if file.strip().lstrip("*") == name and re.fullmatch(r"[0-9a-f]{64}|[0-9a-f]{128}", value):
            return value
    raise RoomError("its maker's list of checksums does not name this image")


def unpack(got: Path, out: Path) -> None:
    with got.open("rb") as f:
        head = f.read(6)
    if head[:4] == b"QFI\xfb":
        return from_qcow2(got, out)
    if head[:2] == b"\x1f\x8b" or head == b"\xfd7zXZ\x00":
        try:
            with tarfile.open(got, "r|*") as t:
                for m in t:
                    if m.isfile() and m.name.endswith(".raw"):
                        with out.open("wb") as f:
                            _holes(t.extractfile(m), f, m.size)
                        return
        except (tarfile.TarError, OSError, EOFError, zlib.error) as exc:
            raise RoomError(f"the image could not be unpacked ({type(exc).__name__})") from None
        raise RoomError("there is no disk image (.raw) in that archive")
    with got.open("rb") as f:
        f.seek(512)
        if f.read(8) != b"EFI PART":
            raise RoomError("that is no disk image a virtual machine can start from")
    os.replace(got, out)


def _holes(src, dst, size: int) -> None:
    """Copies; what is only zeros stays a hole and takes no space."""
    left = size
    while left > 0:
        part = src.read(min(1 << 20, left))
        if not part:
            raise RoomError("the image is cut off")
        left -= len(part)
        if part.count(0) == len(part):
            dst.seek(len(part), 1)
        else:
            dst.write(part)
        if shutil.disk_usage(Path(dst.name).parent).free < 2 << 30:
            raise RoomError("there is not enough free disk space for this image")
    dst.truncate(size)


def from_qcow2(got: Path, out: Path) -> None:
    """The format of QEMU, versions 2 and 3 (docs/interop/qcow2 there)."""
    with got.open("rb") as f, out.open("wb") as to:
        head = f.read(112)
        if len(head) < 72:
            raise RoomError("the image is cut off")
        _, version, backing, _, bits, size, locked, tables, table = struct.unpack(">4sIQIIQIIQ", head[:48])
        wants = struct.unpack(">Q", head[72:80])[0] if version >= 3 and len(head) >= 80 else 0
        kind = head[104] if version >= 3 and struct.unpack(">I", head[100:104])[0] > 104 else 0
        # Dirty (1) and compression (8) are fine; other files, larger entries and damage are not.
        if version not in (2, 3) or backing or locked or wants & ~0b1001 or not 9 <= bits <= 21 or kind not in (0, 1):
            raise RoomError("this kind of qcow2 image cannot be used")
        if not 0 < size <= 2 << 40 or tables > (size >> (2 * bits - 3)) + 1:
            raise RoomError("the image is damaged")
        cluster, entries = 1 << bits, 1 << (bits - 3)
        f.seek(table)
        level1 = struct.unpack(f">{tables}Q", _all(f, tables * 8))
        checked = 0
        for i, one in enumerate(level1):
            at = one & 0x00FFFFFFFFFFFE00
            if not at:
                continue
            f.seek(at)
            for j, two in enumerate(struct.unpack(f">{entries}Q", _all(f, cluster))):
                where = (i * entries + j) << bits
                if not two or where >= size:
                    continue
                if two >> 62 & 1:
                    data = _squeezed(f, two, bits, cluster, kind)
                elif two & 1 and version >= 3 or not two & 0x00FFFFFFFFFFFE00:
                    continue
                else:
                    f.seek(two & 0x00FFFFFFFFFFFE00)
                    data = f.read(cluster).ljust(cluster, b"\0")
                if data.count(0) != len(data):
                    to.seek(where)
                    to.write(data[: size - where])
            checked += 1
            if checked % 4 == 0 and shutil.disk_usage(out.parent).free < 2 << 30:
                raise RoomError("there is not enough free disk space for this image")
        to.truncate(size)


def _all(f, n: int) -> bytes:
    data = f.read(n)
    if len(data) != n:
        raise RoomError("the image is cut off")
    return data


def _squeezed(f, entry: int, bits: int, cluster: int, kind: int) -> bytes:
    shift = 62 - (bits - 8)
    at = entry & ((1 << shift) - 1)
    sectors = (entry >> shift) & ((1 << (bits - 8)) - 1)
    f.seek(at)
    packed = f.read((sectors + 1) * 512 - (at & 511))
    try:
        if kind == 0:
            data = zlib.decompressobj(-15).decompress(packed, cluster)
        else:
            data = _zstd(packed, cluster)
    except (zlib.error, ValueError, OSError) as exc:
        raise RoomError(f"the image is damaged ({type(exc).__name__})") from None
    if len(data) != cluster:
        raise RoomError("the image is damaged")
    return data


def _zstd(packed: bytes, cluster: int) -> bytes:
    with contextlib.suppress(ImportError):
        from compression import zstd  # Python 3.14

        return zstd.ZstdDecompressor().decompress(packed, cluster)
    raise RoomError("this qcow2 image is packed with zstd, which this Colleo cannot read; use another image")
