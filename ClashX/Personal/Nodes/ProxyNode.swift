//
//  ProxyNode.swift
//  ClashX Meta (Personal Enhanced)
//

import Foundation

struct ProxyNode: Codable, Identifiable, Equatable, Sendable {
    var id: String = UUID().uuidString
    var name: String
    var type: String // ss, vmess, vless, trojan, hysteria2, tuic, socks5, http, raw
    var server: String = ""
    var port: Int = 443
    var password: String = "" // password or uuid
    var username: String = "" // socks5 / http username
    var cipher: String = "" // ss cipher or vmess cipher (auto)
    var tls: Bool = false
    var sni: String = ""
    var skipCertVerify: Bool = false
    var udp: Bool = true
    var network: String = "" // "", tcp, ws, grpc, h2, xhttp
    var wsPath: String = ""
    var wsHost: String = ""
    var xhttpMode: String = "" // auto, packet-up, stream-up, stream-one
    var flow: String = "" // e.g. xtls-rprx-vision
    var fingerprint: String = "" // client-fingerprint
    var realityPublicKey: String = ""
    var realityShortId: String = ""
    var obfs: String = "" // hysteria2 obfs
    var obfsPassword: String = "" // hysteria2 obfs-password
    var rawYaml: String = "" // extra YAML fields or full proxy YAML when type == "raw"
    var rawProtocol: String = "" // original Clash proxy type when imported as raw YAML
    var sourceUrl: String = "" // subscription URL if imported from subscription

    func summary() -> String {
        if type == "raw" && server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "YAML 片段" : "订阅节点 (YAML)"
        }
        let cleanServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleanServer.isEmpty ? "" : "\(cleanServer):\(port)"

        var tags: [String] = []
        if tls || type == "trojan" || type == "hysteria2" || type == "tuic" {
            tags.append("TLS")
        }
        if !realityPublicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tags.append("Reality")
        }
        let cleanNet = network.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !cleanNet.isEmpty && cleanNet != "tcp" {
            tags.append(cleanNet.uppercased())
        }
        if !sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tags.append("订阅")
        }

        if !base.isEmpty && !tags.isEmpty {
            return "\(base) · \(tags.joined(separator: "/"))"
        }
        if !base.isEmpty {
            return base
        }
        if !tags.isEmpty {
            return tags.joined(separator: "/")
        }
        return "YAML"
    }

    func protocolBadge() -> String {
        let effective = (type == "raw" && !rawProtocol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ? rawProtocol
            : type
        switch effective.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ss": return "SS"
        case "ssr": return "SSR"
        case "vmess": return "VMESS"
        case "vless": return "VLESS"
        case "trojan": return "TROJAN"
        case "hysteria2", "hy2": return "HY2"
        case "hysteria": return "HY"
        case "tuic": return "TUIC"
        case "anytls": return "ANYTLS"
        case "wireguard", "wg": return "WG"
        case "socks5": return "SOCKS5"
        case "http": return "HTTP"
        case "raw": return "YAML"
        default:
            return String(effective.uppercased().prefix(6))
        }
    }

    var isSubscriptionNode: Bool {
        !sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct SubscriptionRecord: Codable, Identifiable, Equatable, Sendable {
    var id: String { url }
    var url: String
    var lastUpdated: Date?
    var nodeCount: Int = 0
    var lastError: String?
}
