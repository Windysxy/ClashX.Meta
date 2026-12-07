# ClashX Meta（个人增强版 · macOS）

基于上游 [MetaCubeX/ClashX.Meta](https://github.com/MetaCubeX/ClashX.Meta)（`meta` 分支）维护的原生 Swift / SwiftUI macOS 代理客户端分支，内置 [Mihomo (Clash.Meta)](https://github.com/MetaCubeX/mihomo) 内核。在保留完整系统代理与增强模式（TUN）能力的基础上，围绕日常使用体验与 Android 端 [ClashMetaForAndroid](https://github.com/Windysxy/ClashMetaForAndroid) 保持一致的设计思路，增加了常驻一键控台、精简顶部菜单栏、内置分流规则与独立节点管理（含 VLESS XHTTP）、精细化应用/域名/会话流量统计、搬瓦工 KiwiVM VPS 监控与 macOS 原生 WidgetKit 桌面小组件，避免闭源 Catalyst/Electron 客户端的 UI 内存与图层泄漏问题。

---

## 相比上游 `meta` 分支的新增特性

### 1. 常驻代理控台与精简顶部菜单栏
- **侧边栏常驻控制卡片**：Dashboard 侧边栏顶部常驻展示当前代理接管状态（系统代理 / TUN 增强模式、出站模式与当前节点），支持 Shadowrocket 风格一键启停代理、单项精细开关与模式切换，并实时同步状态至桌面小组件。
- **精简状态栏菜单**：重构顶部状态栏下拉菜单为清爽的一级核心操作（运行状态、系统代理/增强模式开关、模式切换、控制台、测速等），并将低频配置项归组收拢至「更多」子菜单。
- **默认启用原生 SwiftUI Dashboard**：开箱即进入新版控制台，减少多余窗口层级与资源占用。

### 2. 内置分流规则与独立节点管理（侧边栏「节点管理」）
- **开箱即用的内置分流规则**：内嵌 `ClashX/Resources/default_rules.yaml`（同步自个人版 Shadowrocket 优化分流规则，已剥离 Android 专属段，保留国内外分流、国内 DoH、WebRTC STUN/TURN 直连、局域网 CIDR，并默认开启 `find-process-mode: always` 以确保进程级流量精准归因）。
- **多协议解析与订阅导入**：支持单条/批量导入 `vless://`（含 **XHTTP / splithttp + mode + path + host + Reality + flow + fp**）、`vmess://`、`trojan://`、`ss://`、`hysteria2://` / `hy2://`、`tuic://`、`socks5://`，以及 Base64 批量链接、Clash YAML `proxies:` 与 HTTP/HTTPS 订阅链接。
- **自动合并与热切换**：自动将节点与内置规则合并输出至 `~/.config/clash.meta/PersonalNodes.yaml`（自动重名去重、选中节点置顶 `PROXY` 组、>=2 节点自动生成 `AUTO` url-test 组），内核运行时支持零断连切换节点与配置热重载。
- **跨端规则一键同步**：执行 `./scripts/sync_rules_from_android.sh` 可从同级目录 `../ClashMetaForAndroid` 一键同步最新内置分流规则。

### 3. 精细化代理流量统计（侧边栏「流量统计」）
- **仅统计净代理流量**：基于 `/connections` 每 3 秒做增量连接差值采集，精确剔除 `DIRECT` 直连流量，按 macOS `.app` 包名自动归并进程（如各类 Helper 进程自动归并至宿主应用），持久化至 `~/.config/clash.meta/personal/traffic_stats.json`（域名明细自动保留 90 天）。
- **多维度排行与下钻**：支持按 **今日 / 本月 / 今年 / 全部** 查看应用代理流量排行，点击任意应用右侧即时下钻 **域名级代理流量归因明细**（支持 **主域名汇总 / 完整域名** 切换，展示命中规则与出口节点）。
- **会话历史**：记录每次代理运行会话的代理/直连流量与占比，支持按会话下钻应用与域名明细。

### 4. 搬瓦工（BandwagonHost）KiwiVM VPS 流量监控（侧边栏「VPS 监控」）
- **KiwiVM REST API v1 原生直连**：支持 `getLiveServiceInfo`、`getServiceInfo`、`getRawUsageStats`，自动按 `monthly_data_multiplier` 折算实际配额，兼容 KVM / OpenVZ 与异常告警（暂停、策略违规、CPU/磁盘限速、IP 空路由）。
- **多机管理与本地安全存储**：支持多台 VPS 快速切换，凭据仅以 `0600` 权限保存在 `~/.config/clash.meta/personal/vps_accounts.json`。
- **原生 Swift Charts 趋势图**：展示月流量进度、重置倒计时、RAM / Swap / 磁盘 / 负载实时卡片，以及 **24 小时 / 7 天 / 30 天** 入站/出站流量趋势图。
- **与 Android 对齐的节流刷新与退避策略**：
  - 后台每 **30 分钟** 定期刷新状态（15 分钟 TTL 缓存，仅拉取状态接口、跳过重型历史统计接口）。
  - 切入页面或切换账号复用 **2 分钟状态 TTL / 10 分钟趋势 TTL** 缓存；手动刷新带 **5 秒** 防抖。
  - 遇到 API 429 限流自动进入 **5 分钟** 退避冷却，避免叠加请求触发长期封禁。

### 5. AI 额度监控（侧边栏「AI 额度」· 多 Agent 可扩展架构）
- **内置 Antigravity 官方 CLI（零凭据接触）**：直接调用本机官方 `agy usage --json`（绝不读取或复用 OAuth 凭据/内部私有接口），展示 **Gemini Models** 与 **Claude & GPT** 各自的 **5 小时窗口** 与 **周窗口（Weekly）** 剩余百分比、进度条、精确重置倒计时与模型清单。
- **开放多 Agent 扩展通道（Universal JSON v1）**：页面顶部常驻多 Agent 切换栏与「添加 Agent」入口，预留两条通用扩展通道，随时可接入 Claude Code、Codex、Copilot 等其他 Coding Agents：
  - **自定义脚本 / CLI**：配置任意本地脚本/命令输出通用 JSON v1，自动纳入统一的防风控调度与面板展示（弹窗内置「测试解析」与 JSON 示例复制）。
  - **本地 JSON 文件**：被动监听外部工具/Hook 写入的本地 JSON 文件，零子进程、零额外网络请求。
- **活动感知防风控调度**：
  - **锁屏 / 休眠自动暂停**：监听 macOS 休眠与屏幕锁定状态，人不在电脑前 0 请求。
  - **亮屏低频 + 随机抖动**：默认 **30 分钟**（可选 15/30/60 分钟）并叠加 **±15% 随机抖动**，避开机械整点轮询；亦可在页面内随时切换为 **仅事件与手动（零定时）** 模式。
  - **重置点补刷 + 可选 `Stop` Hook 联动**：窗口重置点到期后自动补刷一次；支持一键在 `~/.gemini/config/hooks.json` 安全追加/移除 `clashx-agent-quota` 轻量触发标记（保留 `botmux` 等现有 Hook，仅 `touch` 零阻塞，默认 8 分钟防抖）。
  - **硬保护**：单飞锁（同时最多 1 个子进程）、手动刷新 60 秒防抖、异常自动 15 / 30 / 60 分钟指数退避。
- **小组件展示模式切换**：支持「单 Agent 详情（当前选中）」与「多 Agent 汇总总览」两种桌面小组件视图。

### 6. macOS 原生桌面小组件（WidgetKit：`ClashXWidgets`）
- **代理状态与流量小组件**（小 / 中尺寸）：展示代理运行状态、当前节点、今日/本次会话/本月代理流量、实时代理速率及今日 Top 3 代理应用排行。
- **VPS 流量与状态小组件**（小 / 中尺寸）：展示搬瓦工月流量配额进度、剩余流量、重置倒计时、实例负载、RAM 用量、限速/空路由告警，以及相对形式的 **上次刷新** 时间（如 `刚刚`、`5 分钟前`、`2 小时前`；通过预计算时间轴平滑跳动，零额外 API 请求）。
- **AI 额度监控小组件**（小 / 中尺寸）：独立展示 Antigravity Gemini 与 Claude & GPT 的 5 小时与周剩余额度进度条、动态重置倒计时及相对形式的 **上次刷新** 时间。
- **脱敏桥接与免付费签名兼容**：主 App 仅向小组件容器写入脱敏展示快照（绝不写入 KiwiVM API Key、VEID、OAuth 凭据或节点密码），在本地 ad-hoc 签名（`-`）下即可直接构建运行，无需付费 Apple Developer 账号。

---

## 下载与安装（推荐）

直接前往 [GitHub Releases](https://github.com/Windysxy/ClashX.Meta/releases) 下载对应架构的 `.dmg` 或 `.zip` 安装包（由 GitHub Actions `macos-26` 云端自动构建，同时提供 **Apple Silicon `arm64`** 与 **Universal 通用包**）：

1. 双击 `.dmg` 将 `ClashX Meta.app` 拖入 `/Applications`。
2. 因安装包采用本地 ad-hoc 签名（未做付费 Apple 公证），首次从浏览器下载打开若提示「已损坏，无法打开」，在终端执行一次去除隔离属性即可正常运行：

   ```bash
   xattr -cr "/Applications/ClashX Meta.app"
   ```

> **切换提示**：在替换或首次启用本客户端前，请先手动退出当前运行中的旧版 `ClashX Meta` 或其他代理客户端（如 Shadowrocket），避免系统代理或 TUN 端口冲突。

---

## 运行与构建要求

- **运行环境**：macOS（Apple Silicon `arm64` 实测验证），无需付费开发者账号。
- **构建环境**：Xcode（含 Swift 6 工具链）。

---

## 本地离线构建

1. **准备内核与规则依赖**（首次克隆后若 `ClashX/Resources/` 下未包含内核与 Geo 文件，请先拉取上游依赖）：

   ```bash
   bash install_dependency.sh
   ```

2. **执行单架构（`arm64`）本地构建**：

   ```bash
   # Debug 快速构建（ad-hoc 签名，不会启动应用或改动系统代理）
   ./scripts/local_build.sh

   # Release 正式构建（自动计算并注入内置 mihomo 内核 MD5，完成后自动还原源码）
   ./scripts/local_build.sh --release
   ```

3. **获取产物**：
   - Debug：`.build-derived/Build/Products/Debug/ClashX Meta.app`
   - Release：`.build-derived/Build/Products/Release/ClashX Meta.app`

> **切换提示**：在替换或首次启用本客户端前，请先手动退出当前运行中的旧版 `ClashX Meta` 或其他代理客户端（如 Shadowrocket），避免系统代理或 TUN 端口冲突。

---

## 本地配置与数据目录

- 默认配置目录：`~/.config/clash.meta/`
- 自动合并生成的个人节点配置：`~/.config/clash.meta/PersonalNodes.yaml`
- 个人增强数据目录：`~/.config/clash.meta/personal/`（包含流量统计 `traffic_stats.json`、`0600` 权限的 VPS 凭据 `vps_accounts.json` 以及 AI 额度设置与缓存 `agent_quota_*.json`）
- 桌面小组件脱敏快照：`~/Library/Containers/com.metacubex.ClashX.meta.Widgets/Data/Library/Application Support/ClashXMetaWidgets/widget_snapshot.json`

---

## 上游项目与协议

- 上游项目：[MetaCubeX/ClashX.Meta](https://github.com/MetaCubeX/ClashX.Meta)（`meta` 分支）
- 内核项目：[MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo)
- 开源协议：遵循原项目 [GNU AGPL-3.0](LICENSE) 许可协议。
