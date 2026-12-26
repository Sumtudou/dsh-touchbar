# Changelog

## Plugin 0.3.1 — 2026-12-26

Updated for DeepSeek Harness 0.4.0-alpha.2. The Timer service key moved from
`timer` to `std:timer`; the Host half now injects `std:timer`, and the plugin
declares `engines.dsh: ^0.4.0-alpha.2`.

## Plugin 0.3.0 — 2026-12-05

The bundle package is now **`dsh-touchbar`**. The old name, `dsh-session-hud`,
was already taken on npm by an unrelated project, and the package name is the
identity DSH installs and loads.

- `plugin/package.json`, `plugin/cordis.patch.yml`, the Client module id, and
  the market index move to `dsh-touchbar`. The plugin code is unchanged from
  0.2.0.
- Published as `dsh-touchbar@0.3.0` on npm; the market index installs from npm.
- Reinstalling is a package rename, so remove the old bundle in **Plugins**
  first; otherwise both copies publish the same feed.

## 0.3.1 — 2026-12-05

### Added

- The interface follows the system language: Chinese or English. Menus, strip
  status, the balance label and the previous-step label are localized;
  `DSH_TOUCHBAR_LANG=zh|en` forces one for screenshots or an unsupported locale.
- `docs/demo.gif` and `docs/demo.zh.gif`: the README animation, rendered from the
  app's own HUD view (`--record <dir>` plus `scripts/make-demo.sh`), showing the
  strip following a Session switch, an approval, and idle. The landing page uses
  the Chinese cut.

## 0.3.0 — 2026-12-05
## 0.3.0 — 2026-12-05

First downloadable release: the app ships as a prebuilt universal bundle, so
installing it no longer needs Xcode.

The DSH plugin is unchanged at 0.2.0; the market index still points at the
commit that introduced it.

### Added

- **GitHub Releases**: `.github/workflows/release.yml` builds the app on every
  `v*` tag and publishes `DSH-TouchBar-<version>-universal.zip` plus its SHA-256.
- **`scripts/install.sh`**: one-line install. Downloads the release, verifies the
  checksum, installs to `/Applications` or `~/Applications`, clears the
  quarantine flag, optionally enables launch at login.
- **Menu bar item**: strip status, open the Web UI, re-present the strip,
  launch at login, open the state directory, quit. A dock-less app had no way to
  quit or to tell whether it was running.
- **`--doctor`**: environment report (feed freshness, beacon port, Touch Bar
  private API, login item) for bug reports.
- **`--version`, `--help`, `--set-launch-at-login on|off`**.
- **App icon**, drawn by `scripts/make-icon.swift` from the same artwork as
  `plugin/icon.svg`.
- **CI** (`.github/workflows/ci.yml`): builds the universal app, checks both
  slices, runs the CLI smoke test, verifies the release checksum, and uploads a
  rendered strip preview on every push to `main` and every PR.

### Changed

- Deployment target is **macOS 12.0** instead of 13.0, and the bundle is
  **universal** (arm64 + x86_64), so 2016–2019 Touch Bar Macs are covered.
- The app re-renders only when the feed timestamp changes, with a 5 s tick to
  age “离线”; it used to redraw every 0.5 s regardless.
- A failed Touch Bar present is retried every 5 s instead of 2 Hz.
- The beacon listener rejects non-`GET` methods and session ids that are not
  short and boring.
- Release version comes from the repo's `VERSION` file; `app/build.sh` stamps it
  into `Info.plist` and `scripts/install.sh` / the release workflow read it.

### Fixed

- `CFBundleShortVersionString` said `0.1.0` while the plugin was `0.2.0`.
- The README documented “Development” twice.
- `README.zh.md` “开发” appeared twice.

## 0.2.0 — 2026-11-30

- The HUD follows the Session the browser is showing (loopback beacon).
- Market index 0.2.0, installable from the DSH plugin market.

## 0.1.0 — 2026-11-30

- First public version: Host plugin publishes session status, tokens and spend;
  the Touch Bar app renders it.
