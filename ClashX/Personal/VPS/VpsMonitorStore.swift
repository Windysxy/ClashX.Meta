//
//  VpsMonitorStore.swift
//  ClashX Meta (Personal Enhanced)
//

import Combine
import Foundation

@MainActor
final class VpsMonitorStore: ObservableObject {
    static let shared = VpsMonitorStore()

    @Published private(set) var accounts: [VpsAccountConfig] = []
    @Published var selectedAccountId: String? {
        didSet {
            guard !isLoadingFromDisk else { return }
            persistCache()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        }
    }
    @Published private(set) var snapshots: [String: VpsStatusSnapshot] = [:]
    @Published private(set) var usagePoints: [String: [VpsUsagePoint]] = [:]
    @Published var isRefreshing = false
    @Published var errorMessage: String?

    private var isLoadingFromDisk = false

    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private let decoder = JSONDecoder()

    private var storeDir: URL {
        URL(fileURLWithPath: kConfigFolderPath, isDirectory: true)
            .appendingPathComponent("personal", isDirectory: true)
    }

    private var accountsFileURL: URL { storeDir.appendingPathComponent("vps_accounts.json") }
    private var cacheFileURL: URL { storeDir.appendingPathComponent("vps_cache.json") }

    var selectedAccount: VpsAccountConfig? {
        if let id = selectedAccountId, let found = accounts.first(where: { $0.id == id }) {
            return found
        }
        return accounts.first
    }

    var currentSnapshot: VpsStatusSnapshot? {
        guard let id = selectedAccount?.id else { return nil }
        return snapshots[id]
    }

    var currentUsagePoints: [VpsUsagePoint] {
        guard let id = selectedAccount?.id else { return [] }
        return usagePoints[id] ?? []
    }

    private init() {
        loadFromDisk()
    }

    func loadFromDisk() {
        isLoadingFromDisk = true
        defer { isLoadingFromDisk = false }
        if let data = try? Data(contentsOf: accountsFileURL),
           let decoded = try? decoder.decode([VpsAccountConfig].self, from: data) {
            accounts = decoded
        }
        if let data = try? Data(contentsOf: cacheFileURL),
           let cache = try? decoder.decode(VpsCachePayload.self, from: data) {
            snapshots = cache.snapshots
            usagePoints = cache.usagePoints
            selectedAccountId = cache.selectedAccountId ?? accounts.first?.id
        } else {
            selectedAccountId = accounts.first?.id
        }
    }

    func saveAccount(_ account: VpsAccountConfig) {
        if let idx = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[idx] = account
        } else {
            accounts.append(account)
        }
        selectedAccountId = account.id
        persistAccounts()
        persistCache()
    }

    func deleteAccount(id: String) {
        accounts.removeAll { $0.id == id }
        snapshots.removeValue(forKey: id)
        usagePoints.removeValue(forKey: id)
        if selectedAccountId == id {
            selectedAccountId = accounts.first?.id
        }
        persistAccounts()
        persistCache()
    }

    func refreshCurrent(includeUsageStats: Bool = true) async {
        guard let account = selectedAccount else { return }
        await refresh(account: account, includeUsageStats: includeUsageStats)
    }

    func refresh(account: VpsAccountConfig, includeUsageStats: Bool = true) async {
        errorMessage = nil
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            // Try live info first; fall back to fast serviceInfo if VPS is powered off or live times out
            let snapshot: VpsStatusSnapshot
            do {
                snapshot = try await KiwiVmClient.fetchLiveServiceInfo(account: account)
            } catch {
                snapshot = try await KiwiVmClient.fetchServiceInfo(account: account)
            }
            snapshots[account.id] = snapshot

            if includeUsageStats {
                if let points = try? await KiwiVmClient.fetchRawUsageStats(account: account), !points.isEmpty {
                    usagePoints[account.id] = points
                }
            }
            persistCache()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Persistence

    private func persistAccounts() {
        try? fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(accounts) {
            try? data.write(to: accountsFileURL, options: .atomic)
            // Owner-only permission (0600) since file holds KiwiVM API keys
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: accountsFileURL.path)
        }
    }

    private func persistCache() {
        try? fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        let payload = VpsCachePayload(
            snapshots: snapshots,
            usagePoints: usagePoints,
            selectedAccountId: selectedAccountId
        )
        if let data = try? encoder.encode(payload) {
            try? data.write(to: cacheFileURL, options: .atomic)
        }
    }
}
