//
//  VpsStatusView.swift
//  ClashX Meta (Personal Enhanced)
//
//  Native macOS SwiftUI + Swift Charts BandwagonHost KiwiVM VPS monitor.
//

import Charts
import SwiftUI

struct VpsStatusView: View {
    @ObservedObject private var store = VpsMonitorStore.shared

    @State private var chartRange: VpsChartRange = .hours24
    @State private var showAddAccountSheet = false
    @State private var editingAccount: VpsAccountConfig?

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let err = store.errorMessage {
                        errorBanner(err)
                    }
                    if let notice = store.statusNotice {
                        noticeBanner(notice)
                    }

                    if store.accounts.isEmpty {
                        emptyStateCard
                    } else {
                        accountSelectorBar
                        if let snap = store.currentSnapshot {
                            if snap.hasAnyAlert {
                                alertCard(snap)
                            }
                            trafficQuotaCard(snap)
                            systemResourcesGrid(snap)
                            usageChartCard
                        } else {
                            VStack(spacing: 10) {
                                Text("尚未拉取该 VPS 的状态数据")
                                    .font(.headline)
                                Button("立即刷新 KiwiVM 状态") {
                                    Task { await store.refreshCurrent() }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(store.isRefreshing)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(10)
                        }
                    }
                }
                .padding(16)
            }
        }
        .onAppear {
            Task { await store.refreshIfStale() }
        }
        .sheet(isPresented: $showAddAccountSheet) {
            VpsAccountEditorSheet(account: nil) { newAcc in
                store.saveAccount(newAcc)
                Task { await store.refresh(account: newAcc) }
            }
        }
        .sheet(item: $editingAccount) { acc in
            VpsAccountEditorSheet(account: acc) { updated in
                store.saveAccount(updated)
                Task { await store.refresh(account: updated) }
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("搬瓦工 KiwiVM VPS 监控")
                    .font(.headline)
                Text("后台每 30 分钟静默同步状态（15 分钟缓存）· 切页 2 分钟 / 趋势 10 分钟 TTL · 手动 5 秒防抖")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()

            Button {
                showAddAccountSheet = true
            } label: {
                Label("添加 VPS", systemImage: "plus")
            }

            if !store.accounts.isEmpty {
                Button {
                    Task { await store.refreshCurrent(includeUsageStats: true) }
                } label: {
                    if store.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("刷新状态", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isRefreshing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Account Bar

    private var accountSelectorBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.accounts) { acc in
                        let isSelected = acc.id == store.selectedAccount?.id
                        let snap = store.snapshots[acc.id]
                        Button {
                            store.selectedAccountId = acc.id
                            Task { await store.refreshIfStale() }
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(statusDotColor(snap))
                                    .frame(width: 7, height: 7)
                                Text(acc.displayName(fallbackHostname: snap?.hostname))
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isSelected ? Color.accentColor : Color(NSColor.controlBackgroundColor))
                            .foregroundColor(isSelected ? .white : .primary)
                            .cornerRadius(7)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let cur = store.selectedAccount {
                Button {
                    editingAccount = cur
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help("编辑当前 VPS 凭据")

                Button(role: .destructive) {
                    store.deleteAccount(id: cur.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("删除当前 VPS")
            }
        }
    }

    // MARK: - Alert Banner

    private func alertCard(_ snap: VpsStatusSnapshot) -> some View {
        var warnings: [String] = []
        if snap.suspended { warnings.append("实例已暂停 (Suspended)") }
        if snap.policyViolation { warnings.append("存在策略违规 (Policy Violation)") }
        if snap.isCpuThrottled { warnings.append("CPU 已触发限速") }
        if snap.isDiskThrottled { warnings.append("磁盘 I/O 已触发限速") }
        if !snap.nullroutedIps.isEmpty { warnings.append("IP 被空路由: \(snap.nullroutedIps.joined(separator: ", "))") }

        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.red)
            Text(warnings.joined(separator: " · "))
                .font(.subheadline.weight(.medium))
            Spacer()
        }
        .padding(12)
        .background(Color.red.opacity(0.12))
        .cornerRadius(8)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "xmark.octagon.fill").foregroundColor(.red)
            Text(message).font(.subheadline).textSelection(.enabled)
            Spacer()
            Button("关闭") { store.errorMessage = nil }.buttonStyle(.borderless)
        }
        .padding(10)
        .background(Color.red.opacity(0.1))
        .cornerRadius(8)
    }

    private func noticeBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.badge.checkmark").foregroundColor(.accentColor)
            Text(message).font(.subheadline)
            Spacer()
            Button("关闭") { store.statusNotice = nil }.buttonStyle(.borderless)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08))
        .cornerRadius(8)
    }

    // MARK: - Monthly Traffic Quota Card

    private func trafficQuotaCard(_ snap: VpsStatusSnapshot) -> some View {
        let pct = snap.usagePercent
        let barColor: Color = pct >= 90 ? .red : (pct >= 75 ? .orange : .accentColor)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.selectedAccount?.displayName(fallbackHostname: snap.hostname) ?? snap.hostname)
                        .font(.title3.weight(.bold))
                    Text([snap.nodeLocation, snap.nodeAlias, snap.plan].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%.1f%%", pct))
                        .font(.title2.weight(.bold).monospacedDigit())
                        .foregroundColor(barColor)
                    Text(snap.resetCountdownText())
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(barColor)
                        .frame(width: geo.size.width * min(1.0, max(0.01, pct / 100.0)))
                }
            }
            .frame(height: 10)

            HStack {
                Text("已用 \(PersonalByteFormatter.formatBytes(snap.usedBytes)) / 总计 \(PersonalByteFormatter.formatBytes(snap.totalBytes))")
                    .font(.subheadline.monospacedDigit())
                Spacer()
                Text("剩余 \(PersonalByteFormatter.formatBytes(snap.remainingBytes))")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                if snap.multiplier != 1.0 {
                    Text(String(format: "倍率 ×%.2g", snap.multiplier))
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.15))
                        .foregroundColor(.purple)
                        .cornerRadius(4)
                }
            }
        }
        .padding(14)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Live System Resources Grid

    private func systemResourcesGrid(_ snap: VpsStatusSnapshot) -> some View {
        let memText: String = {
            if let used = snap.memUsedBytes {
                return "\(PersonalByteFormatter.formatBytes(used)) / \(PersonalByteFormatter.formatBytes(snap.planRamBytes))"
            }
            return PersonalByteFormatter.formatBytes(snap.planRamBytes)
        }()

        let diskText: String = {
            if let used = snap.usedDiskBytes {
                return "\(PersonalByteFormatter.formatBytes(used)) / \(PersonalByteFormatter.formatBytes(snap.effectiveDiskTotalBytes))"
            }
            return PersonalByteFormatter.formatBytes(snap.effectiveDiskTotalBytes)
        }()

        let ipLine: String = {
            let ip = snap.ipAddresses.first ?? "-"
            if let port = snap.sshPort {
                return "\(ip):\(port)"
            }
            return ip
        }()

        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            miniResourceCard(title: "实例状态 / 负载", value: snap.veStatus ?? (snap.isLive ? "Running" : "Cached"), sub: "Load: \(snap.loadAverage ?? "-")")
            miniResourceCard(title: "内存 (RAM)", value: memText, sub: snap.swapUsedBytes.map { "Swap 已用 \(PersonalByteFormatter.formatBytes($0))" } ?? "VM: \(snap.vmType.uppercased())")
            miniResourceCard(title: "磁盘空间", value: diskText, sub: snap.os.isEmpty ? "-" : snap.os)
            miniResourceCard(title: "IP / SSH", value: ipLine, sub: snap.hostname.isEmpty ? "-" : snap.hostname)
            miniResourceCard(title: "Abuse 积分", value: "\(snap.totalAbusePoints) / \(snap.maxAbusePoints)", sub: snap.hasAnyAlert ? "请检查上方告警" : "状态正常")
            miniResourceCard(title: "上次更新", value: Date(timeIntervalSince1970: TimeInterval(snap.fetchedAtMs) / 1000.0).formatted(date: .omitted, time: .shortened), sub: snap.isLive ? "实时 Live 数据" : "快速缓存数据")
        }
    }

    private func miniResourceCard(title: String, value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .textSelection(.enabled)
            Text(sub)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    // MARK: - Swift Charts Traffic Trend

    private var usageChartCard: some View {
        let buckets = KiwiVmClient.aggregateUsageBuckets(points: store.currentUsagePoints, range: chartRange)
        let rangeIn = buckets.reduce(0) { $0 + $1.networkInBytes }
        let rangeOut = buckets.reduce(0) { $0 + $1.networkOutBytes }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("VPS 流量趋势")
                        .font(.headline)
                    Text("区间总计 \(PersonalByteFormatter.formatBytes(rangeIn + rangeOut))（入站 \(PersonalByteFormatter.formatBytes(rangeIn)) · 出站 \(PersonalByteFormatter.formatBytes(rangeOut))）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Picker("范围", selection: $chartRange) {
                    ForEach(VpsChartRange.allCases) { r in
                        Text(r.rawValue).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }

            if buckets.isEmpty {
                Text("暂无历史流量趋势点（点击右上角「刷新状态」拉取 getRawUsageStats）")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
            } else {
                Chart {
                    ForEach(buckets) { b in
                        BarMark(
                            x: .value("时间", b.date),
                            y: .value("流量 (MB)", Double(b.networkInBytes) / 1_048_576.0)
                        )
                        .foregroundStyle(by: .value("方向", "入站"))

                        BarMark(
                            x: .value("时间", b.date),
                            y: .value("流量 (MB)", Double(b.networkOutBytes) / 1_048_576.0)
                        )
                        .foregroundStyle(by: .value("方向", "出站"))
                    }
                }
                .chartForegroundStyleScale([
                    "入站": Color.blue.opacity(0.75),
                    "出站": Color.green.opacity(0.8),
                ])
                .chartYAxisLabel("MB")
                .frame(height: 220)
            }
        }
        .padding(14)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var emptyStateCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "cloud")
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text("还没有配置搬瓦工 VPS 监控")
                .font(.headline)
            Text("填入 KiwiVM 的 VEID 和 API Key，即可在 Mac 上实时查看月流量配额、重置倒计时、资源负载和 24h / 7d / 30d 流量趋势。")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button("添加第一个 VPS") {
                showAddAccountSheet = true
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.7))
        .cornerRadius(10)
    }

    private func statusDotColor(_ snap: VpsStatusSnapshot?) -> Color {
        guard let snap else { return .gray }
        if snap.hasAnyAlert || snap.usagePercent >= 90 { return .red }
        if snap.usagePercent >= 75 { return .orange }
        return .green
    }
}

// MARK: - Account Add / Edit Sheet

private struct VpsAccountEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var label: String
    @State private var veid: String
    @State private var apiKey: String
    private let existingId: String?
    let onSave: (VpsAccountConfig) -> Void

    init(account: VpsAccountConfig?, onSave: @escaping (VpsAccountConfig) -> Void) {
        self.existingId = account?.id
        _label = State(initialValue: account?.label ?? "")
        _veid = State(initialValue: account?.veid ?? "")
        _apiKey = State(initialValue: account?.apiKey ?? "")
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existingId == nil ? "添加搬瓦工 VPS（KiwiVM）" : "编辑 VPS 凭据")
                .font(.headline)

            Form {
                TextField("备注名称（如 洛杉矶 GIA）", text: $label)
                TextField("VEID（数字 ID）", text: $veid)
                SecureField("KiwiVM API Key", text: $apiKey)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存并刷新") {
                    let config = VpsAccountConfig(
                        id: existingId ?? UUID().uuidString,
                        label: label.trimmingCharacters(in: .whitespacesAndNewlines),
                        veid: veid.trimmingCharacters(in: .whitespacesAndNewlines),
                        apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    onSave(config)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(veid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}
