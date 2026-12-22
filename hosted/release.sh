#!/bin/sh
# Put the files of dist/download (scripts/sign_release.py) on the website.
# latest.json goes last: the page then never names a file that is not there.
set -eu
cd "$(dirname "$0")"
put() { wrangler r2 object put "colleo-releases/$1" --file "../dist/download/$1" --content-type "$2" --remote >/dev/null; echo "    $1"; }
put Colleo.dmg application/x-apple-diskimage
put SHA256SUMS "text/plain; charset=utf-8"
put latest.json application/json
