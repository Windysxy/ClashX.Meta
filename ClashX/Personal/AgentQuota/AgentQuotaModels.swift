//
//  AgentQuotaModels.swift
//  ClashX Meta (Personal Enhanced)
//
//  Extensible multi-agent quota models & parsers supporting:
//  1) Official `agy usage --json` (Antigravity CLI)
//  2) Universal Agent Quota JSON v1 via custom CLI/script (`custom_command`)
//  3) Passive local JSON file ingestion (`json_file`) — zero network/subprocess overhead
//

import Foundation

enum AgentQuotaProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case antigravity = "antigravity"
    case customCommand = "custom_command"
    case jsonFile = "json_file"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .antigravity:
            return "Antigravity CLI"
        case .customCommand:
            return "自定义脚本 / CLI"
        case .jsonFile:
            return "本地 JSON 文件"
        }
    }

    var shortBadge: String {
        switch self {
        case .antigravity:
            return "官方 CLI"
        case .customCommand:
            return "脚本接入"
        case .jsonFile:
            return "文件接入"
        }
    }

    var iconName: String {
        switch self {
        case .antigravity:
            return "sparkles"
        case .customCommand:
            return "terminal"
        case .jsonFile:
            return "doc.text"
        }
    }

    var channelHint: String {
        switch self {
        case .antigravity:
            return "调用本机官方 agy usage --json（绝不接触 OAuth 凭据）"
        case .customCommand:
            return "执行自定义本地脚本/CLI，读取其标准输出的通用 JSON v1"
        case .jsonFile:
            return "被动读取外部工具/Hook 写入的本地通用 JSON v1 文件（零主动请求）"
        }
    }
}

struct AgentQuotaAccount: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var providerKind: AgentQuotaProviderKind
    var enabled: Bool
    /// For `.antigravity`: optional custom `agy` binary path (empty = auto-discover).
    /// For `.customCommand`: shell command or executable script path outputting universal JSON v1.
    /// For `.jsonFile`: path to local JSON file (supports `~`).
    var sourcePathOrCommand: String

    static func defaultAntigravity() -> AgentQuotaAccount {
        AgentQuotaAccount(
            id: "antigravity-default",
            name: "Antigravity",
            providerKind: .antigravity,
            enabled: true,
            sourcePathOrCommand: ""
        )
    }
}

enum AgentQuotaRefreshMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case smartHybrid = "smart_hybrid"
    case eventAndManualOnly = "event_manual_only"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .smartHybrid:
            return "亮屏低频 + 事件联动（推荐）"
        case .eventAndManualOnly:
            return "仅事件与手动（零定时）"
        }
    }
}

enum AgentWidgetDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case selectedAgentDetail = "selected_detail"
    case multiAgentOverview = "multi_overview"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .selectedAgentDetail:
            return "单 Agent 详情（当前选中）"
        case .multiAgentOverview:
            return "多 Agent 汇总总览"
        }
    }
}

struct AgentQuotaSettings: Codable, Equatable, Sendable {
    var enabled: Bool = true
    var refreshMode: AgentQuotaRefreshMode = .smartHybrid
    var intervalMinutes: Int = 30
    var hookDebounceMinutes: Int = 8
    var widgetDisplayMode: AgentWidgetDisplayMode = .selectedAgentDetail
    var customBinaryPath: String = ""

    static let allowedIntervals: [Int] = [15, 30, 60]
    static let defaultSettings = AgentQuotaSettings()

    enum CodingKeys: String, CodingKey {
        case enabled, refreshMode, intervalMinutes, hookDebounceMinutes, widgetDisplayMode, customBinaryPath
    }

    init(
        enabled: Bool = true,
        refreshMode: AgentQuotaRefreshMode = .smartHybrid,
        intervalMinutes: Int = 30,
        hookDebounceMinutes: Int = 8,
        widgetDisplayMode: AgentWidgetDisplayMode = .selectedAgentDetail,
        customBinaryPath: String = ""
    ) {
        self.enabled = enabled
        self.refreshMode = refreshMode
        self.intervalMinutes = intervalMinutes
        self.hookDebounceMinutes = hookDebounceMinutes
        self.widgetDisplayMode = widgetDisplayMode
        self.customBinaryPath = customBinaryPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        refreshMode = try c.decodeIfPresent(AgentQuotaRefreshMode.self, forKey: .refreshMode) ?? .smartHybrid
        intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? 30
        hookDebounceMinutes = try c.decodeIfPresent(Int.self, forKey: .hookDebounceMinutes) ?? 8
        widgetDisplayMode = try c.decodeIfPresent(AgentWidgetDisplayMode.self, forKey: .widgetDisplayMode) ?? .selectedAgentDetail
        customBinaryPath = try c.decodeIfPresent(String.self, forKey: .customBinaryPath) ?? ""
    }
}

struct AgentQuotaBucket: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var window: String
    var remainingFraction: Double
    var resetTime: Date?
    var descriptionText: String?

    var remainingPercent: Double {
        min(100.0, max(0.0, remainingFraction * 100.0))
    }

    var remainingPercentInt: Int {
        Int(remainingPercent.rounded())
    }

    var isFiveHourWindow: Bool {
        let lower = window.lowercased()
        return lower == "5h" || id.lowercased().contains("5h")
    }

    var isWeeklyWindow: Bool {
        let lower = window.lowercased()
        return lower == "weekly" || id.lowercased().contains("weekly")
    }

    var shortWindowTitle: String {
        let lower = window.lowercased()
        if isFiveHourWindow { return "5 小时" }
        if isWeeklyWindow { return "周额度" }
        if lower == "daily" || lower == "24h" { return "日额度" }
        if lower == "monthly" || lower == "30d" { return "月额度" }
        return window.isEmpty ? name : window
    }

    func resetCountdownText(now: Date = Date(), compact: Bool = false) -> String {
        guard let reset = resetTime else {
            if remainingFraction >= 0.999 {
                return compact ? "满额" : "满额未使用"
            }
            return "-"
        }
        let delta = Int(reset.timeIntervalSince(now))
        if delta <= 0 {
            return compact ? "已重置" : "即将重置"
        }
        let days = delta / 86400
        let hours = (delta % 86400) / 3600
        let minutes = (delta % 3600) / 60
        if days > 0 {
            return compact ? "\(days)d \(hours)h" : "\(days) 天 \(hours) 小时后重置"
        }
        if hours > 0 {
            return compact ? "\(hours)h \(minutes)m" : "\(hours) 小时 \(minutes) 分后重置"
        }
        let shownMinutes = max(1, minutes)
        return compact ? "\(shownMinutes)m" : "\(shownMinutes) 分钟后重置"
    }
}

struct AgentQuotaGroup: Codable, Identifiable, Equatable, Sendable {
    var id: String { name }
    var name: String
    var descriptionText: String?
    var buckets: [AgentQuotaBucket]

    var shortName: String {
        let lower = name.lowercased()
        if lower.contains("gemini") { return "Gemini" }
        if lower.contains("claude") && lower.contains("gpt") { return "Claude & GPT" }
        if lower.contains("claude") { return "Claude" }
        if lower.contains("codex") { return "Codex" }
        return name
    }

    var fiveHourBucket: AgentQuotaBucket? {
        buckets.first(where: { $0.isFiveHourWindow })
    }

    var weeklyBucket: AgentQuotaBucket? {
        buckets.first(where: { $0.isWeeklyWindow })
    }

    var primaryBucket: AgentQuotaBucket? {
        fiveHourBucket ?? buckets.first
    }

    var secondaryBucket: AgentQuotaBucket? {
        if let w = weeklyBucket, w.id != primaryBucket?.id { return w }
        return buckets.first(where: { $0.id != primaryBucket?.id })
    }

    var lowestRemainingPercent: Double {
        buckets.map(\.remainingPercent).min() ?? 100.0
    }
}

struct AgentQuotaSnapshot: Codable, Equatable, Sendable {
    var accountId: String
    var providerName: String
    var provider: AgentQuotaProviderKind
    var descriptionText: String?
    var groups: [AgentQuotaGroup]
    var fetchedAtMs: Int64

    var fetchedAt: Date {
        Date(timeIntervalSince1970: TimeInterval(fetchedAtMs) / 1000.0)
    }

    var lowestRemainingPercent: Double {
        groups.map(\.lowestRemainingPercent).min() ?? 100.0
    }

    var primarySummaryBucket: AgentQuotaBucket? {
        groups.compactMap(\.fiveHourBucket).min(by: { $0.remainingPercent < $1.remainingPercent })
            ?? groups.compactMap(\.primaryBucket).min(by: { $0.remainingPercent < $1.remainingPercent })
    }

    var secondarySummaryBucket: AgentQuotaBucket? {
        groups.compactMap(\.weeklyBucket).min(by: { $0.remainingPercent < $1.remainingPercent })
            ?? groups.compactMap(\.secondaryBucket).min(by: { $0.remainingPercent < $1.remainingPercent })
    }
}

// MARK: - Universal + Antigravity JSON Parser

enum AntigravityUsageParser {
    static let universalSchemaExampleJSON = """
    {
      "schema_version": 1,
      "provider_name": "Claude Code",
      "description": "可选说明文字",
      "groups": [
        {
          "name": "Claude Pro",
          "description": "Opus / Sonnet",
          "buckets": [
            {
              "id": "5h",
              "name": "5 小时窗口",
              "window": "5h",
              "remaining_fraction": 0.84,
              "reset_time": "2026-12-07T06:00:00Z"
            },
            {
              "id": "weekly",
              "name": "周额度",
              "window": "weekly",
              "remaining_fraction": 0.92,
              "reset_time": "2026-12-13T00:00:00Z"
            }
          ]
        }
      ]
    }
    """

    private struct RawRoot: Decodable {
        let schema_version: Int?
        let provider_name: String?
        let status: String?
        let error: String?
        let description: String?
        let groups: [RawGroup]?
        let command: RawCommand?
    }

    private struct RawCommand: Decodable {
        let name: String?
        let data: RawData?
    }

    private struct RawData: Decodable {
        let description: String?
        let groups: [RawGroup]?
    }

    private struct RawGroup: Decodable {
        let name: String?
        let description: String?
        let buckets: [RawBucket]?
    }

    private struct RawBucket: Decodable {
        let id: String?
        let name: String?
        let description: String?
        let window: String?
        let remaining_fraction: Double?
        let remaining_percent: Double?
        let reset_time: String?
    }

    enum ParseError: LocalizedError, Equatable {
        case invalidJson
        case nonSuccessStatus(String)
        case emptyGroups

        var errorDescription: String? {
            switch self {
            case .invalidJson:
                return "输出内容无法解析为合法 JSON"
            case .nonSuccessStatus(let msg):
                return "额度查询返回异常状态：\(msg)"
            case .emptyGroups:
                return "JSON 中未包含任何有效的额度分组（groups）"
            }
        }
    }

    /// Parses either official `agy usage --json` output OR the Universal Agent Quota JSON v1 schema.
    static func parse(
        data: Data,
        accountId: String = "antigravity-default",
        providerName: String = "Antigravity",
        providerKind: AgentQuotaProviderKind = .antigravity,
        now: Date = Date()
    ) throws -> AgentQuotaSnapshot {
        let trimmedData = extractJsonObjectData(from: data) ?? data
        guard let root = try? JSONDecoder().decode(RawRoot.self, from: trimmedData) else {
            throw ParseError.invalidJson
        }
        if let status = root.status, status.uppercased() != "SUCCESS" {
            throw ParseError.nonSuccessStatus(root.error ?? status)
        }

        // Accept either official `command.data.groups` OR top-level `groups` (Universal JSON v1)
        let rawGroups = root.command?.data?.groups ?? root.groups
        guard let rawGroups, !rawGroups.isEmpty else {
            throw ParseError.emptyGroups
        }

        let groups: [AgentQuotaGroup] = rawGroups.compactMap { g in
            guard let name = g.name, !name.isEmpty else { return nil }
            let buckets: [AgentQuotaBucket] = (g.buckets ?? []).compactMap { b in
                let id = b.id ?? "\(name)-\(b.window ?? b.name ?? UUID().uuidString)"
                let fraction: Double = {
                    if let f = b.remaining_fraction { return f }
                    if let p = b.remaining_percent { return p / 100.0 }
                    return 1.0
                }()
                let reset = parseResetDate(b.reset_time)
                return AgentQuotaBucket(
                    id: id,
                    name: b.name ?? (b.window ?? id),
                    window: b.window ?? "",
                    remainingFraction: min(1.0, max(0.0, fraction)),
                    resetTime: reset,
                    descriptionText: b.description
                )
            }
            guard !buckets.isEmpty else { return nil }
            return AgentQuotaGroup(
                name: name,
                descriptionText: g.description,
                buckets: buckets
            )
        }

        guard !groups.isEmpty else {
            throw ParseError.emptyGroups
        }

        let resolvedProviderName: String = {
            if let explicit = root.provider_name?.trimmingCharacters(in: .whitespacesAndNewlines),
               !explicit.isEmpty,
               providerKind != .antigravity {
                return explicit
            }
            return providerName
        }()

        return AgentQuotaSnapshot(
            accountId: accountId,
            providerName: resolvedProviderName,
            provider: providerKind,
            descriptionText: root.command?.data?.description ?? root.description,
            groups: groups,
            fetchedAtMs: Int64(now.timeIntervalSince1970 * 1000.0)
        )
    }

    private static func parseResetDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]

        guard let parsed = withFrac.date(from: raw) ?? plain.date(from: raw) else {
            return nil
        }
        // Treat Unix epoch (1970-01-01T00:00:00Z) as "no active window / unused 100%"
        if parsed.timeIntervalSince1970 <= 86400 {
            return nil
        }
        return parsed
    }

    private static func extractJsonObjectData(from data: Data) -> Data? {
        guard let str = String(data: data, encoding: .utf8) else { return nil }
        guard let start = str.firstIndex(of: "{"),
              let end = str.lastIndex(of: "}"),
              start < end else { return nil }
        return String(str[start...end]).data(using: .utf8)
    }
}
