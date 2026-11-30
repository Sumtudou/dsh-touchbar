# DSH Touch Bar

Put the live status of your [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (DSH) session on the Touch Bar of a MacBook Pro.

A persistent strip that always shows:

- Session title and agent status (idle / thinking / waiting for approval)
- Cumulative tokens (`↑` billed input / `↓` output)
- **What this session has cost so far**
- **What the previous step cost**
- **Your current account balance**
- Tap the strip to open the DSH Web UI
- **Follows the Session you are viewing**: switch tabs and the title and spend change with it

![DSH Touch Bar](docs/hud@2x.png)

## How it works

```
DSH Host plugin  ──writes──▶  ~/.dsh/state/session-hud.json  ──reads──▶  Touch Bar app
       ▲                                                        │
       └──── ~/.dsh/state/touchbar-view.json ◀── page beacon ◀──┘
```

The Host only sees live agents; it cannot tell which Session you are looking at. A zero-render Client half reports it: while the current Session is mounted, it sends `GET http://127.0.0.1:17866/session?id=<sessionId>` (a `no-cors` loopback request, heartbeat every 15 s). The app listens on that port, writes the id to `touchbar-view.json`, and the Host prefers that Session — including cold ones, whose title and tokens it reads from the Session list. If the browser blocks local-network access, the Host falls back to the “awaiting approval / most recently active” heuristic.

- **`plugin/`** — a DSH bundle (`dsh-session-hud`). It runs inside the DSH Host process: it reads the live agent registry, the Session event logs, and the approval waterfall, accumulates tokens and the model route, prices them against DeepSeek's published rates, and atomically rewrites the JSON once a second. Account balance is refreshed every 60 s from `GET https://api.deepseek.com/user/balance`. No model requests, no browser involvement.
- **`app/`** — a dock-less AppKit app. It calls the private `+[NSTouchBar presentSystemModalTouchBar:systemTrayItemIdentifier:]` to keep a custom view on the Touch Bar across every app, and reads the JSON every 0.5 s.

The “always visible over every app” behaviour comes from a **system modal touch bar**. That API exists at runtime but not in the public SDK, so the app calls it through the Objective-C runtime.

## Install

### 1. The DSH plugin

In the DSH Web UI: **Plugins** → **Add plugin** → pick the `plugin/` directory of this repository → confirm.

Or call the plugin manager with `install_bundle` pointed at the absolute path of `plugin/`.

> The plugin manager installs with `pnpm`. If the DSH process PATH lacks `node`/`pnpm` (common when DSH is launched from a GUI or LaunchAgent), installation fails with `spawn pnpm ENOENT`. Either put `pnpm` on the DSH process PATH or set `pnpmCommand` for the `plugin-manager` row in the profile's `cordis.patch.yml` to an absolute-path pnpm shim.

### 2. The Touch Bar app

```sh
./app/build.sh
open "app/DSH Touch Bar.app"
```

Requires Xcode command-line tools (`swiftc`). The app is ad-hoc signed, reads one local JSON file, and never touches the network.

### 3. If the Touch Bar still shows F1–F12

macOS can force function keys for a single app. Check:

```sh
defaults read com.apple.touchbar.agent
```

If `PresentationModePerApp` lists an app you use (for example `com.google.Chrome` = functionKeys), that app is pinned to function-keys mode. Fix it in **System Settings → Keyboard → Keyboard Shortcuts… → Function Keys → select the app → “−” → Done**. Editing `defaults` may not take effect immediately: `TouchBarServer` is a root daemon and caches the mode, so the settings UI is the reliable route.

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

## Development

After editing `app/Sources/main.swift`, inspect the layout without staring at the hardware:

```sh
./app/build.sh
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --snapshot /tmp/hud.png
```

`--snapshot` renders the same strip offscreen to a PNG (860×30 pt at 2x).

## Roadmap

- Multiple sessions side by side (like GPT / Claude in the reference photo)
- Approve or reject directly from the Touch Bar
- A Control Strip entry that toggles the strip
- Launch at login (LaunchAgent)
- Price-rate hints when the model or window changes

## Configuration

- **Tap destination**: `DSH_WEB_URL`, then `~/.dsh/state/touchbar.json` (`{"webUrl": "https://your-host/"}`), then `http://127.0.0.1:8123/`.
- **Status file**: the plugin always writes `~/.dsh/state/session-hud.json`; the app reads the same path.

## Privacy

- The balance call uses `DEEPSEEK_API_KEY` in memory only, against `api.deepseek.com/user/balance`; it is never written, printed, or logged.
- No telemetry. The balance call (once a minute) is the plugin's only outbound request.
- The page beacon sends only a Session id, to `127.0.0.1`; nothing leaves the machine.
- The repository contains no keys and no personal paths.

## DSH plugin market

This repository ships a format-1 index at `market/index.json` whose install source is this Git repository, so nothing has to be published to npm first.

1. DSH Web UI → **Plugins** → **Discover** → **Add index source**;
2. Enter `https://sumtudou.github.io/dsh-touchbar/market/index.json` (served by GitHub Pages; fallback: `https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/market/index.json`);
3. Search for “Session HUD” and install.

After publishing to npm (`cd plugin && npm publish`), switch the index entry's `source` to `{"type": "npm"}`. Reaching the official catalog means a PR to the DSH repository.

When the plugin changes, point `versions[0].source.commit` at the new SHA and sync `market/` plus `plugin/icon.svg` to the `gh-pages` branch.

## Development

After editing `app/Sources/main.swift`, inspect the layout without staring at the hardware:

```sh
./app/build.sh
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --snapshot /tmp/hud.png           # live data
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --snapshot /tmp/hud.png --demo    # demo data (the repository screenshot)
```

## License

MIT
