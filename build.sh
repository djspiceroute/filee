#!/bin/zsh
# Build Filee.app.
#
#   ./build.sh            Release build into build/Filee.app, signed with your signing identity (see below)
#   ./build.sh --install  also copy it to /Applications/Filee.app (quits a running Filee first)
#   ./build.sh --test     run the FileeCore unit tests first
#
# Steps: app icon (AppIcon.icon from assets/AppIcon.svg), XcodeGen project, xcodebuild, codesign.
#
# Signing identity: $FILEE_SIGN_IDENTITY, else FILEE_SIGN_IDENTITY in .private/signing.env (git-ignored), for example
#   FILEE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
# Without one, the app is signed ad hoc: it runs, but macOS asks again for folder access after each rebuild.
# A Developer ID + hardened runtime + a stable bundle id keep macOS permission grants across rebuilds.

set -euo pipefail
cd "${0:A:h}"

INSTALL=false
TEST=false
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=true ;;
    --test) TEST=true ;;
  esac
done

start=$(date +%s)
RES=FileeMac/Resources
if [[ -z "${FILEE_SIGN_IDENTITY:-}" && -f .private/signing.env ]]; then
  source .private/signing.env
fi
IDENTITY="${FILEE_SIGN_IDENTITY:--}"
mkdir -p "$RES" build

if $TEST; then
  echo "🧪 FileeCore tests"
  # The failing tests' own lines first (the last 3 lines alone hid which tests failed), then the totals.
  (cd FileeCore && swift test 2>&1 | grep -E "Executed .* tests|error:" | tail -40)
fi

# 1. App icon: the Path chevrons (DJ's final pick, 20th December 2026), layered for Icon Composer so macOS 26 draws
#    it in Default, Dark, Tinted and Clear: FileeMac/Resources/AppIcon.icon, written by app_icon.py from
#    assets/AppIcon.svg and assets/app-icon-variants/AppIcon-dark.svg (the art isn't redrawn). actool compiles it into
#    Assets.car and AppIcon.icns. Rewritten when an SVG changes.
if [[ ! -f "$RES/AppIcon.icon/icon.json" || assets/AppIcon.svg -nt "$RES/AppIcon.icon/icon.json" \
   || assets/app-icon-variants/AppIcon-dark.svg -nt "$RES/AppIcon.icon/icon.json" ]]; then
  echo "🎨 App icon"
  python3 app_icon.py
fi

# 2. Project and build (unsigned; signed below).
echo "🛠  xcodegen"
xcodegen generate --quiet
echo "🛠  xcodebuild (Release)"
if ! xcodebuild -project Filee.xcodeproj -scheme Filee -configuration Release -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO -quiet build > build/xcodebuild.log 2>&1; then
  grep -E "error:" build/xcodebuild.log | sort -u | head -40 >&2
  echo "❌ build failed (build/xcodebuild.log)" >&2
  exit 1
fi
APP=build/DerivedData/Build/Products/Release/Filee.app
rm -rf build/Filee.app
cp -R "$APP" build/Filee.app

# 3. Sign.
echo "🔏 codesign"
if [[ "$IDENTITY" == "-" ]]; then
  echo "⚠️  no signing identity: ad-hoc signature (set FILEE_SIGN_IDENTITY, see the top of this file)"
  codesign --force --sign - --options runtime --entitlements FileeMac/Filee.entitlements build/Filee.app
else
  codesign --force --sign "$IDENTITY" --options runtime --timestamp \
    --entitlements FileeMac/Filee.entitlements build/Filee.app
fi
codesign --verify --strict build/Filee.app

# Quits a running Filee and waits until it's gone. It asks first while files are being copied (SPEC 5.6), and its app must not be
# replaced under it: no answer, no install.
quit_filee() {
  pgrep -f /Applications/Filee.app/Contents/MacOS/Filee >/dev/null || return 0
  # In the background: it returns only once the question is answered.
  osascript -e 'tell application "Filee" to quit' >/dev/null 2>&1 &
  for _ in $(seq 50); do
    pgrep -f /Applications/Filee.app/Contents/MacOS/Filee >/dev/null || return 0
    sleep 0.2
  done
  echo "❌ Filee is still running (it may be asking about a copy): nothing was installed. Quit it, then run this again." >&2
  exit 1
}

if $INSTALL; then
  quit_filee
  rm -rf /Applications/Filee.app
  cp -R build/Filee.app /Applications/Filee.app
  echo "✅ installed /Applications/Filee.app"
  # The agent CLI on the PATH (agent interface).
  mkdir -p ~/.local/bin && ln -sf "$PWD/filee.py" ~/.local/bin/filee
fi

size=$(du -sh build/Filee.app | cut -f1)
echo "✅ build/Filee.app ($size) in $(( $(date +%s) - start ))s"
