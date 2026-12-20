#!/usr/bin/env bash
# Builds, signs, notarizes and staples dist/AmbientBGMMenubar.app, then installs
# it into /Applications. A running copy is left alone; restart it when ready.
#
#   scripts/local-deploy.sh
#
# Notarization uses credentials stored in the Keychain by
# `xcrun notarytool store-credentials <profile>`.
set -euo pipefail

cd "$(dirname "$0")/.."
[ "$(uname -s)" = Darwin ] || { echo "macOS is required." >&2; exit 1; }

SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Cyberneura K.K. (2YN5TLNQ9J)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-cyberneura-notary}"
DEST_DIR="${DEST_DIR:-/Applications}"
DEST_DIR="$(cd "$DEST_DIR" && pwd -P)"
NAME=AmbientBGMMenubar
APP="$PWD/dist/$NAME.app"
DEST="$DEST_DIR/$NAME.app"

WORK=""
STAGING=""
LOCK="$DEST_DIR/.$NAME.local-deploy.lock"
LOCKED=""
cleanup() {
  local keep_staging=""
  if [ -n "$STAGING" ] && [ ! -e "$DEST" ] && [ ! -L "$DEST" ] &&
     { [ -e "$STAGING/previous.app" ] || [ -L "$STAGING/previous.app" ]; }; then
    if ! mv "$STAGING/previous.app" "$DEST"; then
      echo "Restore the previous app from $STAGING/previous.app." >&2 || true
      keep_staging=1
    fi
  fi
  if [ -n "$STAGING" ] && [ -z "$keep_staging" ]; then rm -rf "$STAGING" || true; fi
  if [ -n "$WORK" ]; then rm -rf "$WORK" || true; fi
  if [ -n "$LOCKED" ]; then rmdir "$LOCK" || true; fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Held in DEST_DIR, not in the checkout: a second run (from any checkout) would
# rebuild dist/ under the first, and its final mv into an existing $DEST moves
# the bundle inside the installed one instead of replacing it.
if ! mkdir "$LOCK"; then
  echo "Could not take $LOCK: another local deploy is running (remove it if not), or $DEST_DIR is not writable." >&2
  exit 1
fi
LOCKED=1

# Fail before building if the notarization credentials are unavailable.
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" --output-format json >/dev/null

scripts/make-app.sh --sign "$SIGN_IDENTITY"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/ambientbgm-notarize.XXXXXX")
ditto -c -k --keepParent "$APP" "$WORK/app.zip"
SUBMIT_STATUS=0
xcrun notarytool submit "$WORK/app.zip" --keychain-profile "$NOTARY_PROFILE" \
  --wait --output-format json > "$WORK/result.json" || SUBMIT_STATUS=$?
cat "$WORK/result.json"
if [ "$SUBMIT_STATUS" -ne 0 ] || ! python3 -c \
  'import json,sys; sys.exit(json.load(open(sys.argv[1])).get("status") != "Accepted")' \
  "$WORK/result.json"; then
  echo "Notarization did not complete successfully; the app was not stapled." >&2
  exit 1
fi
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"

# Staged in DEST_DIR so that the final swap is a rename on the same volume,
# and the previous app is put back if the swap fails halfway.
STAGING="$(mktemp -d "$DEST_DIR/.notarized-deploy.XXXXXX")"
ditto "$APP" "$STAGING/$NAME.app"
codesign --verify --deep --strict "$STAGING/$NAME.app"
xcrun stapler validate "$STAGING/$NAME.app"
if [ -e "$DEST" ] || [ -L "$DEST" ]; then mv "$DEST" "$STAGING/previous.app"; fi
mv "$STAGING/$NAME.app" "$DEST"
echo "Installed notarized app: $DEST"
echo "Restart AmbientBGM Menubar when ready. A running copy has not been closed."
