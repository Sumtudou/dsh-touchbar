#!/usr/bin/env bash
# Installs the prebuilt DSH Touch Bar app from GitHub Releases.
#
#   curl -fsSL https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/scripts/install.sh | bash
#
# No sudo, no Xcode: it downloads the universal build, verifies its checksum,
# installs to /Applications (or ~/Applications when that is not writable),
# clears the quarantine flag, and launches it.
set -euo pipefail

REPO="${DSH_TOUCHBAR_REPO:-Sumtudou/dsh-touchbar}"
RELEASES="${DSH_TOUCHBAR_BASE_URL:-https://github.com/$REPO/releases/download}"
API="${DSH_TOUCHBAR_API_URL:-https://api.github.com/repos/$REPO/releases/latest}"

APP_NAME="DSH Touch Bar.app"
AGENT="$HOME/Library/LaunchAgents/dev.jay.dsh-touchbar.plist"
VERSION=""
PREFIX=""
LAUNCH_AT_LOGIN=0
OPEN_AFTER=1
UNINSTALL=0
DRY_RUN=0

say() { printf '%s\n' "$*"; }
die() { printf 'install: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Install DSH Touch Bar from GitHub Releases.

Usage:
  install.sh [options]

Options:
  --version <tag>       install a specific release (for example 0.3.0 or v0.3.0)
  --prefix <dir>        install into <dir> instead of /Applications
  --launch-at-login     keep the app running after login (also in the menu bar)
  --no-open             do not launch the app when done
  --uninstall           remove the app and its login item
  --dry-run             print what would happen, download nothing
  -h, --help            this text

Environment:
  DSH_TOUCHBAR_BASE_URL  override the release download base (mirror/testing)
  DSH_TOUCHBAR_API_URL   override the "latest release" API endpoint
  DSH_TOUCHBAR_REPO      override owner/name (used to build the default URLs)
EOF
}

while (($# > 0)); do
  case "$1" in
    --version) [[ $# -ge 2 ]] || die "--version needs a value"; VERSION="${2#v}"; shift 2 ;;
    --prefix) [[ $# -ge 2 ]] || die "--prefix needs a value"; PREFIX="$2"; shift 2 ;;
    --launch-at-login) LAUNCH_AT_LOGIN=1; shift ;;
    --no-open) OPEN_AFTER=0; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (try --help)" ;;
  esac
done

command -v curl >/dev/null 2>&1 || die "curl is required"
command -v ditto >/dev/null 2>&1 || die "ditto is required"

current_macos="$(sw_vers -productVersion 2>/dev/null || echo 0)"
awk -v a="$current_macos" -v b="12.0" 'BEGIN {
  split(a, x, "."); split(b, y, ".")
  for (i = 1; i <= 3; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 }
  exit 0
}' || die "macOS 12 or newer is required (this is $current_macos)"

case "$PREFIX" in
  "") if [[ -w /Applications ]]; then PREFIX="/Applications"; else PREFIX="$HOME/Applications"; fi ;;
  /*) ;;
  *) die "--prefix must be an absolute path" ;;
esac
TARGET="$PREFIX/$APP_NAME"
[[ "$TARGET" == */"$APP_NAME" ]] || die "refusing to target $TARGET"

if ((UNINSTALL)); then
  pkill -x dsh-touchbar >/dev/null 2>&1 || true
  launchctl bootout "gui/$(id -u)" "$AGENT" >/dev/null 2>&1 || true
  rm -f "$AGENT"
  if [[ -e "$TARGET" ]]; then
    rm -rf "$TARGET"
    say "removed $TARGET"
  fi
  say "uninstalled. The DSH plugin and ~/.dsh/state were left alone."
  exit 0
fi

if [[ -z "$VERSION" ]]; then
  tag="$(curl -fsSL --proto '=https' --tlsv1.2 "$API" \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)"
  [[ -n "$tag" ]] || die "no published release found at $API — see https://github.com/$REPO/releases"
  VERSION="${tag#v}"
fi

ZIP_NAME="DSH-TouchBar-${VERSION}-universal.zip"
ZIP_URL="$RELEASES/v${VERSION}/$ZIP_NAME"

# Release traffic must be HTTPS. A plain-HTTP base URL is only accepted when
# someone deliberately overrides it (an internal mirror, or the test rig).
# (A string rather than an array: bash 3.2, which ships with macOS, treats an
# empty array expansion as an unbound variable under `set -u`.)
TLS="--proto =https --tlsv1.2"
case "$ZIP_URL" in http://*) TLS="" ;; esac

if ((DRY_RUN)); then
  say "version: $VERSION"
  say "url:     $ZIP_URL"
  say "target:  $TARGET"
  say "login:   $LAUNCH_AT_LOGIN"
  exit 0
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/dsh-touchbar.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

say "downloading DSH Touch Bar $VERSION"
curl -fL -sS ${TLS} --retry 3 --retry-delay 1 \
  -o "$WORK/$ZIP_NAME" "$ZIP_URL" \
  || die "download failed: $ZIP_URL"

if curl -fsSL ${TLS} -o "$WORK/$ZIP_NAME.sha256" "$ZIP_URL.sha256"; then
  (cd "$WORK" && shasum -a 256 -c "$ZIP_NAME.sha256") \
    || die "checksum mismatch — download corrupted or tampered with"
else
  say "warning: no checksum published for this release"
fi

mkdir -p "$WORK/unpack"
ditto -x -k "$WORK/$ZIP_NAME" "$WORK/unpack"
[[ -d "$WORK/unpack/$APP_NAME" ]] || die "archive did not contain $APP_NAME"

# A running copy holds the Touch Bar strip and the beacon port; stop it before
# replacing the bundle, or the new copy silently fails to take over.
if pgrep -x dsh-touchbar >/dev/null 2>&1; then
  say "stopping the running copy"
  pkill -x dsh-touchbar >/dev/null 2>&1 || true
  sleep 0.5
fi
mkdir -p "$PREFIX"
rm -rf "$TARGET"
ditto "$WORK/unpack/$APP_NAME" "$TARGET"
# The app is ad-hoc signed, so a browser download would be quarantined; the
# release zip from curl usually is not, but clear it either way.
xattr -dr com.apple.quarantine "$TARGET" >/dev/null 2>&1 || true

if ((LAUNCH_AT_LOGIN)); then
  "$TARGET/Contents/MacOS/dsh-touchbar" --set-launch-at-login on \
    || say "warning: could not register the login item; use the menu bar toggle"
fi

if ((OPEN_AFTER)); then
  open "$TARGET" 2>/dev/null || say "could not launch it; open \"$TARGET\" yourself"
fi

say ""
say "installed $TARGET (v$VERSION)"
say "menu bar: DSH icon — status, quit, launch at login"
say "next: install the DSH plugin (Plugins → Add plugin → the repo's plugin/ directory),"
say "      or add the market index: https://sumtudou.github.io/dsh-touchbar/market/index.json"
