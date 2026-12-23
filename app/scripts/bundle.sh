#!/bin/sh
# Build Colleo.app and FixtureApp.app into app/build/.
#
#   scripts/bundle.sh                  release build, ad-hoc signature
#   COLLEO_CONFIG=debug scripts/bundle.sh debug build (faster, smaller disk use)
#   COLLEO_SIGN_ID="Developer ID Application: Name (TEAMID)" scripts/bundle.sh
#                                      Developer ID signature with hardened runtime
#                                      and a secure timestamp (ready to notarize)
#   COLLEO_SIGNING=stable scripts/bundle.sh
#                                      a stable identity, so macOS keeps the app's
#                                      privacy permissions across rebuilds (this Mac
#                                      only). `make app` uses this (public #831).
#                                      Which identity: the local one if this Mac
#                                      already has it (from an earlier build), else
#                                      your Apple Development identity when there is
#                                      exactly one, else a self-signed one that
#                                      local-identity.sh creates in its own keychain.
#                                      COLLEO_LOCAL_SIGN=1 is the older name.
#   COLLEO_SIGNING=adhoc (the default here, and `make app-adhoc`)
#                                      ad-hoc signature: every rebuild drops the
#                                      permissions. The DMG build (scripts/build_dmg.sh)
#                                      never uses a local identity.
#
# Notarization is a separate, manual step (xcrun notarytool); this script never
# uploads anything.
set -eu
cd "$(dirname "$0")/.."

CONFIG="${COLLEO_CONFIG:-release}"
SIGN_ID="${COLLEO_SIGN_ID:-}"
OUT="build"
# A secure timestamp needs a certificate Apple's timestamp server accepts; a local one has none.
TIMESTAMP="--timestamp"
SIGN_KC=""
# The user's keychain search list, one path per line, without the quotes
# `security list-keychains` prints around each.
keychains() { security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'; }
# Set the search list to the paths on stdin, each one argument (never eval).
set_keychains() {
  set --
  while IFS= read -r kc; do
    [ -n "$kc" ] && set -- "$@" "$kc"
  done
  security list-keychains -d user -s "$@"
}
# Which stable identity. Reads `security find-identity -v -p codesigning` on
# stdin; $1 is 1 when the local signing keychain already exists. Prints
# "local", or "dev <SHA-1> <name>" for the only Apple Development identity.
# The local one wins when it exists: switching identity would drop the grants
# it already holds once more.
sign_choice() {
  if [ "$1" = 1 ]; then cat >/dev/null; echo local; return; fi
  devs="$(grep -E '^[[:space:]]*[0-9]+\) [0-9A-F]{40} "Apple Development: [^"]+"$' || true)"
  if [ -n "$devs" ] && [ "$(printf '%s\n' "$devs" | wc -l | tr -d ' ')" = 1 ]; then
    printf '%s\n' "$devs" | sed -E 's/^[[:space:]]*[0-9]+\) ([0-9A-F]{40}) "(.*)"$/dev \1 \2/'
  else
    echo local
  fi
}

SIGNING="${COLLEO_SIGNING:-adhoc}"
[ "${COLLEO_LOCAL_SIGN:-0}" = 1 ] && SIGNING=stable
case "$SIGNING" in
  adhoc|stable) ;;
  *) echo "error: COLLEO_SIGNING must be adhoc or stable, not $SIGNING" >&2; exit 2 ;;
esac
LOCAL_KC="$HOME/Library/Keychains/colleo-signing.keychain-db"
SIGNED_WITH=""
if [ -n "$SIGN_ID" ]; then
  SIGNED_WITH="the identity in COLLEO_SIGN_ID"
elif [ "$SIGNING" = stable ]; then
  have_local=0
  [ -f "$LOCAL_KC" ] && have_local=1
  choice="$(security find-identity -v -p codesigning 2>/dev/null | sign_choice "$have_local")"
  TIMESTAMP="--timestamp=none"  # a local build needs no secure timestamp (and no network)
  case "$choice" in
    dev\ *)
      SIGN_ID="$(printf '%s\n' "$choice" | cut -d' ' -f2)"
      SIGNED_WITH="your Apple Development identity ($(printf '%s\n' "$choice" | cut -d' ' -f3-))"
      ;;
    *)
      # Read before local-identity.sh: creating its keychain adds it to the list.
      OLD_KCS="$(keychains)"
      trap 'printf "%s\n" "$OLD_KCS" | set_keychains' EXIT
      SIGN_ID="$(scripts/local-identity.sh)"
      SIGN_KC="$LOCAL_KC"
      SIGNED_WITH="the local identity \"Colleo Local Signing\" (its own keychain, $LOCAL_KC)"
      # codesign only finds identities on the user's keychain search list, so add
      # the signing keychain while this script runs; the trap puts the list back.
      printf '%s\n%s\n' "$OLD_KCS" "$SIGN_KC" | set_keychains
      echo "    While it builds, this keychain is added to your keychain search list (security list-keychains);"
      echo "    your list is put back when the build ends."
      ;;
  esac
fi

sign() {
  if [ -n "$SIGN_KC" ]; then codesign --keychain "$SIGN_KC" "$@"; else codesign "$@"; fi
}

echo "==> swift build -c $CONFIG (ColleoApp, FixtureApp, colleo-client, colleo-webkit)"
swift build -c "$CONFIG" --product ColleoApp
swift build -c "$CONFIG" --product FixtureApp
swift build -c "$CONFIG" --product colleo-client
swift build -c "$CONFIG" --product colleo-webkit
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

make_app() {
  name="$1"; exe="$2"; plist="$3"; ents="$4"; icon="${5:-}"
  app="$OUT/$name.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$BIN/$exe" "$app/Contents/MacOS/$name"
  cp "$plist" "$app/Contents/Info.plist"
  if [ -n "$icon" ]; then
    cp "$icon" "$app/Contents/Resources/$(basename "$icon")"
  fi
  if [ "$name" = Colleo ]; then
    # The browser plugin's WebKit version: no download. An app of its own, or
    # macOS would take it for Colleo itself (quit, open and update reach it).
    helper="$app/Contents/Helpers/Colleo Browser.app"
    mkdir -p "$helper/Contents/MacOS" "$helper/Contents/Resources"
    cp "$BIN/colleo-webkit" "$helper/Contents/MacOS/colleo-webkit"
    cp Resources/AppIcon.icns "$helper/Contents/Resources/"
    cp Resources/Browser-Info.plist "$helper/Contents/Info.plist"
    for key in CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
      plutil -replace "$key" -string "$(plutil -extract "$key" raw "$plist")" "$helper/Contents/Info.plist"
    done
    if [ -n "$SIGN_ID" ]; then
      sign --force --options runtime "$TIMESTAMP" --sign "$SIGN_ID" "$helper"
    else
      codesign --force --options runtime --sign - "$helper"
    fi
    # The benchmark's model picks (best overall, best value, best local per
    # provider), read by the app for its defaults and the Models page.
    cp ../src/colleo/model_picks.json "$app/Contents/Resources/model_picks.json"
    # The app's words in every language (Words.swift).
    mkdir -p "$app/Contents/Resources/lang"
    cp ../src/colleo/lang/*.json "$app/Contents/Resources/lang/"
    # macOS shows a language for the app only when the app really has it.
    plutil -replace CFBundleLocalizations -json '["en"]' "$app/Contents/Info.plist"
    for f in ../src/colleo/lang/*.json; do
      plutil -insert CFBundleLocalizations -string "$(basename "$f" .json)" -append "$app/Contents/Info.plist"
    done
    # What macOS itself asks for the app (microphone, screen, Accessibility), in the same languages.
    python3 ../scripts/words.py permissions "$app"
    # The iPad app, shown on an iPad that is a second screen (Sidecar).
    mkdir -p "$app/Contents/Resources/phone"
    cp ../src/colleo/phone/worker/{app.html,app.css,app.js.txt,words.txt,icon.png} "$app/Contents/Resources/phone/"
    # Embed the local Python brain manifest inside the bundle so full app-data
    # wipes (`rm -rf ~/Library/Application Support/Colleo`) never break brain discovery.
    local_root="$(cd .. && pwd)"
    if [ "${COLLEO_FOR_OTHERS:-0}" != 1 ] && [ -x "$local_root/.venv/bin/python" ]; then  # never in a DMG: it names this Mac's folders
      printf '{\n  "python": "%s/.venv/bin/python",\n  "root": "%s"\n}\n' "$local_root" "$local_root" \
        > "$app/Contents/Resources/brain.json"
    fi
  fi
  printf 'APPL????' > "$app/Contents/PkgInfo"
  if [ -n "$SIGN_ID" ]; then
    sign --force --options runtime "$TIMESTAMP" --entitlements "$ents" --sign "$SIGN_ID" "$app"
  else
    codesign --force --options runtime --entitlements "$ents" --sign - "$app"
  fi
  codesign --verify --strict "$app"
  echo "    built $app ($(codesign -dv "$app" 2>&1 | grep -E '^(Identifier|Signature)' | tr '\n' ' '))"
}

mkdir -p "$OUT"
make_app "Colleo" ColleoApp Resources/Colleo-Info.plist Resources/Colleo.entitlements Resources/AppIcon.icns
make_app "FixtureApp" FixtureApp Resources/FixtureApp-Info.plist Resources/FixtureApp.entitlements
# Headless client next to the apps, same signature.
cp "$BIN/colleo-client" "$OUT/colleo-client"
if [ -n "$SIGN_ID" ]; then
  sign --force --options runtime "$TIMESTAMP" --sign "$SIGN_ID" "$OUT/colleo-client"
else
  codesign --force --options runtime --sign - "$OUT/colleo-client"
fi

plutil -lint "$OUT/Colleo.app/Contents/Info.plist" "$OUT/FixtureApp.app/Contents/Info.plist" >/dev/null
echo "==> done: $OUT/Colleo.app $OUT/FixtureApp.app $OUT/colleo-client"
if [ -z "$SIGN_ID" ]; then
  echo "    signing: ad hoc. Each rebuild drops macOS permissions (Screen Recording, Accessibility, Microphone)."
  echo "    make app signs with a stable identity so they stay; COLLEO_SIGN_ID signs with a Developer ID (docs/app.md)."
elif [ "$SIGNING" = stable ] && [ "$SIGNED_WITH" != "the identity in COLLEO_SIGN_ID" ]; then
  echo "    signing: $SIGNED_WITH."
  echo "    Why: macOS ties Screen Recording, Accessibility and Microphone to the signature, so with a stable"
  echo "    one they survive rebuilds. Builds signed this way run only on this Mac."
  echo "    Undo: make app-adhoc (ad-hoc signature, permissions drop on each rebuild)."
  if [ -n "$SIGN_KC" ]; then
    echo "    Remove the local identity: make forget-signing (then allow Colleo again after the next build)."
  fi
fi
