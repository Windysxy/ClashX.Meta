//
//  AgentQuotaStore.swift
//  ClashX Meta (Personal Enhanced)
//
//  Smart, anti-abuse-friendly scheduler for Antigravity CLI quota monitoring:
//  - Calls only the official local `agy usage --json` binary (never touches OAuth tokens)
//  - Pauses completely while Mac is asleep, display is off, or screen is locked (0 requests overnight)
//  - Base periodic interval (default 30 min) with ±15% random jitter to avoid mechanical clockwork polling
//  - Reset-time catchup: gently refreshes shortly after a cached 5h / weekly reset_time passes
//  - Optional `agy` Stop hook integration: watches a lightweight trigger file with configurable debounce
//  - Single-flight lock, 60s manual refresh debounce, and exponential backoff (15m -> 30m -> 60m) on failure
//

import AppKit
import Combine
import Foundation

@MainActor
final class AgentQuotaStore: ObservableObject {
    static let shared = AgentQuotaStore()

    static let viewAppearTtlSec: TimeInterval = 15 * 60       // 15 min TTL when opening dashboard tab
    static let manualDebounceSec: TimeInterval = 60           // 60 sec debounce on manual refresh button
    static let jitterRange: ClosedRange<Double> = 0.85...1.15 // ±15% jitter
    static let backoffStepsSec: [TimeInterval] = [15 * 60, 30 * 60, 60 * 60]

    @Published var settings: AgentQuotaSettings = .defaultSettings {
        didSet {
            guard !isLoadingFromDisk else { return }
            persistSettings()
            recomputeNextScheduledRefresh()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        }
    }

    @Published private(set) var currentSnapshot: AgentQuotaSnapshot?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isScreenActive = true
    @Published private(set) var nextScheduledRefreshAt: Date?
    @Published private(set) var backoffUntil: Date?
    @Published private(set) var isStopHookInstalled = false
    @Published var statusNotice: String?
    @Published var errorMessage: String?

    private var isLoadingFromDisk = false
    private var lastFetchAt: Date?
    private var lastManualRefreshAt: Date?
    private var consecutiveFailures = 0
    private var lastProcessedTriggerMtime: Date?
    private var handledResetTimestamps: Set<Int64> = []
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

    private var storeDir: URL {
        URL(fileURLWithPath: kConfigFolderPath, isDirectory: true)
            .appendingPathComponent("personal", isDirectory: true)
    }

    private var settingsFileURL: URL { storeDir.appendingPathComponent("agent_quota_settings.json") }
    private var cacheFileURL: URL { storeDir.appendingPathComponent("agent_quota_cache.json") }
    private var triggerFileURL: URL { storeDir.appendingPathComponent("agent_quota_trigger") }

    var resolvedBinaryPath: String? {
        AntigravityCliRunner.resolveBinaryPath(customPath: settings.customBinaryPath)
    }

    var manualCooldownRemainingSec: Int {
        guard let last = lastManualRefreshAt else { return 0 }
        let rem = Self.manualDebounceSec - Date().timeIntervalSince(last)
        return max(0, Int(ceil(rem)))
    }

    private init() {
        loadFromDisk()
        refreshStopHookState()
        // Record existing trigger mtime so we don't fire immediately on stale files from previous boots
        lastProcessedTriggerMtime = currentTriggerMtime()
    }

    // MARK: - Lifecycle & Smart Scheduler

    func startSmartMonitoring() {
        guard schedulerTask == nil else { return }
        installActivityObservers()
        recomputeNextScheduledRefresh()

        schedulerTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            // Gentle launch settle delay (20s) before checking whether initial fetch is needed
            try? await clock.sleep(for: .seconds(20))
            while !Task.isCancelled {
                await self?.tickScheduler()
                // Lightweight 30s local check — never makes network calls unless due & awake
                try? await clock.sleep(for: .seconds(30))
            }
        }
    }

    func stopSmartMonitoring() {
        schedulerTask?.cancel()
        schedulerTask = nil
        removeActivityObservers()
    }

    func refreshOnViewAppear() async {
        refreshStopHookState()
        guard settings.enabled, isScreenActive, !isRefreshing else { return }
        let now = Date()
        if let until = backoffUntil, until > now { return }
        if let last = lastFetchAt, now.timeIntervalSince(last) < Self.viewAppearTtlSec {
            return
        }
        await performFetch(reason: "打开页面自动刷新")
    }

    func refreshManually() async {
        refreshStopHookState()
        guard !isRefreshing else { return }
        let now = Date()
        if let lastManual = lastManualRefreshAt {
            let elapsed = now.timeIntervalSince(lastManual)
            if elapsed < Self.manualDebounceSec {
                let wait = Int(ceil(Self.manualDebounceSec - elapsed))
                statusNotice = "为保护账号安全，手动刷新冷却中（还需 \(wait) 秒）"
                return
            }
        }
        lastManualRefreshAt = now
        // Manual refresh explicitly clears prior backoff
        backoffUntil = nil
        await performFetch(reason: "手动刷新")
    }

    func toggleStopHook(_ enable: Bool) {
        do {
            try AntigravityHookManager.setInstalled(enable)
            refreshStopHookState()
            statusNotice = enable
                ? "已启用 Antigravity Stop Hook 联动（对话结束仅写轻量标记，不阻塞、带 \(settings.hookDebounceMinutes) 分钟防抖）"
                : "已关闭 Antigravity Stop Hook 联动"
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshStopHookState() {
        isStopHookInstalled = AntigravityHookManager.isInstalled()
    }

    // MARK: - Internal Tick Logic

    private func tickScheduler() async {
        guard settings.enabled, isScreenActive, !isRefreshing else { return }
        let now = Date()

        if let until = backoffUntil, until > now {
            return
        }

        // 1) Check optional Stop Hook trigger file (with debounce + short natural pause)
        if let mtime = currentTriggerMtime() {
            let isNewTrigger = lastProcessedTriggerMtime.map { mtime > $0 } ?? true
            if isNewTrigger {
                let debounceSec = TimeInterval(max(5, settings.hookDebounceMinutes) * 60)
                let sinceLastFetch = lastFetchAt.map { now.timeIntervalSince($0) } ?? .infinity
                if sinceLastFetch >= debounceSec {
                    lastProcessedTriggerMtime = mtime
                    // Natural randomized pause (3~8s) after turn ends
                    let pauseSec = UInt64(Int.random(in: 3...8))
                    try? await Task.sleep(nanoseconds: pauseSec * 1_000_000_000)
                    guard isScreenActive, !isRefreshing else { return }
                    await performFetch(reason: "对话结束联动刷新")
                    return
                } else {
                    // Mark consumed if it happened inside cooldown window
                    lastProcessedTriggerMtime = mtime
                }
            }
        }

        // 2) Check reset-time catchup (when a cached 5h/weekly reset_time just elapsed)
        if let snap = currentSnapshot {
            for group in snap.groups {
                for bucket in group.buckets {
                    guard let reset = bucket.resetTime else { continue }
                    let resetMs = Int64(reset.timeIntervalSince1970 * 1000.0)
                    // Reset happened after our last fetch, and at least 15s ago so backend has rolled over
                    if resetMs > snap.fetchedAtMs,
                       now.timeIntervalSince(reset) >= 15,
                       !handledResetTimestamps.contains(resetMs) {
                        handledResetTimestamps.insert(resetMs)
                        await performFetch(reason: "窗口重置自动补刷")
                        return
                    }
                }
            }
        }

        // 3) Smart hybrid low-frequency jittered periodic refresh (only while awake & unlocked)
        guard settings.refreshMode == .smartHybrid else {
            nextScheduledRefreshAt = nil
            return
        }

        if let scheduled = nextScheduledRefreshAt {
            if now >= scheduled {
                await performFetch(reason: "亮屏低频定时刷新")
            }
        } else {
            // No snapshot yet -> do a gentle initial fetch; otherwise schedule jittered next run
            if currentSnapshot == nil {
                await performFetch(reason: "首次获取额度")
            } else {
                recomputeNextScheduledRefresh()
            }
        }
    }

    private func performFetch(reason: String) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        statusNotice = nil
        errorMessage = nil
        defer { isRefreshing = false }

        do {
            let snapshot = try await AntigravityCliRunner.fetchUsage(
                customBinaryPath: settings.customBinaryPath,
                timeoutSeconds: 20
            )
            currentSnapshot = snapshot
            lastFetchAt = Date()
            consecutiveFailures = 0
            backoffUntil = nil
            errorMessage = nil
            statusNotice = "\(reason)成功"
            persistCache()
            recomputeNextScheduledRefresh()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        } catch {
            consecutiveFailures += 1
            let stepIndex = min(consecutiveFailures - 1, Self.backoffStepsSec.count - 1)
            let backoffDuration = Self.backoffStepsSec[stepIndex]
            backoffUntil = Date().addingTimeInterval(backoffDuration)
            let mins = Int(backoffDuration / 60)
            errorMessage = error.localizedDescription
            statusNotice = "已自动进入 \(mins) 分钟冷却退避（避免连续重试）"
            recomputeNextScheduledRefresh()
            WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
        }
    }

    private func recomputeNextScheduledRefresh() {
        guard settings.enabled, settings.refreshMode == .smartHybrid else {
            nextScheduledRefreshAt = nil
            return
        }
        let baseSec = TimeInterval(max(15, settings.intervalMinutes) * 60)
        let jitterFactor = Double.random(in: Self.jitterRange)
        let interval = baseSec * jitterFactor
        let anchor = lastFetchAt ?? Date()
        var candidate = anchor.addingTimeInterval(interval)
        let now = Date()
        if candidate <= now {
            // Spread out wake-up refresh by 15~45s so we never fire instantly on unlock
            candidate = now.addingTimeInterval(Double.random(in: 15...45))
        }
        if let until = backoffUntil, until > candidate {
            candidate = until
        }
        nextScheduledRefreshAt = candidate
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
                Task { @MainActor in
                    self?.isScreenActive = false
                }
            }
            workspaceObservers.append(obs)
        }

        let resumeEvents: [NSNotification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
        ]
        for name in resumeEvents {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.handleScreenBecameActive()
                }
            }
            workspaceObservers.append(obs)
        }

        let lockObs = distCenter.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isScreenActive = false
            }
        }
        let unlockObs = distCenter.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleScreenBecameActive()
            }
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
        // If a scheduled refresh was missed while asleep/locked, add a gentle randomized wake delay
        if let scheduled = nextScheduledRefreshAt, scheduled <= Date() {
            nextScheduledRefreshAt = Date().addingTimeInterval(Double.random(in: 20...50))
        }
    }

    // MARK: - Persistence & Trigger File

    private func currentTriggerMtime() -> Date? {
        guard let attrs = try? fm.attributesOfItem(atPath: triggerFileURL.path),
              let mtime = attrs[.modificationDate] as? Date else {
            return nil
        }
        return mtime
    }

    private func loadFromDisk() {
        isLoadingFromDisk = true
        defer { isLoadingFromDisk = false }

        if let data = try? Data(contentsOf: settingsFileURL),
           let decoded = try? decoder.decode(AgentQuotaSettings.self, from: data) {
            settings = decoded
        }

        if let data = try? Data(contentsOf: cacheFileURL),
           let decoded = try? decoder.decode(AgentQuotaSnapshot.self, from: data) {
            currentSnapshot = decoded
            lastFetchAt = decoded.fetchedAt
        }
    }

    private func persistSettings() {
        do {
            try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
            let data = try encoder.encode(settings)
            try data.write(to: settingsFileURL, options: .atomic)
        } catch {}
    }

    private func persistCache() {
        guard let currentSnapshot else { return }
        do {
            try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
            let data = try encoder.encode(currentSnapshot)
            try data.write(to: cacheFileURL, options: .atomic)
        } catch {}
    }
}
