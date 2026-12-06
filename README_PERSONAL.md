# ClashX Meta（个人增强版 · macOS）

基于上游 [MetaCubeX/ClashX.Meta](https://github.com/MetaCubeX/ClashX.Meta)（`meta` 分支，内置 `mihomo v1.19.34` 内核）维护的原生 Swift / SwiftUI macOS 代理客户端分支。设计思路与个人版 `ClashMetaForAndroid` 对齐，保留完整的系统代理与 TUN 模式能力，并避免闭源 Catalyst/Electron 客户端的 UI 内存与图层泄漏问题。

---

## 相比上游 `meta` 分支的新增特性

### 1. 内置分流规则与独立节点管理（侧边栏「节点管理」）
- **内置优化分流规则**：内嵌 `ClashX/Resources/default_rules.yaml`（同步自个人版 Shadowrocket 优化分流规则，已剥离 Android 专属段，保留国内外分流、国内 DoH、WebRTC STUN/TURN 直连、局域网 CIDR 等）。
- **多协议解析与订阅导入**：支持单条/批量导入 `vless://`（含 **XHTTP / splithttp + mode + path + host + Reality + flow + fp**）、`vmess://`、`trojan://`、`ss://`、`hysteria2://` / `hy2://`、`tuic://`、`socks5://`，以及 Base64 批量链接、Clash YAML `proxies:` 与 HTTP/HTTPS 订阅链接。
- **自动合并与热切换**：自动合并节点与内置规则输出至 `~/.config/clash.meta/PersonalNodes.yaml`（自动重名去重、选中节点置顶 `PROXY` 组、>=2 节点自动生成 `AUTO` url-test 组），内核运行时支持零断连切节点和配置热重载。
- **与 Android 规则同步**：执行 `./scripts/sync_rules_from_android.sh` 可一键从 `../ClashMetaForAndroid` 同步内置规则。

### 2. 精细化代理流量统计（侧边栏「流量统计」）
- **仅统计净代理流量**：基于 `/connections` 每 3 秒做增量连接差值采集，精确剔除 `DIRECT` 直连流量，按 macOS `.app` 包名自动归并进程（如 Chrome Helper 归并至 `Google Chrome`），持久化至 `~/.config/clash.meta/personal/traffic_stats.json`（域名明细自动保留 90 天）。
- **多维度排行与下钻**：支持按 **今日 / 本月 / 今年 / 全部** 查看应用代理流量排行，点击任意应用右侧即时下钻 **域名级代理流量归因明细**（支持 **主域名汇总 / 完整域名** 切换，展示命中规则与出口节点）。
- **会话历史**：记录每次代理运行会话的代理/直连流量与占比，支持按会话下钻应用与域名明细。

### 3. 搬瓦工 KiwiVM VPS 流量监控（侧边栏「VPS 监控」）
- **KiwiVM REST API v1 直连**：支持 `getLiveServiceInfo`、`getServiceInfo`、`getRawUsageStats`，自动乘以 `monthly_data_multiplier`，兼容 KVM / OpenVZ 与异常告警（暂停、策略违规、CPU/磁盘限速、IP 空路由）。
- **多 VPS 管理与本地安全存储**：支持多台 VPS 切换，凭据仅以 `0600` 权限保存在 `~/.config/clash.meta/personal/vps_accounts.json`。
- **原生 Swift Charts 趋势图**：展示月流量进度、重置倒计时、RAM/Swap/磁盘/负载实时卡片及 **24 小时 / 7 天 / 30 天** 入站/出站流量趋势图。

### 4. macOS 原生桌面小组件（WidgetKit：`ClashXWidgets`）
- **代理状态与流量小组件**（小 / 中尺寸）：展示运行状态、当前节点、今日/本次会话/本月代理流量、实时代理速率及今日 Top 3 代理应用排行。
- **VPS 流量与状态小组件**（小 / 中尺寸）：展示搬瓦工月流量配额进度、剩余流量、重置倒计时、实例负载、RAM 用量与限速/空路由告警。
- **安全且免付费签名兼容**：主 App 仅向小组件容器写入脱敏后的展示快照（绝不写入 KiwiVM API Key 或节点密码），在 ad-hoc 本地签名（`-`）下即可直接构建打包。

---

## 本地离线构建

```bash
# Debug 单架构 (arm64) 快速构建（ad-hoc 签名，不会启动应用或改动系统代理）
./scripts/local_build.sh

# Release 单架构 (arm64) 正式构建（自动计算并注入内置 mihomo 内核 MD5）
./scripts/local_build.sh --release
```

产物位于：
- Debug：`.build-derived/Build/Products/Debug/ClashX Meta.app`
- Release：`.build-derived/Build/Products/Release/ClashX Meta.app`

> 注意：在切换启用本客户端前，请先手动退出当前运行中的其他代理客户端（如 Shadowrocket），避免系统代理或 TUN 端口冲突。
