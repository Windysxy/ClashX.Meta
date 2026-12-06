//
//  ProxyNodeUriParser.swift
//  ClashX Meta (Personal Enhanced)
//
//  1:1 Swift port of ClashMetaForAndroid ProxyNodeUriParser.kt
//  Supports: VLESS (including XHTTP/splithttp & Reality), VMess, Trojan, SS,
//  Hysteria2/hy2, TUIC, SOCKS5, Base64 lists, and Clash YAML `proxies:`.
//

import Foundation

enum ProxyNodeUriParser {
    private static let proxySchemes: [String] = [
        "ss://", "vmess://", "vless://", "trojan://",
        "hysteria2://", "hy2://", "tuic://", "socks5://", "socks://",
    ]

    static func isSubscriptionUrl(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        return (lower.hasPrefix("http://") || lower.hasPrefix("https://"))
            && !t.contains(" ") && !t.contains("\t")
    }

    static func extractSubscriptionUrls(_ input: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for rawLine in input.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), isSubscriptionUrl(line) else { continue }
            if seen.insert(line).inserted {
                result.append(line)
            }
        }
        return result
    }

    static func parseSubscriptionContent(_ content: String, sourceUrl: String = "") -> [ProxyNode] {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 1. Try Clash/mihomo YAML format if `proxies:` section is present
        let yamlNodes = parseClashYamlProxies(trimmed, sourceUrl: sourceUrl)
        if !yamlNodes.isEmpty {
            return yamlNodes
        }

        // 2. Try URI list or Base64-encoded URI list
        return parseBatch(trimmed).map { node in
            var copy = node
            if !sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                copy.sourceUrl = sourceUrl
            }
            return copy
        }
    }

    static func parseBatch(_ input: String) -> [ProxyNode] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // If input looks like Clash YAML proxies, parse directly
        let yamlNodes = parseClashYamlProxies(trimmed, sourceUrl: "")
        if !yamlNodes.isEmpty {
            return yamlNodes
        }

        // If input has no known proxy URI schemes, try Base64-decoding
        var expanded = trimmed
        var wasDecoded = false
        if !containsKnownProxyScheme(trimmed),
           let decoded = decodeBase64Safe(trimmed),
           containsKnownProxyScheme(decoded) || decoded.contains("proxies:") {
            expanded = decoded
            wasDecoded = true
        }

        if wasDecoded {
            let decodedYaml = parseClashYamlProxies(expanded, sourceUrl: "")
            if !decodedYaml.isEmpty {
                return decodedYaml
            }
        }

        var results: [ProxyNode] = []
        for rawLine in expanded.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || isSubscriptionUrl(line) { continue }
            if let node = parseSingle(line) {
                results.append(node)
            }
        }
        return results
    }

    static func parseClashYamlProxies(_ yamlText: String, sourceUrl: String) -> [ProxyNode] {
        let lines = yamlText.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        guard let proxiesStart = lines.firstIndex(where: { line in
            let trimmedEnd = line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            if trimmedEnd == "proxies:" { return true }
            return !line.hasPrefix(" ") && !line.hasPrefix("\t")
                && line.trimmingCharacters(in: .whitespaces).hasPrefix("proxies:")
        }) else {
            return []
        }

        var rawBlocks: [[String]] = []
        var currentBlock: [String]?
        var itemIndent = -1

        if proxiesStart + 1 < lines.count {
            for i in (proxiesStart + 1)..<lines.count {
                let line = lines[i]
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

                guard let indent = leadingIndent(of: line) else { continue }

                // Reached next top-level YAML key (e.g. proxy-groups:, rules:, dns:)
                if indent == 0 && !trimmed.hasPrefix("-") {
                    break
                }

                if trimmed.hasPrefix("-") {
                    if itemIndent < 0 || indent <= itemIndent {
                        itemIndent = indent
                        if let existing = currentBlock {
                            rawBlocks.append(existing)
                        }
                        currentBlock = [line]
                        continue
                    }
                }

                currentBlock?.append(line)
            }
        }
        if let existing = currentBlock {
            rawBlocks.append(existing)
        }

        guard !rawBlocks.isEmpty else { return [] }

        var nodes: [ProxyNode] = []
        for block in rawBlocks {
            let normalized = normalizeYamlBlock(block)
            let joined = normalized.joined(separator: "\n")
            guard let name = extractYamlField(from: joined, key: "name") else { continue }
            let proto = extractYamlField(from: joined, key: "type") ?? ""
            let server = extractYamlField(from: joined, key: "server") ?? ""
            let port = extractYamlField(from: joined, key: "port").flatMap(Int.init) ?? 443

            if proto.caseInsensitiveCompare("direct") == .orderedSame && name == "Default-Direct" {
                continue
            }

            nodes.append(
                ProxyNode(
                    name: name,
                    type: "raw",
                    server: server,
                    port: port,
                    rawYaml: joined,
                    rawProtocol: proto,
                    sourceUrl: sourceUrl
                )
            )
        }
        return nodes
    }

    static func parseSingle(_ rawUri: String) -> ProxyNode? {
        let uriStr = rawUri.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = uriStr.lowercased()
        if lower.hasPrefix("ss://") {
            return parseShadowsocks(uriStr)
        } else if lower.hasPrefix("vmess://") {
            return parseVmess(uriStr)
        } else if lower.hasPrefix("vless://") {
            return parseVless(uriStr)
        } else if lower.hasPrefix("trojan://") {
            return parseTrojan(uriStr)
        } else if lower.hasPrefix("hysteria2://") || lower.hasPrefix("hy2://") {
            return parseHysteria2(uriStr)
        } else if lower.hasPrefix("tuic://") {
            return parseTuic(uriStr)
        } else if lower.hasPrefix("socks5://") || lower.hasPrefix("socks://") {
            return parseSocks5(uriStr)
        }
        return nil
    }

    // MARK: - Protocol Parsers

    private static func parseShadowsocks(_ uriStr: String) -> ProxyNode? {
        guard let body = substringAfter(uriStr, delimiter: "://") else { return nil }
        let fragmentRaw = substringAfter(body, delimiter: "#") ?? ""
        let fragment = decodeUrl(fragmentRaw)
        let beforeHash = substringBefore(body, delimiter: "#")
        let mainPart = substringBefore(beforeHash, delimiter: "?")

        let method: String
        let password: String
        let server: String
        let port: Int

        if mainPart.contains("@") {
            let userInfoRaw = substringBefore(mainPart, delimiter: "@")
            let hostPort = substringAfter(mainPart, delimiter: "@") ?? ""
            let decodedUserInfo: String
            if userInfoRaw.contains(":") {
                decodedUserInfo = decodeUrl(userInfoRaw)
            } else {
                guard let decoded = decodeBase64Safe(userInfoRaw) else { return nil }
                decodedUserInfo = decoded
            }
            method = substringBefore(decodedUserInfo, delimiter: ":")
            password = substringAfter(decodedUserInfo, delimiter: ":") ?? ""
            guard let (h, p) = parseHostPort(hostPort) else { return nil }
            server = h
            port = p
        } else {
            guard let decoded = decodeBase64Safe(mainPart) else { return nil }
            guard let atIdx = decoded.lastIndex(of: "@") else { return nil }
            let userInfo = String(decoded[..<atIdx])
            let hostPort = String(decoded[decoded.index(after: atIdx)...])
            guard !hostPort.isEmpty else { return nil }
            method = substringBefore(userInfo, delimiter: ":")
            password = substringAfter(userInfo, delimiter: ":") ?? ""
            guard let (h, p) = parseHostPort(hostPort) else { return nil }
            server = h
            port = p
        }

        guard !server.isEmpty, port > 0, !method.isEmpty else { return nil }
        let name = fragment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "SS-\(server):\(port)"
            : fragment
        return ProxyNode(
            name: name,
            type: "ss",
            server: server,
            port: port,
            password: password,
            cipher: method,
            udp: true
        )
    }

    private static func parseVmess(_ uriStr: String) -> ProxyNode? {
        guard let afterScheme = substringAfter(uriStr, delimiter: "://") else { return nil }
        let encoded = substringBefore(afterScheme, delimiter: "#").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decoded = decodeBase64Safe(encoded),
              let data = decoded.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        func str(_ key: String) -> String {
            guard let val = obj[key] else { return "" }
            if let s = val as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = val as? NSNumber { return n.stringValue }
            return ""
        }

        let server = str("add")
        guard let port = Int(str("port")), port > 0 else { return nil }
        let uuid = str("id")
        guard !server.isEmpty, !uuid.isEmpty else { return nil }

        let name = str("ps").isEmpty ? "VMess-\(server):\(port)" : str("ps")
        let cipher = str("scy").isEmpty ? "auto" : str("scy")
        let tls = str("tls").caseInsensitiveCompare("tls") == .orderedSame
        let sni = str("sni").isEmpty ? str("host") : str("sni")
        let netRaw = str("net").lowercased()
        let network = ["ws", "grpc", "h2"].contains(netRaw) ? netRaw : ""
        let wsPath = str("path")
        let wsHost = str("host")
        let fp = str("fp")

        return ProxyNode(
            name: name,
            type: "vmess",
            server: server,
            port: port,
            password: uuid,
            cipher: cipher,
            tls: tls,
            sni: sni,
            udp: true,
            network: network,
            wsPath: wsPath,
            wsHost: wsHost,
            fingerprint: fp
        )
    }

    private static func parseVless(_ uriStr: String) -> ProxyNode? {
        guard let parsed = parseStandardProxyUrl(uriStr, defaultPort: 443) else { return nil }
        let uuid = parsed.userInfo
        guard !parsed.host.isEmpty, !uuid.isEmpty else { return nil }

        let name = parsed.fragment.isEmpty ? "VLESS-\(parsed.host):\(parsed.port)" : parsed.fragment
        let security = (parsed.query["security"] ?? "").lowercased()
        let tls = security == "tls" || security == "reality"
        let sni = parsed.query["sni"] ?? ""
        let fp = parsed.query["fp"] ?? ""
        let flow = parsed.query["flow"] ?? ""
        let pbk = parsed.query["pbk"] ?? ""
        let sid = parsed.query["sid"] ?? ""
        let rawNet = (parsed.query["type"] ?? "").lowercased()
        let network: String
        switch rawNet {
        case "ws", "grpc", "h2", "xhttp":
            network = rawNet
        case "splithttp":
            network = "xhttp"
        default:
            network = ""
        }
        let pathQuery = parsed.query["path"] ?? ""
        let path = pathQuery.isEmpty ? (parsed.query["serviceName"] ?? "") : pathQuery
        let host = parsed.query["host"] ?? ""
        let xhttpMode = parsed.query["mode"] ?? ""
        let insecure = parsed.query["allowInsecure"] == "1" || parsed.query["insecure"] == "1"

        return ProxyNode(
            name: name,
            type: "vless",
            server: parsed.host,
            port: parsed.port,
            password: uuid,
            tls: tls,
            sni: sni,
            skipCertVerify: insecure,
            udp: true,
            network: network,
            wsPath: path,
            wsHost: host,
            xhttpMode: xhttpMode,
            flow: flow,
            fingerprint: fp,
            realityPublicKey: pbk,
            realityShortId: sid
        )
    }

    private static func parseTrojan(_ uriStr: String) -> ProxyNode? {
        guard let parsed = parseStandardProxyUrl(uriStr, defaultPort: 443) else { return nil }
        let password = parsed.userInfo
        guard !parsed.host.isEmpty, !password.isEmpty else { return nil }

        let name = parsed.fragment.isEmpty ? "Trojan-\(parsed.host):\(parsed.port)" : parsed.fragment
        let sniRaw = parsed.query["sni"] ?? ""
        let sni = sniRaw.isEmpty ? (parsed.query["peer"] ?? "") : sniRaw
        let insecure = parsed.query["allowInsecure"] == "1" || parsed.query["insecure"] == "1"
        let netRaw = (parsed.query["type"] ?? "").lowercased()
        let network = ["ws", "grpc"].contains(netRaw) ? netRaw : ""
        let pathRaw = parsed.query["path"] ?? ""
        let path = pathRaw.isEmpty ? (parsed.query["serviceName"] ?? "") : pathRaw
        let host = parsed.query["host"] ?? ""
        let fp = parsed.query["fp"] ?? ""

        return ProxyNode(
            name: name,
            type: "trojan",
            server: parsed.host,
            port: parsed.port,
            password: password,
            tls: true,
            sni: sni,
            skipCertVerify: insecure,
            udp: true,
            network: network,
            wsPath: path,
            wsHost: host,
            fingerprint: fp
        )
    }

    private static func parseHysteria2(_ uriStr: String) -> ProxyNode? {
        let normalized: String
        if uriStr.lowercased().hasPrefix("hy2://"), let rest = substringAfter(uriStr, delimiter: "://") {
            normalized = "hysteria2://\(rest)"
        } else {
            normalized = uriStr
        }
        guard let parsed = parseStandardProxyUrl(normalized, defaultPort: 443) else { return nil }
        let password = parsed.userInfo
        guard !parsed.host.isEmpty, !password.isEmpty else { return nil }

        let name = parsed.fragment.isEmpty ? "HY2-\(parsed.host):\(parsed.port)" : parsed.fragment
        let sni = parsed.query["sni"] ?? ""
        let insecure = parsed.query["insecure"] == "1" || parsed.query["allowInsecure"] == "1"
        let obfs = parsed.query["obfs"] ?? ""
        let obfsPassword = parsed.query["obfs-password"] ?? ""

        return ProxyNode(
            name: name,
            type: "hysteria2",
            server: parsed.host,
            port: parsed.port,
            password: password,
            tls: true,
            sni: sni,
            skipCertVerify: insecure,
            udp: true,
            obfs: obfs,
            obfsPassword: obfsPassword
        )
    }

    private static func parseTuic(_ uriStr: String) -> ProxyNode? {
        guard let parsed = parseStandardProxyUrl(uriStr, defaultPort: 443) else { return nil }
        guard !parsed.host.isEmpty, !parsed.userInfo.isEmpty else { return nil }

        let uuid = substringBefore(parsed.userInfo, delimiter: ":")
        let password = substringAfter(parsed.userInfo, delimiter: ":") ?? ""
        guard !uuid.isEmpty else { return nil }

        let name = parsed.fragment.isEmpty ? "TUIC-\(parsed.host):\(parsed.port)" : parsed.fragment
        let sni = parsed.query["sni"] ?? ""
        let insecure = parsed.query["allow_insecure"] == "1"
            || parsed.query["allowInsecure"] == "1"
            || parsed.query["insecure"] == "1"

        return ProxyNode(
            name: name,
            type: "tuic",
            server: parsed.host,
            port: parsed.port,
            password: password,
            username: uuid,
            tls: true,
            sni: sni,
            skipCertVerify: insecure,
            udp: true
        )
    }

    private static func parseSocks5(_ uriStr: String) -> ProxyNode? {
        guard let parsed = parseStandardProxyUrl(uriStr, defaultPort: 1080) else { return nil }
        guard !parsed.host.isEmpty else { return nil }

        let username: String
        let password: String
        if parsed.userInfo.contains(":") {
            username = substringBefore(parsed.userInfo, delimiter: ":")
            password = substringAfter(parsed.userInfo, delimiter: ":") ?? ""
        } else {
            username = parsed.userInfo
            password = ""
        }
        let name = parsed.fragment.isEmpty ? "SOCKS5-\(parsed.host):\(parsed.port)" : parsed.fragment

        return ProxyNode(
            name: name,
            type: "socks5",
            server: parsed.host,
            port: parsed.port,
            password: password,
            username: username,
            udp: true
        )
    }

    // MARK: - Helpers

    private struct ParsedProxyUrl {
        let userInfo: String
        let host: String
        let port: Int
        let query: [String: String]
        let fragment: String
    }

    /// Tolerant URL parser that handles unescaped characters in fragments/query values
    /// (common in subscription URIs like `#🇭🇰 香港 01` or `path=/a?b=c`).
    private static func parseStandardProxyUrl(_ uriStr: String, defaultPort: Int) -> ParsedProxyUrl? {
        guard let afterScheme = substringAfter(uriStr, delimiter: "://") else { return nil }

        let fragmentRaw = substringAfter(afterScheme, delimiter: "#") ?? ""
        let fragment = decodeUrl(fragmentRaw).trimmingCharacters(in: .whitespacesAndNewlines)
        let beforeHash = substringBefore(afterScheme, delimiter: "#")

        let queryRaw = substringAfter(beforeHash, delimiter: "?") ?? ""
        let authorityAndPath = substringBefore(beforeHash, delimiter: "?")

        let userInfo: String
        let hostPortPath: String
        if let atIdx = authorityAndPath.lastIndex(of: "@") {
            userInfo = decodeUrl(String(authorityAndPath[..<atIdx]))
            hostPortPath = String(authorityAndPath[authorityAndPath.index(after: atIdx)...])
        } else {
            userInfo = ""
            hostPortPath = authorityAndPath
        }

        let hostPortPart = substringBefore(hostPortPath, delimiter: "/")
        let host: String
        let port: Int
        if hostPortPart.hasPrefix("[") {
            guard let endBracket = hostPortPart.firstIndex(of: "]") else { return nil }
            host = String(hostPortPart[hostPortPart.index(after: hostPortPart.startIndex)..<endBracket])
            let remainder = String(hostPortPart[hostPortPart.index(after: endBracket)...])
            if remainder.hasPrefix(":"), let parsedPort = Int(remainder.dropFirst()), parsedPort > 0 {
                port = parsedPort
            } else {
                port = defaultPort
            }
        } else if let colonIdx = hostPortPart.lastIndex(of: ":") {
            host = String(hostPortPart[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsedPort = Int(hostPortPart[hostPortPart.index(after: colonIdx)...]), parsedPort > 0 {
                port = parsedPort
            } else {
                port = defaultPort
            }
        } else {
            host = hostPortPart.trimmingCharacters(in: .whitespacesAndNewlines)
            port = defaultPort
        }

        var query: [String: String] = [:]
        if !queryRaw.isEmpty {
            for pair in queryRaw.split(separator: "&", omittingEmptySubsequences: true) {
                let pairStr = String(pair)
                let k = decodeUrl(substringBefore(pairStr, delimiter: "="))
                let v = decodeUrl(substringAfter(pairStr, delimiter: "=") ?? "")
                if !k.isEmpty {
                    query[k] = v
                }
            }
        }

        return ParsedProxyUrl(
            userInfo: userInfo,
            host: host,
            port: port,
            query: query,
            fragment: fragment
        )
    }

    private static func containsKnownProxyScheme(_ text: String) -> Bool {
        let lower = text.lowercased()
        return proxySchemes.contains { lower.contains($0) }
    }

    private static func parseHostPort(_ hostPort: String) -> (String, Int)? {
        let cleaned = substringBefore(hostPort.trimmingCharacters(in: .whitespacesAndNewlines), delimiter: "/")
        if cleaned.hasPrefix("[") {
            guard let endBracket = cleaned.firstIndex(of: "]") else { return nil }
            let host = String(cleaned[cleaned.index(after: cleaned.startIndex)..<endBracket])
            let portPart = String(cleaned[cleaned.index(after: endBracket)...])
            guard portPart.hasPrefix(":"), let port = Int(portPart.dropFirst()) else { return nil }
            return (host, port)
        } else {
            guard let colon = cleaned.lastIndex(of: ":"), colon > cleaned.startIndex else { return nil }
            let host = String(cleaned[..<colon])
            guard let port = Int(cleaned[cleaned.index(after: colon)...]) else { return nil }
            return (host, port)
        }
    }

    private static func leadingIndent(of line: String) -> Int? {
        var count = 0
        for ch in line {
            if ch == " " || ch == "\t" {
                count += 1
            } else {
                return count
            }
        }
        return nil
    }

    private static func normalizeYamlBlock(_ block: [String]) -> [String] {
        let nonEmpty = block.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let firstLine = nonEmpty.first else { return [] }
        let baseIndent = leadingIndent(of: firstLine) ?? 0
        return nonEmpty.map { line in
            let spaces = leadingIndent(of: line) ?? 0
            let drop = min(spaces, baseIndent)
            return String(line.dropFirst(drop))
        }
    }

    private static func extractYamlField(from block: String, key: String) -> String? {
        let escapedKey = NSRegularExpression.escapedPattern(for: key)
        let quotedPattern = #"(?:^|[\{\s,-])\#(escapedKey)\s*:\s*(?:"((?:[^"\\]|\\.)*)"|'([^']*)')"#
        if let regex = try? NSRegularExpression(pattern: quotedPattern, options: [.anchorsMatchLines]),
           let match = regex.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)) {
            let v1 = rangeString(block, match.range(at: 1))
            let v2 = rangeString(block, match.range(at: 2))
            let v = v1.isEmpty ? v2 : v1
            if !v.isEmpty {
                return v.replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
        }

        let plainPattern = #"(?:^|[\{\s,-])\#(escapedKey)\s*:\s*([^,\}\n#]+)"#
        if let regex = try? NSRegularExpression(pattern: plainPattern, options: [.anchorsMatchLines]),
           let match = regex.firstMatch(in: block, range: NSRange(block.startIndex..., in: block)) {
            let v = rangeString(block, match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty {
                return v
            }
        }
        return nil
    }

    private static func rangeString(_ text: String, _ nsRange: NSRange) -> String {
        guard nsRange.location != NSNotFound, let r = Range(nsRange, in: text) else { return "" }
        return String(text[r])
    }

    private static func substringBefore(_ text: String, delimiter: String) -> String {
        guard let range = text.range(of: delimiter) else { return text }
        return String(text[..<range.lowerBound])
    }

    private static func substringAfter(_ text: String, delimiter: String) -> String? {
        guard let range = text.range(of: delimiter) else { return nil }
        return String(text[range.upperBound...])
    }

    static func decodeUrl(_ value: String) -> String {
        let plusReplaced = value.replacingOccurrences(of: "+", with: " ")
        return plusReplaced.removingPercentEncoding ?? value
    }

    static func decodeBase64Safe(_ input: String) -> String? {
        let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        guard !clean.isEmpty else { return nil }

        var normalized = clean
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        switch normalized.count % 4 {
        case 2: normalized += "=="
        case 3: normalized += "="
        default: break
        }
        guard let data = Data(base64Encoded: normalized, options: [.ignoreUnknownCharacters]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
