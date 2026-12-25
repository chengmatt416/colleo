#!/bin/sh
# From a fresh clone to a working Colleo.app in one command.
#
#   scripts/install.sh            Python brain in .venv + Colleo.app (release build)
#   scripts/install.sh --debug    faster debug build of the app
#   scripts/install.sh --brain    only the Python brain (no Swift build)
#   scripts/install.sh --open     open Colleo.app when done
#   COLLEO_SIGNING=adhoc scripts/install.sh
#                                 ad-hoc signature (make app-adhoc)
#
# The app is signed with a stable identity by default, so macOS keeps its
# permissions when you rebuild (public #831; see app/scripts/bundle.sh for
# which identity, and the build output for how to undo it).
#
# Needs macOS 14+, the Command Line Tools (Swift 6) and Python 3.11+ (or uv,
# which fetches Python for you). Installs pinned dependencies only, into
# .venv inside this folder. Writes one small file that tells the app where
# its brain lives: ~/Library/Application Support/Colleo/brain.json.
# Nothing is installed system-wide and no key is asked for here.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_BUILD=1
OPEN=0
PY_ORACLE=0
for arg in "$@"; do
  case "$arg" in
    --debug) COLLEO_CONFIG=debug; export COLLEO_CONFIG ;;
    --brain) APP_BUILD=0 ;;
    --open) OPEN=1 ;;
    --python-oracle) PY_ORACLE=1 ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg (see --help)"; exit 2 ;;
  esac
done

step() { printf '\n==> %s\n' "$1"; }
fail() { printf '\nerror: %s\n' "$1" >&2; exit 1; }
START=$(date +%s)

[ "$(uname -s)" = Darwin ] || fail "Colleo runs on macOS only."
MACOS_MAJOR=$(sw_vers -productVersion | cut -d. -f1)
[ "$MACOS_MAJOR" -ge 14 ] || fail "Colleo needs macOS 14 or newer (this Mac has $(sw_vers -productVersion))."

# ---------------------------------------------------------------- Rust brain
step "Rust brain (colleo)"
RUST_BIN=""
if command -v rustup >/dev/null 2>&1; then
  TOOLCHAIN_BIN="$(dirname "$(rustup which --toolchain 1.98.1 cargo)")"
  export PATH="$TOOLCHAIN_BIN:$PATH"
fi
if command -v cargo >/dev/null 2>&1; then
  cargo build --locked --release --manifest-path "$ROOT/clients/Cargo.toml" -p colleo-cli
  RUST_BIN="$ROOT/clients/target/release/colleo"
  "$RUST_BIN" --version >/dev/null || fail "the Rust brain did not start"
  echo "    Rust brain built at $RUST_BIN"
else
  fail "cargo is missing (install Rust 1.98.1 with rustup)"
fi

# ---------------------------------------------------------------- Optional Python oracle
VENV="$ROOT/.venv"
if [ "$PY_ORACLE" = 1 ]; then
step "Python oracle (.venv)"
UV="$(command -v uv || true)"
pick_python() {
  for name in python3.13 python3.12 python3.11 python3; do
    p="$(command -v "$name" || true)"
    [ -n "$p" ] || continue
    if "$p" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
      echo "$p"; return 0
    fi
  done
  return 1
}
if [ ! -x "$VENV/bin/python" ] || ! "$VENV/bin/python" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
  rm -rf "$VENV"
  if [ -n "$UV" ]; then
    "$UV" venv --quiet --no-python-downloads --python ">=3.12,<3.14" "$VENV" 2>/dev/null \
      || "$UV" venv --quiet --python ">=3.11" "$VENV"
  else
    PY="$(pick_python)" || fail "Python 3.11 or newer is missing."
    "$PY" -m venv "$VENV"
  fi
fi
echo "    $("$VENV/bin/python" --version) at $VENV"
TARGET="$ROOT"
if "$VENV/bin/python" -c 'import sys; sys.exit(0 if (3, 12) <= sys.version_info[:2] < (3, 14) else 1)' 2>/dev/null; then
  TARGET="$ROOT[local-stt]"
fi
if [ -n "$UV" ]; then
  "$UV" pip install --quiet --python "$VENV/bin/python" -e "$TARGET"
else
  "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check -e "$TARGET"
fi
"$VENV/bin/python" -m colleo.cli --version >/dev/null || fail "the Python oracle did not import"
fi

# Tell the app where its brain is. Paths only, never keys.
SUPPORT="$HOME/Library/Application Support/Colleo"
mkdir -p "$SUPPORT"
if [ -x "$VENV/bin/python" ]; then
  printf '{\n  "rust": "%s",\n  "python": "%s",\n  "root": "%s"\n}\n' "$RUST_BIN" "$VENV/bin/python" "$ROOT" > "$SUPPORT/brain.json"
else
  printf '{\n  "rust": "%s",\n  "root": "%s"\n}\n' "$RUST_BIN" "$ROOT" > "$SUPPORT/brain.json"
fi
echo "    recorded in $SUPPORT/brain.json"

# ---------------------------------------------------------------- Swift app
if [ "$APP_BUILD" = 1 ]; then
  step "Colleo.app (Swift)"
  command -v swift >/dev/null 2>&1 || fail "Swift is missing. Install the Command Line Tools: xcode-select --install"
  SWIFT_VERSION=$(swift --version 2>/dev/null | sed -n 's/.*Swift version \([0-9]*\)\..*/\1/p' | head -1)
  [ "${SWIFT_VERSION:-0}" -ge 6 ] || fail "Swift 6 or newer is needed (found: $(swift --version 2>&1 | head -1)). Update the Command Line Tools."
  # A source build keeps its permissions across rebuilds unless told otherwise.
  COLLEO_SIGNING="${COLLEO_SIGNING:-stable}" "$ROOT/app/scripts/bundle.sh"
fi

# ---------------------------------------------------------------- done
END=$(date +%s)
step "Ready in $((END - START)) s"
if [ "$APP_BUILD" = 1 ]; then
  echo "    open app/build/Colleo.app     the app starts its brain by itself"
fi
echo "    make doctor                     check permissions and keys, with fixes in plain words"
echo "    make brain                      run the brain by hand (for the CLI or another client)"
if [ "$OPEN" = 1 ] && [ "$APP_BUILD" = 1 ]; then
  open "$ROOT/app/build/Colleo.app"
fi
