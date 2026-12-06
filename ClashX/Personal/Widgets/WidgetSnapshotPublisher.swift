//
//  WidgetSnapshotPublisher.swift
//  ClashX Meta (Personal Enhanced)
//
//  Publishes sanitized Proxy Traffic + KiwiVM VPS snapshots to ClashXWidgets.
//

import Foundation
import WidgetKit

@MainActor
final class WidgetSnapshotPublisher {
    static let shared = WidgetSnapshotPublisher()

    private let fm = FileManager.default
    private var lastTimelineReload = Date.distantPast
    private let minReloadInterval: TimeInterval = 15
    private var isPublishing = false

    private init() {}

    func publishSnapshot(forceReloadTimeline: Bool = false) {
        guard !isPublishing else { return }
        isPublishing = true
        defer { isPublishing = false }

        let envelope = buildCurrentEnvelope()
        guard let data = try? WidgetSnapshotStorage.encode(envelope) else { return }

        let targets = [
            WidgetSnapshotStorage.mainAppTargetURL(),
            WidgetSnapshotStorage.personalConfigMirrorURL(),
        ]
        for url in targets {
            do {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                // Ignore if widget container directory cannot be created yet
            }
        }

        let now = Date()
        if forceReloadTimeline || now.timeIntervalSince(lastTimelineReload) >= minReloadInterval {
            lastTimelineReload = now
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    private func buildCurrentEnvelope() -> WidgetSnapshotEnvelope {
        let traffic = TrafficStatsManager.shared
        let nodes = NodeStore.shared
        let vps = VpsMonitorStore.shared
        let quota = AgentQuotaStore.shared

        let coreRunning = ConfigManager.shared.kernelState.isOperational
        let proxyActive = ProxyManager.shared.isIconActive
        let isRunning = coreRunning && proxyActive
        let mode = ConfigOverride.shared.mode.rawValue
        let activeProfile = ConfigManager.selectConfigName
        let activeNode: String = {
            if !coreRunning { return "内核未运行" }
            if !proxyActive { return "待命（未接管）" }
            if let saved = ConfigManager.selectedProxyRecords.first(where: { $0.config == activeProfile && $0.group == "PROXY" })?.selected,
               !saved.isEmpty {
                return saved
            }
            if let selected = nodes.effectiveSelectedNode?.name, !selected.isEmpty {
                return selected
            }
            return "PROXY"
        }()

        let activeSession = traffic.activeSession
        let topApps = traffic.appRankings(period: .today).prefix(3).map {
            WidgetTopApp(label: $0.appLabel, bytes: $0.total)
        }

        let proxySnap = WidgetProxySnapshot(
            isRunning: isRunning,
            mode: mode,
            activeProfile: activeProfile,
            activeNode: activeNode,
            liveProxyUpSpeed: traffic.liveProxyUpSpeed,
            liveProxyDownSpeed: traffic.liveProxyDownSpeed,
            sessionProxyBytes: activeSession?.proxyTotal ?? 0,
            sessionDirectBytes: activeSession?.directTotal ?? 0,
            sessionProxyRatio: activeSession?.proxyRatio ?? 0,
            todayProxyBytes: traffic.totalProxyBytes(period: .today),
            monthProxyBytes: traffic.totalProxyBytes(period: .month),
            topApps: topApps
        )

        var vpsSnap: WidgetVpsSnapshot?
        if let account = vps.selectedAccount, let raw = vps.currentSnapshot {
            var alerts: [String] = []
            if raw.suspended { alerts.append("暂停") }
            if raw.policyViolation { alerts.append("违规") }
            if raw.isCpuThrottled { alerts.append("CPU限速") }
            if raw.isDiskThrottled { alerts.append("磁盘限速") }
            if !raw.nullroutedIps.isEmpty { alerts.append("IP空路由") }

            vpsSnap = WidgetVpsSnapshot(
                displayName: account.displayName(fallbackHostname: raw.hostname),
                location: raw.nodeLocation,
                plan: raw.plan,
                usedBytes: raw.usedBytes,
                totalBytes: raw.totalBytes,
                remainingBytes: raw.remainingBytes,
                usagePercent: raw.usagePercent,
                multiplier: raw.multiplier,
                resetCountdown: raw.resetCountdownText(),
                veStatus: raw.veStatus ?? (raw.isLive ? "Running" : "Cached"),
                loadAverage: raw.loadAverage ?? "-",
                memUsedBytes: raw.memUsedBytes,
                memTotalBytes: raw.planRamBytes,
                hasAnyAlert: raw.hasAnyAlert,
                alertSummary: alerts.joined(separator: "·"),
                fetchedAt: Date(timeIntervalSince1970: TimeInterval(raw.fetchedAtMs) / 1000.0)
            )
        }

        var agentQuotaSnap: WidgetAgentQuotaSnapshot?
        let activeSnaps: [(AgentQuotaAccount, AgentQuotaSnapshot)] = quota.enabledAccounts.compactMap { acc in
            guard let snap = quota.snapshots[acc.id] else { return nil }
            return (acc, snap)
        }

        if quota.settings.widgetDisplayMode == .multiAgentOverview && activeSnaps.count >= 2 {
            let mappedGroups = activeSnaps.prefix(4).map { acc, snap in
                let primary = snap.primarySummaryBucket
                let secondary = snap.secondarySummaryBucket
                return WidgetAgentQuotaGroup(
                    name: acc.name,
                    shortName: acc.name,
                    primaryLabel: shortWindowBadge(primary),
                    fiveHourPercent: primary?.remainingPercent,
                    fiveHourResetAt: primary?.resetTime,
                    secondaryLabel: shortWindowBadge(secondary),
                    weeklyPercent: secondary?.remainingPercent,
                    weeklyResetAt: secondary?.resetTime
                )
            }
            let latestFetch = activeSnaps.map(\.1.fetchedAt).max() ?? Date()
            let hasAnyError = activeSnaps.contains { acc, _ in quota.accountErrors[acc.id] != nil }
            agentQuotaSnap = WidgetAgentQuotaSnapshot(
                providerName: "AI 额度总览",
                groups: mappedGroups,
                fetchedAt: latestFetch,
                hasError: hasAnyError,
                statusNote: quota.settings.enabled ? "" : "监测已关闭"
            )
        } else if let account = quota.selectedAccount, let rawQuota = quota.snapshots[account.id] {
            let mappedGroups = rawQuota.groups.map { g in
                let primary = g.primaryBucket
                let secondary = g.secondaryBucket
                return WidgetAgentQuotaGroup(
                    name: g.name,
                    shortName: g.shortName,
                    primaryLabel: shortWindowBadge(primary),
                    fiveHourPercent: primary?.remainingPercent,
                    fiveHourResetAt: primary?.resetTime,
                    secondaryLabel: shortWindowBadge(secondary),
                    weeklyPercent: secondary?.remainingPercent,
                    weeklyResetAt: secondary?.resetTime
                )
            }
            let hasError = quota.accountErrors[account.id] != nil
            let note: String = {
                if let until = quota.backoffUntil[account.id], until > Date() { return "退避冷却中" }
                if !quota.settings.enabled || !account.enabled { return "监测已关闭" }
                return ""
            }()
            agentQuotaSnap = WidgetAgentQuotaSnapshot(
                providerName: account.name,
                groups: mappedGroups,
                fetchedAt: rawQuota.fetchedAt,
                hasError: hasError,
                statusNote: note
            )
        }

        return WidgetSnapshotEnvelope(
            updatedAt: Date(),
            proxy: proxySnap,
            vps: vpsSnap,
            agentQuota: agentQuotaSnap
        )
    }

    private func shortWindowBadge(_ bucket: AgentQuotaBucket?) -> String? {
        guard let bucket else { return nil }
        if bucket.isFiveHourWindow { return "5h" }
        if bucket.isWeeklyWindow { return "周" }
        let lower = bucket.window.lowercased()
        if lower == "daily" || lower == "24h" { return "日" }
        if lower == "monthly" || lower == "30d" { return "月" }
        return bucket.window.isEmpty ? nil : String(bucket.window.prefix(4))
    }
}
