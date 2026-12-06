//
//  TrafficStatsModels.swift
//  ClashX Meta (Personal Enhanced)
//

import Foundation

enum TrafficStatsPeriod: String, CaseIterable, Identifiable, Sendable {
    case today = "今日"
    case month = "本月"
    case year = "今年"
    case all = "全部"

    var id: String { rawValue }
}

enum TrafficDomainViewMode: String, CaseIterable, Identifiable, Sendable {
    case rootDomain = "主域名汇总"
    case fullHost = "完整域名"

    var id: String { rawValue }
}

struct TrafficSessionRecord: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var startedAt: Date
    var endedAt: Date
    var active: Bool
    var profileName: String
    var proxyUpload: Int64
    var proxyDownload: Int64
    var directUpload: Int64
    var directDownload: Int64

    var proxyTotal: Int64 { proxyUpload + proxyDownload }
    var directTotal: Int64 { directUpload + directDownload }
    var grandTotal: Int64 { proxyTotal + directTotal }
    var proxyRatio: Double {
        guard grandTotal > 0 else { return 0 }
        return Double(proxyTotal) / Double(grandTotal)
    }
}

struct AppTrafficBucket: Codable, Identifiable, Equatable, Sendable {
    var id: String { appKey }
    var appKey: String
    var appLabel: String
    var upload: Int64
    var download: Int64

    var total: Int64 { upload + download }
}

struct DomainTrafficBucket: Codable, Identifiable, Equatable, Sendable {
    var id: String { host }
    var host: String
    var rule: String
    var node: String
    var upload: Int64
    var download: Int64

    var total: Int64 { upload + download }
}

struct DomainTrafficSummary: Identifiable, Equatable, Sendable {
    var id: String { displayHost }
    var displayHost: String
    var hostCount: Int
    var rule: String
    var node: String
    var upload: Int64
    var download: Int64

    var total: Int64 { upload + download }
}

struct TrafficStatsDatabase: Codable, Sendable {
    var sessions: [TrafficSessionRecord] = []
    /// dateKey ("yyyy-MM-dd") -> appKey -> AppTrafficBucket
    var dailyAppTraffic: [String: [String: AppTrafficBucket]] = [:]
    /// dateKey ("yyyy-MM-dd") -> appKey -> host -> DomainTrafficBucket
    var dailyAppDomainTraffic: [String: [String: [String: DomainTrafficBucket]]] = [:]
    /// sessionId -> appKey -> AppTrafficBucket
    var sessionAppTraffic: [String: [String: AppTrafficBucket]] = [:]
    /// sessionId -> appKey -> host -> DomainTrafficBucket
    var sessionAppDomainTraffic: [String: [String: [String: DomainTrafficBucket]]] = [:]
}

enum PersonalByteFormatter {
    static func formatBytes(_ bytes: Int64) -> String {
        let b = max(0, bytes)
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(b)
        var idx = 0
        while value >= 1024.0 && idx < units.count - 1 {
            value /= 1024.0
            idx += 1
        }
        if idx == 0 {
            return "\(b) B"
        }
        if value >= 100 {
            return String(format: "%.1f %@", value, units[idx])
        }
        return String(format: "%.2f %@", value, units[idx])
    }

    static func formatSpeed(_ bytesPerSec: Int64) -> String {
        "\(formatBytes(bytesPerSec))/s"
    }
}
