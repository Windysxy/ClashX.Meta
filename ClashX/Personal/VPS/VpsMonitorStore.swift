//
//  VpsMonitorStore.swift
//  ClashX Meta (Personal Enhanced)
//
//  Aligned 1:1 with ClashMetaForAndroid VPS refresh strategy:
//  - Background periodic refresh for widgets: every 30 min (with 15 min TTL guard, status only — skips heavy usage stats)
//  - On-appear / account-switch auto-refresh: 2 min TTL for status, 10 min TTL for raw usage stats
//  - Manual refresh button: 5 sec debounce (force refreshes status + usage stats)
//  - Safety net: 5 min automatic backoff on HTTP 429 / KiwiVM rate-limit errors (never amplifies retries)
//

import Combine
import Foundation

@MainActor
final class VpsMonitorStore: ObservableObject {
    static let shared = VpsMonitorStore()

    static let periodicCheckIntervalSec: TimeInterval = 30 * 60 // 30 min (matches Android updatePeriodMillis)
    static let periodicTtlSec: TimeInterval = 15 * 60           // 15 min (matches Android PERIODIC_TTL_MS)
    static let autoRefreshTtlSec: TimeInterval = 120            // 2 min  (matches Android AUTO_REFRESH_TTL_MS)
    static let usageCacheTtlSec: TimeInterval = 600             // 10 min (matches Android USAGE_CACHE_TTL_MS)
    static let manualDebounceSec: TimeInterval = 5              // 5 sec  (matches Android MANUAL_DEBOUNCE_MS)
    static let rateLimitBackoffSec: TimeInterval = 300          // 5 min  backoff on 429/rate-limit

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
    private var lastManualRefreshAt: [String: Date] = [:]
    private var lastStatusFetchAt: [String: Date] = [:]
    private var lastUsageFetchAt: [String: Date] = [:]
    private var backoffUntil: [String: Date] = [:]
    private var periodicTask: Task<Void, Never>?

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

    // MARK: - Background Periodic Refresh (for Desktop Widgets)

    func startPeriodicRefresh() {
        guard periodicTask == nil else { return }
        periodicTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            // Initial gentle check shortly after launch (respects 15 min TTL)
            try? await clock.sleep(for: .seconds(15))
            while !Task.isCancelled {
                await self?.periodicRefreshIfNeeded()
                try? await clock.sleep(for: .seconds(Int64(Self.periodicCheckIntervalSec)))
            }
        }
    }

    func stopPeriodicRefresh() {
        periodicTask?.cancel()
        periodicTask = nil
    }

    private func periodicRefreshIfNeeded() async {
        guard let account = selectedAccount, !isRefreshing else { return }
        let now = Date()
        if let until = backoffUntil[account.id], until > now { return }
        if let last = lastStatusFetchAt[account.id], now.timeIntervalSince(last) < Self.periodicTtlSec {
            return
        }
        // Periodic background refresh only fetches status (never heavy raw usage stats)
        await performRefresh(account: account, force: false, includeUsageStats: false, statusTtl: Self.periodicTtlSec)
    }

    // MARK: - Load / Account CRUD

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
        lastManualRefreshAt.removeValue(forKey: account.id)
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
        lastManualRefreshAt.removeValue(forKey: id)
        lastStatusFetchAt.removeValue(forKey: id)
        lastUsageFetchAt.removeValue(forKey: id)
        backoffUntil.removeValue(forKey: id)
        if selectedAccountId == id {
            selectedAccountId = accounts.first?.id
        }
        persistAccounts()
        persistCache()
    }

    // MARK: - Refresh Entrypoints

    /// Called when opening VpsStatusView or switching VPS account (2 min status TTL, 10 min usage TTL).
    func refreshIfStale() async {
        guard let account = selectedAccount else { return }
        await performRefresh(account: account, force: false, includeUsageStats: true, statusTtl: Self.autoRefreshTtlSec)
    }

    /// Called when user explicitly clicks Refresh or saves an account (5 sec debounce).
    func refreshCurrent(force: Bool = true, includeUsageStats: Bool = true) async {
        guard let account = selectedAccount else { return }
        await performRefresh(account: account, force: force, includeUsageStats: includeUsageStats, statusTtl: Self.autoRefreshTtlSec)
    }

    func refresh(account: VpsAccountConfig, force: Bool = true, includeUsageStats: Bool = true) async {
        await performRefresh(account: account, force: force, includeUsageStats: includeUsageStats, statusTtl: Self.autoRefreshTtlSec)
    }

    private func performRefresh(
        account: VpsAccountConfig,
        force: Bool,
        includeUsageStats: Bool,
        statusTtl: TimeInterval
    ) async {
        guard !isRefreshing else { return }

        let now = Date()
        if let until = backoffUntil[account.id], until > now {
            if force {
                let waitSec = Int(ceil(until.timeIntervalSince(now)))
                errorMessage = "KiwiVM 触发限流退避保护，请等待 \(waitSec) 秒后再试"
            }
            return
        }

        if force, let lastManual = lastManualRefreshAt[account.id] {
            let elapsed = now.timeIntervalSince(lastManual)
            if elapsed < Self.manualDebounceSec {
                let waitSec = max(1, Int(ceil(Self.manualDebounceSec - elapsed)))
                statusNotice = "操作过快，请 \(waitSec) 秒后再手动刷新"
                return
            }
        }

        let statusAge = lastStatusFetchAt[account.id].map { now.timeIntervalSince($0) } ?? .infinity
        let needStatus = force || snapshots[account.id] == nil || statusAge >= statusTtl

        let hasCachedUsage = !(usagePoints[account.id]?.isEmpty ?? true)
        let usageAge = lastUsageFetchAt[account.id].map { now.timeIntervalSince($0) } ?? .infinity
        let needUsage = includeUsageStats && (force || !hasCachedUsage || usageAge >= Self.usageCacheTtlSec)

        guard needStatus || needUsage else { return }

        if force {
            lastManualRefreshAt[account.id] = now
            errorMessage = nil
            statusNotice = nil
        }

        isRefreshing = true
        defer { isRefreshing = false }

        do {
            if needStatus {
                let snapshot: VpsStatusSnapshot
                do {
                    snapshot = try await KiwiVmClient.fetchLiveServiceInfo(account: account)
                } catch let err as KiwiVmError where err.isRateLimit || err.isAuthOrClientError {
                    throw err
                } catch {
                    snapshot = try await KiwiVmClient.fetchServiceInfo(account: account)
                }
                lastStatusFetchAt[account.id] = Date()
                backoffUntil.removeValue(forKey: account.id)
                snapshots[account.id] = snapshot
            }

            if needUsage {
                do {
                    let points = try await KiwiVmClient.fetchRawUsageStats(account: account)
                    if !points.isEmpty {
                        usagePoints[account.id] = points
                    }
                    lastUsageFetchAt[account.id] = Date()
                } catch let err as KiwiVmError where err.isRateLimit {
                    backoffUntil[account.id] = Date().addingTimeInterval(Self.rateLimitBackoffSec)
                    if force {
                        statusNotice = "状态已更新；趋势接口触发限流，已退避 5 分钟"
                    }
                } catch {
                    // Preserve cached usage points silently
                }
            }

            persistCache()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        } catch let err as KiwiVmError where err.isRateLimit {
            backoffUntil[account.id] = Date().addingTimeInterval(Self.rateLimitBackoffSec)
            if force {
                errorMessage = "触发 KiwiVM 限流保护，已自动退避 5 分钟：\(err.localizedDescription)"
            }
        } catch {
            if force {
                errorMessage = error.localizedDescription
            }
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
