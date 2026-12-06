//
//  WidgetSharedSnapshot.swift
//  ClashX Meta (Personal Enhanced)
//
//  Shared codable snapshot contract compiled into both ClashX Meta and ClashXWidgets.
//  Strictly contains display metrics only — never stores API keys or proxy credentials.
//

import Foundation

struct WidgetTopApp: Codable, Identifiable, Equatable, Sendable {
    var id: String { label }
    var label: String
    var bytes: Int64
}

struct WidgetProxySnapshot: Codable, Equatable, Sendable {
    var isRunning: Bool
    var mode: String
    var activeProfile: String
    var activeNode: String
    var liveProxyUpSpeed: Int64
    var liveProxyDownSpeed: Int64
    var sessionProxyBytes: Int64
    var sessionDirectBytes: Int64
    var sessionProxyRatio: Double
    var todayProxyBytes: Int64
    var monthProxyBytes: Int64
    var topApps: [WidgetTopApp]

    static let placeholder = WidgetProxySnapshot(
        isRunning: true,
        mode: "rule",
        activeProfile: "PersonalNodes",
        activeNode: "HK-XHTTP",
        liveProxyUpSpeed: 42_000,
        liveProxyDownSpeed: 1_280_000,
        sessionProxyBytes: 428_000_000,
        sessionDirectBytes: 912_000_000,
        sessionProxyRatio: 0.32,
        todayProxyBytes: 1_450_000_000,
        monthProxyBytes: 38_600_000_000,
        topApps: [
            WidgetTopApp(label: "Google Chrome", bytes: 680_000_000),
            WidgetTopApp(label: "Antigravity", bytes: 320_000_000),
            WidgetTopApp(label: "agy", bytes: 190_000_000),
        ]
    )
}

struct WidgetVpsSnapshot: Codable, Equatable, Sendable {
    var displayName: String
    var location: String
    var plan: String
    var usedBytes: Int64
    var totalBytes: Int64
    var remainingBytes: Int64
    var usagePercent: Double
    var multiplier: Double
    var resetCountdown: String
    var veStatus: String
    var loadAverage: String
    var memUsedBytes: Int64?
    var memTotalBytes: Int64
    var hasAnyAlert: Bool
    var alertSummary: String
    var fetchedAt: Date

    static let placeholder = WidgetVpsSnapshot(
        displayName: "LA-GIA",
        location: "US, California",
        plan: "kvmv5-20g-1g-1t-dc6",
        usedBytes: 182_000_000_000,
        totalBytes: 1_000_000_000_000,
        remainingBytes: 818_000_000_000,
        usagePercent: 18.2,
        multiplier: 1.0,
        resetCountdown: "14 天 6 小时后重置",
        veStatus: "Running",
        loadAverage: "0.14/0.11/0.09",
        memUsedBytes: 412_000_000,
        memTotalBytes: 1_073_741_824,
        hasAnyAlert: false,
        alertSummary: "",
        fetchedAt: Date()
    )
}

struct WidgetAgentQuotaGroup: Codable, Identifiable, Equatable, Sendable {
    var id: String { name }
    var name: String
    var shortName: String
    var primaryLabel: String?
    var fiveHourPercent: Double?
    var fiveHourResetAt: Date?
    var secondaryLabel: String?
    var weeklyPercent: Double?
    var weeklyResetAt: Date?

    var effectivePrimaryLabel: String { primaryLabel ?? "5h" }
    var effectiveSecondaryLabel: String { secondaryLabel ?? "周" }
}

struct WidgetAgentQuotaSnapshot: Codable, Equatable, Sendable {
    var providerName: String
    var groups: [WidgetAgentQuotaGroup]
    var fetchedAt: Date
    var hasError: Bool
    var statusNote: String

    static let placeholder = WidgetAgentQuotaSnapshot(
        providerName: "Antigravity",
        groups: [
            WidgetAgentQuotaGroup(
                name: "Gemini Models",
                shortName: "Gemini",
                fiveHourPercent: 99.8,
                fiveHourResetAt: Date().addingTimeInterval(4 * 3600 + 55 * 60),
                weeklyPercent: 95.5,
                weeklyResetAt: Date().addingTimeInterval(6 * 86400 + 16 * 3600)
            ),
            WidgetAgentQuotaGroup(
                name: "Claude and GPT models",
                shortName: "Claude & GPT",
                fiveHourPercent: 100.0,
                fiveHourResetAt: nil,
                weeklyPercent: 100.0,
                weeklyResetAt: nil
            ),
        ],
        fetchedAt: Date(),
        hasError: false,
        statusNote: ""
    )
}

struct WidgetSnapshotEnvelope: Codable, Equatable, Sendable {
    var updatedAt: Date
    var proxy: WidgetProxySnapshot
    var vps: WidgetVpsSnapshot?
    var agentQuota: WidgetAgentQuotaSnapshot? = nil

    static let placeholder = WidgetSnapshotEnvelope(
        updatedAt: Date(),
        proxy: .placeholder,
        vps: .placeholder,
        agentQuota: .placeholder
    )
}

enum WidgetSnapshotStorage {
    static let widgetBundleIdentifier = "com.metacubex.ClashX.meta.Widgets"
    static let subfolderName = "ClashXMetaWidgets"
    static let fileName = "widget_snapshot.json"

    /// Path inside the sandboxed WidgetKit extension's own Application Support container.
    /// The non-sandboxed main app writes here directly, and the sandboxed extension reads
    /// its own Application Support directory — works with both ad-hoc and Developer signing.
    static func mainAppTargetURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("Library/Containers/\(widgetBundleIdentifier)/Data/Library/Application Support/\(subfolderName)/\(fileName)")
    }

    /// Path read inside the sandboxed WidgetKit extension.
    static func widgetExtensionLocalURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent(subfolderName, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// Mirror copy inside ~/.config/clash.meta/personal/ for inspection.
    static func personalConfigMirrorURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent(".config/clash.meta/personal/\(fileName)")
    }

    static func encode(_ envelope: WidgetSnapshotEnvelope) throws -> Data {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(envelope)
    }

    static func decode(_ data: Data) throws -> WidgetSnapshotEnvelope {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(WidgetSnapshotEnvelope.self, from: data)
    }

    static func loadForWidget() -> WidgetSnapshotEnvelope? {
        if let url = widgetExtensionLocalURL(),
           let data = try? Data(contentsOf: url),
           let env = try? decode(data) {
            return env
        }
        return nil
    }
}

enum WidgetByteFormat {
    static func bytes(_ value: Int64) -> String {
        let b = max(0, value)
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(b)
        var idx = 0
        while v >= 1024.0 && idx < units.count - 1 {
            v /= 1024.0
            idx += 1
        }
        if idx == 0 { return "\(b) B" }
        if v >= 100 { return String(format: "%.1f %@", v, units[idx]) }
        return String(format: "%.2f %@", v, units[idx])
    }

    static func speed(_ value: Int64) -> String {
        "\(bytes(value))/s"
    }
}
