# dsh-touchbar

Host half of [DSH Touch Bar](https://github.com/Sumtudou/dsh-touchbar): it
publishes the active DeepSeek Harness Session as a small JSON feed for the
companion Touch Bar app, which lives in the same repository.

Once a second it rewrites `~/.dsh/state/session-hud.json` with the Session
title, status (idle / thinking / waiting for approval), token totals, live
spend, previous-step spend, and the account balance. A zero-render browser
half reports the Session you are looking at over a loopback beacon, so the
strip follows the tab you switch to.

## Install

DSH Web UI → **Plugins** → **Discover** → **Add index source**, enter
`https://sumtudou.github.io/dsh-touchbar/market/index.json`, then install
**Session HUD (Touch Bar)**. A local checkout also works: **Plugins** →
**Add plugin** → this `plugin/` directory.

Requires DSH 0.4.0-alpha.2 or newer. The app itself is a separate download from the
[releases page](https://github.com/Sumtudou/dsh-touchbar/releases).

## What it talks to

No model requests and no telemetry. The only outbound call is
`GET https://api.deepseek.com/user/balance` once a minute, authenticated with
`DEEPSEEK_API_KEY` in memory only. Everything else is local files under
`~/.dsh/state/`.

MIT.
