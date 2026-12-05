# Releasing

Everything a release needs is in the repository: `VERSION` is the app version,
and a `v*` tag triggers the release workflow, which builds the universal bundle,
attaches it to a GitHub Release with its SHA-256, and leaves `scripts/install.sh`
something to download.

The plugin has its own version (`plugin/package.json`) and its own release path
(the market index); the two do not have to move together.

## Cut an app release

1. Bump `VERSION` (single source of truth for `Info.plist`, the workflow, and
   the installer).
2. Move the `CHANGELOG.md` entries under the new version and date.
3. Commit, then tag and push:

   ```sh
   git commit -am "release: 0.3.0"
   git tag v0.3.0
   git push origin main
   git push origin v0.3.0
   ```

4. Watch **Actions → Release**. It checks that the tag equals `v$(cat VERSION)`,
   builds, verifies both slices and the checksum, then publishes. A tag whose
   version does not match `VERSION` fails on purpose — delete it rather than
   moving it.

5. Verify the release:

   ```sh
   curl -fsSL https://api.github.com/repos/Sumtudou/dsh-touchbar/releases/latest \
     | grep '"tag_name"'
   curl -fsSL https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/scripts/install.sh \
     | bash -s -- --dry-run
   ```

6. Smoke-test the installer on a machine that is not the build machine:

   ```sh
   curl -fsSL https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/scripts/install.sh | bash
   ```

## Test the packaging locally

```sh
./app/build.sh --dist
lipo -archs "app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar"   # arm64 x86_64
cd dist && shasum -a 256 -c DSH-TouchBar-*-universal.zip.sha256
```

To exercise the installer without publishing, serve the `dist/` layout over
HTTP and point the script at it:

```sh
mkdir -p /tmp/rel/v0.3.0 && cp dist/DSH-TouchBar-0.3.0-universal.zip* /tmp/rel/v0.3.0/
(cd /tmp/rel && python3 -m http.server 18777) &
DSH_TOUCHBAR_BASE_URL=http://127.0.0.1:18777 \
  ./scripts/install.sh --version 0.3.0 --prefix /tmp/test-apps --no-open
```

## When the plugin changes

The market index installs the package from npm, so a plugin change is an npm
release plus an index bump.

1. Bump `plugin/package.json` and `versions[0]` in `market/index.json` (version,
   `publishTimestamp`); keep `"source": { "type": "npm" }`.
2. `cd plugin && npm publish --access public`, then `npm view dsh-touchbar version`.
3. Run `./scripts/sync-pages.sh` to publish the index to `gh-pages`.
4. Check it in the DSH Web UI: **Plugins → Discover**, then install the new
   version. The fallback raw URL must still parse as JSON.

For an unreleased plugin, the index can instead point at Git
(`"source": { "type": "git", "url": ..., "commit": ..., "path": "plugin" }`);
switch it back to npm before publishing the index.

### Publishing the plugin to npm

The package is `dsh-touchbar` — the original `dsh-session-hud` was taken on npm
by another project, and the package name is what DSH installs.

```sh
cd plugin
npm login                 # once per machine, browser flow
npm publish --access public
npm view dsh-touchbar version
```

The token must be a **granular access token** with *Read and write* on
`dsh-touchbar` and **Bypass two-factor authentication** checked; a token without
that checkbox still fails with `EOTP`, and an account with passkey-only 2FA has
no one-time code to give the CLI. Keep `versions[0].version` equal to
`plugin/package.json`, then run `./scripts/sync-pages.sh`.

The first publish of a brand-new package shows a public `0.0.0-stage`
placeholder ("Temporary package placeholder for staged publishing") for a few
minutes while npm processes the upload. That is not a staged release:
`npm stage list` stays empty, and the real version appears once processing
finishes. Check with `npm view dsh-touchbar version` before pointing the index at
it.

## Notarization

The release is ad-hoc signed and not notarized: that requires a paid Apple
Developer Program membership (Developer ID Application certificate). With one,
the release workflow gains two steps — `codesign --options runtime --timestamp`
with the Developer ID identity, then `notarytool submit --wait` and
`stapler staple` — and `scripts/install.sh` no longer needs to clear quarantine.
Until then, the installer clears the flag and the README says so.

## GitHub Pages

`gh-pages` serves two things:

- `/` — the landing page from `site/index.html`, with `site/assets/` copied to
  `assets/` and `plugin/icon.svg` as the favicon;
- `/market/index.json` — the plugin market index.

The branch is deployed output, so do not edit it by hand. Change `site/` or
`market/` on `main`, then publish:

```sh
./scripts/sync-pages.sh
```

It copies the files into a temporary worktree of `origin/gh-pages`, commits,
and pushes. Allow a minute for the Pages build, then check
<https://sumtudou.github.io/dsh-touchbar/> and the index URL.

## Repository metadata

Not part of the tag, but part of being found: the GitHub **About** panel should
carry a description, the homepage URL, and topics such as
`deepseek`, `deepseek-harness`, `touchbar`, `macos`, `menubar`, `dsh-plugin`.
The plugin market index is the other entry point — keep it listed.
