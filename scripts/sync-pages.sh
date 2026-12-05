#!/usr/bin/env bash
# Publishes the landing page and the plugin market index to GitHub Pages.
#
#   ./scripts/sync-pages.sh
#
# The `gh-pages` branch is the deployed artifact, not a place to edit: this
# copies site/ and market/ plugin/icon.svg from the working tree, commits, and
# pushes. Run it after changing the site, the market index, or the plugin icon.
set -euo pipefail
cd "$(dirname "$0")/.."

BRANCH=gh-pages
WORKTREE="$(mktemp -d "${TMPDIR:-/tmp}/dsh-pages.XXXXXX")/pages"
cleanup() {
  git worktree remove --force "$WORKTREE" >/dev/null 2>&1 || true
  rm -rf "$(dirname "$WORKTREE")"
}
trap cleanup EXIT

git fetch --quiet origin "$BRANCH"
git worktree add --quiet --detach "$WORKTREE" "origin/$BRANCH"

mkdir -p "$WORKTREE/assets" "$WORKTREE/market" "$WORKTREE/plugin"
cp site/index.html "$WORKTREE/index.html"
cp site/assets/* "$WORKTREE/assets/"
cp market/index.json "$WORKTREE/market/index.json"
cp plugin/icon.svg "$WORKTREE/plugin/icon.svg"

cd "$WORKTREE"
git add -A
if git diff --cached --quiet; then
  echo "pages: nothing to publish"
  exit 0
fi
git commit --quiet -m "pages: sync site and market index"
git push --quiet origin "HEAD:$BRANCH"
echo "pages: published https://sumtudou.github.io/dsh-touchbar/"
