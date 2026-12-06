//
//  TrafficStatsView.swift
//  ClashX Meta (Personal Enhanced)
//

import SwiftUI

struct TrafficStatsView: View {
    private enum SectionTab: String, CaseIterable, Identifiable {
        case apps = "应用排行"
        case sessions = "会话历史"
        var id: String { rawValue }
    }

    @ObservedObject private var manager = TrafficStatsManager.shared

    @State private var activeTab: SectionTab = .apps
    @State private var selectedPeriod: TrafficStatsPeriod = .today
    @State private var domainMode: TrafficDomainViewMode = .rootDomain
    @State private var selectedAppKey: String?
    @State private var selectedSessionId: String?
    @State private var selectedSessionAppKey: String?
    @State private var showClearConfirm = false

    var body: some View {
        // Observe revision so live polling updates smoothly
        let _ = manager.revision

        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summaryCards
                    sectionControlBar

                    switch activeTab {
                    case .apps:
                        appsRankingContent
                    case .sessions:
                        sessionsContent
                    }
                }
                .padding(16)
            }
        }
        .alert("确认清空全部历史流量统计？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                selectedAppKey = nil
                selectedSessionId = nil
                selectedSessionAppKey = nil
                manager.clearAllHistory()
            }
        } message: {
            Text("将清空本地持久化的会话历史、应用流量排行和域名明细记录。")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("精细化代理流量统计")
                    .font(.headline)
                Text("仅统计走代理节点的净流量（已剔除 DIRECT 直连），域名明细自动保留 90 天")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button(role: .destructive) {
                showClearConfirm = true
            } label: {
                Label("清空统计", systemImage: "trash")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Summary Cards

    private var summaryCards: some View {
        let activeSession = manager.activeSession
        let todayBytes = manager.totalProxyBytes(period: .today)
        let monthBytes = manager.totalProxyBytes(period: .month)

        return HStack(spacing: 12) {
            statCard(
                title: "本次会话代理流量",
                value: PersonalByteFormatter.formatBytes(activeSession?.proxyTotal ?? 0),
                subtitle: activeSession != nil
                    ? "代理占比 \(Int((activeSession!.proxyRatio * 100).rounded()))% · 实时 ↑\(PersonalByteFormatter.formatSpeed(manager.liveProxyUpSpeed)) ↓\(PersonalByteFormatter.formatSpeed(manager.liveProxyDownSpeed))"
                    : "内核未运行或尚无活动会话",
                icon: "bolt.horizontal.circle.fill",
                tint: .accentColor
            )
            statCard(
                title: "今日代理流量",
                value: PersonalByteFormatter.formatBytes(todayBytes),
                subtitle: "\(manager.appRankings(period: .today).count) 个活跃应用",
                icon: "sun.max.fill",
                tint: .orange
            )
            statCard(
                title: "本月代理流量",
                value: PersonalByteFormatter.formatBytes(monthBytes),
                subtitle: "今年累计 \(PersonalByteFormatter.formatBytes(manager.totalProxyBytes(period: .year)))",
                icon: "calendar",
                tint: .green
            )
        }
    }

    private func statCard(title: String, value: String, subtitle: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundColor(tint)
                Text(title)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
            Text(subtitle)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Section Controls

    private var sectionControlBar: some View {
        HStack(spacing: 12) {
            Picker("视图", selection: $activeTab) {
                ForEach(SectionTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)

            if activeTab == .apps {
                Picker("周期", selection: $selectedPeriod) {
                    ForEach(TrafficStatsPeriod.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)
            }

            Spacer()

            Picker("域名聚合", selection: $domainMode) {
                ForEach(TrafficDomainViewMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)
        }
    }

    // MARK: - Apps Ranking + Domain Attribution

    private var appsRankingContent: some View {
        let apps = manager.appRankings(period: selectedPeriod)
        let maxBytes = max(1, apps.first?.total ?? 1)
        let activeAppKey = selectedAppKey.flatMap { k in apps.contains(where: { $0.appKey == k }) ? k : nil }
            ?? apps.first?.appKey

        return Group {
            if apps.isEmpty {
                emptyPlaceholder(
                    icon: "chart.pie",
                    title: "\(selectedPeriod.rawValue)暂无代理流量记录",
                    detail: "代理运行后将自动按进程聚合代理流量与域名明细。"
                )
            } else {
                HStack(alignment: .top, spacing: 14) {
                    // Left: App rankings
                    VStack(alignment: .leading, spacing: 8) {
                        Text("应用 / 进程代理流量排行（\(apps.count)）")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)

                        LazyVStack(spacing: 6) {
                            ForEach(apps) { app in
                                let isSelected = app.appKey == activeAppKey
                                appRow(app: app, maxBytes: maxBytes, isSelected: isSelected)
                                    .onTapGesture { selectedAppKey = app.appKey }
                            }
                        }
                    }
                    .frame(minWidth: 280, maxWidth: 360)

                    // Right: Domain breakdown
                    VStack(alignment: .leading, spacing: 8) {
                        if let appKey = activeAppKey,
                           let app = apps.first(where: { $0.appKey == appKey }) {
                            let domains = manager.domainBreakdown(
                                period: selectedPeriod,
                                appKey: appKey,
                                mode: domainMode
                            )
                            Text("「\(app.appLabel)」域名归因明细（\(domains.count)）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.secondary)
                            domainList(domains)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: - Sessions History + Drill-down

    private var sessionsContent: some View {
        let sessions = manager.sessions
        let effectiveSessionId = selectedSessionId.flatMap { id in sessions.contains(where: { $0.id == id }) ? id : nil }
            ?? sessions.first?.id

        return Group {
            if sessions.isEmpty {
                emptyPlaceholder(
                    icon: "clock.arrow.circlepath",
                    title: "暂无代理会话记录",
                    detail: "每次启动代理核心都会自动记录本次会话的代理/直连流量与应用明细。"
                )
            } else {
                HStack(alignment: .top, spacing: 14) {
                    // Left: Session list
                    VStack(alignment: .leading, spacing: 8) {
                        Text("代理会话历史（\(sessions.count)）")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)

                        LazyVStack(spacing: 6) {
                            ForEach(sessions) { session in
                                let isSelected = session.id == effectiveSessionId
                                sessionRow(session: session, isSelected: isSelected)
                                    .onTapGesture {
                                        selectedSessionId = session.id
                                        selectedSessionAppKey = nil
                                    }
                            }
                        }
                    }
                    .frame(minWidth: 280, maxWidth: 350)

                    // Right: Session apps + domain drill-down
                    if let sid = effectiveSessionId {
                        let sApps = manager.sessionAppRankings(sessionId: sid)
                        let maxB = max(1, sApps.first?.total ?? 1)
                        let effAppKey = selectedSessionAppKey.flatMap { k in sApps.contains(where: { $0.appKey == k }) ? k : nil }
                            ?? sApps.first?.appKey

                        VStack(alignment: .leading, spacing: 12) {
                            Text("会话内应用代理明细（\(sApps.count)）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.secondary)

                            if sApps.isEmpty {
                                Text("该会话期间未记录到应用代理流量。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .padding(16)
                            } else {
                                LazyVStack(spacing: 6) {
                                    ForEach(sApps.prefix(10)) { app in
                                        appRow(app: app, maxBytes: maxB, isSelected: app.appKey == effAppKey)
                                            .onTapGesture { selectedSessionAppKey = app.appKey }
                                    }
                                }

                                if let appKey = effAppKey,
                                   let app = sApps.first(where: { $0.appKey == appKey }) {
                                    let domains = manager.sessionDomainBreakdown(
                                        sessionId: sid,
                                        appKey: appKey,
                                        mode: domainMode
                                    )
                                    Text("「\(app.appLabel)」会话域名明细（\(domains.count)）")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.secondary)
                                        .padding(.top, 4)
                                    domainList(domains)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    // MARK: - Subcomponents

    private func appRow(app: AppTrafficBucket, maxBytes: Int64, isSelected: Bool) -> some View {
        let ratio = min(1.0, max(0.02, Double(app.total) / Double(maxBytes)))
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(app.appLabel)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer()
                Text(PersonalByteFormatter.formatBytes(app.total))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(isSelected ? Color.accentColor : Color.accentColor.opacity(0.55))
                        .frame(width: geo.size.width * ratio)
                }
            }
            .frame(height: 5)

            HStack(spacing: 10) {
                Text("↑ \(PersonalByteFormatter.formatBytes(app.upload))")
                Text("↓ \(PersonalByteFormatter.formatBytes(app.download))")
            }
            .font(.caption2.monospacedDigit())
            .foregroundColor(.secondary)
        }
        .padding(10)
        .background(isSelected ? Color.accentColor.opacity(0.10) : Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    private func sessionRow(session: TrafficSessionRecord, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if session.active {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                }
                Text(session.profileName)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer()
                Text(PersonalByteFormatter.formatBytes(session.proxyTotal))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            HStack {
                Text(session.startedAt.formatted(date: .abbreviated, time: .shortened))
                Spacer()
                Text("代理 \(Int((session.proxyRatio * 100).rounded()))% · 直连 \(PersonalByteFormatter.formatBytes(session.directTotal))")
            }
            .font(.caption2)
            .foregroundColor(.secondary)
        }
        .padding(10)
        .background(isSelected ? Color.accentColor.opacity(0.10) : Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    private func domainList(_ domains: [DomainTrafficSummary]) -> some View {
        Group {
            if domains.isEmpty {
                Text("无域名明细记录")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(16)
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(domains) { d in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(d.displayHost)
                                        .font(.subheadline.monospaced())
                                        .lineLimit(1)
                                        .textSelection(.enabled)
                                    if d.hostCount > 1 {
                                        Text("\(d.hostCount) 子域")
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.secondary.opacity(0.15))
                                            .cornerRadius(4)
                                    }
                                }
                                HStack(spacing: 6) {
                                    if !d.rule.isEmpty {
                                        Text(d.rule)
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.orange.opacity(0.15))
                                            .foregroundColor(.orange)
                                            .cornerRadius(4)
                                            .lineLimit(1)
                                    }
                                    if !d.node.isEmpty {
                                        Text(d.node)
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.blue.opacity(0.15))
                                            .foregroundColor(.blue)
                                            .cornerRadius(4)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(PersonalByteFormatter.formatBytes(d.total))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                Text("↑\(PersonalByteFormatter.formatBytes(d.upload)) ↓\(PersonalByteFormatter.formatBytes(d.download))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color(NSColor.controlBackgroundColor))
                        .cornerRadius(8)
                    }
                }
            }
        }
    }

    private func emptyPlaceholder(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 30))
                .foregroundColor(.secondary)
            Text(title).font(.headline)
            Text(detail)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
        .cornerRadius(10)
    }
}
