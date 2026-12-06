//
//  ProxySubscriptionFetcher.swift
//  ClashX Meta (Personal Enhanced)
//

import Foundation

enum SubscriptionFetchError: LocalizedError {
    case invalidURL
    case httpStatus(Int, String)
    case emptyNodes

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的订阅链接"
        case let .httpStatus(code, snippet):
            return snippet.isEmpty ? "HTTP \(code)" : "HTTP \(code): \(snippet)"
        case .emptyNodes:
            return "订阅响应中未解析到有效节点（支持 Clash YAML、Base64 及常见节点链接）"
        }
    }
}

enum ProxySubscriptionFetcher {
    private static let userAgents = [
        "ClashXMeta/1.19.34",
        "ClashMetaForAndroid/2.11.37",
        "Shadowrocket/2000",
    ]

    static func fetchNodes(from urlString: String) async throws -> [ProxyNode] {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw SubscriptionFetchError.invalidURL
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var lastError: Error?

        for ua in userAgents {
            do {
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.setValue(ua, forHTTPHeaderField: "User-Agent")
                request.setValue("*/*", forHTTPHeaderField: "Accept")

                let (data, response) = try await session.data(for: request)
                if let httpResp = response as? HTTPURLResponse, !(200...299).contains(httpResp.statusCode) {
                    let errSnippet = String(data: data.prefix(200), encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    throw SubscriptionFetchError.httpStatus(httpResp.statusCode, errSnippet)
                }

                guard let body = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1) else {
                    continue
                }
                let parsed = ProxyNodeUriParser.parseSubscriptionContent(body, sourceUrl: trimmed)
                if !parsed.isEmpty {
                    return parsed
                }
            } catch {
                lastError = error
                if case SubscriptionFetchError.httpStatus = error {
                    continue
                }
                // Transport error (DNS / connection refused / timeout) - no need to retry another UA
                throw error
            }
        }

        if let lastError {
            throw lastError
        }
        throw SubscriptionFetchError.emptyNodes
    }
}
