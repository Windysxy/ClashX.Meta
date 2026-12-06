//
//  TrafficStatsEngine.swift
//  ClashX Meta (Personal Enhanced)
//
//  Pure Foundation delta-tracking engine for proxy/direct session totals,
//  per-process (app) daily/session traffic, and per-domain rule/node attribution.
//

import Foundation

struct TrafficConnectionSample: Sendable {
    var id: String
    var chains: [String]
    var upload: Int64
    var download: Int64
    var rule: String
    var rulePayload: String
    var host: String
    var sniffHost: String
    var destinationIP: String
    var process: String
    var processPath: String
}

final class TrafficStatsEngine {
    static let domainRetentionDays = 90
    static let maxStoredSessions = 200

    private(set) var db: TrafficStatsDatabase
    private(set) var activeSessionId: String?
    private var lastConnectionBytes: [String: (upload: Int64, download: Int64)] = [:]

    private static let multiPartTlds: Set<String> = [
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "ac.cn",
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
        "com.hk", "org.hk", "edu.hk", "gov.hk",
        "com.tw", "org.tw", "edu.tw", "gov.tw",
        "com.sg", "com.au", "co.kr", "com.br",
    ]

    init(database: TrafficStatsDatabase = TrafficStatsDatabase()) {
        self.db = database
    }

    // MARK: - Session Lifecycle

    @discardableResult
    func startSession(profileName: String, at now: Date = Date()) -> String {
        markAllSessionsInactive(at: now)
        pruneOldDomainData(referenceDate: now)
        lastConnectionBytes.removeAll()

        let id = UUID().uuidString
        let record = TrafficSessionRecord(
            id: id,
            startedAt: now,
            endedAt: now,
            active: true,
            profileName: profileName,
            proxyUpload: 0,
            proxyDownload: 0,
            directUpload: 0,
            directDownload: 0
        )
        db.sessions.insert(record, at: 0)
        trimExcessSessions()
        activeSessionId = id
        return id
    }

    func updateActiveProfileLabel(_ profileName: String) {
        guard let activeSessionId,
              let idx = db.sessions.firstIndex(where: { $0.id == activeSessionId }) else {
            return
        }
        db.sessions[idx].profileName = profileName
    }

    func finishActiveSession(at now: Date = Date()) {
        markAllSessionsInactive(at: now)
        activeSessionId = nil
        lastConnectionBytes.removeAll()
    }

    func clearAll() {
        let activeLabel = db.sessions.first(where: { $0.id == activeSessionId })?.profileName
        db = TrafficStatsDatabase()
        lastConnectionBytes.removeAll()
        if let activeLabel {
            _ = startSession(profileName: activeLabel)
        } else {
            activeSessionId = nil
        }
    }

    // MARK: - Ingest Connection Snapshot

    /// Processes a point-in-time list of active connections and returns the delta bytes observed.
    @discardableResult
    func ingest(
        connections: [TrafficConnectionSample],
        profileName: String,
        at now: Date = Date()
    ) -> (proxyUp: Int64, proxyDown: Int64, directUp: Int64, directDown: Int64) {
        if activeSessionId == nil {
            _ = startSession(profileName: profileName, at: now)
        }
        guard let sessionId = activeSessionId,
              let sessionIdx = db.sessions.firstIndex(where: { $0.id == sessionId }) else {
            return (0, 0, 0, 0)
        }

        let dateKey = Self.dateKey(for: now)
        var currentIds = Set<String>(minimumCapacity: connections.count)

        var totalProxyUp: Int64 = 0
        var totalProxyDown: Int64 = 0
        var totalDirectUp: Int64 = 0
        var totalDirectDown: Int64 = 0

        for conn in connections {
            currentIds.insert(conn.id)
            let prev = lastConnectionBytes[conn.id]
            let upDelta: Int64
            let downDelta: Int64
            if let prev {
                upDelta = conn.upload >= prev.upload ? (conn.upload - prev.upload) : conn.upload
                downDelta = conn.download >= prev.download ? (conn.download - prev.download) : conn.download
            } else {
                upDelta = max(0, conn.upload)
                downDelta = max(0, conn.download)
            }
            lastConnectionBytes[conn.id] = (conn.upload, conn.download)

            guard upDelta > 0 || downDelta > 0 else { continue }

            let isProxy = Self.isProxyConnection(chains: conn.chains)
            if !isProxy {
                totalDirectUp += upDelta
                totalDirectDown += downDelta
                continue
            }

            totalProxyUp += upDelta
            totalProxyDown += downDelta

            let (appKey, appLabel) = Self.resolveAppIdentity(
                process: conn.process,
                processPath: conn.processPath
            )
            accumulateApp(
                in: &db.dailyAppTraffic[dateKey, default: [:]],
                appKey: appKey,
                appLabel: appLabel,
                up: upDelta,
                down: downDelta
            )
            accumulateApp(
                in: &db.sessionAppTraffic[sessionId, default: [:]],
                appKey: appKey,
                appLabel: appLabel,
                up: upDelta,
                down: downDelta
            )

            let effectiveHost = Self.resolveHost(
                sniffHost: conn.sniffHost,
                host: conn.host,
                destinationIP: conn.destinationIP
            )
            if !effectiveHost.isEmpty {
                let rule = Self.formatRule(rule: conn.rule, payload: conn.rulePayload)
                let node = Self.resolveExitNode(chains: conn.chains)

                accumulateDomain(
                    in: &db.dailyAppDomainTraffic[dateKey, default: [:]][appKey, default: [:]],
                    host: effectiveHost,
                    rule: rule,
                    node: node,
                    up: upDelta,
                    down: downDelta
                )
                accumulateDomain(
                    in: &db.sessionAppDomainTraffic[sessionId, default: [:]][appKey, default: [:]],
                    host: effectiveHost,
                    rule: rule,
                    node: node,
                    up: upDelta,
                    down: downDelta
                )
            }
        }

        // Remove closed connections from tracking map so memory stays bounded
        if lastConnectionBytes.count > currentIds.count {
            lastConnectionBytes = lastConnectionBytes.filter { currentIds.contains($0.key) }
        }

        db.sessions[sessionIdx].endedAt = now
        db.sessions[sessionIdx].profileName = profileName
        db.sessions[sessionIdx].proxyUpload += totalProxyUp
        db.sessions[sessionIdx].proxyDownload += totalProxyDown
        db.sessions[sessionIdx].directUpload += totalDirectUp
        db.sessions[sessionIdx].directDownload += totalDirectDown

        return (totalProxyUp, totalProxyDown, totalDirectUp, totalDirectDown)
    }

    // MARK: - Queries

    func activeSession() -> TrafficSessionRecord? {
        guard let activeSessionId else { return db.sessions.first(where: { $0.active }) }
        return db.sessions.first(where: { $0.id == activeSessionId })
    }

    func totalProxyBytes(period: TrafficStatsPeriod, referenceDate: Date = Date()) -> Int64 {
        appRankings(period: period, referenceDate: referenceDate).reduce(0) { $0 + $1.total }
    }

    func appRankings(period: TrafficStatsPeriod, referenceDate: Date = Date()) -> [AppTrafficBucket] {
        let matchingDates = matchingDateKeys(for: period, referenceDate: referenceDate)
        var merged: [String: AppTrafficBucket] = [:]
        for key in matchingDates {
            guard let dayMap = db.dailyAppTraffic[key] else { continue }
            for (appKey, bucket) in dayMap {
                accumulateApp(
                    in: &merged,
                    appKey: appKey,
                    appLabel: bucket.appLabel,
                    up: bucket.upload,
                    down: bucket.download
                )
            }
        }
        return merged.values.sorted { $0.total > $1.total }
    }

    func sessionAppRankings(sessionId: String) -> [AppTrafficBucket] {
        guard let map = db.sessionAppTraffic[sessionId] else { return [] }
        return map.values.sorted { $0.total > $1.total }
    }

    func domainBreakdown(
        period: TrafficStatsPeriod,
        appKey: String,
        mode: TrafficDomainViewMode,
        referenceDate: Date = Date()
    ) -> [DomainTrafficSummary] {
        let matchingDates = matchingDateKeys(for: period, referenceDate: referenceDate)
        var rawDomains: [String: DomainTrafficBucket] = [:]
        for key in matchingDates {
            guard let hostMap = db.dailyAppDomainTraffic[key]?[appKey] else { continue }
            for (host, bucket) in hostMap {
                accumulateDomain(
                    in: &rawDomains,
                    host: host,
                    rule: bucket.rule,
                    node: bucket.node,
                    up: bucket.upload,
                    down: bucket.download
                )
            }
        }
        return summarizeDomains(Array(rawDomains.values), mode: mode)
    }

    func sessionDomainBreakdown(
        sessionId: String,
        appKey: String,
        mode: TrafficDomainViewMode
    ) -> [DomainTrafficSummary] {
        guard let hostMap = db.sessionAppDomainTraffic[sessionId]?[appKey] else { return [] }
        return summarizeDomains(Array(hostMap.values), mode: mode)
    }

    // MARK: - Classification & Domain Grouping Helpers

    static func isProxyConnection(chains: [String]) -> Bool {
        guard !chains.isEmpty else { return false }
        let nonProxy: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"]
        return chains.contains { !nonProxy.contains($0.trimmingCharacters(in: .whitespaces).uppercased()) }
    }

    static func resolveExitNode(chains: [String]) -> String {
        // In mihomo /connections, chains is ordered [leafExitNode, ..., topGroup]
        let nonProxy: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "PASS"]
        if let first = chains.first?.trimmingCharacters(in: .whitespaces), !first.isEmpty {
            return first
        }
        return chains.first(where: { !nonProxy.contains($0.uppercased()) }) ?? "PROXY"
    }

    static func formatRule(rule: String, payload: String) -> String {
        let r = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.isEmpty { return "MATCH" }
        return p.isEmpty ? r : "\(r)(\(p))"
    }

    static func resolveHost(sniffHost: String, host: String, destinationIP: String) -> String {
        let candidates = [sniffHost, host, destinationIP]
        for c in candidates {
            let trimmed = c.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return ""
    }

    /// Resolves a macOS app identity from processPath (extracting `.app` bundle name) or process name.
    static func resolveAppIdentity(process: String, processPath: String) -> (key: String, label: String) {
        let cleanPath = processPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanProc = process.trimmingCharacters(in: .whitespacesAndNewlines)

        // Extract top-level `.app` bundle name (e.g. "/Applications/Google Chrome.app/Contents/..." -> "Google Chrome")
        if !cleanPath.isEmpty {
            let components = cleanPath.split(separator: "/")
            for comp in components {
                if comp.hasSuffix(".app") {
                    let appName = String(comp.dropLast(4))
                    if !appName.isEmpty {
                        return ("app:\(appName)", appName)
                    }
                }
            }
            if let last = components.last, !last.isEmpty {
                let procName = String(last)
                return ("proc:\(procName)", procName)
            }
        }

        if !cleanProc.isEmpty {
            return ("proc:\(cleanProc)", cleanProc)
        }

        return ("system:unknown", "系统服务 / 未知")
    }

    static func rootDomain(of host: String) -> String {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return lower }
        // Keep IPv4 / IPv6 addresses verbatim
        if lower.contains(":") || lower.allSatisfy({ $0.isNumber || $0 == "." }) {
            return lower
        }
        let parts = lower.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return lower }
        let lastTwo = "\(parts[parts.count - 2]).\(parts[parts.count - 1])"
        if multiPartTlds.contains(lastTwo) && parts.count >= 3 {
            return "\(parts[parts.count - 3]).\(lastTwo)"
        }
        return lastTwo
    }

    static func dateKey(for date: Date) -> String {
        let cal = Calendar.current
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    // MARK: - Private

    private func summarizeDomains(_ buckets: [DomainTrafficBucket], mode: TrafficDomainViewMode) -> [DomainTrafficSummary] {
        switch mode {
        case .fullHost:
            return buckets
                .map {
                    DomainTrafficSummary(
                        displayHost: $0.host,
                        hostCount: 1,
                        rule: $0.rule,
                        node: $0.node,
                        upload: $0.upload,
                        download: $0.download
                    )
                }
                .sorted { $0.total > $1.total }

        case .rootDomain:
            struct Agg {
                var hosts: Set<String>
                var rule: String
                var node: String
                var maxHostTotal: Int64
                var upload: Int64
                var download: Int64
            }
            var grouped: [String: Agg] = [:]
            for b in buckets {
                let root = Self.rootDomain(of: b.host)
                if var existing = grouped[root] {
                    existing.hosts.insert(b.host)
                    existing.upload += b.upload
                    existing.download += b.download
                    if b.total > existing.maxHostTotal {
                        existing.maxHostTotal = b.total
                        if !b.rule.isEmpty { existing.rule = b.rule }
                        if !b.node.isEmpty { existing.node = b.node }
                    }
                    grouped[root] = existing
                } else {
                    grouped[root] = Agg(
                        hosts: [b.host],
                        rule: b.rule,
                        node: b.node,
                        maxHostTotal: b.total,
                        upload: b.upload,
                        download: b.download
                    )
                }
            }
            return grouped
                .map { root, agg in
                    DomainTrafficSummary(
                        displayHost: root,
                        hostCount: agg.hosts.count,
                        rule: agg.rule,
                        node: agg.node,
                        upload: agg.upload,
                        download: agg.download
                    )
                }
                .sorted { $0.total > $1.total }
        }
    }

    private func matchingDateKeys(for period: TrafficStatsPeriod, referenceDate: Date) -> [String] {
        let today = Self.dateKey(for: referenceDate)
        switch period {
        case .today:
            return [today]
        case .month:
            let prefix = String(today.prefix(7)) // "yyyy-MM"
            return db.dailyAppTraffic.keys.filter { $0.hasPrefix(prefix) }
        case .year:
            let prefix = String(today.prefix(4)) // "yyyy"
            return db.dailyAppTraffic.keys.filter { $0.hasPrefix(prefix) }
        case .all:
            return Array(db.dailyAppTraffic.keys)
        }
    }

    private func markAllSessionsInactive(at now: Date) {
        for i in db.sessions.indices where db.sessions[i].active {
            db.sessions[i].active = false
            if db.sessions[i].endedAt < now {
                db.sessions[i].endedAt = now
            }
        }
    }

    private func pruneOldDomainData(referenceDate: Date) {
        guard let cutoffDate = Calendar.current.date(byAdding: .day, value: -Self.domainRetentionDays, to: referenceDate) else {
            return
        }
        let cutoffKey = Self.dateKey(for: cutoffDate)
        db.dailyAppDomainTraffic = db.dailyAppDomainTraffic.filter { $0.key >= cutoffKey }
    }

    private func trimExcessSessions() {
        guard db.sessions.count > Self.maxStoredSessions else { return }
        let removed = db.sessions.suffix(from: Self.maxStoredSessions)
        for s in removed {
            db.sessionAppTraffic.removeValue(forKey: s.id)
            db.sessionAppDomainTraffic.removeValue(forKey: s.id)
        }
        db.sessions = Array(db.sessions.prefix(Self.maxStoredSessions))
    }

    private func accumulateApp(
        in map: inout [String: AppTrafficBucket],
        appKey: String,
        appLabel: String,
        up: Int64,
        down: Int64
    ) {
        if var existing = map[appKey] {
            existing.upload += up
            existing.download += down
            if !appLabel.isEmpty { existing.appLabel = appLabel }
            map[appKey] = existing
        } else {
            map[appKey] = AppTrafficBucket(appKey: appKey, appLabel: appLabel, upload: up, download: down)
        }
    }

    private func accumulateDomain(
        in map: inout [String: DomainTrafficBucket],
        host: String,
        rule: String,
        node: String,
        up: Int64,
        down: Int64
    ) {
        if var existing = map[host] {
            existing.upload += up
            existing.download += down
            if !rule.isEmpty { existing.rule = rule }
            if !node.isEmpty { existing.node = node }
            map[host] = existing
        } else {
            map[host] = DomainTrafficBucket(host: host, rule: rule, node: node, upload: up, download: down)
        }
    }
}
