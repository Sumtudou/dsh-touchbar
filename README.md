# DSH Touch Bar

[![Release](https://img.shields.io/github/v/release/Sumtudou/dsh-touchbar?sort=semver)](https://github.com/Sumtudou/dsh-touchbar/releases/latest)
[![npm](https://img.shields.io/npm/v/dsh-touchbar?label=npm&color=cb3837)](https://www.npmjs.com/package/dsh-touchbar)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: macOS 12+](https://img.shields.io/badge/platform-macOS%2012%2B-lightgrey.svg)](#requirements)

Put the live status of your [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (DSH) session on the Touch Bar of a MacBook Pro.

A persistent strip that always shows:

- Session title and agent status (idle / thinking / waiting for approval)
- Cumulative tokens (`↑` billed input / `↓` output)
- **What this session has cost so far**
- **What the previous step cost**
- **Your current account balance**
- Tap the strip to open the DSH Web UI
- **Follows the Session you are viewing**: switch tabs and the title and spend change with it

![DSH Touch Bar](docs/demo.gif)

*Demo data. Switch Sessions and the strip follows: title, status, spend, and balance.*

## Quick start

Two pieces: a DSH plugin that publishes the state, and a small Mac app that draws it. Install the app first.

**1. The app** — prebuilt universal binary (Apple Silicon + Intel), no Xcode:

```sh
curl -fsSL https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/scripts/install.sh | bash
```

The script downloads the latest [release](https://github.com/Sumtudou/dsh-touchbar/releases/latest), verifies its SHA-256, installs to `/Applications` (or `~/Applications` when that is not writable), clears the quarantine flag, and launches the app. Add `--launch-at-login` to start it at login:

```sh
curl -fsSL https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/scripts/install.sh | bash -s -- --launch-at-login
```

Prefer to do it by hand? Download `DSH-TouchBar-<version>-universal.zip` from Releases, move `DSH Touch Bar.app` into `/Applications`, then run `xattr -dr com.apple.quarantine "/Applications/DSH Touch Bar.app"` — the bundle is ad-hoc signed, not notarized, so Gatekeeper needs that on first launch.

**2. The plugin** — DSH Web UI → **Plugins** → **Discover** → **Add index source** → enter `https://sumtudou.github.io/dsh-touchbar/market/index.json` → install **Session HUD** (the index installs [`dsh-touchbar`](https://www.npmjs.com/package/dsh-touchbar) from npm).

No plugin market? See [DSH plugin market](#dsh-plugin-market) for the manual route.

A **DSH icon appears in the menu bar**: strip status, open the Web UI, re-present the strip, launch at login, quit. Quitting used to require `killall` — now it is a menu item. If something looks broken, `"/Applications/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --doctor` prints an environment report (feed freshness, beacon port, Touch Bar API, login item) that is useful in an issue.

## Requirements

- A MacBook Pro **with a Touch Bar** (2016–2019 models; the Touch Bar must not be pinned to F1–F12).
- **macOS 12 Monterey or newer.**
- **DSH 0.4.0-alpha.2 or newer** (the plugin declares `engines.dsh`).
- The app itself needs no Xcode when installed from a release.

Tested on a MacBookPro17,1 (M1, macOS 14). The Intel slice builds and runs, but has not been tested on Intel Touch Bar hardware — reports welcome.

## How it works

```
DSH Host plugin  ──writes──▶  ~/.dsh/state/session-hud.json  ──reads──▶  Touch Bar app
       ▲                                                        │
       └──── ~/.dsh/state/touchbar-view.json ◀── page beacon ◀──┘
```

The Host only sees live agents; it cannot tell which Session you are looking at. A zero-render Client half reports it: while the current Session is mounted, it sends `GET http://127.0.0.1:17866/session?id=<sessionId>` (a `no-cors` loopback request, heartbeat every 15 s). The app listens on that port, writes the id to `touchbar-view.json`, and the Host prefers that Session — including cold ones, whose title and tokens it reads from the Session list. If the browser blocks local-network access, the Host falls back to the “awaiting approval / most recently active” heuristic.

- **`plugin/`** — a DSH bundle (`dsh-touchbar`). It runs inside the DSH Host process: it reads the live agent registry, the Session event logs, and the approval waterfall, accumulates tokens and the model route, prices them against DeepSeek's published rates, and atomically rewrites the JSON once a second. Account balance is refreshed every 60 s from `GET https://api.deepseek.com/user/balance`. No model requests, no browser involvement.
- **`app/`** — a dock-less AppKit app. It calls the private `+[NSTouchBar presentSystemModalTouchBar:systemTrayItemIdentifier:]` to keep a custom view on the Touch Bar across every app, and reads the JSON every 0.5 s.

The “always visible over every app” behaviour comes from a **system modal touch bar**. That API exists at runtime but not in the public SDK, so the app calls it through the Objective-C runtime.

## Install from source

```sh
./app/build.sh            # universal: arm64 + x86_64
open "app/DSH Touch Bar.app"
```

Requires Xcode command-line tools (`swiftc`). `ARCHS=arm64 ./app/build.sh` builds one slice for faster iteration; `./app/build.sh --dist` also writes `dist/DSH-TouchBar-<version>-universal.zip` and its SHA-256.

For the plugin, either add the market index above or, in the DSH Web UI, **Plugins** → **Add plugin** → pick this repository's `plugin/` directory.

> The plugin manager installs with `pnpm`. If the DSH process PATH lacks `node`/`pnpm` (common when DSH is launched from a GUI or LaunchAgent), installation fails with `spawn pnpm ENOENT`. Either put `pnpm` on the DSH process PATH or set `pnpmCommand` for the `plugin-manager` row in the profile's `cordis.patch.yml` to an absolute-path pnpm shim.

## Troubleshooting

**The Touch Bar shows F1–F12 instead.** macOS can force function keys for a single app. Check:

```sh
defaults read com.apple.touchbar.agent
```

If `PresentationModePerApp` lists an app you use (for example `com.google.Chrome` = functionKeys), that app is pinned to function-keys mode. Fix it in **System Settings → Keyboard → Keyboard Shortcuts… → Function Keys → select the app → “−” → Done**. Editing `defaults` may not take effect immediately: `TouchBarServer` is a root daemon and caches the mode, so the settings UI is the reliable route.

**The strip says “等待状态文件”.** The plugin is not publishing. Check that it is installed and enabled, then run `--doctor`: it reports whether `~/.dsh/state/session-hud.json` exists and how old it is.

**Nothing in the menu bar.** `open -a "DSH Touch Bar"` to launch it; macOS only shows the icon while the app runs. Use the menu's **重新挂到 Touch Bar** if the strip disappeared after a display change.

**Session following does not work.** Chrome/Safari may ask for Local Network Access once; allow it. Everything else keeps working if you decline.

## Pricing

Rates come from [DeepSeek's published price list](https://api-docs.deepseek.com/quick_start/pricing) (2026-12, CNY per million tokens):

| Model | Cache hit | Cache miss | Output |
| --- | --- | --- | --- |
| deepseek-flash | 0.02 / 0.04 | 1 / 2 | 4 / 8 |
| deepseek-v4-pro | 0.15 / 0.30 | 4.5 / 9.0 | 13.5 / 27.0 |

(The two numbers are off-peak / peak. **Peak** is Beijing time, Monday–Friday 09:00–12:00 and 14:00–18:00; everything else, weekends included, is off-peak at half the peak price.)

Every `assistant/message` usage record is priced at the window that applied when it was recorded, then summed, so a long session that spans both windows is still correct. Cache writes bill at the cache-miss rate. Chinese public holidays are not modelled (see `HOLIDAYS` in `plugin/index.js`).

## Limitations

- Built on a private API; a macOS release may remove it.
- Shows the most recently active or running top-level session; subagents are not listed separately.
- Balance needs `DEEPSEEK_API_KEY`; an OAuth-only account may return nothing, and the field stays empty.
- Requires Touch Bar hardware, with the Touch Bar not pinned to F1–F12 mode.
- The browser may ask for Local Network Access once (Chrome); allowing it is what enables session following. Declining keeps everything else working.
- Cold Sessions carry no per-message timestamps, so their spend is estimated at the current rate.
- Holidays are priced as ordinary weekdays.
- The release is ad-hoc signed, not notarized (that needs a paid Developer ID). `scripts/install.sh` clears quarantine; a browser download needs the `xattr` line above.

## Configuration

- **Tap destination**: `DSH_WEB_URL`, then `~/.dsh/state/touchbar.json` (`{"webUrl": "https://your-host/"}`), then `http://127.0.0.1:8123/`.
- **Status file**: the plugin always writes `~/.dsh/state/session-hud.json`; the app reads the same path.
- **UI language**: follows the system language — Chinese or English. Override with `DSH_TOUCHBAR_LANG=zh` or `DSH_TOUCHBAR_LANG=en`.
- **Launch at login**: menu bar → **Launch at login**, or `dsh-touchbar --set-launch-at-login on|off`. It writes `~/Library/LaunchAgents/dev.jay.dsh-touchbar.plist`; if you move the app, toggle it again.

## Privacy

- The balance call uses `DEEPSEEK_API_KEY` in memory only, against `api.deepseek.com/user/balance`; it is never written, printed, or logged.
- No telemetry. The balance call (once a minute) is the plugin's only outbound request.
- The page beacon sends only a Session id, to `127.0.0.1`; nothing leaves the machine.
- The repository contains no keys and no personal paths.

## DSH plugin market

This repository ships a format-1 index at `market/index.json`; it installs [`dsh-touchbar`](https://www.npmjs.com/package/dsh-touchbar) from npm.

1. DSH Web UI → **Plugins** → **Discover** → **Add index source**;
2. Enter `https://sumtudou.github.io/dsh-touchbar/market/index.json` (served by GitHub Pages; fallback: `https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/market/index.json`);
3. Search for “Session HUD” and install.

When the plugin changes, bump `plugin/package.json`, `npm publish`, update `versions[0]` in the index, then run `./scripts/sync-pages.sh` to publish the index (and the landing page at <https://sumtudou.github.io/dsh-touchbar/>) to `gh-pages`. Reaching the official catalog means a PR to the DSH repository. See [docs/RELEASING.md](docs/RELEASING.md).

## Development

After editing `app/Sources/main.swift`, inspect the layout without staring at the hardware:

```sh
./app/build.sh
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --snapshot /tmp/hud.png           # live data
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --snapshot /tmp/hud.png --demo    # demo data (the repository screenshot)
```

`--snapshot` renders the same strip offscreen to a PNG (860×30 pt at 2x). `--doctor` prints the environment report, `scripts/make-demo.sh en|zh` re-renders the README animation from the same HUD view (`--record <dir>` writes the frames), and `scripts/make-icon.swift` regenerates the app icon from the same artwork as `plugin/icon.svg`.

## Roadmap

- Multiple sessions side by side (like GPT / Claude in the reference photo)
- Approve or reject directly from the Touch Bar
- A Control Strip entry that toggles the strip
- Price-rate hints when the model or window changes
- Developer ID signing + notarization, once the certificate exists

## License

MIT
