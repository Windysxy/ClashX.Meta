//
//  NodeConfigManager.swift
//  ClashX Meta (Personal Enhanced)
//

import Combine
import Foundation

@MainActor
final class NodeStore: ObservableObject {
    static let shared = NodeStore()

    @Published private(set) var nodes: [ProxyNode] = []
    @Published private(set) var subscriptions: [SubscriptionRecord] = []
    @Published private(set) var selectedNodeId: String?
    @Published var isBusy = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()
    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    private var storeDir: URL {
        URL(fileURLWithPath: kConfigFolderPath, isDirectory: true)
            .appendingPathComponent("personal", isDirectory: true)
    }

    private var nodesFileURL: URL { storeDir.appendingPathComponent("custom_nodes.json") }
    private var subscriptionsFileURL: URL { storeDir.appendingPathComponent("custom_node_subscriptions.json") }
    private var selectedNodeFileURL: URL { storeDir.appendingPathComponent("custom_nodes_selected.txt") }

    var mergedProfilePath: String {
        Paths.localConfigPath(for: NodeYamlBuilder.profileName)
    }

    var effectiveSelectedNode: ProxyNode? {
        NodeYamlBuilder.resolveEffectiveSelectedNode(nodes: nodes, selectedNodeId: selectedNodeId)
    }

    private init() {
        reloadFromDisk()
    }

    func reloadFromDisk() {
        if let data = try? Data(contentsOf: nodesFileURL),
           let decoded = try? decoder.decode([ProxyNode].self, from: data) {
            nodes = decoded
        } else {
            nodes = []
        }

        if let data = try? Data(contentsOf: subscriptionsFileURL),
           let decoded = try? decoder.decode([SubscriptionRecord].self, from: data) {
            subscriptions = decoded
        } else {
            subscriptions = []
        }

        if let text = try? String(contentsOf: selectedNodeFileURL, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            selectedNodeId = trimmed.isEmpty ? nil : trimmed
        } else {
            selectedNodeId = nil
        }
    }

    func loadDefaultRulesTemplate() -> String {
        if let url = Bundle.main.url(forResource: "default_rules", withExtension: "yaml"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return """
        mode: rule
        ipv6: true
        allow-lan: false
        log-level: info
        unified-delay: true

        proxies:
          - name: Default-Direct
            type: direct

        proxy-groups:
          - name: PROXY
            type: select
            proxies:
              - Default-Direct
              - DIRECT

        rules:
          - MATCH,PROXY
        """
    }

    func buildMergedYaml() -> String {
        let template = loadDefaultRulesTemplate()
        return NodeYamlBuilder.mergeWithTemplate(
            templateYaml: template,
            nodes: nodes,
            selectedNodeId: selectedNodeId
        )
    }

    @discardableResult
    func writeMergedProfileToDisk() throws -> String {
        let configDir = URL(fileURLWithPath: kConfigFolderPath, isDirectory: true)
        try fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let yaml = buildMergedYaml()
        try yaml.write(toFile: mergedProfilePath, atomically: true, encoding: .utf8)
        return mergedProfilePath
    }

    // MARK: - Mutations

    func importText(_ input: String, autoApply: Bool = true) async {
        errorMessage = nil
        statusMessage = nil

        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "请输入节点链接、Clash YAML 或订阅地址"
            return
        }

        isBusy = true
        defer { isBusy = false }

        let directNodes = ProxyNodeUriParser.parseBatch(trimmed)
        let subUrls = ProxyNodeUriParser.extractSubscriptionUrls(trimmed)

        var addedDirectCount = 0
        if !directNodes.isEmpty {
            nodes.append(contentsOf: directNodes)
            addedDirectCount = directNodes.count
        }

        var fetchedSubNodes = 0
        var subErrors: [String] = []
        for url in subUrls {
            do {
                let fetched = try await ProxySubscriptionFetcher.fetchNodes(from: url)
                nodes = NodeYamlBuilder.mergeSubscriptionNodes(
                    existingNodes: nodes,
                    sourceUrl: url,
                    fetchedNodes: fetched
                )
                upsertSubscription(url: url, nodeCount: fetched.count, error: nil)
                fetchedSubNodes += fetched.count
            } catch {
                upsertSubscription(url: url, nodeCount: 0, error: error.localizedDescription)
                subErrors.append("\(url): \(error.localizedDescription)")
            }
        }

        if addedDirectCount == 0 && fetchedSubNodes == 0 {
            if !subErrors.isEmpty {
                errorMessage = "订阅拉取失败：\(subErrors.joined(separator: "；"))"
            } else {
                errorMessage = "未解析到有效节点或订阅链接（支持 VLESS/XHTTP、VMess、Trojan、SS、Hysteria2、TUIC、SOCKS5 及 Clash YAML）"
            }
            return
        }

        if selectedNodeId == nil || !nodes.contains(where: { $0.id == selectedNodeId }) {
            selectedNodeId = nodes.first?.id
        }

        persistAll()
        var parts: [String] = []
        if addedDirectCount > 0 { parts.append("导入 \(addedDirectCount) 个节点") }
        if fetchedSubNodes > 0 { parts.append("拉取 \(subUrls.count) 个订阅共 \(fetchedSubNodes) 个节点") }
        if !subErrors.isEmpty { parts.append("\(subErrors.count) 个订阅失败") }
        statusMessage = parts.joined(separator: "，")

        if autoApply {
            await applyProfileIfOperational()
        } else {
            _ = try? writeMergedProfileToDisk()
        }
    }

    func saveNode(_ node: ProxyNode, autoApply: Bool = true) async {
        errorMessage = nil
        if let idx = nodes.firstIndex(where: { $0.id == node.id }) {
            nodes[idx] = node
            statusMessage = "已更新节点：\(node.name)"
        } else {
            nodes.append(node)
            if selectedNodeId == nil {
                selectedNodeId = node.id
            }
            statusMessage = "已添加节点：\(node.name)"
        }
        persistAll()
        if autoApply {
            await applyProfileIfOperational()
        } else {
            _ = try? writeMergedProfileToDisk()
        }
    }

    func deleteNode(id: String, autoApply: Bool = true) async {
        errorMessage = nil
        nodes.removeAll { $0.id == id }
        if selectedNodeId == id {
            selectedNodeId = nodes.first?.id
        }
        persistAll()
        statusMessage = "已删除节点"
        if autoApply {
            await applyProfileIfOperational()
        } else {
            _ = try? writeMergedProfileToDisk()
        }
    }

    func selectNode(id: String) async {
        errorMessage = nil
        guard nodes.contains(where: { $0.id == id }) else { return }
        selectedNodeId = id
        persistSelectedNodeId()
        _ = try? writeMergedProfileToDisk()

        guard let effective = effectiveSelectedNode else { return }
        statusMessage = "已选择节点：\(effective.name)"
        WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)

        // If core is currently running with PersonalNodes, switch live in PROXY group with zero disconnect
        if ConfigManager.shared.kernelState.isOperational {
            if ConfigManager.selectConfigName == NodeYamlBuilder.profileName {
                let ok = await ApiRequest.updateProxyGroup(group: "PROXY", selectProxy: effective.name)
                if ok {
                    ConfigManager.recordProxySelection(group: "PROXY", selected: effective.name)
                    await MenuItemFactory.recreateProxyMenuItems()
                    NotificationCenter.default.post(name: .reloadDashboard, object: nil)
                    return
                }
            }
            await applyProfileAndReload()
        }
    }

    func refreshSubscription(url: String) async {
        errorMessage = nil
        isBusy = true
        defer { isBusy = false }

        do {
            let fetched = try await ProxySubscriptionFetcher.fetchNodes(from: url)
            nodes = NodeYamlBuilder.mergeSubscriptionNodes(
                existingNodes: nodes,
                sourceUrl: url,
                fetchedNodes: fetched
            )
            upsertSubscription(url: url, nodeCount: fetched.count, error: nil)
            if selectedNodeId == nil || !nodes.contains(where: { $0.id == selectedNodeId }) {
                selectedNodeId = nodes.first?.id
            }
            persistAll()
            statusMessage = "订阅已更新：获取 \(fetched.count) 个节点"
            await applyProfileIfOperational()
        } catch {
            upsertSubscription(url: url, nodeCount: nodes.filter { $0.sourceUrl == url }.count, error: error.localizedDescription)
            persistSubscriptions()
            errorMessage = "刷新订阅失败：\(error.localizedDescription)"
        }
    }

    func refreshAllSubscriptions() async {
        guard !subscriptions.isEmpty else {
            statusMessage = "当前没有已保存的订阅链接"
            return
        }
        errorMessage = nil
        isBusy = true
        defer { isBusy = false }

        var totalFetched = 0
        var failures: [String] = []
        let urls = subscriptions.map(\.url)
        for url in urls {
            do {
                let fetched = try await ProxySubscriptionFetcher.fetchNodes(from: url)
                nodes = NodeYamlBuilder.mergeSubscriptionNodes(
                    existingNodes: nodes,
                    sourceUrl: url,
                    fetchedNodes: fetched
                )
                upsertSubscription(url: url, nodeCount: fetched.count, error: nil)
                totalFetched += fetched.count
            } catch {
                upsertSubscription(url: url, nodeCount: nodes.filter { $0.sourceUrl == url }.count, error: error.localizedDescription)
                failures.append(error.localizedDescription)
            }
        }

        if selectedNodeId == nil || !nodes.contains(where: { $0.id == selectedNodeId }) {
            selectedNodeId = nodes.first?.id
        }
        persistAll()

        if failures.isEmpty {
            statusMessage = "已刷新 \(urls.count) 个订阅，共 \(totalFetched) 个节点"
        } else {
            errorMessage = "部分订阅刷新失败（\(failures.count)/\(urls.count)）：\(failures.first ?? "")"
        }
        await applyProfileIfOperational()
    }

    func removeSubscription(url: String, deleteItsNodes: Bool) async {
        subscriptions.removeAll { $0.url == url }
        if deleteItsNodes {
            nodes.removeAll { $0.sourceUrl == url }
            if let sel = selectedNodeId, !nodes.contains(where: { $0.id == sel }) {
                selectedNodeId = nodes.first?.id
            }
        }
        persistAll()
        statusMessage = deleteItsNodes ? "已删除订阅及其节点" : "已移除订阅记录（保留现有节点）"
        await applyProfileIfOperational()
    }

    /// Writes PersonalNodes.yaml; if the core is already running, hot-reloads it.
    /// Does NOT force-start the core if the core is stopped.
    func applyProfileIfOperational() async {
        do {
            _ = try writeMergedProfileToDisk()
            if ConfigManager.shared.kernelState.isOperational {
                await applyProfileAndReload()
            }
        } catch {
            errorMessage = "写入配置文件失败：\(error.localizedDescription)"
        }
    }

    /// Explicit user action: writes PersonalNodes.yaml, selects it, and reloads if running.
    func applyProfileAndReload() async {
        errorMessage = nil
        do {
            _ = try writeMergedProfileToDisk()
        } catch {
            errorMessage = "写入配置文件失败：\(error.localizedDescription)"
            return
        }

        ConfigManager.selectConfigName = NodeYamlBuilder.profileName
        if let effective = effectiveSelectedNode {
            ConfigManager.recordProxySelection(group: "PROXY", selected: effective.name)
        }

        guard ConfigManager.shared.kernelState.isOperational else {
            statusMessage = "已生成 \(NodeYamlBuilder.profileName).yaml（内置规则已合并，内核启动后生效）"
            return
        }

        if let err = await ConfigReloadManager.shared.updateConfig(
            configName: NodeYamlBuilder.profileName,
            showNotification: true
        ) {
            errorMessage = "配置重载失败：\(err)"
        } else {
            if let effective = effectiveSelectedNode {
                _ = await ApiRequest.updateProxyGroup(group: "PROXY", selectProxy: effective.name)
            }
            statusMessage = "已合并内置规则并热重载 \(NodeYamlBuilder.profileName).yaml"
        }
    }

    // MARK: - Persistence

    private func upsertSubscription(url: String, nodeCount: Int, error: String?) {
        let now = Date()
        if let idx = subscriptions.firstIndex(where: { $0.url == url }) {
            subscriptions[idx].lastUpdated = now
            subscriptions[idx].nodeCount = nodeCount
            subscriptions[idx].lastError = error
        } else {
            subscriptions.append(SubscriptionRecord(
                url: url,
                lastUpdated: now,
                nodeCount: nodeCount,
                lastError: error
            ))
        }
    }

    private func persistAll() {
        persistNodes()
        persistSubscriptions()
        persistSelectedNodeId()
    }

    private func persistNodes() {
        try? fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(nodes) {
            try? data.write(to: nodesFileURL, options: .atomic)
        }
    }

    private func persistSubscriptions() {
        try? fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        if subscriptions.isEmpty {
            try? fm.removeItem(at: subscriptionsFileURL)
        } else if let data = try? encoder.encode(subscriptions) {
            try? data.write(to: subscriptionsFileURL, options: .atomic)
        }
    }

    private func persistSelectedNodeId() {
        try? fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        if let selectedNodeId, !selectedNodeId.isEmpty {
            try? selectedNodeId.write(to: selectedNodeFileURL, atomically: true, encoding: .utf8)
        } else {
            try? fm.removeItem(at: selectedNodeFileURL)
        }
    }
}
