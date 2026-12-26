# DSH Touch Bar

[![Release](https://img.shields.io/github/v/release/Sumtudou/dsh-touchbar?sort=semver)](https://github.com/Sumtudou/dsh-touchbar/releases/latest)
[![npm](https://img.shields.io/npm/v/dsh-touchbar?label=npm&color=cb3837)](https://www.npmjs.com/package/dsh-touchbar)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: macOS 12+](https://img.shields.io/badge/platform-macOS%2012%2B-lightgrey.svg)](#环境要求)

把 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)（DSH）当前会话的状态，投射到带 Touch Bar 的 MacBook Pro 上。

一条常驻的 Touch Bar 状态栏，随时能看到：

- 会话名 + 运行状态（待命 / 思考中 / 等你审批）
- 累计 token（↑ 计费输入 / ↓ 输出）
- **这条会话已经花了多少钱**
- **上一步花了多少钱**
- **当前账号余额**
- 点整条 → 打开 DSH 网页版
- **跟着你正在看的会话走**：切到隔壁会话，标题和花费立刻跟着换

![DSH Touch Bar](docs/demo.zh.gif)

*演示数据。切到另一个会话，状态栏就跟着换：标题、状态、花费、余额。*

## 快速开始

两半：一个发布状态的 DSH 插件，一个负责画的小 App。先装 App。

**1. App** —— 预编译通用包（Apple Silicon + Intel），不用装 Xcode：

```sh
curl -fsSL https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/scripts/install.sh | bash
```

脚本会下载最新的 [Release](https://github.com/Sumtudou/dsh-touchbar/releases/latest)、校验 SHA-256、装到 `/Applications`（不可写就装到 `~/Applications`）、去掉隔离属性，然后启动。想开机自启就加参数：

```sh
curl -fsSL https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/scripts/install.sh | bash -s -- --launch-at-login
```

也可以手动：从 Release 页下载 `DSH-TouchBar-<版本>-universal.zip`，把 `DSH Touch Bar.app` 拖进 `/Applications`，再执行 `xattr -dr com.apple.quarantine "/Applications/DSH Touch Bar.app"` —— 包是 ad-hoc 签名、没有公证，首次启动需要这一步。

**2. 插件** —— DSH 网页版 → **插件** → **Discover** → **添加索引源** → 填 `https://sumtudou.github.io/dsh-touchbar/market/index.json` → 搜“会话状态栏（Touch Bar）”安装（索引会从 npm 装 [`dsh-touchbar`](https://www.npmjs.com/package/dsh-touchbar)）。

没有插件市场入口的话，看下面[「上架 DSH 插件市场」](#上架-dsh-插件市场)里的手动装法。

装好后**菜单栏会出现一个 DSH 图标**：看挂载状态、打开 DSH 网页、重新挂到 Touch Bar、开机自启、退出。以前退出得 `killall`，现在是一行菜单。哪里不对就运行 `"/Applications/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --doctor`，它会打印一份环境报告（状态文件新鲜度、信标端口、Touch Bar 私有 API、登录项），贴到 issue 里比描述半天管用。

## 环境要求

- **带 Touch Bar 的 MacBook Pro**（2016–2019 款；Touch Bar 不能处在 F1–F12 模式）。
- **macOS 12 Monterey 或更新**。
- **DSH 0.4.0-alpha.2 或更新**（插件声明了 `engines.dsh`）。
- 从 Release 装的话不需要 Xcode。

只在 MacBookPro17,1（M1 / macOS 14）上实测过。Intel 那一份能编译、能跑，但没在 Intel Touch Bar 真机上验证过 —— 欢迎回报。

## 它是怎么工作的

```
DSH Host 插件  ──写──▶  ~/.dsh/state/session-hud.json  ──读──▶  Touch Bar App
       ▲                                                        │
       └──── ~/.dsh/state/touchbar-view.json ◀── 网页里的信标 ◀──┘
```

Host 只能看到「活着的 agent」，看不出你正在浏览哪个会话。所以网页里有一个**不渲染任何东西**的 Client 半：当前会话挂载时，它向 `http://127.0.0.1:17866/session?id=<会话ID>` 发一个本地回环请求（`no-cors`、15 秒心跳）。Touch Bar App 监听这个端口，把 ID 写进 `touchbar-view.json`；Host 读到后就优先显示这个会话，冷会话也会去会话列表里取它的标题和 token。浏览器拦掉了本地网络访问时，Host 退回「最近活跃/等你审批」的启发式。

- **`plugin/`**：一个 DSH bundle（包名 `dsh-touchbar`）。它挂在 DSH Host 进程里，读 agent 注册表、会话事件日志和审批 waterfall，累计 token 与模型路由，按 DeepSeek 价目表算钱，每秒原子写一次 JSON；余额每 60 秒查一次 `GET https://api.deepseek.com/user/balance`。整个过程不发模型请求、不碰浏览器。
- **`app/`**：一个无 Dock 图标的 AppKit 小程序。它用私有的 `+[NSTouchBar presentSystemModalTouchBar:systemTrayItemIdentifier:]` 把一条自定义视图常驻在 Touch Bar 上，每 0.5 秒读一次 JSON。

之所以能“常驻在任何 App 上”，靠的是 **system modal touch bar**（私有 API，运行时有、公开 SDK 里没有，所以用 Objective-C runtime 调用）。

## 从源码构建

```sh
./app/build.sh            # 通用二进制：arm64 + x86_64
open "app/DSH Touch Bar.app"
```

需要 Xcode 命令行工具（`swiftc`）。`ARCHS=arm64 ./app/build.sh` 只编一个架构，本地改代码时更快；`./app/build.sh --dist` 会额外产出 `dist/DSH-TouchBar-<版本>-universal.zip` 和对应的 SHA-256。

插件可以走上面的市场索引，也可以在 DSH 网页版里 **插件 → 添加插件 → 选本仓库的 `plugin/` 目录**。

> 插件管理器用 `pnpm` 装包。如果 DSH 进程的 PATH 里没有 `node`/`pnpm`（从 GUI/LaunchAgent 启动时很常见），会报 `spawn pnpm ENOENT`。两种解法：把 `pnpm` 放进 DSH 进程的 PATH，或在 profile 的 `cordis.patch.yml` 里给 `plugin-manager` 配 `pnpmCommand` 指向一个绝对路径的 pnpm shim。

## 常见问题

**Touch Bar 还是显示 F1–F12。** macOS 可以给单个 App 强制“显示功能键”。检查：

```sh
defaults read com.apple.touchbar.agent
```

`PresentationModePerApp` 里如果出现了你常用的 App（例如 `com.google.Chrome` = functionKeys），说明它被设成了功能键模式。到 **系统设置 → 键盘 → 键盘快捷键… → 左侧「功能键」→ 选中对应 App → 点「−」→ 完成**。改 `defaults` 不一定立即生效，`TouchBarServer` 是 root 进程且会缓存，走设置界面最可靠。

**状态栏显示“等待状态文件”。** 插件没在写状态。确认插件已安装并启用，然后跑 `--doctor`：它会告诉你 `~/.dsh/state/session-hud.json` 在不在、多久没更新。

**菜单栏里没有图标。** 用 `open -a "DSH Touch Bar"` 启动；App 没跑的时候菜单栏不会留图标。如果切显示器后状态栏消失了，点菜单里的 **重新挂到 Touch Bar**。

**不跟随当前会话。** Chrome/Safari 可能弹一次「本地网络访问」，允许即可；拒绝也只是不跟随，其他功能不受影响。

## 计费

价格取自 [DeepSeek 官方价目表](https://api-docs.deepseek.com/zh-cn/quick_start/pricing)（2026-12，元 / 百万 tokens）：

| 模型 | 缓存命中 | 缓存未命中 | 输出 |
| --- | --- | --- | --- |
| deepseek-flash | 0.02 / 0.04 | 1 / 2 | 4 / 8 |
| deepseek-v4-pro | 0.15 / 0.30 | 4.5 / 9.0 | 13.5 / 27.0 |

（“空闲 / 高峰”两组价；**高峰** = 北京时间周一至周五 9:00–12:00、14:00–18:00，其余时间含周末都是空闲价，即高峰的一半。）

每条 `assistant/message` 的 `usage` 按它自己的时间戳所在时段计价再累加，所以一条跨峰谷的长会话不会被算错。缓存写入按“缓存未命中”价计。中国法定节假日没有建模（见 `plugin/index.js` 里的 `HOLIDAYS`）。

## 已知限制

- 用的是私有 API；macOS 哪天删了它，这个 App 就失效。
- 只显示“最近活跃或正在运行”的普通会话；子代理不单列。
- 余额读取需要 `DEEPSEEK_API_KEY`；只有 OAuth 账号登录时可能取不到，此时余额留空。
- 需要 Touch Bar 机型（MacBookPro17,1 这种），且 Touch Bar 不能处于 F1–F12 模式。
- 浏览器可能对「公网页面访问本地网络」弹权限框（Chrome 的 Local Network Access）；允许一次即可。拒绝也不影响其他功能，只是不跟随当前会话。
- 冷会话没有逐条 usage 时间戳，花费按当前时段单价估算。
- 节假日按工作日价算。
- Release 是 ad-hoc 签名、没有公证（公证要付费 Developer ID）。`scripts/install.sh` 会处理隔离属性；手动从浏览器下载的话要补那条 `xattr`。

## 配置

- **点击跳转地址**：读环境变量 `DSH_WEB_URL`，其次 `~/.dsh/state/touchbar.json`（`{"webUrl": "https://your-host/"}`），都没有就打开 `http://127.0.0.1:8123/`。
- **状态文件**：插件固定写 `~/.dsh/state/session-hud.json`（App 读同一个文件）。
- **界面语言**：跟随系统语言（中文 / 英文），可用 `DSH_TOUCHBAR_LANG=zh` 或 `DSH_TOUCHBAR_LANG=en` 覆盖。
- **开机自启**：菜单栏 → 开机自启，或 `dsh-touchbar --set-launch-at-login on|off`。它会写 `~/Library/LaunchAgents/dev.jay.dsh-touchbar.plist`；App 挪了位置就再切一次。

## 隐私

- 余额查询只在内存里用 `DEEPSEEK_API_KEY` 调一次 `api.deepseek.com/user/balance`，不写入、不打印、不进日志。
- 插件不发送任何遥测；唯一的出站请求就是这次余额查询（60 秒一次）。
- 浏览器信标只发一个会话 ID，目标是 `127.0.0.1`，不出本机。
- 仓库里没有任何密钥或个人路径。

## 上架 DSH 插件市场

仓库自带一份 format 1 的索引：`market/index.json`，从 npm 安装 [`dsh-touchbar`](https://www.npmjs.com/package/dsh-touchbar)。

1. DSH 网页版 → **插件** → **Discover** → **索引源 → 添加索引源**；
2. 填 `https://sumtudou.github.io/dsh-touchbar/market/index.json`（GitHub Pages 托管；备用：`https://raw.githubusercontent.com/Sumtudou/dsh-touchbar/main/market/index.json`）；
3. 搜索 “Session HUD” 即可安装。

改了插件代码就升 `plugin/package.json` 版本、`npm publish`、更新索引里的 `versions[0]`，再跑 `./scripts/sync-pages.sh` 把索引（以及 <https://sumtudou.github.io/dsh-touchbar/> 这个落地页）发布到 `gh-pages`。想进官方目录则需要给 DSH 仓库提 PR。完整流程见 [docs/RELEASING.md](docs/RELEASING.md)。

## 开发

改完 `app/Sources/main.swift` 后可以直接看渲染效果，不用盯着硬件：

```sh
./app/build.sh
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --snapshot /tmp/hud.png           # 真实数据
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --snapshot /tmp/hud.png --demo    # 演示数据（仓库截图就是它）
```

`--snapshot` 会把同一条状态栏离屏渲染成 PNG（860×30 pt，2x）；`--doctor` 打印环境报告；`scripts/make-demo.sh en|zh` 用同一个 HUD 视图重新生成 README 里的动画（`--record <dir>` 只出帧）；`scripts/make-icon.swift` 用和 `plugin/icon.svg` 同一套图形重新生成 App 图标。

## Roadmap

- 多条会话并排（像 GPT / Claude 那样并排显示）
- 审批直接在 Touch Bar 上点“同意 / 拒绝”
- Control Strip 里常驻一个入口图标，点开收起
- 模型/时段切换时的价格提示
- Developer ID 签名 + 公证（等证书到位）

## License

MIT
