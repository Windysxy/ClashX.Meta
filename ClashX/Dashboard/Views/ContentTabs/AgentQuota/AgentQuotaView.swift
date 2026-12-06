//
//  AgentQuotaView.swift
//  ClashX Dashboard (Personal Enhanced)
//
//  Extensible multi-agent AI quota dashboard supporting:
//  - Built-in Antigravity CLI (`agy usage --json`)
//  - Custom CLI / script providers (Universal JSON v1)
//  - Passive local JSON file ingestion (zero active requests)
//

import AppKit
import SwiftUI

struct AgentQuotaView: View {
    @ObservedObject private var store = AgentQuotaStore.shared
    @State private var now = Date()
    @State private var showAddSheet = false
    @State private var editingAccount: AgentQuotaAccount?
    @State private var showSchemaGuide = false

    private let uiClock = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerBar
                agentSwitcherBar
                statusBanners

                if let account = store.selectedAccount {
                    selectedAccountSection(account)
                }

                schedulingAndSafetyCard
                extensibilityGuideCard
            }
            .padding(20)
        }
        .background(Color(NSColor.windowBackgroundColor))
        .onAppear {
            now = Date()
            Task { await store.refreshSelectedOnViewAppear() }
        }
        .onReceive(uiClock) { tick in
            now = tick
        }
        .sheet(isPresented: $showAddSheet) {
            AgentAccountEditorSheet(existing: nil) { name, kind, source in
                let created = store.addAccount(name: name, providerKind: kind, sourcePathOrCommand: source)
                Task { await store.refreshManually(accountId: created.id) }
            }
        }
        .sheet(item: $editingAccount) { acc in
            AgentAccountEditorSheet(existing: acc) { name, kind, source in
                var updated = acc
                updated.name = name
                updated.providerKind = kind
                updated.sourcePathOrCommand = source
                store.updateAccount(updated)
            }
        }
    }

    // MARK: - Top Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.title2)
                        .foregroundColor(.accentColor)
                    Text("AI 额度监控")
                        .font(.title2.weight(.bold))
                    Text("已接入 \(store.accounts.count) 个 Agent")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundColor(.accentColor)
                        .cornerRadius(6)
                }
                Text("支持内置 Antigravity CLI，以及通过自定义脚本或本地 JSON 文件接入其他 Coding Agents。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button {
                showAddSheet = true
            } label: {
                Label("添加 Agent", systemImage: "plus")
            }
            .buttonStyle(.bordered)

            Button {
                Task { await store.refreshManually() }
            } label: {
                HStack(spacing: 6) {
                    if store.isSelectedRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(store.isSelectedRefreshing ? "获取中..." : "刷新当前")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isSelectedRefreshing || store.selectedAccount == nil)
        }
    }

    // MARK: - Multi-Agent Switcher Bar

    private var agentSwitcherBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(store.accounts) { account in
                    agentPill(account)
                }

                Button {
                    showAddSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.dashed")
                        Text("接入其他 Coding Agent")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundColor(Color.secondary.opacity(0.45))
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
        }
    }

    private func agentPill(_ account: AgentQuotaAccount) -> some View {
        let isSelected = store.selectedAccount?.id == account.id
        let snap = store.snapshots[account.id]
        let hasErr = store.accountErrors[account.id] != nil
        let pctText: String = {
            if let snap {
                return String(format: "%.0f%%", snap.lowestRemainingPercent)
            }
            return "--"
        }()

        return Button {
            store.selectedAccountId = account.id
            Task { await store.refreshSelectedOnViewAppear() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: account.providerKind.iconName)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(hasErr ? .orange : (isSelected ? .accentColor : .secondary))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(account.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                        Text(account.providerKind.shortBadge)
                            .font(.system(size: 9, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08))
                            .cornerRadius(4)
                            .foregroundColor(.secondary)
                    }
                    Text(snap != nil ? "最低余量 \(pctText) · \(relativeAgo(from: snap!.fetchedAt, now: now))" : "等待获取")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color(NSColor.controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Banners

    @ViewBuilder
    private var statusBanners: some View {
        if let err = store.selectedErrorMessage, !err.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                Text(err)
                    .font(.caption)
                Spacer()
                Button("忽略") { store.clearSelectedError() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            .padding(10)
            .background(Color.orange.opacity(0.12))
            .cornerRadius(8)
        }

        if let notice = store.statusNotice, !notice.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundColor(.accentColor)
                Text(notice)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("关闭") { store.statusNotice = nil }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.08))
            .cornerRadius(8)
        }
    }

    // MARK: - Selected Account Detail

    private func selectedAccountSection(_ account: AgentQuotaAccount) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(account.name)
                            .font(.headline)
                        Text(account.providerKind.displayName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.14))
                            .foregroundColor(.secondary)
                            .cornerRadius(4)
                    }
                    HStack(spacing: 8) {
                        if let snap = store.snapshots[account.id] {
                            Label("上次刷新 \(relativeAgo(from: snap.fetchedAt, now: now))（\(exactTime(snap.fetchedAt))）", systemImage: "clock")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            Text("尚未获取额度数据")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Text("·")
                            .foregroundColor(.secondary)
                        Text(scheduleStatusSummary(for: account))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Button("编辑配置") {
                    editingAccount = account
                }
                .controlSize(.small)

                if store.accounts.count > 1 {
                    Button(role: .destructive) {
                        store.deleteAccount(id: account.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .controlSize(.small)
                    .help("移除此 Agent")
                }
            }

            if let snap = store.snapshots[account.id] {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 14) {
                    ForEach(snap.groups) { group in
                        AgentQuotaGroupCard(group: group, now: now)
                    }
                }
                if let desc = snap.descriptionText, !desc.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lightbulb")
                            .foregroundColor(.secondary)
                            .padding(.top, 1)
                        Text(desc)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(10)
                }
            } else {
                emptyStateCard(for: account)
            }
        }
    }

    private func emptyStateCard(for account: AgentQuotaAccount) -> some View {
        VStack(spacing: 12) {
            Image(systemName: account.providerKind.iconName)
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text("尚未拉取 \(account.name) 额度")
                .font(.headline)
            Text(account.providerKind.channelHint)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button("立即获取一次") {
                Task { await store.refreshManually(accountId: account.id) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isSelectedRefreshing)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(12)
    }

    private func scheduleStatusSummary(for account: AgentQuotaAccount) -> String {
        if !store.settings.enabled || !account.enabled {
            return "自动监测已关闭"
        }
        if account.providerKind == .jsonFile {
            return "被动监听本地 JSON 文件变化（0 主动请求）"
        }
        if !store.isScreenActive {
            return "锁屏/休眠暂停中（0 请求）"
        }
        if let backoff = store.backoffUntil[account.id], backoff > now {
            return "冷却退避至 \(exactTime(backoff))"
        }
        if store.settings.refreshMode == .eventAndManualOnly {
            return "仅事件与手动模式（零后台定时）"
        }
        if let next = store.nextScheduledRefreshAt[account.id], next > now {
            return "下次预计 \(exactTime(next))（含随机抖动）"
        }
        return "亮屏低频模式（每 \(store.settings.intervalMinutes) 分钟 ±15%）"
    }

    // MARK: - Scheduling & Safety Card

    private var schedulingAndSafetyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("调度策略、小组件模式与防风控保护", systemImage: "shield.checkered")
                    .font(.headline)
                Spacer()
                Toggle("启用全局监测", isOn: $store.settings.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("刷新模式（CLI / 脚本通道）")
                        .font(.subheadline.weight(.medium))
                    Text("亮屏低频模式在锁屏/休眠时自动暂停（0 请求），并叠加 ±15% 随机抖动避开机械整点轮询。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Picker("", selection: $store.settings.refreshMode) {
                    ForEach(AgentQuotaRefreshMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 240)
            }

            if store.settings.refreshMode == .smartHybrid {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("亮屏基准周期")
                            .font(.subheadline.weight(.medium))
                        Text("实际间隔在基准周期的 85%~115% 之间随机波动，并在窗口重置点自动补刷一次。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $store.settings.intervalMinutes) {
                        Text("15 分钟").tag(15)
                        Text("30 分钟（推荐）").tag(30)
                        Text("60 分钟").tag(60)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 260)
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("桌面小组件展示模式")
                        .font(.subheadline.weight(.medium))
                    Text("单 Agent 时显示完整模型分组；接入多个 Coding Agents 后可切换为多 Agent 汇总总览。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Picker("", selection: $store.settings.widgetDisplayMode) {
                    ForEach(AgentWidgetDisplayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 240)
            }

            if store.accounts.contains(where: { $0.providerKind == .antigravity }) {
                Divider()
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Antigravity 对话结束联动（Stop Hook）")
                                .font(.subheadline.weight(.medium))
                            Text(store.isStopHookInstalled ? "已安装" : "未安装")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(store.isStopHookInstalled ? Color.green.opacity(0.16) : Color.secondary.opacity(0.15))
                                .foregroundColor(store.isStopHookInstalled ? .green : .secondary)
                                .cornerRadius(4)
                        }
                        Text("在 ~/.gemini/config/hooks.json 中仅增删 clashx-agent-quota（保留 botmux 等现有 Hook），每轮结束仅 touch 标记文件，零阻塞且带 \(store.settings.hookDebounceMinutes) 分钟防抖。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { store.isStopHookInstalled },
                        set: { store.toggleStopHook($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }

            if let account = store.selectedAccount, account.providerKind == .antigravity {
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Antigravity CLI 检测状态")
                            .font(.subheadline.weight(.medium))
                        if let resolved = store.resolvedBinaryPath(for: account) {
                            Text("已就绪：\(resolved)")
                                .font(.caption.monospaced())
                                .foregroundColor(.secondary)
                        } else {
                            Text("未检测到可执行 agy，请点击「编辑配置」手动指定路径")
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                    }
                    Spacer()
                    Button("编辑路径...") {
                        editingAccount = account
                    }
                    .controlSize(.small)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundColor(.green)
                    .font(.caption)
                Text("绝不接触或复用第三方 OAuth 凭据；内置单飞锁、60 秒手动防抖、锁屏停跑与 15/30/60 分钟失败指数退避。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(12)
    }

    // MARK: - Extensibility / Universal JSON Spec Card

    private var extensibilityGuideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("接入其他 Coding Agents 的通用通道（Universal JSON v1）", systemImage: "puzzlepiece.extension")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(showSchemaGuide ? "收起示例" : "查看协议示例") {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showSchemaGuide.toggle()
                    }
                }
                .controlSize(.small)
            }

            Text("后续如需接入 Claude Code、Codex、Copilot 等平台，点击右上角「添加 Agent」选择「自定义脚本 / CLI」或「本地 JSON 文件」，只要输出/写入下方格式即可直接纳入统一面板与桌面小组件：")
                .font(.caption)
                .foregroundColor(.secondary)

            if showSchemaGuide {
                VStack(alignment: .leading, spacing: 8) {
                    Text(AntigravityUsageParser.universalSchemaExampleJSON)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05))
                        .cornerRadius(8)

                    HStack {
                        Text("提示：支持 remaining_fraction（0~1）或 remaining_percent（0~100）；window 支持 5h / daily / weekly / monthly 或任意自定义窗口名。")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("复制 JSON 示例") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(AntigravityUsageParser.universalSchemaExampleJSON, forType: .string)
                            store.statusNotice = "已复制通用 Agent 额度 JSON v1 示例到剪贴板"
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(12)
    }

    // MARK: - Formatters

    private func relativeAgo(from date: Date, now: Date) -> String {
        let diff = max(0, Int(now.timeIntervalSince(date)))
        if diff < 60 { return "刚刚" }
        let mins = diff / 60
        if mins < 60 { return "\(mins) 分钟前" }
        let hours = mins / 60
        if hours < 24 { return "\(hours) 小时前" }
        return "\(hours / 24) 天前"
    }

    private func exactTime(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt.string(from: date)
    }
}

// MARK: - Add / Edit Agent Sheet

private struct AgentAccountEditorSheet: View {
    let existing: AgentQuotaAccount?
    let onSave: (String, AgentQuotaProviderKind, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var providerKind: AgentQuotaProviderKind = .customCommand
    @State private var sourcePathOrCommand: String = ""
    @State private var isTesting = false
    @State private var testStatusMessage: String?
    @State private var testIsError = false

    init(existing: AgentQuotaAccount?, onSave: @escaping (String, AgentQuotaProviderKind, String) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _providerKind = State(initialValue: existing?.providerKind ?? .customCommand)
        _sourcePathOrCommand = State(initialValue: existing?.sourcePathOrCommand ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? "添加 Coding Agent 额度源" : "编辑 Agent 配置")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("接入方式")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Picker("", selection: $providerKind) {
                    ForEach(AgentQuotaProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                Text(providerKind.channelHint)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("显示名称")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                TextField(namePlaceholder, text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(sourceFieldLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                TextField(sourcePlaceholder, text: $sourcePathOrCommand)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
            }

            if let msg = testStatusMessage {
                HStack(spacing: 6) {
                    Image(systemName: testIsError ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundColor(testIsError ? .red : .green)
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(testIsError ? .red : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background((testIsError ? Color.red : Color.green).opacity(0.1))
                .cornerRadius(6)
            }

            HStack {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AntigravityUsageParser.universalSchemaExampleJSON, forType: .string)
                    testIsError = false
                    testStatusMessage = "已复制通用 JSON v1 协议示例到剪贴板"
                } label: {
                    Text("复制 JSON 协议")
                }
                .controlSize(.small)

                Button {
                    runTest()
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("测试解析")
                    }
                }
                .disabled(isTesting)

                Spacer()

                Button("取消") { dismiss() }
                Button("保存") {
                    let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSave(finalName.isEmpty ? defaultName : finalName, providerKind, sourcePathOrCommand)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(providerKind != .antigravity && sourcePathOrCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    private var defaultName: String {
        switch providerKind {
        case .antigravity: return "Antigravity"
        case .customCommand: return "Custom Agent"
        case .jsonFile: return "Local JSON Agent"
        }
    }

    private var namePlaceholder: String {
        switch providerKind {
        case .antigravity: return "例如 Antigravity"
        case .customCommand: return "例如 Claude Code / Codex"
        case .jsonFile: return "例如 Cursor / Copilot"
        }
    }

    private var sourceFieldLabel: String {
        switch providerKind {
        case .antigravity: return "agy 可执行文件路径（留空自动探测 ~/.local/bin/agy）"
        case .customCommand: return "可执行脚本或命令（标准输出 Universal JSON v1）"
        case .jsonFile: return "本地 JSON 文件路径（支持 ~，被动只读监听）"
        }
    }

    private var sourcePlaceholder: String {
        switch providerKind {
        case .antigravity: return "留空自动探测，或填写 ~/.local/bin/agy"
        case .customCommand: return "例如 ~/.local/bin/claude-quota.sh"
        case .jsonFile: return "例如 ~/.config/clash.meta/personal/agents/claude.json"
        }
    }

    private func runTest() {
        isTesting = true
        testStatusMessage = nil
        Task {
            do {
                let snap = try await AgentQuotaStore.shared.testAccountDraft(
                    name: name.isEmpty ? defaultName : name,
                    providerKind: providerKind,
                    sourcePathOrCommand: sourcePathOrCommand
                )
                let summary = snap.groups.map { g in
                    String(format: "%@(%.0f%%)", g.shortName, g.lowestRemainingPercent)
                }.joined(separator: " / ")
                testIsError = false
                testStatusMessage = "解析成功：\(snap.groups.count) 个分组 — \(summary)"
            } catch {
                testIsError = true
                testStatusMessage = error.localizedDescription
            }
            isTesting = false
        }
    }
}

// MARK: - Group Card Subview

private struct AgentQuotaGroupCard: View {
    let group: AgentQuotaGroup
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(group.name)
                    .font(.headline)
                Spacer()
                Text(String(format: "最低余量 %.0f%%", group.lowestRemainingPercent))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(quotaColor(group.lowestRemainingPercent).opacity(0.14))
                    .foregroundColor(quotaColor(group.lowestRemainingPercent))
                    .cornerRadius(6)
            }

            VStack(spacing: 12) {
                ForEach(orderedBuckets) { bucket in
                    bucketRow(bucket)
                }
            }

            if let desc = group.descriptionText, !desc.isEmpty {
                Divider()
                Text(desc)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(12)
    }

    private var orderedBuckets: [AgentQuotaBucket] {
        group.buckets.sorted { lhs, rhs in
            if lhs.isFiveHourWindow != rhs.isFiveHourWindow {
                return lhs.isFiveHourWindow
            }
            return lhs.id < rhs.id
        }
    }

    private func bucketRow(_ bucket: AgentQuotaBucket) -> some View {
        let pct = bucket.remainingPercent
        let tint = quotaColor(pct)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(bucket.shortWindowTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(format: "%.1f%%", pct))
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundColor(tint)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(tint)
                        .frame(width: geo.size.width * min(1.0, max(0.02, bucket.remainingFraction)))
                }
            }
            .frame(height: 8)

            HStack {
                Label(bucket.resetCountdownText(now: now, compact: false), systemImage: "clock")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                if let reset = bucket.resetTime {
                    Text(formatResetDate(reset))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    private func quotaColor(_ remainingPercent: Double) -> Color {
        if remainingPercent <= 15 { return .red }
        if remainingPercent <= 35 { return .orange }
        return .green
    }

    private func formatResetDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        return fmt.string(from: date)
    }
}
