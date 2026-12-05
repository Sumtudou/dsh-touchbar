#!/usr/bin/env bash
# Renders the README animation from the app's own HUD renderer.
#
#   ./scripts/make-demo.sh en   # docs/demo.gif
#   ./scripts/make-demo.sh zh   # docs/demo.zh.gif
#
# Frames come from `dsh-touchbar --record`, so the GIF is the real strip
# layout with scripted demo data (no screen recording: the Touch Bar is a
# separate display and does not appear in a Mac screenshot).
set -euo pipefail
cd "$(dirname "$0")/.."

LANG_CODE="${1:-en}"
case "$LANG_CODE" in
  en) OUT="docs/demo.gif" ;;
  zh) OUT="docs/demo.zh.gif" ;;
  *) echo "usage: $0 [en|zh]" >&2; exit 1 ;;
esac

if [[ ! -x "app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" ]]; then
  ./app/build.sh
fi

FRAMES="$(mktemp -d "${TMPDIR:-/tmp}/dsh-demo.XXXXXX")"
trap 'rm -rf "$FRAMES"' EXIT

DSH_TOUCHBAR_LANG="$LANG_CODE" \
  "app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --record "$FRAMES"

FFMPEG="${FFMPEG:-$(command -v ffmpeg || true)}"
[[ -n "$FFMPEG" ]] || FFMPEG="/opt/homebrew/bin/ffmpeg"
if [[ ! -x "$FFMPEG" ]]; then
  echo "make-demo: ffmpeg is required (brew install ffmpeg)" >&2
  exit 1
fi

"$FFMPEG" -y -loglevel error -framerate 8 -i "$FRAMES/frame-%03d.png" \
  -filter_complex "split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
  -loop 0 "$OUT"

echo "wrote $OUT ($(du -h "$OUT" | cut -f1))"
