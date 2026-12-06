//
//  ClashXWidgetsBundle.swift
//  ClashXWidgets
//
//  Native macOS WidgetKit extension providing:
//  1) ProxyTrafficWidget (systemSmall & systemMedium)
//  2) VpsStatusWidget (systemSmall & systemMedium)
//  3) AgentQuotaWidget (systemSmall & systemMedium)
//

import SwiftUI
import WidgetKit

// MARK: - Timeline Entry & Provider

struct ClashWidgetEntry: TimelineEntry {
    let date: Date
    let envelope: WidgetSnapshotEnvelope
    let isPlaceholder: Bool
}

struct ClashWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> ClashWidgetEntry {
        ClashWidgetEntry(date: Date(), envelope: .placeholder, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (ClashWidgetEntry) -> Void) {
        if context.isPreview {
            completion(ClashWidgetEntry(date: Date(), envelope: .placeholder, isPlaceholder: true))
            return
        }
        let env = WidgetSnapshotStorage.loadForWidget() ?? .placeholder
        completion(ClashWidgetEntry(date: Date(), envelope: env, isPlaceholder: false))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ClashWidgetEntry>) -> Void) {
        let now = Date()
        let env = WidgetSnapshotStorage.loadForWidget()
            ?? WidgetSnapshotEnvelope(
                updatedAt: now,
                proxy: WidgetProxySnapshot(
                    isRunning: false,
                    mode: "rule",
                    activeProfile: "未连接",
                    activeNode: "等待启动 ClashX Meta",
                    liveProxyUpSpeed: 0,
                    liveProxyDownSpeed: 0,
                    sessionProxyBytes: 0,
                    sessionDirectBytes: 0,
                    sessionProxyRatio: 0,
                    todayProxyBytes: 0,
                    monthProxyBytes: 0,
                    topApps: []
                ),
                vps: nil,
                agentQuota: nil
            )
        let offsetsMin = [0, 1, 2, 5, 10, 15, 20, 30, 45, 60]
        let entries = offsetsMin.map { mins in
            ClashWidgetEntry(
                date: now.addingTimeInterval(TimeInterval(mins * 60)),
                envelope: env,
                isPlaceholder: false
            )
        }
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 60, to: now) ?? now.addingTimeInterval(3600)
        completion(Timeline(entries: entries, policy: .after(nextRefresh)))
    }
}

// MARK: - 1. Proxy Traffic Widget

struct ProxyTrafficWidget: Widget {
    let kind = "ClashXProxyTrafficWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ClashWidgetProvider()) { entry in
            ProxyTrafficWidgetView(entry: entry)
                .applyWidgetBackground()
        }
        .configurationDisplayName("代理状态与流量")
        .description("展示当前代理状态、节点、今日/本次会话净代理流量及 Top 应用排行。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct ProxyTrafficWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ClashWidgetEntry

    var body: some View {
        switch family {
        case .systemMedium:
            mediumLayout
        default:
            smallLayout
        }
    }

    private var proxy: WidgetProxySnapshot { entry.envelope.proxy }

    private var smallLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(proxy.isRunning ? Color.green : Color.secondary)
                    .frame(width: 7, height: 7)
                Text(proxy.activeNode)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(proxy.mode.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 2)

            Text("今日代理")
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(WidgetByteFormat.bytes(proxy.todayProxyBytes))
                .font(.title2.weight(.bold).monospacedDigit())
                .minimumScaleFactor(0.7)
                .lineLimit(1)

            Spacer(minLength: 2)

            HStack {
                Text("本次 \(WidgetByteFormat.bytes(proxy.sessionProxyBytes))")
                Spacer()
                Text("\(Int((proxy.sessionProxyRatio * 100).rounded()))%")
            }
            .font(.caption2.monospacedDigit())
            .foregroundColor(.secondary)

            HStack(spacing: 6) {
                Text("↑\(WidgetByteFormat.speed(proxy.liveProxyUpSpeed))")
                Spacer()
                Text("↓\(WidgetByteFormat.speed(proxy.liveProxyDownSpeed))")
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundColor(.accentColor)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
        .padding(2)
    }

    private var mediumLayout: some View {
        HStack(spacing: 14) {
            // Left: status + metrics
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(proxy.isRunning ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(proxy.activeNode)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }

                Text("今日代理流量")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(WidgetByteFormat.bytes(proxy.todayProxyBytes))
                    .font(.title2.weight(.bold).monospacedDigit())
                    .minimumScaleFactor(0.75)
                    .lineLimit(1)

                Spacer(minLength: 2)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("本次会话").font(.system(size: 9)).foregroundColor(.secondary)
                        Text(WidgetByteFormat.bytes(proxy.sessionProxyBytes))
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("本月累计").font(.system(size: 9)).foregroundColor(.secondary)
                        Text(WidgetByteFormat.bytes(proxy.monthProxyBytes))
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                }

                Text("↑\(WidgetByteFormat.speed(proxy.liveProxyUpSpeed))  ↓\(WidgetByteFormat.speed(proxy.liveProxyDownSpeed))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(.accentColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            // Right: Top 3 apps today
            VStack(alignment: .leading, spacing: 6) {
                Text("今日代理 Top 应用")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary)

                if proxy.topApps.isEmpty {
                    Spacer()
                    Text("暂无应用明细")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                } else {
                    let maxB = max(1, proxy.topApps.first?.bytes ?? 1)
                    ForEach(proxy.topApps.prefix(3)) { app in
                        let ratio = min(1.0, max(0.08, Double(app.bytes) / Double(maxB)))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(app.label)
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(WidgetByteFormat.bytes(app.bytes))
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.1))
                                    Capsule().fill(Color.accentColor.opacity(0.8))
                                        .frame(width: geo.size.width * ratio)
                                }
                            }
                            .frame(height: 4)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(2)
    }
}

// MARK: - 2. KiwiVM VPS Status Widget

struct VpsStatusWidget: Widget {
    let kind = "ClashXVpsStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ClashWidgetProvider()) { entry in
            VpsStatusWidgetView(entry: entry)
                .applyWidgetBackground()
        }
        .configurationDisplayName("VPS 流量与状态")
        .description("展示搬瓦工 KiwiVM 月流量配额、重置倒计时、实例负载与限速告警。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct VpsStatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ClashWidgetEntry

    var body: some View {
        if let vps = entry.envelope.vps {
            switch family {
            case .systemMedium:
                mediumLayout(vps)
            default:
                smallLayout(vps)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "cloud")
                    .font(.title2)
                    .foregroundColor(.secondary)
                Text("未配置 VPS 监控")
                    .font(.caption.weight(.semibold))
                Text("请在 ClashX Meta → VPS 监控中添加 VEID 与 Key")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(4)
        }
    }

    private func progressColor(_ vps: WidgetVpsSnapshot) -> Color {
        if vps.hasAnyAlert || vps.usagePercent >= 90 { return .red }
        if vps.usagePercent >= 75 { return .orange }
        return .accentColor
    }

    private func smallLayout(_ vps: WidgetVpsSnapshot) -> some View {
        let tint = progressColor(vps)
        let refreshedAgo = WidgetTimeFormat.relativeAgo(from: vps.fetchedAt, now: entry.date)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle().fill(vps.hasAnyAlert ? Color.red : Color.green).frame(width: 7, height: 7)
                Text(vps.displayName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(refreshedAgo)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 1)

            Text(String(format: "%.1f%%", vps.usagePercent))
                .font(.title.weight(.bold).monospacedDigit())
                .foregroundColor(tint)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(tint)
                        .frame(width: geo.size.width * min(1.0, max(0.03, vps.usagePercent / 100.0)))
                }
            }
            .frame(height: 6)

            Text("\(WidgetByteFormat.bytes(vps.usedBytes)) / \(WidgetByteFormat.bytes(vps.totalBytes))")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Spacer(minLength: 1)

            Text(vps.hasAnyAlert && !vps.alertSummary.isEmpty ? "⚠ \(vps.alertSummary)" : vps.resetCountdown)
                .font(.caption2)
                .foregroundColor(vps.hasAnyAlert ? .red : .secondary)
                .lineLimit(1)
        }
        .padding(2)
    }

    private func mediumLayout(_ vps: WidgetVpsSnapshot) -> some View {
        let tint = progressColor(vps)
        let refreshedAgo = WidgetTimeFormat.relativeAgo(from: vps.fetchedAt, now: entry.date)
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(vps.hasAnyAlert ? Color.red : Color.green).frame(width: 8, height: 8)
                    Text(vps.displayName)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                    if !vps.location.isEmpty {
                        Text(vps.location)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if vps.hasAnyAlert && !vps.alertSummary.isEmpty {
                    Text(vps.alertSummary)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.18))
                        .foregroundColor(.red)
                        .cornerRadius(4)
                } else {
                    Text(String(format: "%.1f%%", vps.usagePercent))
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundColor(tint)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(tint)
                        .frame(width: geo.size.width * min(1.0, max(0.02, vps.usagePercent / 100.0)))
                }
            }
            .frame(height: 8)

            HStack {
                Text("已用 \(WidgetByteFormat.bytes(vps.usedBytes)) / \(WidgetByteFormat.bytes(vps.totalBytes))")
                    .font(.caption.monospacedDigit())
                Spacer()
                Text("剩余 \(WidgetByteFormat.bytes(vps.remainingBytes))")
                    .font(.caption.weight(.semibold).monospacedDigit())
            }

            Divider()

            HStack(spacing: 10) {
                Label(vps.resetCountdown, systemImage: "clock")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("Load \(vps.loadAverage)")
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Label("上次刷新 \(refreshedAgo)", systemImage: "arrow.clockwise")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(2)
    }
}

// MARK: - 3. Agent Quota Widget (Antigravity)

struct AgentQuotaWidget: Widget {
    let kind = "ClashXAgentQuotaWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ClashWidgetProvider()) { entry in
            AgentQuotaWidgetView(entry: entry)
                .applyWidgetBackground()
        }
        .configurationDisplayName("AI 额度监控")
        .description("展示 Antigravity Gemini 与 Claude/GPT 的 5 小时与周剩余额度、重置倒计时及上次刷新时间。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct AgentQuotaWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ClashWidgetEntry

    var body: some View {
        if let quota = entry.envelope.agentQuota, !quota.groups.isEmpty {
            switch family {
            case .systemMedium:
                mediumLayout(quota)
            default:
                smallLayout(quota)
            }
        } else {
            unconfiguredView
        }
    }

    private var unconfiguredView: some View {
        VStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.title2)
                .foregroundColor(.secondary)
            Text("暂无 AI 额度数据")
                .font(.caption.weight(.semibold))
            Text("打开 ClashX Meta → AI 额度 点击刷新")
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(8)
    }

    private func quotaColor(_ pct: Double) -> Color {
        if pct <= 15 { return .red }
        if pct <= 35 { return .orange }
        return .green
    }

    private func smallLayout(_ quota: WidgetAgentQuotaSnapshot) -> some View {
        let refreshedAgo = WidgetTimeFormat.relativeAgo(from: quota.fetchedAt, now: entry.date)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(quota.hasError ? .orange : .accentColor)
                Text(quota.providerName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(refreshedAgo)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            ForEach(quota.groups.prefix(2)) { group in
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.shortName)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                    if let pct5h = group.fiveHourPercent {
                        compactQuotaBar(label: group.effectivePrimaryLabel, percent: pct5h)
                    }
                    if let pctW = group.weeklyPercent {
                        compactQuotaBar(label: group.effectiveSecondaryLabel, percent: pctW)
                    }
                }
            }

            Spacer(minLength: 0)

            Text(soonestResetHint(quota))
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(2)
    }

    private func compactQuotaBar(label: String, percent: Double) -> some View {
        let tint = quotaColor(percent)
        return HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 16, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(tint)
                        .frame(width: geo.size.width * min(1.0, max(0.03, percent / 100.0)))
                }
            }
            .frame(height: 5)
            Text(String(format: "%.0f%%", percent))
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(tint)
                .frame(width: 28, alignment: .trailing)
        }
    }

    private func mediumLayout(_ quota: WidgetAgentQuotaSnapshot) -> some View {
        let refreshedAgo = WidgetTimeFormat.relativeAgo(from: quota.fetchedAt, now: entry.date)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(quota.hasError ? .orange : .accentColor)
                Text("\(quota.providerName) 额度")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                Spacer()
                if !quota.statusNote.isEmpty {
                    Text(quota.statusNote)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16))
                        .foregroundColor(.orange)
                        .cornerRadius(4)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                ForEach(quota.groups.prefix(2)) { group in
                    mediumGroupColumn(group)
                }
            }

            Divider()

            HStack(spacing: 8) {
                Label(soonestResetHint(quota), systemImage: "clock")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Label("上次刷新 \(refreshedAgo)", systemImage: "arrow.clockwise")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(2)
    }

    private func mediumGroupColumn(_ group: WidgetAgentQuotaGroup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(group.shortName)
                .font(.caption.weight(.semibold))
                .lineLimit(1)

            if let pct5h = group.fiveHourPercent {
                mediumBucketRow(
                    title: group.effectivePrimaryLabel,
                    percent: pct5h,
                    resetText: WidgetTimeFormat.resetCountdown(to: group.fiveHourResetAt, percent: pct5h, now: entry.date)
                )
            }

            if let pctW = group.weeklyPercent {
                mediumBucketRow(
                    title: group.effectiveSecondaryLabel,
                    percent: pctW,
                    resetText: WidgetTimeFormat.resetCountdown(to: group.weeklyResetAt, percent: pctW, now: entry.date)
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func mediumBucketRow(title: String, percent: Double, resetText: String) -> some View {
        let tint = quotaColor(percent)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                Text(String(format: "%.0f%%", percent))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundColor(tint)
                Spacer(minLength: 2)
                Text(resetText)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(tint)
                        .frame(width: geo.size.width * min(1.0, max(0.03, percent / 100.0)))
                }
            }
            .frame(height: 5)
        }
    }

    private func soonestResetHint(_ quota: WidgetAgentQuotaSnapshot) -> String {
        var best: (label: String, date: Date)?
        for g in quota.groups {
            if let d = g.fiveHourResetAt, d > entry.date {
                if best == nil || d < best!.date { best = ("\(g.shortName) \(g.effectivePrimaryLabel)", d) }
            }
            if let d = g.weeklyResetAt, d > entry.date {
                if best == nil || d < best!.date { best = ("\(g.shortName) \(g.effectiveSecondaryLabel)", d) }
            }
        }
        guard let best else { return "所有窗口满额" }
        let cd = WidgetTimeFormat.resetCountdown(to: best.date, percent: 0, now: entry.date)
        return "\(best.label) \(cd)后重置"
    }
}

// MARK: - Relative Time Formatter

private enum WidgetTimeFormat {
    static func relativeAgo(from date: Date, now: Date) -> String {
        let diff = max(0, Int(now.timeIntervalSince(date)))
        if diff < 60 { return "刚刚" }
        let mins = diff / 60
        if mins < 60 { return "\(mins) 分钟前" }
        let hours = mins / 60
        if hours < 24 { return "\(hours) 小时前" }
        let days = hours / 24
        return "\(days) 天前"
    }

    static func resetCountdown(to resetAt: Date?, percent: Double, now: Date) -> String {
        guard let resetAt else {
            return percent >= 99.9 ? "满额" : "-"
        }
        let delta = Int(resetAt.timeIntervalSince(now))
        if delta <= 0 { return "已重置" }
        let days = delta / 86400
        let hours = (delta % 86400) / 3600
        let mins = (delta % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(max(1, mins))m"
    }
}

// MARK: - Background Compatibility Helper

private extension View {
    @ViewBuilder
    func applyWidgetBackground() -> some View {
        if #available(macOS 14.0, *) {
            self.containerBackground(.fill.tertiary, for: .widget)
        } else {
            self.padding()
                .background(Color(NSColor.windowBackgroundColor))
        }
    }
}

// MARK: - Widget Bundle Entrypoint

@main
struct ClashXWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ProxyTrafficWidget()
        VpsStatusWidget()
        AgentQuotaWidget()
    }
}
