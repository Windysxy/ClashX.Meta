//
//  AgentQuotaStore.swift
//  ClashX Meta (Personal Enhanced)
//
//  Multi-agent, anti-abuse-friendly quota store supporting:
//  - Built-in Antigravity CLI (`agy usage --json`)
//  - Custom CLI / script providers outputting Universal Agent Quota JSON v1
//  - Passive local JSON file providers (zero subprocess / zero network requests)
//
//  Safety & anti-abuse protections:
//  - Pauses active polling while Mac is asleep, display is off, or screen is locked (0 requests overnight)
//  - Base periodic interval (default 30 min) with ±15% random jitter
//  - Reset-time catchup when a cached 5h / weekly reset_time elapses
//  - Optional Antigravity Stop hook trigger file with configurable debounce
//  - Per-account single-flight lock, 60s manual refresh debounce, and exponential backoff (15m -> 30m -> 60m)
//

import AppKit
import Combine
import Foundation

@MainActor
final class AgentQuotaStore: ObservableObject {
    static let shared = AgentQuotaStore()

    static let viewAppearTtlSec: TimeInterval = 15 * 60
    static let manualDebounceSec: TimeInterval = 60
    static let jitterRange: ClosedRange<Double> = 0.85...1.15
    static let backoffStepsSec: [TimeInterval] = [15 * 60, 30 * 60, 60 * 60]

    @Published var settings: AgentQuotaSettings = .defaultSettings {
        didSet {
            guard !isLoadingFromDisk else { return }
            persistState()
            recomputeAllSchedules()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        }
    }

    @Published private(set) var accounts: [AgentQuotaAccount] = []
    @Published var selectedAccountId: String? {
        didSet {
            guard !isLoadingFromDisk else { return }
            persistState()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        }
    }

    @Published private(set) var snapshots: [String: AgentQuotaSnapshot] = [:]
    @Published private(set) var refreshingAccountIds: Set<String> = []
    @Published private(set) var isScreenActive = true
    @Published private(set) var nextScheduledRefreshAt: [String: Date] = [:]
    @Published private(set) var backoffUntil: [String: Date] = [:]
    @Published private(set) var accountErrors: [String: String] = [:]
    @Published private(set) var isStopHookInstalled = false
    @Published var statusNotice: String?

    private var isLoadingFromDisk = false
    private var lastFetchAt: [String: Date] = [:]
    private var lastManualRefreshAt: [String: Date] = [:]
    private var consecutiveFailures: [String: Int] = [:]
    private var lastJsonFileMtime: [String: Date] = [:]
    private var lastProcessedTriggerMtime: Date?
    private var handledResetKeys: Set<String> = []
    private var schedulerTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private let decoder = JSONDecoder()

    private struct PersistedStoreState: Codable {
        var settings: AgentQuotaSettings
        var accounts: [AgentQuotaAccount]
        var selectedAccountId: String?
        var snapshots: [String: AgentQuotaSnapshot]
    }

    private var storeDir: URL {
        URL(fileURLWithPath: kConfigFolderPath, isDirectory: true)
            .appendingPathComponent("personal", isDirectory: true)
    }

    private var stateFileURL: URL { storeDir.appendingPathComponent("agent_quota_state_v2.json") }
    private var legacySettingsURL: URL { storeDir.appendingPathComponent("agent_quota_settings.json") }
    private var legacyCacheURL: URL { storeDir.appendingPathComponent("agent_quota_cache.json") }
    private var triggerFileURL: URL { storeDir.appendingPathComponent("agent_quota_trigger") }

    var selectedAccount: AgentQuotaAccount? {
        if let id = selectedAccountId, let found = accounts.first(where: { $0.id == id }) {
            return found
        }
        return accounts.first
    }

    var currentSnapshot: AgentQuotaSnapshot? {
        guard let id = selectedAccount?.id else { return nil }
        return snapshots[id]
    }

    var isSelectedRefreshing: Bool {
        guard let id = selectedAccount?.id else { return false }
        return refreshingAccountIds.contains(id)
    }

    var selectedErrorMessage: String? {
        guard let id = selectedAccount?.id else { return nil }
        return accountErrors[id]
    }

    var selectedBackoffUntil: Date? {
        guard let id = selectedAccount?.id else { return nil }
        return backoffUntil[id]
    }

    var selectedNextScheduledAt: Date? {
        guard let id = selectedAccount?.id else { return nil }
        return nextScheduledRefreshAt[id]
    }

    var enabledAccounts: [AgentQuotaAccount] {
        accounts.filter(\.enabled)
    }

    func resolvedBinaryPath(for account: AgentQuotaAccount) -> String? {
        guard account.providerKind == .antigravity else { return nil }
        return AntigravityCliRunner.resolveBinaryPath(customPath: account.sourcePathOrCommand)
    }

    private init() {
        loadFromDisk()
        refreshStopHookState()
        lastProcessedTriggerMtime = fileMtime(at: triggerFileURL.path)
    }

    // MARK: - Account CRUD

    func addAccount(name: String, providerKind: AgentQuotaProviderKind, sourcePathOrCommand: String) -> AgentQuotaAccount {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? providerKind.displayName : trimmedName
        let account = AgentQuotaAccount(
            id: UUID().uuidString.lowercased(),
            name: finalName,
            providerKind: providerKind,
            enabled: true,
            sourcePathOrCommand: sourcePathOrCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        accounts.append(account)
        selectedAccountId = account.id
        recomputeSchedule(for: account)
        persistState()
        WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        return account
    }

    func updateAccount(_ updated: AgentQuotaAccount) {
        guard let idx = accounts.firstIndex(where: { $0.id == updated.id }) else { return }
        accounts[idx] = updated
        accountErrors[updated.id] = nil
        backoffUntil[updated.id] = nil
        recomputeSchedule(for: updated)
        persistState()
        WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
    }

    func deleteAccount(id: String) {
        accounts.removeAll(where: { $0.id == id })
        snapshots.removeValue(forKey: id)
        lastFetchAt.removeValue(forKey: id)
        lastManualRefreshAt.removeValue(forKey: id)
        backoffUntil.removeValue(forKey: id)
        accountErrors.removeValue(forKey: id)
        nextScheduledRefreshAt.removeValue(forKey: id)
        if accounts.isEmpty {
            accounts = [.defaultAntigravity()]
        }
        if selectedAccountId == id || selectedAccountId == nil {
            selectedAccountId = accounts.first?.id
        }
        persistState()
        WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
    }

    func clearSelectedError() {
        guard let id = selectedAccount?.id else { return }
        accountErrors[id] = nil
    }

    func testAccountDraft(name: String, providerKind: AgentQuotaProviderKind, sourcePathOrCommand: String) async throws -> AgentQuotaSnapshot {
        let draft = AgentQuotaAccount(
            id: "preview-draft",
            name: name.isEmpty ? providerKind.displayName : name,
            providerKind: providerKind,
            enabled: true,
            sourcePathOrCommand: sourcePathOrCommand
        )
        return try await AntigravityCliRunner.fetch(account: draft, timeoutSeconds: 15)
    }

    // MARK: - Lifecycle & Smart Scheduler

    func startSmartMonitoring() {
        guard schedulerTask == nil else { return }
        installActivityObservers()
        recomputeAllSchedules()

        schedulerTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            try? await clock.sleep(for: .seconds(20))
            while !Task.isCancelled {
                await self?.tickScheduler()
                try? await clock.sleep(for: .seconds(30))
            }
        }
    }

    func stopSmartMonitoring() {
        schedulerTask?.cancel()
        schedulerTask = nil
        removeActivityObservers()
    }

    func refreshSelectedOnViewAppear() async {
        refreshStopHookState()
        guard settings.enabled, isScreenActive, let account = selectedAccount, account.enabled else { return }
        guard !refreshingAccountIds.contains(account.id) else { return }

        if account.providerKind == .jsonFile {
            await performFetch(account: account, reason: "读取本地文件")
            return
        }

        let now = Date()
        if let until = backoffUntil[account.id], until > now { return }
        if let last = lastFetchAt[account.id], now.timeIntervalSince(last) < Self.viewAppearTtlSec {
            return
        }
        await performFetch(account: account, reason: "打开页面自动刷新")
    }

    func refreshManually(accountId: String? = nil) async {
        refreshStopHookState()
        let target: AgentQuotaAccount? = {
            if let id = accountId { return accounts.first(where: { $0.id == id }) }
            return selectedAccount
        }()
        guard let account = target else { return }
        guard !refreshingAccountIds.contains(account.id) else { return }

        // Local JSON file reads have zero network/rate-limit impact — allow instant manual reload
        if account.providerKind != .jsonFile {
            let now = Date()
            if let lastManual = lastManualRefreshAt[account.id] {
                let elapsed = now.timeIntervalSince(lastManual)
                if elapsed < Self.manualDebounceSec {
                    let wait = Int(ceil(Self.manualDebounceSec - elapsed))
                    statusNotice = "为保护账号安全，\(account.name) 手动刷新冷却中（还需 \(wait) 秒）"
                    return
                }
            }
            lastManualRefreshAt[account.id] = now
        }

        backoffUntil[account.id] = nil
        await performFetch(account: account, reason: "手动刷新")
    }

    func toggleStopHook(_ enable: Bool) {
        do {
            try AntigravityHookManager.setInstalled(enable)
            refreshStopHookState()
            statusNotice = enable
                ? "已启用 Antigravity Stop Hook 联动（对话结束仅写轻量标记，不阻塞、带 \(settings.hookDebounceMinutes) 分钟防抖）"
                : "已关闭 Antigravity Stop Hook 联动"
        } catch {
            if let id = selectedAccount?.id {
                accountErrors[id] = error.localizedDescription
            }
        }
    }

    func refreshStopHookState() {
        isStopHookInstalled = AntigravityHookManager.isInstalled()
    }

    // MARK: - Internal Tick Logic

    private func tickScheduler() async {
        guard settings.enabled, isScreenActive else { return }
        let now = Date()

        // 1) Passive JSON file accounts: check mtime (zero network / zero subprocess)
        for account in enabledAccounts where account.providerKind == .jsonFile {
            guard !refreshingAccountIds.contains(account.id) else { continue }
            let expanded = (account.sourcePathOrCommand as NSString).expandingTildeInPath
            if let mtime = fileMtime(at: expanded) {
                let prev = lastJsonFileMtime[account.id]
                if prev == nil || mtime > prev! {
                    lastJsonFileMtime[account.id] = mtime
                    await performFetch(account: account, reason: "本地 JSON 更新")
                }
            }
        }

        // 2) Optional Antigravity Stop Hook trigger file
        if let mtime = fileMtime(at: triggerFileURL.path) {
            let isNewTrigger = lastProcessedTriggerMtime.map { mtime > $0 } ?? true
            if isNewTrigger {
                lastProcessedTriggerMtime = mtime
                let debounceSec = TimeInterval(max(5, settings.hookDebounceMinutes) * 60)
                let agyAccounts = enabledAccounts.filter { $0.providerKind == .antigravity }
                for account in agyAccounts {
                    guard !refreshingAccountIds.contains(account.id) else { continue }
                    if let until = backoffUntil[account.id], until > now { continue }
                    let sinceLast = lastFetchAt[account.id].map { now.timeIntervalSince($0) } ?? .infinity
                    if sinceLast >= debounceSec {
                        let pauseSec = UInt64(Int.random(in: 3...8))
                        try? await Task.sleep(nanoseconds: pauseSec * 1_000_000_000)
                        guard isScreenActive, !refreshingAccountIds.contains(account.id) else { continue }
                        await performFetch(account: account, reason: "对话结束联动刷新")
                    }
                }
            }
        }

        // 3) Reset-time catchup + jittered low-frequency refresh for CLI/script accounts
        for account in enabledAccounts where account.providerKind != .jsonFile {
            guard !refreshingAccountIds.contains(account.id) else { continue }
            if let until = backoffUntil[account.id], until > now { continue }

            // 3a) Reset-time catchup
            if let snap = snapshots[account.id] {
                var didCatchup = false
                for group in snap.groups {
                    for bucket in group.buckets {
                        guard let reset = bucket.resetTime else { continue }
                        let resetMs = Int64(reset.timeIntervalSince1970 * 1000.0)
                        let key = "\(account.id)#\(resetMs)"
                        if resetMs > snap.fetchedAtMs,
                           now.timeIntervalSince(reset) >= 15,
                           !handledResetKeys.contains(key) {
                            handledResetKeys.insert(key)
                            await performFetch(account: account, reason: "窗口重置自动补刷")
                            didCatchup = true
                            break
                        }
                    }
                    if didCatchup { break }
                }
                if didCatchup { continue }
            }

            // 3b) Smart hybrid low-frequency jittered schedule
            guard settings.refreshMode == .smartHybrid else {
                nextScheduledRefreshAt[account.id] = nil
                continue
            }

            if let scheduled = nextScheduledRefreshAt[account.id] {
                if now >= scheduled {
                    await performFetch(account: account, reason: "亮屏低频定时刷新")
                }
            } else {
                if snapshots[account.id] == nil {
                    await performFetch(account: account, reason: "首次获取额度")
                } else {
                    recomputeSchedule(for: account)
                }
            }
        }
    }

    private func performFetch(account: AgentQuotaAccount, reason: String) async {
        guard !refreshingAccountIds.contains(account.id) else { return }
        refreshingAccountIds.insert(account.id)
        accountErrors[account.id] = nil
        defer { refreshingAccountIds.remove(account.id) }

        do {
            let snapshot = try await AntigravityCliRunner.fetch(account: account, timeoutSeconds: 20)
            snapshots[account.id] = snapshot
            lastFetchAt[account.id] = Date()
            consecutiveFailures[account.id] = 0
            backoffUntil[account.id] = nil
            accountErrors[account.id] = nil
            if account.providerKind == .jsonFile {
                let expanded = (account.sourcePathOrCommand as NSString).expandingTildeInPath
                lastJsonFileMtime[account.id] = fileMtime(at: expanded)
            }
            if selectedAccount?.id == account.id {
                statusNotice = "\(account.name) \(reason)成功"
            }
            persistState()
            recomputeSchedule(for: account)
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        } catch {
            if account.providerKind == .jsonFile {
                accountErrors[account.id] = error.localizedDescription
            } else {
                let fails = (consecutiveFailures[account.id] ?? 0) + 1
                consecutiveFailures[account.id] = fails
                let stepIdx = min(fails - 1, Self.backoffStepsSec.count - 1)
                let backoffSec = Self.backoffStepsSec[stepIdx]
                backoffUntil[account.id] = Date().addingTimeInterval(backoffSec)
                accountErrors[account.id] = error.localizedDescription
                if selectedAccount?.id == account.id {
                    statusNotice = "\(account.name) 已自动进入 \(Int(backoffSec / 60)) 分钟冷却退避"
                }
            }
            recomputeSchedule(for: account)
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        }
    }

    private func recomputeAllSchedules() {
        for account in accounts {
            recomputeSchedule(for: account)
        }
    }

    private func recomputeSchedule(for account: AgentQuotaAccount) {
        guard settings.enabled, account.enabled, account.providerKind != .jsonFile, settings.refreshMode == .smartHybrid else {
            nextScheduledRefreshAt[account.id] = nil
            return
        }
        let baseSec = TimeInterval(max(15, settings.intervalMinutes) * 60)
        let interval = baseSec * Double.random(in: Self.jitterRange)
        let anchor = lastFetchAt[account.id] ?? Date()
        var candidate = anchor.addingTimeInterval(interval)
        let now = Date()
        if candidate <= now {
            candidate = now.addingTimeInterval(Double.random(in: 15...45))
        }
        if let until = backoffUntil[account.id], until > candidate {
            candidate = until
        }
        nextScheduledRefreshAt[account.id] = candidate
    }

    // MARK: - Sleep / Screen Lock Observers

    private func installActivityObservers() {
        guard workspaceObservers.isEmpty && distributedObservers.isEmpty else { return }
        let wsCenter = NSWorkspace.shared.notificationCenter
        let distCenter = DistributedNotificationCenter.default()

        let pauseEvents: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
        ]
        for name in pauseEvents {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.isScreenActive = false }
            }
            workspaceObservers.append(obs)
        }

        let resumeEvents: [NSNotification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
        ]
        for name in resumeEvents {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleScreenBecameActive() }
            }
            workspaceObservers.append(obs)
        }

        let lockObs = distCenter.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.isScreenActive = false }
        }
        let unlockObs = distCenter.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleScreenBecameActive() }
        }
        distributedObservers.append(contentsOf: [lockObs, unlockObs])
    }

    private func removeActivityObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers { wsCenter.removeObserver(obs) }
        workspaceObservers.removeAll()

        let distCenter = DistributedNotificationCenter.default()
        for obs in distributedObservers { distCenter.removeObserver(obs) }
        distributedObservers.removeAll()
    }

    private func handleScreenBecameActive() {
        let wasInactive = !isScreenActive
        isScreenActive = true
        guard wasInactive else { return }
        let now = Date()
        for (id, scheduled) in nextScheduledRefreshAt where scheduled <= now {
            nextScheduledRefreshAt[id] = now.addingTimeInterval(Double.random(in: 20...50))
        }
    }

    // MARK: - Persistence & Migration

    private func fileMtime(at path: String) -> Date? {
        guard !path.isEmpty,
              let attrs = try? fm.attributesOfItem(atPath: path),
              let mtime = attrs[.modificationDate] as? Date else {
            return nil
        }
        return mtime
    }

    private func loadFromDisk() {
        isLoadingFromDisk = true
        defer { isLoadingFromDisk = false }

        if let data = try? Data(contentsOf: stateFileURL),
           let state = try? decoder.decode(PersistedStoreState.self, from: data) {
            settings = state.settings
            accounts = state.accounts.isEmpty ? [.defaultAntigravity()] : state.accounts
            selectedAccountId = state.selectedAccountId ?? accounts.first?.id
            snapshots = state.snapshots
            for (id, snap) in snapshots {
                lastFetchAt[id] = snap.fetchedAt
            }
            return
        }

        // Seamless migration from v1 single-agent files
        if let sData = try? Data(contentsOf: legacySettingsURL),
           let s = try? decoder.decode(AgentQuotaSettings.self, from: sData) {
            settings = s
        }

        var defaultAcc = AgentQuotaAccount.defaultAntigravity()
        if !settings.customBinaryPath.isEmpty {
            defaultAcc.sourcePathOrCommand = settings.customBinaryPath
        }
        accounts = [defaultAcc]
        selectedAccountId = defaultAcc.id

        // Try loading legacy v1 snapshot if present
        struct LegacyV1Snapshot: Decodable {
            var descriptionText: String?
            var groups: [AgentQuotaGroup]
            var fetchedAtMs: Int64
        }
        if let cData = try? Data(contentsOf: legacyCacheURL),
           let legacy = try? decoder.decode(LegacyV1Snapshot.self, from: cData) {
            let migrated = AgentQuotaSnapshot(
                accountId: defaultAcc.id,
                providerName: defaultAcc.name,
                provider: .antigravity,
                descriptionText: legacy.descriptionText,
                groups: legacy.groups,
                fetchedAtMs: legacy.fetchedAtMs
            )
            snapshots[defaultAcc.id] = migrated
            lastFetchAt[defaultAcc.id] = migrated.fetchedAt
        }
    }

    private func persistState() {
        do {
            try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
            let state = PersistedStoreState(
                settings: settings,
                accounts: accounts,
                selectedAccountId: selectedAccountId,
                snapshots: snapshots
            )
            let data = try encoder.encode(state)
            try data.write(to: stateFileURL, options: .atomic)
        } catch {}
    }
}
