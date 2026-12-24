#!/bin/sh
# Builds what Colleo's sandboxes need on the Mac: the engine (colleo-room) and
# the small program inside every room (colleo-door).
#   sh rooms/build.sh <out dir> [signing identity]
# Writes colleo-room-<version>-mac-arm64.tar.gz and prints the lines for
# src/colleo/rooms/pins.json. Needs Xcode 26 and Rust with the target
# aarch64-unknown-linux-musl. COLLEO_ROOM_BUILD keeps the build folder.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(mkdir -p "$1" && cd "$1" && pwd)
identity=${2:--}
version=1.0.0
tmp=$(mktemp -d "${TMPDIR:-/tmp}/colleo-room.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
work=${COLLEO_ROOM_BUILD:-$tmp/build}
swift build -c release --package-path "$here" --scratch-path "$work/swift" --only-use-versions-from-resolved-file
CARGO_TARGET_DIR="$work/door" CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER=rust-lld \
  cargo build --release --locked --quiet --target aarch64-unknown-linux-musl --manifest-path "$here/door/Cargo.toml"
root="$tmp/root"
mkdir -p "$root"
cp "$work/swift/release/colleo-room" "$work/door/aarch64-unknown-linux-musl/release/colleo-door" "$root/"
strip -x "$root/colleo-room"
codesign --force --options runtime --sign "$identity" --entitlements "$here/room.entitlements" "$root/colleo-room"
cp "$here/NOTICE" "$root/NOTICE"
file="$out/colleo-room-$version-mac-arm64.tar.gz"
COPYFILE_DISABLE=1 tar -czf "$file" -C "$root" colleo-room colleo-door NOTICE
echo "$(wc -c <"$file" | tr -d ' ') $(shasum -a 256 "$file" | cut -d' ' -f1)"
