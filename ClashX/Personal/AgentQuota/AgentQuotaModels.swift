//
//  AgentQuotaModels.swift
//  ClashX Meta (Personal Enhanced)
//
//  Data models & official `agy usage --json` parser for Agent Quota monitoring.
//  Abstracted by provider kind so additional Agent platforms can be added cleanly.
//

import Foundation

enum AgentQuotaProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case antigravity = "antigravity"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .antigravity:
            return "Antigravity"
        }
    }

    var subtitle: String {
        switch self {
        case .antigravity:
            return "官方 agy usage --json"
        }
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

struct AgentQuotaSettings: Codable, Equatable, Sendable {
    var enabled: Bool = true
    var refreshMode: AgentQuotaRefreshMode = .smartHybrid
    var intervalMinutes: Int = 30
    var hookDebounceMinutes: Int = 8
    var customBinaryPath: String = ""

    static let allowedIntervals: [Int] = [15, 30, 60]
    static let defaultSettings = AgentQuotaSettings()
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
        if isFiveHourWindow { return "5 小时" }
        if isWeeklyWindow { return "周额度" }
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
        return name
    }

    var fiveHourBucket: AgentQuotaBucket? {
        buckets.first(where: { $0.isFiveHourWindow })
    }

    var weeklyBucket: AgentQuotaBucket? {
        buckets.first(where: { $0.isWeeklyWindow })
    }

    var lowestRemainingPercent: Double {
        buckets.map(\.remainingPercent).min() ?? 100.0
    }
}

struct AgentQuotaSnapshot: Codable, Equatable, Sendable {
    var provider: AgentQuotaProviderKind
    var descriptionText: String?
    var groups: [AgentQuotaGroup]
    var fetchedAtMs: Int64

    var fetchedAt: Date {
        Date(timeIntervalSince1970: TimeInterval(fetchedAtMs) / 1000.0)
    }

    var nextResetDate: Date? {
        groups
            .flatMap(\.buckets)
            .compactMap(\.resetTime)
            .sorted()
            .first
    }

    func soonestFutureReset(now: Date = Date()) -> (group: String, bucket: AgentQuotaBucket)? {
        var best: (group: String, bucket: AgentQuotaBucket, reset: Date)?
        for g in groups {
            for b in g.buckets {
                guard let rt = b.resetTime, rt > now else { continue }
                if let cur = best {
                    if rt < cur.reset { best = (g.shortName, b, rt) }
                } else {
                    best = (g.shortName, b, rt)
                }
            }
        }
        return best.map { ($0.group, $0.bucket) }
    }
}

// MARK: - Official `agy usage --json` Parser

enum AntigravityUsageParser {
    private struct RawRoot: Decodable {
        let status: String?
        let error: String?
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
        let reset_time: String?
    }

    enum ParseError: LocalizedError, Equatable {
        case invalidJson
        case nonSuccessStatus(String)
        case emptyGroups

        var errorDescription: String? {
            switch self {
            case .invalidJson:
                return "agy usage 输出格式无法解析为 JSON"
            case .nonSuccessStatus(let msg):
                return "agy usage 返回异常状态：\(msg)"
            case .emptyGroups:
                return "agy usage 未返回任何模型额度分组"
            }
        }
    }

    static func parse(data: Data, now: Date = Date()) throws -> AgentQuotaSnapshot {
        // Trim any accidental leading/trailing non-JSON lines if CLI emitted notices
        let trimmedData = extractJsonObjectData(from: data) ?? data
        guard let root = try? JSONDecoder().decode(RawRoot.self, from: trimmedData) else {
            throw ParseError.invalidJson
        }
        if let status = root.status, status.uppercased() != "SUCCESS" {
            throw ParseError.nonSuccessStatus(root.error ?? status)
        }
        guard let rawGroups = root.command?.data?.groups, !rawGroups.isEmpty else {
            throw ParseError.emptyGroups
        }

        let groups: [AgentQuotaGroup] = rawGroups.compactMap { g in
            guard let name = g.name, !name.isEmpty else { return nil }
            let buckets: [AgentQuotaBucket] = (g.buckets ?? []).compactMap { b in
                let id = b.id ?? "\(name)-\(b.window ?? b.name ?? UUID().uuidString)"
                let fraction = b.remaining_fraction ?? 1.0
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

        return AgentQuotaSnapshot(
            provider: .antigravity,
            descriptionText: root.command?.data?.description,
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
