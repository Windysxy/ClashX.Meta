//
//  KiwiVmClient.swift
//  ClashX Meta (Personal Enhanced)
//
//  1:1 Swift port of ClashMetaForAndroid KiwiVmClient.kt
//  BandwagonHost KiwiVM REST API v1 client (https://api.64clouds.com/v1)
//

import Foundation

enum KiwiVmError: LocalizedError {
    case invalidResponse
    case httpStatus(Int, String)
    case apiError(Int, String)

    var isRateLimit: Bool {
        switch self {
        case let .httpStatus(code, snippet):
            if code == 429 || code == 503 { return true }
            let low = snippet.lowercased()
            return low.contains("rate") || low.contains("limit") || low.contains("too many")
        case let .apiError(_, message):
            let low = message.lowercased()
            return low.contains("rate") || low.contains("limit") || low.contains("too many") || low.contains("throttle")
        case .invalidResponse:
            return false
        }
    }

    var isAuthOrClientError: Bool {
        switch self {
        case let .httpStatus(code, _):
            return code == 400 || code == 401 || code == 403
        case let .apiError(code, _):
            return code != 0
        case .invalidResponse:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "KiwiVM 返回数据格式异常"
        case let .httpStatus(code, snippet):
            return snippet.isEmpty ? "HTTP \(code)" : "HTTP \(code): \(snippet)"
        case let .apiError(code, message):
            return message.isEmpty ? "KiwiVM API 错误 (\(code))" : "KiwiVM API 错误 (\(code)): \(message)"
        }
    }
}

enum KiwiVmClient {
    private static let apiBase = "https://api.64clouds.com/v1"

    static func fetchServiceInfo(account: VpsAccountConfig) async throws -> VpsStatusSnapshot {
        let json = try await postApi(endpoint: "getServiceInfo", account: account, timeout: 12)
        return parseServiceInfo(accountId: account.id, json: json, isLive: false)
    }

    static func fetchLiveServiceInfo(account: VpsAccountConfig) async throws -> VpsStatusSnapshot {
        let json = try await postApi(endpoint: "getLiveServiceInfo", account: account, timeout: 22)
        return parseServiceInfo(accountId: account.id, json: json, isLive: true)
    }

    static func fetchRawUsageStats(account: VpsAccountConfig) async throws -> [VpsUsagePoint] {
        let json = try await postApi(endpoint: "getRawUsageStats", account: account, timeout: 22)
        return parseRawUsageStats(json: json)
    }

    private static func postApi(
        endpoint: String,
        account: VpsAccountConfig,
        timeout: TimeInterval
    ) async throws -> [String: Any] {
        guard let url = URL(string: "\(apiBase)/\(endpoint)") else {
            throw KiwiVmError.invalidResponse
        }

        let veid = urlFormEncode(account.veid.trimmingCharacters(in: .whitespacesAndNewlines))
        let apiKey = urlFormEncode(account.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        let bodyData = "veid=\(veid)&api_key=\(apiKey)".data(using: .utf8)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ClashXMeta/VpsMonitor", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let snippet = String(data: data.prefix(180), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw KiwiVmError.httpStatus(http.statusCode, snippet)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw KiwiVmError.invalidResponse
        }

        let errorCode = intValue(json["error"]) ?? -1
        if errorCode != 0 {
            let msg = stringValue(json["message"])
            throw KiwiVmError.apiError(errorCode, msg)
        }

        return json
    }

    // MARK: - Pure Parsers (Unit-Testable Offline)

    static func parseServiceInfo(
        accountId: String,
        json: [String: Any],
        isLive: Bool,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> VpsStatusSnapshot {
        let rawMult = doubleValue(json["monthly_data_multiplier"]) ?? 1.0
        let multiplier = (rawMult.isFinite && rawMult > 0) ? rawMult : 1.0

        let rawUsed = max(0, int64Value(json["data_counter"]) ?? 0)
        let rawTotal = max(0, int64Value(json["plan_monthly_data"]) ?? 0)
        let usedBytes = max(0, Int64((Double(rawUsed) * multiplier).rounded()))
        let totalBytes = max(0, Int64((Double(rawTotal) * multiplier).rounded()))

        let vmTypeRaw = stringValue(json["vm_type"]).lowercased()
        let planRamBytes = max(0, int64Value(json["plan_ram"]) ?? 0)
        let planSwapBytes = max(0, int64Value(json["plan_swap"]) ?? 0)
        let planDiskBytes = max(0, int64Value(json["plan_disk"]) ?? 0)

        var veStatus = nonEmptyString(json["ve_status"])
        var loadAverage = nonEmptyString(json["load_average"])
        let memAvailBytes = positiveInt64(json["mem_available_kb"]).map { $0 * 1024 }
        let swapTotalBytes = positiveInt64(json["swap_total_kb"]).map { $0 * 1024 }
        let swapAvailBytes = nonNegativeInt64(json["swap_available_kb"]).map { $0 * 1024 }
        var usedDiskBytes = nonNegativeInt64(json["ve_used_disk_space_b"])
        var diskQuotaBytes: Int64?
        if let gb = doubleValue(json["ve_disk_quota_gb"]), gb.isFinite, gb > 0 {
            diskQuotaBytes = Int64((gb * 1024.0 * 1024.0 * 1024.0).rounded())
        }

        // OpenVZ fallback
        if let vzStatus = json["vz_status"] as? [String: Any] {
            if veStatus == nil { veStatus = nonEmptyString(vzStatus["status"]) }
            if loadAverage == nil { loadAverage = nonEmptyString(vzStatus["load_average"]) }
        }
        if let vzQuota = json["vz_quota"] as? [String: Any] {
            if usedDiskBytes == nil {
                usedDiskBytes = nonNegativeInt64(vzQuota["occupied_kb"]).map { $0 * 1024 }
            }
            if diskQuotaBytes == nil {
                diskQuotaBytes = positiveInt64(vzQuota["softlimit_kb"]).map { $0 * 1024 }
            }
        }

        let liveHostname = stringValue(json["live_hostname"])
        let hostname = liveHostname.isEmpty ? stringValue(json["hostname"]) : liveHostname
        let sshPortVal = intValue(json["ssh_port"])
        let sshPort = (sshPortVal ?? 0) > 0 ? sshPortVal : nil

        let ipAddresses = parseStringArray(json["ip_addresses"])

        var nullroutedIps: [String] = []
        if let dict = json["ip_nullroutes"] as? [String: Any] {
            nullroutedIps = dict.keys
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .sorted()
        } else {
            nullroutedIps = parseStringArray(json["ip_nullroutes"])
        }

        return VpsStatusSnapshot(
            accountId: accountId,
            fetchedAtMs: nowMs,
            isLive: isLive,
            vmType: vmTypeRaw.isEmpty ? "kvm" : vmTypeRaw,
            hostname: hostname,
            nodeAlias: stringValue(json["node_alias"]),
            nodeLocation: stringValue(json["node_location"]),
            plan: stringValue(json["plan"]),
            os: stringValue(json["os"]),
            ipAddresses: ipAddresses,
            usedBytes: usedBytes,
            totalBytes: totalBytes,
            multiplier: multiplier,
            nextResetEpochSec: max(0, int64Value(json["data_next_reset"]) ?? 0),
            planRamBytes: planRamBytes,
            memAvailableBytes: memAvailBytes,
            planSwapBytes: planSwapBytes,
            swapTotalBytes: swapTotalBytes,
            swapAvailableBytes: swapAvailBytes,
            planDiskBytes: planDiskBytes,
            usedDiskBytes: usedDiskBytes,
            diskQuotaBytes: diskQuotaBytes,
            veStatus: veStatus,
            loadAverage: loadAverage,
            sshPort: sshPort,
            isCpuThrottled: flexibleBool(json["is_cpu_throttled"]),
            isDiskThrottled: flexibleBool(json["is_disk_throttled"]),
            suspended: flexibleBool(json["suspended"]),
            policyViolation: flexibleBool(json["policy_violation"]),
            nullroutedIps: nullroutedIps,
            totalAbusePoints: intValue(json["total_abuse_points"]) ?? 0,
            maxAbusePoints: intValue(json["max_abuse_points"]) ?? 0
        )
    }

    static func parseRawUsageStats(json: [String: Any]) -> [VpsUsagePoint] {
        guard let arr = json["data"] as? [[String: Any]] else { return [] }
        var points: [VpsUsagePoint] = []
        points.reserveCapacity(arr.count)
        for row in arr {
            guard let ts = int64Value(row["timestamp"]), ts > 0 else { continue }
            let cpu = min(100, max(0, intValue(row["cpu_usage"]) ?? 0))
            let netIn = max(0, int64Value(row["network_in_bytes"]) ?? 0)
            let netOut = max(0, int64Value(row["network_out_bytes"]) ?? 0)
            let diskRead = max(0, int64Value(row["disk_read_bytes"]) ?? 0)
            let diskWrite = max(0, int64Value(row["disk_write_bytes"]) ?? 0)
            points.append(
                VpsUsagePoint(
                    timestampSec: ts,
                    cpuUsage: cpu,
                    networkInBytes: netIn,
                    networkOutBytes: netOut,
                    diskReadBytes: diskRead,
                    diskWriteBytes: diskWrite
                )
            )
        }
        points.sort { $0.timestampSec < $1.timestampSec }
        return points
    }

    static func aggregateUsageBuckets(
        points: [VpsUsagePoint],
        range: VpsChartRange,
        nowSec: Int64 = Int64(Date().timeIntervalSince1970)
    ) -> [VpsChartBucket] {
        let cutoff = nowSec - range.durationSec
        let filtered = points.filter { $0.timestampSec >= cutoff }
        guard !filtered.isEmpty else { return [] }

        let bucketSize = range.bucketSec
        struct Acc {
            var inBytes: Int64 = 0
            var outBytes: Int64 = 0
            var cpuSum: Int = 0
            var count: Int = 0
        }
        var grouped: [Int64: Acc] = [:]
        for p in filtered {
            let start = (p.timestampSec / bucketSize) * bucketSize
            var acc = grouped[start] ?? Acc()
            acc.inBytes += p.networkInBytes
            acc.outBytes += p.networkOutBytes
            acc.cpuSum += p.cpuUsage
            acc.count += 1
            grouped[start] = acc
        }

        return grouped
            .map { start, acc in
                VpsChartBucket(
                    bucketStartSec: start,
                    networkInBytes: acc.inBytes,
                    networkOutBytes: acc.outBytes,
                    avgCpu: acc.count > 0 ? Double(acc.cpuSum) / Double(acc.count) : 0
                )
            }
            .sorted { $0.bucketStartSec < $1.bucketStartSec }
    }

    // MARK: - JSON Extraction Helpers

    private static func urlFormEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func stringValue(_ raw: Any?) -> String {
        if let s = raw as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = raw as? NSNumber { return n.stringValue }
        return ""
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        let s = stringValue(raw)
        return s.isEmpty ? nil : s
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        if let i = raw as? Int64 { return i }
        if let i = raw as? Int { return Int64(i) }
        if let n = raw as? NSNumber { return n.int64Value }
        if let s = raw as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func positiveInt64(_ raw: Any?) -> Int64? {
        guard let v = int64Value(raw), v > 0 else { return nil }
        return v
    }

    private static func nonNegativeInt64(_ raw: Any?) -> Int64? {
        guard let v = int64Value(raw), v >= 0 else { return nil }
        return v
    }

    private static func flexibleBool(_ raw: Any?) -> Bool {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.intValue != 0 }
        if let s = raw as? String {
            let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lower == "true" || lower == "1"
        }
        return false
    }

    private static func parseStringArray(_ raw: Any?) -> [String] {
        guard let arr = raw as? [Any] else { return [] }
        return arr.compactMap { item in
            let s = stringValue(item)
            return s.isEmpty ? nil : s
        }
    }
}
