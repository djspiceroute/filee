#!/bin/zsh
# Make a Filee release: build/release/Filee-<version>.dmg, its .sha256 and release.json.
#
#   ./release.sh                 build (with the unit tests), sign, check, DMG; notarise and staple with a Developer ID
#   ./release.sh --check         say what is set up for a notarised release; build and change nothing
#   ./release.sh --skip-build    use the build/Filee.app that ./build.sh made (CI does this)
#   ./release.sh --no-notarize   Developer ID signed, but not sent to Apple (a local try-out)
#   ./release.sh --allow-dirty   release with uncommitted changes (refused by default with a Developer ID)
#
# Two modes, picked from the signing identity ($FILEE_SIGN_IDENTITY, else .private/signing.env, as build.sh does):
#   developer-id  The identity is a "Developer ID Application: ..." certificate in the keychain. The app and the DMG
#                 are signed with the hardened runtime and a secure timestamp, notarised with notarytool (keychain
#                 profile $FILEE_NOTARY_PROFILE, default "filee"), stapled, and checked with spctl and stapler.
#                 Any failed step stops the release. Opens on other Macs with the standard prompt only.
#   ad hoc        No identity: the app is signed ad hoc and the DMG is Filee-<version>-adhoc.dmg. It runs on this
#                 Mac; on other Macs Gatekeeper blocks it (System Settings > Privacy & Security > Open Anyway).
# Another identity (Apple Development, say) signs but can't be notarised: it's treated like --no-notarize.
#
# Setting up notarisation once (the password is a secret: type it yourself, never put it in the repo):
#   1. account.apple.com > Sign-In and Security > App-Specific Passwords: make one named "notarytool".
#   2. xcrun notarytool store-credentials filee --apple-id <Apple ID e-mail> --team-id <TEAMID>
#   3. Put FILEE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" in .private/signing.env.
#   ./release.sh --check then says "ready".
#
# This script never publishes anything: it makes files in build/release/. Uploading them is a separate, manual step.

set -euo pipefail
cd "${0:A:h}"

CHECK=false
SKIP_BUILD=false
NOTARIZE=true
ALLOW_DIRTY=false
for arg in "$@"; do
  case "$arg" in
    --check) CHECK=true ;;
    --skip-build) SKIP_BUILD=true ;;
    --no-notarize) NOTARIZE=false ;;
    --allow-dirty) ALLOW_DIRTY=true ;;
    -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "❌ unknown option: $arg (see ./release.sh --help)" >&2; exit 2 ;;
  esac
done

fail() { echo "❌ $1" >&2; [[ -n "${2:-}" ]] && echo "   $2" >&2; exit 1; }
step() { echo "▸ $1"; }

if [[ -z "${FILEE_SIGN_IDENTITY:-}" && -f .private/signing.env ]]; then
  source .private/signing.env
fi
IDENTITY="${FILEE_SIGN_IDENTITY:--}"
PROFILE="${FILEE_NOTARY_PROFILE:-filee}"

DIRTY=false
if git rev-parse --git-dir >/dev/null 2>&1 && [[ -n "$(git status --porcelain)" ]]; then
  DIRTY=true
fi

# Mode. The identity must be in the keychain, or codesign fails halfway through.
MODE=adhoc
if [[ "$IDENTITY" != "-" ]]; then
  if [[ "$IDENTITY" == "Developer ID Application:"* ]]; then
    MODE=developer-id
  else
    MODE=signed
    NOTARIZE=false
  fi
fi
[[ "$MODE" == adhoc ]] && NOTARIZE=false

if $DIRTY && ! $ALLOW_DIRTY && ! $CHECK; then
  if [[ "$MODE" == developer-id ]]; then
    fail "uncommitted changes: a release is built from a commit" "commit first, or pass --allow-dirty"
  fi
  echo "⚠️  uncommitted changes (fine for an ad hoc DMG)"
fi

if [[ "$IDENTITY" != "-" ]]; then
  # Read the whole output first: under pipefail, grep -q exiting early can SIGPIPE the writer and fail the pipe.
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  if ! grep -qF "\"$IDENTITY\"" <<< "$IDENTITIES"; then
    fail "signing identity not in the keychain: $IDENTITY" \
      "security find-identity -v -p codesigning lists the ones you have"
  fi
fi

# The notary profile is checked before the build, so a missing one fails in seconds, not after it.
PROFILE_OK=false
if [[ "$MODE" == developer-id ]]; then
  if xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    PROFILE_OK=true
  fi
fi

if $CHECK; then
  echo "Signing identity:  ${IDENTITY/#-/none (ad hoc)}"
  echo "Mode:              $MODE"
  if [[ "$MODE" == developer-id ]]; then
    if $PROFILE_OK; then echo "Notary profile:    $PROFILE (works)"
    else echo "Notary profile:    $PROFILE (missing or refused: xcrun notarytool store-credentials $PROFILE ...)"; fi
  fi
  echo "Working tree:      $($DIRTY && echo 'uncommitted changes' || echo clean)"
  if [[ "$MODE" == developer-id ]] && $PROFILE_OK; then
    echo "✅ ready for a notarised release"
  else
    echo "⚠️  not ready for a notarised release: ./release.sh makes an ${MODE/adhoc/ad hoc} DMG"
  fi
  exit 0
fi

if [[ "$MODE" == developer-id ]] && $NOTARIZE && ! $PROFILE_OK; then
  fail "notary profile \"$PROFILE\" missing or refused" \
    "xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID e-mail> --team-id <TEAMID> (or --no-notarize)"
fi

start=$(date +%s)
APP=build/Filee.app
OUT=build/release

# 1. Build. build.sh signs with the same identity, hardened runtime, and a secure timestamp with a real identity.
if $SKIP_BUILD; then
  [[ -d "$APP" ]] || fail "no $APP: run ./build.sh first, or drop --skip-build"
  step "using the existing $APP"
else
  step "build (./build.sh --test)"
  ./build.sh --test
fi

VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
BUILD=$(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")
[[ -n "$VERSION" && -n "$BUILD" ]] || fail "no version in $APP/Contents/Info.plist"

# 2. Check the app's signature: valid, hardened runtime, the right identity, a timestamp with a real identity.
step "check the app's signature"
codesign --verify --strict --deep "$APP" || fail "the app's signature doesn't verify"
SIG=$(codesign -dvv "$APP" 2>&1)
[[ "$SIG" =~ 'flags=0x[0-9a-f]+\([^)]*runtime' ]] || fail "the app isn't signed with the hardened runtime" "notarisation requires it"
if [[ "$MODE" == adhoc ]]; then
  [[ "$SIG" == *"Signature=adhoc"* ]] || fail "expected an ad hoc signature" "$APP was signed with another identity"
else
  [[ "$SIG" == *"Authority=$IDENTITY"* ]] || fail "the app isn't signed with $IDENTITY" "rebuild without --skip-build"
  [[ "$SIG" == *"Timestamp="* ]] || fail "the app's signature has no secure timestamp" "notarisation requires it"
fi
ENTITLEMENTS="$(codesign -d --entitlements - "$APP" 2>/dev/null || true)"
grep -q "com.apple.security.automation.apple-events" <<< "$ENTITLEMENTS" \
  || fail "the app's entitlements are missing com.apple.security.automation.apple-events"

rm -rf "$OUT"
mkdir -p "$OUT"
NAME="Filee-$VERSION"
[[ "$MODE" == adhoc ]] && NAME="$NAME-adhoc"
DMG="$OUT/$NAME.dmg"

# notarise <file>: submit, wait, stop with Apple's log on anything but Accepted.
notarise() {
  local file=$1 label=$2 json="$OUT/notary-$2.json"
  step "notarise the $label (a few minutes)"
  if ! xcrun notarytool submit "$file" --keychain-profile "$PROFILE" --wait --output-format json > "$json"; then
    fail "notarytool submit failed for the $label" "$json"
  fi
  local result
  result=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("status",""), d.get("id",""))' "$json")
  local nstatus=${result%% *} nid=${result#* }
  if [[ "$nstatus" != Accepted ]]; then
    [[ -n "$nid" ]] && xcrun notarytool log "$nid" --keychain-profile "$PROFILE" "$OUT/notary-$label-log.json" >/dev/null 2>&1 || true
    fail "Apple didn't accept the $label: ${nstatus:-no status}" "the reasons: $OUT/notary-$label-log.json"
  fi
}

# 3. Notarise and staple the app itself, so it opens offline once dragged out of the DMG.
if $NOTARIZE; then
  ditto -c -k --keepParent "$APP" "$OUT/Filee-notarize.zip"
  notarise "$OUT/Filee-notarize.zip" app
  rm -f "$OUT/Filee-notarize.zip"
  step "staple the app"
  xcrun stapler staple "$APP" >/dev/null || fail "stapler couldn't staple the app"
fi

# 4. The DMG: Filee next to an Applications link, so it's dragged across.
step "make $DMG"
STAGE="$OUT/stage"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Filee.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Filee $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null \
  || fail "hdiutil couldn't make the DMG"
rm -rf "$STAGE"

if [[ "$MODE" != adhoc ]]; then
  step "sign the DMG"
  codesign --force --sign "$IDENTITY" --timestamp "$DMG" || fail "codesign couldn't sign the DMG"
  codesign --verify --strict "$DMG" || fail "the DMG's signature doesn't verify"
fi

# 5. Notarise and staple the DMG, then check both as Gatekeeper would.
GATEKEEPER="not checked (not notarised)"
if $NOTARIZE; then
  notarise "$DMG" dmg
  step "staple the DMG"
  xcrun stapler staple "$DMG" >/dev/null || fail "stapler couldn't staple the DMG"
  step "Gatekeeper check"
  xcrun stapler validate "$APP" >/dev/null || fail "the app's ticket doesn't validate"
  xcrun stapler validate "$DMG" >/dev/null || fail "the DMG's ticket doesn't validate"
  APP_GK=$(spctl -a -vv -t exec "$APP" 2>&1) || fail "Gatekeeper rejects the app" "$APP_GK"
  [[ "$APP_GK" == *"Notarized Developer ID"* ]] || fail "Gatekeeper doesn't see a notarised app" "$APP_GK"
  DMG_GK=$(spctl -a -vv -t open --context context:primary-signature "$DMG" 2>&1) \
    || fail "Gatekeeper rejects the DMG" "$DMG_GK"
  GATEKEEPER="accepted (Notarized Developer ID)"
fi

# 6. Checksum and a summary for the release notes.
SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
echo "$SHA  $NAME.dmg" > "$DMG.sha256"
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
python3 - "$OUT/release.json" <<EOF
import json, sys
json.dump({
    "version": "$VERSION", "build": "$BUILD", "mode": "$MODE", "notarized": $($NOTARIZE && echo True || echo False),
    "dmg": "$NAME.dmg", "sha256": "$SHA", "commit": "$COMMIT", "dirty": $($DIRTY && echo True || echo False),
    "gatekeeper": "$GATEKEEPER",
}, open(sys.argv[1], "w"), indent=2)
EOF

size=$(du -h "$DMG" | cut -f1)
echo "✅ $DMG ($size, $MODE) in $(( $(date +%s) - start ))s"
echo "   sha256 $SHA"
case "$MODE" in
  adhoc) echo "⚠️  ad hoc: Gatekeeper blocks it on other Macs. Set a Developer ID for a notarised release (./release.sh --check)." ;;
  *) $NOTARIZE || echo "⚠️  not notarised: Gatekeeper blocks it on other Macs." ;;
esac
