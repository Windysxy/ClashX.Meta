//
//  TrafficStatsManager.swift
//  ClashX Meta (Personal Enhanced)
//

import Combine
import Foundation

@MainActor
final class TrafficStatsManager: ObservableObject {
    static let shared = TrafficStatsManager()

    @Published private(set) var revision: Int = 0
    @Published private(set) var liveProxyUpSpeed: Int64 = 0
    @Published private(set) var liveProxyDownSpeed: Int64 = 0

    let engine: TrafficStatsEngine

    private let fm = FileManager.default
    private let pollIntervalSec: TimeInterval = 3.0
    private let flushEveryPolls = 5 // ~15s disk flush
    private var pollCount = 0
    private var pollTask: Task<Void, Never>?
    private var wasOperational = false

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private var storeDir: URL {
        URL(fileURLWithPath: kConfigFolderPath, isDirectory: true)
            .appendingPathComponent("personal", isDirectory: true)
    }

    private var dbFileURL: URL {
        storeDir.appendingPathComponent("traffic_stats.json")
    }

    private init() {
        let url = URL(fileURLWithPath: kConfigFolderPath, isDirectory: true)
            .appendingPathComponent("personal/traffic_stats.json")
        if let data = try? Data(contentsOf: url),
           let loaded = try? decoder.decode(TrafficStatsDatabase.self, from: data) {
            self.engine = TrafficStatsEngine(database: loaded)
        } else {
            self.engine = TrafficStatsEngine()
        }
    }

    func startObserving() {
        guard pollTask == nil else { return }
        pollTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await clock.sleep(for: .seconds(3))
            }
        }
    }

    func flushAndFinish() {
        pollTask?.cancel()
        pollTask = nil
        engine.finishActiveSession()
        persistToDisk()
        WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
    }

    func clearAllHistory() {
        engine.clearAll()
        persistToDisk()
        revision += 1
        WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
    }

    // MARK: - Queries for Views

    var sessions: [TrafficSessionRecord] {
        engine.db.sessions
    }

    var activeSession: TrafficSessionRecord? {
        engine.activeSession()
    }

    func totalProxyBytes(period: TrafficStatsPeriod) -> Int64 {
        engine.totalProxyBytes(period: period)
    }

    func appRankings(period: TrafficStatsPeriod) -> [AppTrafficBucket] {
        engine.appRankings(period: period)
    }

    func sessionAppRankings(sessionId: String) -> [AppTrafficBucket] {
        engine.sessionAppRankings(sessionId: sessionId)
    }

    func domainBreakdown(period: TrafficStatsPeriod, appKey: String, mode: TrafficDomainViewMode) -> [DomainTrafficSummary] {
        engine.domainBreakdown(period: period, appKey: appKey, mode: mode)
    }

    func sessionDomainBreakdown(sessionId: String, appKey: String, mode: TrafficDomainViewMode) -> [DomainTrafficSummary] {
        engine.sessionDomainBreakdown(sessionId: sessionId, appKey: appKey, mode: mode)
    }

    // MARK: - Internal Polling

    private func pollOnce() async {
        let operational = ConfigManager.shared.kernelState.isOperational
        if !operational {
            if wasOperational {
                wasOperational = false
                liveProxyUpSpeed = 0
                liveProxyDownSpeed = 0
                engine.finishActiveSession()
                persistToDisk()
                revision += 1
            }
            return
        }

        let profileLabel = currentProfileLabel()
        if !wasOperational {
            wasOperational = true
            _ = engine.startSession(profileName: profileLabel)
            revision += 1
        }

        guard let snapshot = await ApiRequest.getConnectionsSnapshot() else { return }

        let samples = snapshot.connections.map { conn in
            TrafficConnectionSample(
                id: conn.id,
                chains: conn.chains,
                upload: conn.upload,
                download: conn.download,
                rule: conn.rule,
                rulePayload: conn.rulePayload,
                host: conn.metadata.host,
                sniffHost: conn.metadata.sniffHost,
                destinationIP: conn.metadata.destinationIP,
                process: conn.metadata.process,
                processPath: conn.metadata.processPath
            )
        }

        let delta = engine.ingest(connections: samples, profileName: profileLabel)
        liveProxyUpSpeed = Int64(Double(delta.proxyUp) / pollIntervalSec)
        liveProxyDownSpeed = Int64(Double(delta.proxyDown) / pollIntervalSec)

        pollCount += 1
        if pollCount % flushEveryPolls == 0 {
            persistToDisk()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: false)
        }
        revision += 1
    }

    private func currentProfileLabel() -> String {
        let profile = ConfigManager.selectConfigName
        if profile == NodeYamlBuilder.profileName,
           let node = NodeStore.shared.effectiveSelectedNode?.name,
           !node.isEmpty {
            return "\(profile) · \(node)"
        }
        return profile
    }

    private func persistToDisk() {
        try? fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(engine.db) {
            try? data.write(to: dbFileURL, options: .atomic)
        }
    }
}
