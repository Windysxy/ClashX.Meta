//
//  AgentQuotaView.swift
//  ClashX Dashboard (Personal Enhanced)
//
//  Sidebar page displaying Antigravity CLI quota (Gemini Models & Claude/GPT models),
//  with sleep-aware jittered scheduling controls and optional Stop hook integration.
//

import SwiftUI

struct AgentQuotaView: View {
    @ObservedObject private var store = AgentQuotaStore.shared
    @State private var now = Date()
    @State private var customPathDraft = ""
    @State private var showBinarySheet = false

    private let uiClock = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerBar
                statusBanners

                if let snap = store.currentSnapshot {
                    quotaGroupsGrid(snap)
                    if let desc = snap.descriptionText, !desc.isEmpty {
                        explanationNoteCard(desc)
                    }
                } else {
                    emptyStateCard
                }

                schedulingAndSafetyCard
            }
            .padding(20)
        }
        .background(Color(NSColor.windowBackgroundColor))
        .onAppear {
            now = Date()
            Task { await store.refreshOnViewAppear() }
        }
        .onReceive(uiClock) { tick in
            now = tick
        }
        .sheet(isPresented: $showBinarySheet) {
            customBinarySheet
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.title2)
                        .foregroundColor(.accentColor)
                    Text("AI 额度监控")
                        .font(.title2.weight(.bold))
                    Text("Antigravity")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundColor(.accentColor)
                        .cornerRadius(6)
                }

                HStack(spacing: 12) {
                    if let snap = store.currentSnapshot {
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

                    Text(scheduleStatusSummary)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            Button {
                Task { await store.refreshManually() }
            } label: {
                HStack(spacing: 6) {
                    if store.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(store.isRefreshing ? "获取中..." : "立即刷新")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isRefreshing)
        }
    }

    private var scheduleStatusSummary: String {
        if !store.settings.enabled {
            return "自动监测已关闭"
        }
        if !store.isScreenActive {
            return "锁屏/休眠暂停中（0 请求）"
        }
        if let backoff = store.backoffUntil, backoff > now {
            return "冷却退避至 \(exactTime(backoff))"
        }
        if store.settings.refreshMode == .eventAndManualOnly {
            return "仅事件与手动模式（零后台定时）"
        }
        if let next = store.nextScheduledRefreshAt, next > now {
            return "下次预计 \(exactTime(next))（含随机抖动）"
        }
        return "亮屏低频模式（每 \(store.settings.intervalMinutes) 分钟 ±15%）"
    }

    // MARK: - Notices / Errors

    @ViewBuilder
    private var statusBanners: some View {
        if let err = store.errorMessage, !err.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                Text(err)
                    .font(.caption)
                    .foregroundColor(.primary)
                Spacer()
                Button("忽略") { store.errorMessage = nil }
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

    // MARK: - Quota Group Cards

    private func quotaGroupsGrid(_ snap: AgentQuotaSnapshot) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 14) {
            ForEach(snap.groups) { group in
                AgentQuotaGroupCard(group: group, now: now)
            }
        }
    }

    private func explanationNoteCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lightbulb")
                .foregroundColor(.secondary)
                .padding(.top, 1)
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(10)
    }

    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 36))
                .foregroundColor(.secondary)
            Text("尚未拉取 Antigravity 额度")
                .font(.headline)
            Text("点击右上角「立即刷新」，将通过本机官方 agy usage --json 获取 Gemini 与 Claude/GPT 剩余额度。")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("立即获取一次") {
                Task { await store.refreshManually() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isRefreshing)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(12)
    }

    // MARK: - Smart Scheduling & Safety Controls

    private var schedulingAndSafetyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("调度策略与防风控保护", systemImage: "shield.checkered")
                    .font(.headline)
                Spacer()
                Toggle("启用监测", isOn: $store.settings.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider()

            // Refresh mode picker
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("刷新模式")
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
                        Text("实际间隔在基准周期的 85%~115% 之间随机波动，并在 5h/周窗口重置点自动补刷一次。")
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

            Divider()

            // Optional Stop Hook toggle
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
                    Text("在 ~/.gemini/config/hooks.json 中仅追加 clashx-agent-quota 条目（保留 botmux 等现有 Hook），每轮对话结束仅 touch 轻量触发文件，零阻塞且带 \(store.settings.hookDebounceMinutes) 分钟防抖。")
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

            Divider()

            // CLI binary detection row
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("官方 CLI 路径")
                        .font(.subheadline.weight(.medium))
                    if let resolved = store.resolvedBinaryPath {
                        Text("已就绪：\(resolved)")
                            .font(.caption.monospaced())
                            .foregroundColor(.secondary)
                    } else {
                        Text("未检测到可执行 agy，请确认安装路径或手动指定")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
                Spacer()
                Button("指定路径...") {
                    customPathDraft = store.settings.customBinaryPath
                    showBinarySheet = true
                }
                .controlSize(.small)
            }

            // Reassurance footer
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundColor(.green)
                    .font(.caption)
                Text("仅调用本机官方 agy usage --json；绝不读取或复用 OAuth 凭据；内置单飞锁、60 秒手动防抖与 15/30/60 分钟失败指数退避。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(12)
    }

    private var customBinarySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("指定 agy CLI 路径")
                .font(.headline)
            Text("留空将自动探测 ~/.local/bin/agy、/opt/homebrew/bin/agy 与 /usr/local/bin/agy。")
                .font(.caption)
                .foregroundColor(.secondary)
            TextField("例如 ~/.local/bin/agy", text: $customPathDraft)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showBinarySheet = false }
                Button("保存") {
                    store.settings.customBinaryPath = customPathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    showBinarySheet = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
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
        // Show 5h window first, then weekly window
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
