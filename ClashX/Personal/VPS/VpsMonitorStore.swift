//
//  VpsMonitorStore.swift
//  ClashX Meta (Personal Enhanced)
//
//  Manages KiwiVM VPS accounts, cached snapshots, and strict API rate-limiting:
//  - Zero background polling (manual refresh only; WidgetKit never hits network)
//  - 60s minimum cooldown per account for service info calls
//  - 10min minimum cooldown per account for heavy getRawUsageStats calls
//  - 5min automatic backoff if KiwiVM returns HTTP 429 or rate-limit errors
//  - Never amplifies auth/rate-limit errors with fallback retries
//

import Combine
import Foundation

@MainActor
final class VpsMonitorStore: ObservableObject {
    static let shared = VpsMonitorStore()

    static let statusCooldownSec: TimeInterval = 60
    static let usageStatsCooldownSec: TimeInterval = 600
    static let rateLimitBackoffSec: TimeInterval = 300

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
    @Published var statusNotice: String?
    @Published var errorMessage: String?

    private var isLoadingFromDisk = false
    private var lastStatusFetchAt: [String: Date] = [:]
    private var lastUsageFetchAt: [String: Date] = [:]
    private var backoffUntil: [String: Date] = [:]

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
            for (accId, snap) in cache.snapshots where snap.fetchedAtMs > 0 {
                lastStatusFetchAt[accId] = Date(timeIntervalSince1970: TimeInterval(snap.fetchedAtMs) / 1000.0)
            }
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
        // Clear any prior cooldown/backoff when credentials are newly added or edited
        lastStatusFetchAt.removeValue(forKey: account.id)
        lastUsageFetchAt.removeValue(forKey: account.id)
        backoffUntil.removeValue(forKey: account.id)
        selectedAccountId = account.id
        persistAccounts()
        persistCache()
    }

    func deleteAccount(id: String) {
        accounts.removeAll { $0.id == id }
        snapshots.removeValue(forKey: id)
        usagePoints.removeValue(forKey: id)
        lastStatusFetchAt.removeValue(forKey: id)
        lastUsageFetchAt.removeValue(forKey: id)
        backoffUntil.removeValue(forKey: id)
        if selectedAccountId == id {
            selectedAccountId = accounts.first?.id
        }
        persistAccounts()
        persistCache()
    }

    func remainingCooldownSeconds(for accountId: String, now: Date = Date()) -> Int {
        var remaining: TimeInterval = 0
        if let until = backoffUntil[accountId] {
            remaining = max(remaining, until.timeIntervalSince(now))
        }
        if let last = lastStatusFetchAt[accountId] {
            remaining = max(remaining, Self.statusCooldownSec - now.timeIntervalSince(last))
        }
        return max(0, Int(ceil(remaining)))
    }

    func refreshCurrent(includeUsageStats: Bool = true) async {
        guard let account = selectedAccount else { return }
        await refresh(account: account, includeUsageStats: includeUsageStats)
    }

    func refresh(account: VpsAccountConfig, includeUsageStats: Bool = true) async {
        guard !isRefreshing else { return }

        let now = Date()
        if let until = backoffUntil[account.id], until > now {
            let waitSec = Int(ceil(until.timeIntervalSince(now)))
            errorMessage = "KiwiVM 触发频控保护，请等待 \(waitSec) 秒后再试"
            return
        }

        if let last = lastStatusFetchAt[account.id] {
            let elapsed = now.timeIntervalSince(last)
            if elapsed < Self.statusCooldownSec {
                let waitSec = Int(ceil(Self.statusCooldownSec - elapsed))
                statusNotice = "频控保护：距上次刷新不足 60 秒（还需 \(waitSec) 秒），当前展示本地缓存"
                errorMessage = nil
                return
            }
        }

        errorMessage = nil
        statusNotice = nil
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            // Try live info first; only fall back to getServiceInfo on transport/timeout errors,
            // NEVER amplify HTTP 429 rate-limit or API auth errors with a second request.
            let snapshot: VpsStatusSnapshot
            do {
                snapshot = try await KiwiVmClient.fetchLiveServiceInfo(account: account)
            } catch let err as KiwiVmError where err.isRateLimit || err.isAuthOrClientError {
                throw err
            } catch {
                snapshot = try await KiwiVmClient.fetchServiceInfo(account: account)
            }

            let fetchTime = Date()
            lastStatusFetchAt[account.id] = fetchTime
            backoffUntil.removeValue(forKey: account.id)
            snapshots[account.id] = snapshot

            // Only fetch heavy getRawUsageStats if never fetched or >= 10 minutes elapsed
            let hasCachedUsage = !(usagePoints[account.id]?.isEmpty ?? true)
            let usageElapsed = lastUsageFetchAt[account.id].map { fetchTime.timeIntervalSince($0) } ?? .infinity
            let shouldFetchUsage = includeUsageStats && (!hasCachedUsage || usageElapsed >= Self.usageStatsCooldownSec)

            if shouldFetchUsage {
                do {
                    let points = try await KiwiVmClient.fetchRawUsageStats(account: account)
                    if !points.isEmpty {
                        usagePoints[account.id] = points
                    }
                    lastUsageFetchAt[account.id] = Date()
                } catch let err as KiwiVmError where err.isRateLimit {
                    backoffUntil[account.id] = Date().addingTimeInterval(Self.rateLimitBackoffSec)
                    statusNotice = "状态已更新；历史趋势接口触发频控，已暂停拉取 5 分钟"
                } catch {
                    // Keep cached usage points silently if non-fatal
                }
            } else if includeUsageStats && hasCachedUsage {
                let nextMin = max(1, Int(ceil((Self.usageStatsCooldownSec - usageElapsed) / 60.0)))
                statusNotice = "状态已更新（趋势图 10 分钟内复用缓存，约 \(nextMin) 分钟后可再拉取）"
            }

            persistCache()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        } catch let err as KiwiVmError where err.isRateLimit {
            backoffUntil[account.id] = Date().addingTimeInterval(Self.rateLimitBackoffSec)
            errorMessage = "触发 KiwiVM 限流保护，已自动退避 5 分钟：\(err.localizedDescription)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Persistence

    private func persistAccounts() {
        try? fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(accounts) {
            try? data.write(to: accountsFileURL, options: .atomic)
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
