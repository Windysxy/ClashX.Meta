//
//  KiwiVmModels.swift
//  ClashX Meta (Personal Enhanced)
//
//  1:1 Swift port of ClashMetaForAndroid KiwiVmModels.kt
//

import Foundation

struct VpsAccountConfig: Codable, Identifiable, Equatable, Sendable {
    var id: String = UUID().uuidString
    var label: String
    var veid: String
    var apiKey: String

    func displayName(fallbackHostname: String? = nil) -> String {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLabel.isEmpty { return trimmedLabel }
        let trimmedHost = (fallbackHostname ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty { return trimmedHost }
        return "VEID \(veid)"
    }
}

struct VpsStatusSnapshot: Codable, Equatable, Sendable {
    var accountId: String
    var fetchedAtMs: Int64
    var isLive: Bool
    var vmType: String
    var hostname: String
    var nodeAlias: String
    var nodeLocation: String
    var plan: String
    var os: String
    var ipAddresses: [String]
    var usedBytes: Int64
    var totalBytes: Int64
    var multiplier: Double
    var nextResetEpochSec: Int64
    var planRamBytes: Int64
    var memAvailableBytes: Int64?
    var planSwapBytes: Int64
    var swapTotalBytes: Int64?
    var swapAvailableBytes: Int64?
    var planDiskBytes: Int64
    var usedDiskBytes: Int64?
    var diskQuotaBytes: Int64?
    var veStatus: String?
    var loadAverage: String?
    var sshPort: Int?
    var isCpuThrottled: Bool
    var isDiskThrottled: Bool
    var suspended: Bool
    var policyViolation: Bool
    var nullroutedIps: [String]
    var totalAbusePoints: Int
    var maxAbusePoints: Int

    var remainingBytes: Int64 {
        max(0, totalBytes - usedBytes)
    }

    var usagePercent: Double {
        guard totalBytes > 0 else { return 0.0 }
        return min(100.0, max(0.0, Double(usedBytes) * 100.0 / Double(totalBytes)))
    }

    var effectiveDiskTotalBytes: Int64 {
        if let q = diskQuotaBytes, q > 0 { return q }
        return planDiskBytes
    }

    var memUsedBytes: Int64? {
        guard let avail = memAvailableBytes, planRamBytes > 0 else { return nil }
        return max(0, planRamBytes - avail)
    }

    var swapUsedBytes: Int64? {
        let total: Int64
        if let st = swapTotalBytes, st > 0 {
            total = st
        } else if planSwapBytes > 0 {
            total = planSwapBytes
        } else {
            return nil
        }
        guard let avail = swapAvailableBytes else { return nil }
        return max(0, total - avail)
    }

    var hasAnyAlert: Bool {
        suspended || policyViolation || !nullroutedIps.isEmpty || isCpuThrottled || isDiskThrottled
    }

    func resetCountdownText(now: Date = Date()) -> String {
        guard nextResetEpochSec > 0 else { return "未知" }
        let resetDate = Date(timeIntervalSince1970: TimeInterval(nextResetEpochSec))
        let diff = Int(resetDate.timeIntervalSince(now))
        if diff <= 0 { return "即将重置" }
        let days = diff / 86400
        let hours = (diff % 86400) / 3600
        if days > 0 {
            return "\(days) 天 \(hours) 小时后重置"
        }
        let mins = (diff % 3600) / 60
        return "\(hours) 小时 \(mins) 分钟后重置"
    }
}

struct VpsUsagePoint: Codable, Identifiable, Equatable, Sendable {
    var id: Int64 { timestampSec }
    var timestampSec: Int64
    var cpuUsage: Int
    var networkInBytes: Int64
    var networkOutBytes: Int64
    var diskReadBytes: Int64
    var diskWriteBytes: Int64

    var totalNetworkBytes: Int64 {
        networkInBytes + networkOutBytes
    }

    var date: Date {
        Date(timeIntervalSince1970: TimeInterval(timestampSec))
    }
}

enum VpsChartRange: String, CaseIterable, Identifiable, Sendable {
    case hours24 = "24 小时"
    case days7 = "7 天"
    case days30 = "30 天"

    var id: String { rawValue }

    var durationSec: Int64 {
        switch self {
        case .hours24: return 24 * 3600
        case .days7: return 7 * 86400
        case .days30: return 30 * 86400
        }
    }

    var bucketSec: Int64 {
        switch self {
        case .hours24: return 3600 // 1h buckets
        case .days7: return 6 * 3600 // 6h buckets
        case .days30: return 86400 // 1d buckets
        }
    }
}

struct VpsChartBucket: Identifiable, Equatable, Sendable {
    var id: Int64 { bucketStartSec }
    var bucketStartSec: Int64
    var networkInBytes: Int64
    var networkOutBytes: Int64
    var avgCpu: Double

    var totalBytes: Int64 { networkInBytes + networkOutBytes }
    var date: Date { Date(timeIntervalSince1970: TimeInterval(bucketStartSec)) }
}

struct VpsCachePayload: Codable, Sendable {
    var snapshots: [String: VpsStatusSnapshot] = [:]
    var usagePoints: [String: [VpsUsagePoint]] = [:]
    var selectedAccountId: String?
}
