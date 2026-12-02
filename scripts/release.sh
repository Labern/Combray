#!/bin/bash
# Build, Developer-ID-sign, notarize and staple Combray, then (with --publish) ship it.
#
#   scripts/release.sh 0.16.0                                  # build + sign + notarize + verify only
#   scripts/release.sh 0.16.0 --publish --notes "What's new"   # …then GitHub release + Homebrew cask
#
# Produces in dist/:
#   Combray.dmg  — what people download: open it, drag Combray to Applications. No warnings.
#   Combray.zip  — the in-app auto-updater's payload (the same stapled app).
#   Combray.pkg  — kept because every install up to 0.15.x only updates when a release carries BOTH
#                  the .zip and the .pkg; dropping it would strand them. Also what Homebrew installs.
#
# One-time setup on this Mac:
#   1. The "Developer ID Application" certificate in your login keychain (Xcode → Settings →
#      Accounts → Manage Certificates → + → Developer ID Application). Optional: "Developer ID
#      Installer" too, which signs the .pkg.
#   2. Notary credentials, stored in the keychain under the profile name below:
#        xcrun notarytool store-credentials combray-notary \
#          --apple-id <your Apple ID> --team-id <TEAMID> --password <app-specific password>
#      (app-specific password: appleid.apple.com → Sign-In and Security → App-Specific Passwords)
#
# Your letters are never part of any artifact. Before anything runs, the archive is snapshotted
# anyway (an APFS clone — instant, takes no extra space).
set -euo pipefail

VERSION="${1:-}"; shift || true
PUBLISH=0; NOTES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --publish) PUBLISH=1 ;;
    --notes) NOTES="$2"; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: scripts/release.sh X.Y.Z [--publish --notes \"…\"]" >&2; exit 2; }
[ "$PUBLISH" = 0 ] || [ -n "$NOTES" ] || { echo "--publish needs --notes (the updater shows them as \"what's new\")" >&2; exit 2; }

BUNDLE_ID="com.labern.combray"
PROFILE="${COMBRAY_NOTARY_PROFILE:-combray-notary}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/.build/Combray.app"
DIST="$ROOT/dist"
DATA="$HOME/Library/Application Support/Combray"

step() { printf '\n\033[1m▸ %s\033[0m\n' "$*"; }
die()  { printf '\n\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

# ── Preflight ───────────────────────────────────────────────────────────────────────────────────
step "Preflight"
cd "$ROOT"
[ -d "$APP" ] || die "$APP not found — the bundle template (Info.plist, icon) lives there."
PLIST="$APP/Contents/Info.plist"
ACTUAL_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$PLIST")
# The bundle id keys UserDefaults (settings, owner profile) — changing it would orphan them.
[ "$ACTUAL_ID" = "$BUNDLE_ID" ] || die "bundle id is '$ACTUAL_ID', expected '$BUNDLE_ID' — refusing (settings would be orphaned)."

APP_ID="${COMBRAY_SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)}"
[ -n "$APP_ID" ] || die "No 'Developer ID Application' certificate in the keychain (see setup at the top of this script)."
PKG_ID="${COMBRAY_INSTALLER_ID:-$(security find-identity -v | sed -n 's/.*"\(Developer ID Installer: .*\)"/\1/p' | head -1)}"
echo "  app signing:  $APP_ID"
echo "  pkg signing:  ${PKG_ID:-none (pkg ships unsigned — fine for the updater and Homebrew)}"
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
  || die "Notary profile '$PROFILE' not found — run the store-credentials command at the top of this script."
if [ "$PUBLISH" = 1 ]; then command -v gh >/dev/null || die "gh (GitHub CLI) is needed for --publish."; fi

# ── Safety snapshot of the archive ──────────────────────────────────────────────────────────────
if [ -d "$DATA" ]; then
  step "Snapshotting your archive"
  SNAP="$HOME/Library/Application Support/Combray Backups/before-v$VERSION-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$(dirname "$SNAP")"
  cp -cR "$DATA" "$SNAP" 2>/dev/null || ditto "$DATA" "$SNAP"
  echo "  $SNAP"
fi

# ── Build ───────────────────────────────────────────────────────────────────────────────────────
step "Building $VERSION"
swift build -c release
cp .build/release/Combray "$APP/Contents/MacOS/Combray"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$PLIST"
xattr -cr "$APP"     # stray Finder/quarantine attributes make codesign refuse the bundle

# ── Sign (Developer ID, hardened runtime, secure timestamp) ─────────────────────────────────────
step "Signing"
# Nested code first (inside-out), then the bundle. No entitlements: no sandbox, so the archive in
# ~/Library/Application Support/Combray stays exactly where every earlier version put it.
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q "Mach-O"; then
    codesign --force --options runtime --timestamp --sign "$APP_ID" "$f"
  fi
done < <(find "$APP/Contents" -type f ! -path "$APP/Contents/MacOS/Combray" -print0)
codesign --force --options runtime --timestamp --sign "$APP_ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

notarize() {   # $1 = file to submit
  local out; out="$DIST/notary-$(basename "$1").json"
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json > "$out" || true
  local status id
  status=$(plutil -extract status raw -o - "$out" 2>/dev/null || echo "unknown")
  id=$(plutil -extract id raw -o - "$out" 2>/dev/null || echo "")
  if [ "$status" != "Accepted" ]; then
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" || cat "$out"
    die "Notarization of $(basename "$1") returned: $status"
  fi
  echo "  $(basename "$1"): Accepted"
}

rm -rf "$DIST"; mkdir -p "$DIST"

# ── Notarize + staple the app (so it passes Gatekeeper offline, however it's installed) ─────────
step "Notarizing the app (a few minutes)"
ditto -c -k --keepParent "$APP" "$DIST/notarize-app.zip"
notarize "$DIST/notarize-app.zip"
rm "$DIST/notarize-app.zip"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

# ── DMG ─────────────────────────────────────────────────────────────────────────────────────────
step "Building Combray.dmg"
STAGE_DMG="$DIST/stage-dmg"
mkdir -p "$STAGE_DMG"
ditto "$APP" "$STAGE_DMG/Combray.app"
ln -s /Applications "$STAGE_DMG/Applications"
hdiutil create -volname "Combray" -srcfolder "$STAGE_DMG" -fs HFS+ -format UDZO -ov "$DIST/Combray.dmg" >/dev/null
rm -rf "$STAGE_DMG"
codesign --force --timestamp --sign "$APP_ID" "$DIST/Combray.dmg"
notarize "$DIST/Combray.dmg"
xcrun stapler staple "$DIST/Combray.dmg"

# ── Updater zip + pkg (same stapled app) ────────────────────────────────────────────────────────
step "Building Combray.zip and Combray.pkg"
ditto -c -k --keepParent "$APP" "$DIST/Combray.zip"
STAGE_PKG="$DIST/stage-pkg"
mkdir -p "$STAGE_PKG/Applications"
ditto "$APP" "$STAGE_PKG/Applications/Combray.app"
PKG_SIGN=(); [ -n "$PKG_ID" ] && PKG_SIGN=(--sign "$PKG_ID" --timestamp)
# --scripts is load-bearing: postinstall hands the app to the user so future updates stay silent.
pkgbuild --root "$STAGE_PKG" --install-location / --scripts scripts/pkg \
  --identifier "$BUNDLE_ID" --version "$VERSION" ${PKG_SIGN[@]+"${PKG_SIGN[@]}"} "$DIST/Combray.pkg"
rm -rf "$STAGE_PKG"
if [ -n "$PKG_ID" ]; then
  notarize "$DIST/Combray.pkg"
  xcrun stapler staple "$DIST/Combray.pkg"
fi

# ── Gatekeeper's own verdict ────────────────────────────────────────────────────────────────────
step "Gatekeeper check"
GK_APP=$(spctl -a -vvv -t exec "$APP" 2>&1 || true); echo "$GK_APP"
grep -q "Notarized Developer ID" <<<"$GK_APP" || die "the app is not accepted as Notarized Developer ID"
GK_DMG=$(spctl -a -vvv -t open --context context:primary-signature "$DIST/Combray.dmg" 2>&1 || true); echo "$GK_DMG"
grep -q "accepted" <<<"$GK_DMG" || die "the dmg is not accepted"
rm -f "$DIST"/notary-*.json
( cd "$DIST" && shasum -a 256 Combray.dmg Combray.zip Combray.pkg )

if [ "$PUBLISH" = 0 ]; then
  step "Built and verified — nothing published. Re-run with --publish --notes \"…\" to ship."
  exit 0
fi

# ── Publish ─────────────────────────────────────────────────────────────────────────────────────
step "Publishing v$VERSION"
gh release create "v$VERSION" "$DIST/Combray.dmg" "$DIST/Combray.zip" "$DIST/Combray.pkg" \
  --repo Labern/Combray --title "v$VERSION" --notes "$NOTES"

PKG_SHA=$(shasum -a 256 "$DIST/Combray.pkg" | cut -d' ' -f1)
# No `zap` stanza: `brew uninstall --zap` would otherwise trash ~/Library/Application Support/Combray —
# every letter in the archive.
CASK=$(cat <<EOF
cask "combray" do
  version "$VERSION"
  sha256 "$PKG_SHA"
  url "https://github.com/Labern/Combray/releases/download/v#{version}/Combray.pkg"
  name "Combray"
  desc "Personal archive that transcribes handwritten letters with Claude"
  homepage "https://github.com/Labern/Combray"
  pkg "Combray.pkg"
  uninstall pkgutil: "$BUNDLE_ID"
end
EOF
)
CASK_SHA=$(gh api repos/Labern/homebrew-combray/contents/Casks/combray.rb --jq .sha)
gh api -X PUT repos/Labern/homebrew-combray/contents/Casks/combray.rb \
  -f message="combray $VERSION" -f sha="$CASK_SHA" -f content="$(printf '%s\n' "$CASK" | base64)" >/dev/null
step "Shipped v$VERSION — https://github.com/Labern/Combray/releases/tag/v$VERSION"
