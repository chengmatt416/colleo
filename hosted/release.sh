#!/bin/sh
# Put the files of dist/download (scripts/sign_release.py) on the website.
# latest.json goes last: the page then never names a file that is not there.
set -eu
cd "$(dirname "$0")"
put() { wrangler r2 object put "colleo-releases/$1" --file "../dist/download/$1" --content-type "$2" --remote >/dev/null; echo "    $1"; }
# The browser plugin's control program (sh browser/build.sh ../dist/download/browser), as pinned in the app.
for f in ../dist/download/browser/*.tar.gz; do
  [ -f "$f" ] || continue
  grep -q "$(shasum -a 256 "$f" | cut -d' ' -f1)" ../src/colleo/browser/pins.json || { echo "$f is not the pinned one" >&2; exit 1; }
  put "browser/$(basename "$f")" application/gzip
done
# The sandboxes' engine (sh rooms/build.sh ../dist/download/rooms), as pinned in the app.
for f in ../dist/download/rooms/*.tar.gz; do
  [ -f "$f" ] || continue
  grep -q "$(shasum -a 256 "$f" | cut -d' ' -f1)" ../src/colleo/rooms/pins.json || { echo "$f is not the pinned one" >&2; exit 1; }
  put "rooms/$(basename "$f")" application/gzip
done
put Colleo.dmg application/x-apple-diskimage
put SHA256SUMS "text/plain; charset=utf-8"
put latest.json application/json
