#!/bin/sh
# Builds Colleo's version of Ardia's agent control framework (see NOTICE).
#   sh browser/build.sh <out dir>
# Writes colleo-browse-<version>-<platform>.tar.gz for this Mac's two processor
# kinds (or this Linux machine) and prints the lines for src/colleo/browser/pins.json.
# Needs git, bun and a C compiler.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(mkdir -p "$1" && cd "$1" && pwd)
commit=8a8fd6935bc9aaa801bc6cf3e631fe4d87d687f7
version=0.12.1.dev0
work=$(mktemp -d "${TMPDIR:-/tmp}/colleo-browse.XXXXXX")
trap 'rm -rf "$work"' EXIT
git -c core.hooksPath=/dev/null init -q "$work/src"
cd "$work/src"
git fetch -q --depth 1 https://github.com/ardia-browser/plugins.git "$commit"
git -c core.hooksPath=/dev/null checkout -q FETCH_HEAD
[ "$(git rev-parse HEAD)" = "$commit" ] || { echo "build.sh: not the pinned commit" >&2; exit 1; }
git apply "$here/colleo.patch"
case $(uname -s)-$(uname -m) in
  Darwin-*) targets="mac-arm64:bun-darwin-arm64 mac-x64:bun-darwin-x64" ;;
  Linux-x86_64) targets="linux-x64:bun-linux-x64-baseline" ;;
  Linux-aarch64|Linux-arm64) targets="linux-arm64:bun-linux-arm64" ;;
  *) echo "build.sh: not for this system" >&2; exit 64 ;;
esac
for t in $targets; do
  name=${t%%:*} root="$work/$name"
  mkdir -p "$root/bin"
  sh plugins/cli/ts/scripts/build.sh --version "$version" --bun-only --target "${t#*:}" --out "$root/bin/colleo-browse" >/dev/null
  cp LICENSE "$root/LICENSE"
  cp "$here/NOTICE" "$root/NOTICE"
  file="$out/colleo-browse-$version-$name.tar.gz"
  tar -czf "$file" -C "$root" bin LICENSE NOTICE
  sum=$( (command -v sha256sum >/dev/null && sha256sum "$file" || shasum -a 256 "$file") | cut -d' ' -f1)
  echo "$name $(wc -c <"$file" | tr -d ' ') $sum"
done
