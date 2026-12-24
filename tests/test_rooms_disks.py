"""Disk images for virtual machines: fetching with a check, and qcow2."""

import asyncio
import hashlib
import io
import struct
import tarfile
import zlib

import httpx
import pytest

from colleo.rooms import disks
from colleo.rooms.engine import RoomError
from colleo.rooms.store import Rooms

C = 1 << 16


def qcow2(clusters: dict[int, bytes], size: int, *, backing=0, version=3, wants=0, squeeze=()) -> bytes:
    """Header, one table of tables, one table, then the data."""
    body, table, at = bytearray(), [0] * (C // 8), 3 * C
    for i, data in clusters.items():
        if i in squeeze:
            z = zlib.compressobj(9, zlib.DEFLATED, -15)
            packed = z.compress(data) + z.flush()
            sectors = (at % 512 + len(packed) - 1) // 512
            table[i] = 1 << 62 | sectors << 54 | at
            packed = packed.ljust(-(-len(packed) // C) * C, b"\0")
        else:
            table[i], packed = 1 << 63 | at, data
        body += packed
        at += len(packed)
    head = struct.pack(">4sIQIIQIIQ", b"QFI\xfb", version, backing, 0, 16, size, 0, 1, C)
    head = head.ljust(72, b"\0") + struct.pack(">QQQII", wants, 0, 0, 4, 104)
    return (
        head.ljust(C, b"\0")
        + struct.pack(">Q", 1 << 63 | 2 * C).ljust(C, b"\0")
        + struct.pack(f">{C // 8}Q", *table)
        + body
    )


def test_qcow2_becomes_the_same_disk(tmp_path):
    a, b = bytes(range(256)) * 256, b"hello" * 13107 + b"!"
    (tmp_path / "q").write_bytes(qcow2({0: a, 5: b, 7: a}, 10 * C - 512, squeeze={5}))
    disks.unpack(tmp_path / "q", tmp_path / "raw")
    raw = (tmp_path / "raw").read_bytes()
    assert len(raw) == 10 * C - 512
    assert raw[:C] == a and raw[5 * C : 6 * C] == b and raw[7 * C : 8 * C] == a
    assert not any(raw[C : 5 * C]) and not any(raw[8 * C :])


@pytest.mark.parametrize("more", [{"backing": 4096}, {"wants": 4}, {"wants": 2}, {"version": 4}])
def test_a_qcow2_that_needs_other_files_or_is_damaged_is_refused(tmp_path, more):
    (tmp_path / "q").write_bytes(qcow2({0: b"x" * C}, C, **more))
    with pytest.raises(RoomError):
        disks.unpack(tmp_path / "q", tmp_path / "raw")


def test_nonsense_is_refused(tmp_path):
    whole = qcow2({0: b"x" * C}, C)
    for i, data in enumerate([b"", b"<html>", whole[: C + 3], whole[:40], b"\x1f\x8bxx", b"QFI\xfb" + b"\xff" * 200]):
        (tmp_path / f"q{i}").write_bytes(data)
        with pytest.raises(RoomError):
            disks.unpack(tmp_path / f"q{i}", tmp_path / "raw")


def packed(raw: bytes) -> bytes:
    b = io.BytesIO()
    with tarfile.open(fileobj=b, mode="w:xz") as t:
        m = tarfile.TarInfo("disk.raw")
        m.size = len(raw)
        t.addfile(m, io.BytesIO(raw))
    return b.getvalue()


@pytest.fixture
def web(monkeypatch):
    """Pages by address; names that contain `home` are at home."""
    pages: dict[str, httpx.Response] = {}
    real = httpx.AsyncClient

    def answer(request):
        return pages.get(str(request.url)) or httpx.Response(404)

    monkeypatch.setattr(
        httpx, "AsyncClient", lambda **k: real(transport=httpx.MockTransport(answer), timeout=k["timeout"])
    )

    async def outside(url):
        if "home" in url or not url.startswith("https://"):
            raise RoomError("not on the public internet")

    monkeypatch.setattr(disks, "_outside", outside)
    return pages


def test_an_image_is_checked_and_fetched_once(web, tmp_path):
    url, sums = disks.KNOWN["debian"]
    raw = b"boot" + bytes(3 << 20) + b"end"
    file = packed(raw)
    web["https://mirror.example/x"] = httpx.Response(200, content=file)
    web[url] = httpx.Response(302, headers={"location": "https://mirror.example/x"})
    web[sums] = httpx.Response(200, text=f"{hashlib.sha512(file).hexdigest()}  {url.rpartition('/')[2]}\n")
    said = []
    got = asyncio.run(disks.ready(tmp_path / "i", url, said.append))
    assert got.read_bytes() == raw and said == ["fetching", "unpacking"]
    web.clear()
    assert asyncio.run(disks.ready(tmp_path / "i", url)) == got
    assert [p.name for p in (tmp_path / "i").iterdir()] == [got.name]


def test_a_changed_image_or_a_way_home_is_thrown_away(web, tmp_path):
    url, sums = disks.KNOWN["debian"]
    web[url] = httpx.Response(200, content=packed(b"x"))
    web[sums] = httpx.Response(200, text=f"{'0' * 128}  {url.rpartition('/')[2]}\n")
    with pytest.raises(RoomError, match="not what its maker"):
        asyncio.run(disks.ready(tmp_path / "i", url))
    web["https://a.example/i"] = httpx.Response(302, headers={"location": "https://nas.home/i"})
    with pytest.raises(RoomError, match="public"):
        asyncio.run(disks.ready(tmp_path / "i", "https://a.example/i"))
    assert not list((tmp_path / "i").iterdir())


def test_the_check_of_an_address_itself():
    for bad in ("http://example.com/x", "https://127.0.0.1/x", "https://localhost/x", "https://192.168.1.4/x"):
        with pytest.raises(RoomError):
            asyncio.run(disks._outside(bad))


def test_virtual_machines_and_images_from_home(tmp_path, monkeypatch):
    monkeypatch.setattr("colleo.rooms.store.machine_limits", lambda: (8, 8192))
    r = Rooms(tmp_path)
    vm = r.create("server", "you", kind="vm", spec={"cpus": 2, "memory_gb": 2, "disk_gb": 20})
    assert vm.image == disks.IMAGE and r.disk(vm).name == "disk.raw" and r.find("server") == vm
    for more in (
        {"spec": {"cpus": 1}},
        {"image": "alpine"},
        {"image": "file:///etc/passwd"},
        {"image": "http://a.example/i"},
    ):
        with pytest.raises(RoomError):
            r.create("other", "you", kind="vm", **more)
    for image in ("localhost:5000/x", "192.168.1.2/x", "nas.local/x"):
        with pytest.raises(RoomError):
            r.create("other", "you", image=image)
    with pytest.raises(RoomError):
        r.create("other", "you", kind="windows")
