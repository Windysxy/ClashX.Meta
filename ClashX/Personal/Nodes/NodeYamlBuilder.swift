//
//  NodeYamlBuilder.swift
//  ClashX Meta (Personal Enhanced)
//
//  Pure Foundation Clash/mihomo YAML generator & template merger.
//  1:1 Swift port of ClashMetaForAndroid NodeConfigManager YAML logic.
//

import Foundation

enum NodeYamlBuilder {
    static let profileName = "PersonalNodes"

    static func mergeSubscriptionNodes(
        existingNodes: [ProxyNode],
        sourceUrl: String,
        fetchedNodes: [ProxyNode]
    ) -> [ProxyNode] {
        let kept = existingNodes.filter { $0.sourceUrl != sourceUrl }
        let stamped = fetchedNodes.map { node -> ProxyNode in
            var copy = node
            copy.sourceUrl = sourceUrl
            return copy
        }
        return kept + stamped
    }

    static func resolveEffectiveSelectedNode(nodes: [ProxyNode], selectedNodeId: String?) -> ProxyNode? {
        guard !nodes.isEmpty else { return nil }
        let uniqueNodes = deduplicateNames(nodes)
        if let selectedNodeId, let found = uniqueNodes.first(where: { $0.id == selectedNodeId }) {
            return found
        }
        return uniqueNodes.first
    }

    static func deduplicateNames(_ nodes: [ProxyNode]) -> [ProxyNode] {
        var seen: [String: Int] = [:]
        return nodes.map { node in
            let trimmedName = node.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let baseName = trimmedName.isEmpty ? "\(node.protocolBadge())-\(node.server):\(node.port)" : trimmedName
            let count = seen[baseName] ?? 0
            seen[baseName] = count + 1
            let finalName = count == 0 ? baseName : "\(baseName) (\(count + 1))"

            if finalName == node.name {
                return node
            }
            var copy = node
            copy.name = finalName
            if node.type == "raw" && !node.rawYaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                copy.rawYaml = replaceYamlName(node.rawYaml, newName: finalName)
            }
            return copy
        }
    }

    static func mergeWithTemplate(
        templateYaml: String,
        nodes: [ProxyNode],
        selectedNodeId: String? = nil
    ) -> String {
        let lines = templateYaml.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var beforeProxies: [String] = []
        var rulesAndAfter: [String] = []

        var state = 0 // 0 = before proxies, 1 = proxies/proxy-groups, 2 = rules onward
        for line in lines {
            if state == 0 && (line.hasPrefix("# Built-in default proxy") || line.hasPrefix("proxies:")) {
                state = 1
                continue
            }
            if state == 1 && line.hasPrefix("rules:") {
                state = 2
            }
            if state == 0 {
                beforeProxies.append(line)
            } else if state == 2 {
                rulesAndAfter.append(line)
            }
        }

        while let last = beforeProxies.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            beforeProxies.removeLast()
        }

        var out: [String] = []
        out.append(beforeProxies.joined(separator: "\n"))
        out.append("")

        if nodes.isEmpty {
            out.append("# No custom proxy nodes configured yet; using Direct placeholder.")
            out.append("proxies:")
            out.append("  - name: Default-Direct")
            out.append("    type: direct")
            out.append("")
            out.append("proxy-groups:")
            out.append("  - name: PROXY")
            out.append("    type: select")
            out.append("    proxies:")
            out.append("      - Default-Direct")
            out.append("      - DIRECT")
        } else {
            let uniqueNodes = deduplicateNames(nodes)
            let selected = uniqueNodes.first(where: { $0.id == selectedNodeId }) ?? uniqueNodes[0]

            out.append("# Custom proxy nodes merged with built-in default routing rules")
            out.append("proxies:")
            for node in uniqueNodes {
                out.append(contentsOf: renderProxyYamlLines(node))
            }
            out.append("")
            out.append("proxy-groups:")
            out.append("  - name: PROXY")
            out.append("    type: select")
            out.append("    proxies:")
            // Put user-selected node first so it is the active default in PROXY
            out.append("      - \(quoteYaml(selected.name))")
            for node in uniqueNodes where node.id != selected.id {
                out.append("      - \(quoteYaml(node.name))")
            }
            if uniqueNodes.count >= 2 {
                out.append("      - AUTO")
            }
            out.append("      - DIRECT")

            if uniqueNodes.count >= 2 {
                out.append("  - name: AUTO")
                out.append("    type: url-test")
                out.append("    url: https://www.gstatic.com/generate_204")
                out.append("    interval: 300")
                out.append("    tolerance: 50")
                out.append("    proxies:")
                for node in uniqueNodes {
                    out.append("      - \(quoteYaml(node.name))")
                }
            }
        }

        out.append("")
        out.append(rulesAndAfter.joined(separator: "\n"))
        var result = out.joined(separator: "\n")
        if !result.hasSuffix("\n") {
            result.append("\n")
        }
        return result
    }

    static func renderProxyYamlLines(_ node: ProxyNode) -> [String] {
        var lines: [String] = []
        if node.type == "raw" {
            let rawLines = node.rawYaml
                .replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

            guard let first = rawLines.first else { return [] }
            let baseIndent = leadingIndent(of: first)
            let normalized = rawLines.map { line -> String in
                let spaces = leadingIndent(of: line)
                return String(line.dropFirst(min(spaces, baseIndent)))
            }

            if let firstNorm = normalized.first {
                if firstNorm.hasPrefix("- ") {
                    for line in normalized {
                        lines.append("  \(line)")
                    }
                } else {
                    lines.append("  - \(firstNorm)")
                    for line in normalized.dropFirst() {
                        lines.append("    \(line)")
                    }
                }
            }
            return lines
        }

        let lowerType = node.type.lowercased()
        lines.append("  - name: \(quoteYaml(node.name))")
        lines.append("    type: \(lowerType)")
        lines.append("    server: \(quoteYaml(node.server.trimmingCharacters(in: .whitespacesAndNewlines)))")
        lines.append("    port: \(node.port)")

        switch lowerType {
        case "ss":
            let cipher = node.cipher.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("    cipher: \(quoteYaml(cipher.isEmpty ? "aes-256-gcm" : cipher))")
            lines.append("    password: \(quoteYaml(node.password))")
            lines.append("    udp: \(node.udp)")

        case "vmess":
            let cipher = node.cipher.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("    uuid: \(quoteYaml(node.password))")
            lines.append("    alterId: 0")
            lines.append("    cipher: \(quoteYaml(cipher.isEmpty ? "auto" : cipher))")
            lines.append("    udp: \(node.udp)")
            if node.tls {
                lines.append("    tls: true")
                if !node.sni.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append("    servername: \(quoteYaml(node.sni))")
                }
                if node.skipCertVerify {
                    lines.append("    skip-cert-verify: true")
                }
            }
            if !node.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    client-fingerprint: \(quoteYaml(node.fingerprint))")
            }
            appendTransport(into: &lines, node: node)

        case "vless":
            lines.append("    uuid: \(quoteYaml(node.password))")
            lines.append("    udp: \(node.udp)")
            if !node.flow.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    flow: \(quoteYaml(node.flow))")
            }
            let hasReality = !node.realityPublicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if node.tls || hasReality {
                lines.append("    tls: true")
                if !node.sni.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append("    servername: \(quoteYaml(node.sni))")
                }
                if node.skipCertVerify {
                    lines.append("    skip-cert-verify: true")
                }
            }
            if !node.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    client-fingerprint: \(quoteYaml(node.fingerprint))")
            }
            if hasReality {
                lines.append("    reality-opts:")
                lines.append("      public-key: \(quoteYaml(node.realityPublicKey))")
                if !node.realityShortId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append("      short-id: \(quoteYaml(node.realityShortId))")
                }
            }
            appendTransport(into: &lines, node: node)

        case "trojan":
            lines.append("    password: \(quoteYaml(node.password))")
            lines.append("    udp: \(node.udp)")
            if !node.sni.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    sni: \(quoteYaml(node.sni))")
            }
            if node.skipCertVerify {
                lines.append("    skip-cert-verify: true")
            }
            if !node.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    client-fingerprint: \(quoteYaml(node.fingerprint))")
            }
            appendTransport(into: &lines, node: node)

        case "hysteria2":
            lines.append("    password: \(quoteYaml(node.password))")
            if !node.sni.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    sni: \(quoteYaml(node.sni))")
            }
            if node.skipCertVerify {
                lines.append("    skip-cert-verify: true")
            }
            if !node.obfs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    obfs: \(quoteYaml(node.obfs))")
                if !node.obfsPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append("    obfs-password: \(quoteYaml(node.obfsPassword))")
                }
            }

        case "tuic":
            lines.append("    uuid: \(quoteYaml(node.username))")
            lines.append("    password: \(quoteYaml(node.password))")
            if !node.sni.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    sni: \(quoteYaml(node.sni))")
            }
            if node.skipCertVerify {
                lines.append("    skip-cert-verify: true")
            }
            lines.append("    udp-relay-mode: native")

        case "socks5":
            if !node.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    username: \(quoteYaml(node.username))")
            }
            if !node.password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    password: \(quoteYaml(node.password))")
            }
            if node.tls {
                lines.append("    tls: true")
                if node.skipCertVerify {
                    lines.append("    skip-cert-verify: true")
                }
            }
            lines.append("    udp: \(node.udp)")

        case "http":
            if !node.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    username: \(quoteYaml(node.username))")
            }
            if !node.password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("    password: \(quoteYaml(node.password))")
            }
            if node.tls {
                lines.append("    tls: true")
                if !node.sni.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append("    sni: \(quoteYaml(node.sni))")
                }
                if node.skipCertVerify {
                    lines.append("    skip-cert-verify: true")
                }
            }

        default:
            break
        }

        // Optional extra YAML fields (e.g. alpn, dialer-proxy)
        if !node.rawYaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            for extraLine in node.rawYaml.components(separatedBy: .newlines) {
                if !extraLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append("    \(extraLine)")
                }
            }
        }

        return lines
    }

    private static func appendTransport(into lines: inout [String], node: ProxyNode) {
        let net = node.network.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let path = node.wsPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = node.wsHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = node.xhttpMode.trimmingCharacters(in: .whitespacesAndNewlines)

        switch net {
        case "ws":
            lines.append("    network: ws")
            lines.append("    ws-opts:")
            lines.append("      path: \(quoteYaml(path.isEmpty ? "/" : path))")
            if !host.isEmpty {
                lines.append("      headers:")
                lines.append("        Host: \(quoteYaml(host))")
            }
        case "grpc":
            lines.append("    network: grpc")
            if !path.isEmpty {
                lines.append("    grpc-opts:")
                lines.append("      grpc-service-name: \(quoteYaml(path))")
            }
        case "h2":
            lines.append("    network: h2")
            lines.append("    h2-opts:")
            lines.append("      path: \(quoteYaml(path.isEmpty ? "/" : path))")
            if !host.isEmpty {
                lines.append("      host:")
                lines.append("        - \(quoteYaml(host))")
            }
        case "xhttp":
            lines.append("    network: xhttp")
            lines.append("    xhttp-opts:")
            lines.append("      path: \(quoteYaml(path.isEmpty ? "/" : path))")
            if !host.isEmpty {
                lines.append("      host: \(quoteYaml(host))")
            }
            if !mode.isEmpty {
                lines.append("      mode: \(quoteYaml(mode))")
            }
        default:
            break
        }
    }

    private static func replaceYamlName(_ rawYaml: String, newName: String) -> String {
        let quoted = quoteYaml(newName)
        let pattern = #"((?:^|[\{\s,-])name\s*:\s*)(?:"(?:[^"\\]|\\.)*"|'[^']*'|[^,\}\n#]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
              let match = regex.firstMatch(in: rawYaml, range: NSRange(rawYaml.startIndex..., in: rawYaml)),
              let fullRange = Range(match.range, in: rawYaml),
              let prefixRange = Range(match.range(at: 1), in: rawYaml) else {
            return rawYaml
        }
        var updated = rawYaml
        updated.replaceSubrange(fullRange, with: "\(rawYaml[prefixRange])\(quoted)")
        return updated
    }

    private static func leadingIndent(of line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " || ch == "\t" {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    static func quoteYaml(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "")
        return "\"\(escaped)\""
    }
}
