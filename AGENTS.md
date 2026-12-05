# AGENTS.md — DSH Touch Bar

给 AI agent 的：改这个仓库之前先读完。这里记录发版、验证、凭据的硬规则，避免每次重新摸索。

## 仓库结构

- `app/` — Swift/AppKit 的 Touch Bar App（无 Dock 图标，菜单栏 + 私有 system modal API）。
- `plugin/` — DSH bundle（Host 半 + Client 半），npm 包名 **`dsh-touchbar`**。
- `market/index.json` — DSH 插件市场索引（format 1），`source` 指向 npm。
- `site/` — GitHub Pages 落地页；`gh-pages` 分支是生成产物，**不要手改**，跑 `scripts/sync-pages.sh`。
- `.github/workflows/` — `ci.yml`（push/PR 构建校验）、`release.yml`（`v*` tag 发 Release）。
- `VERSION` — App 版本的唯一来源；插件版本在 `plugin/package.json`，两者独立。

## 发版规则（硬性）

### App

1. 改 `VERSION` 和 `CHANGELOG.md`，跑一遍本地验证。
2. 提交后打 tag，**tag 必须等于 `v$(cat VERSION)`**：
   ```sh
   git tag v0.3.2
   git push origin main
   git push origin v0.3.2
   ```
3. `release.yml` 校验 tag 与 `VERSION` 一致，构建 universal（arm64 + x86_64）包，
   发布 `DSH-TouchBar-<version>-universal.zip` 和 `.sha256`。
4. **不要移动或强推已发布的 tag**；出问题就发下一个版本。
5. 只改文档/README 不用发 App 版本。

### 插件

1. 改 `plugin/package.json` 的 `version`（包名固定 `dsh-touchbar`）。
2. `cd plugin && npm publish`。本机 `~/.npmrc` 里必须是 granular token 且勾了
   **Bypass two-factor authentication**；否则报 `EOTP`，而且 passkey-only 账号拿不到 6 位码。
3. 更新 `market/index.json` 的 `versions[0].version` 和 `publishTimestamp`，
   `source` 保持 `{"type": "npm"}`；`name` 必须与 npm 包名一致。
4. `./scripts/sync-pages.sh` 把 `site/`、`market/`、`plugin/icon.svg` 发到 `gh-pages`。
5. 验证：`npm view dsh-touchbar version` 与索引版本一致，且
   <https://sumtudou.github.io/dsh-touchbar/market/index.json> 已经是新版本。

> 新包第一次发布时，npm 会先挂出 `0.0.0-stage` 占位几分钟（"Temporary package
> placeholder for staged publishing"）。这不是 staged release：`npm stage list`
> 是空的，不用审批，等 `npm view` 出现真实版本即可。

## 本地验证（提交前）

```sh
./app/build.sh --dist        # universal + dist zip + sha256
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --version
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --snapshot /tmp/hud.png --demo
"app/DSH Touch Bar.app/Contents/MacOS/dsh-touchbar" --doctor
cd plugin && npm pack --dry-run    # 检查 npm 发布内容（9 个文件）
python3 -c "import json; json.load(open('market/index.json'))"
```

安装脚本端到端（不用真发版）：

```sh
mkdir -p /tmp/rel/v0.3.2 && cp dist/DSH-TouchBar-0.3.2-universal.zip* /tmp/rel/v0.3.2/
(cd /tmp/rel && python3 -m http.server 18777) &
DSH_TOUCHBAR_BASE_URL=http://127.0.0.1:18777 \
  ./scripts/install.sh --version 0.3.2 --prefix /tmp/test-apps --no-open
```

## 凭据（绝不提交、绝不打印）

- GitHub token 和 npm token 在仓库外的 `~/dev/user-env.yml`（600、gitignored）：
  ```sh
  TOKEN=$(python3 -c "import yaml;print(yaml.safe_load(open('$HOME/dev/user-env.yml'))['npm']['token'])")
  ```
  调 GitHub API 用 `github.token`，发 npm 用 `npm.token`；**不要 echo 出来**。
- npm 发布依赖 `~/.npmrc` 里的 token；token 过期（约 30 天）后重新建一个勾 Bypass 2FA 的。
- 任何 token、cookie、`.env`、私钥都不进仓库；提交信息、日志、README 里也不能出现。
- 截图和演示数据只用 `--demo` 的假会话，不要把真实会话标题/账号信息提交进仓库。

## 文档约定

- `README.md` / `README.zh.md`、`CHANGELOG.md`、`docs/RELEASING.md` 要同步更新；用户可见行为变了就写 CHANGELOG。
- 代码注释和提交信息用英文（现有风格），和用户交流用中文。
- 演示动画由 `scripts/make-demo.sh en|zh` 用 App 自己的 HUDView 渲染（Touch Bar 是独立显示器，截屏拍不到）。
