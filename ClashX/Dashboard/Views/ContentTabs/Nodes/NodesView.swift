//
//  NodesView.swift
//  ClashX Meta (Personal Enhanced)
//

import AppKit
import SwiftUI

struct NodesView: View {
    @ObservedObject private var store = NodeStore.shared

    @State private var searchText = ""
    @State private var selectedProtocolFilter = "ALL"
    @State private var showImportSheet = false
    @State private var editingNode: ProxyNode?
    @State private var showAddManualSheet = false
    @State private var showYamlPreviewSheet = false

    private let protocolFilters = ["ALL", "VLESS", "VMESS", "TROJAN", "SS", "HY2", "TUIC", "YAML"]

    private var filteredNodes: [ProxyNode] {
        store.nodes.filter { node in
            if selectedProtocolFilter != "ALL" && node.protocolBadge() != selectedProtocolFilter {
                return false
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return true }
            return node.name.localizedCaseInsensitiveContains(q)
                || node.server.localizedCaseInsensitiveContains(q)
                || node.protocolBadge().localizedCaseInsensitiveContains(q)
                || node.network.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    statusBanners
                    activeSummaryCard
                    if !store.subscriptions.isEmpty {
                        subscriptionsSection
                    }
                    filterBar
                    nodesListSection
                }
                .padding(16)
            }
        }
        .sheet(isPresented: $showImportSheet) {
            NodeImportSheet { text in
                await store.importText(text)
            }
        }
        .sheet(isPresented: $showAddManualSheet) {
            NodeEditorSheet(node: nil) { newNode in
                await store.saveNode(newNode)
            }
        }
        .sheet(item: $editingNode) { node in
            NodeEditorSheet(node: node) { updated in
                await store.saveNode(updated)
            }
        }
        .sheet(isPresented: $showYamlPreviewSheet) {
            YamlPreviewSheet(yaml: store.buildMergedYaml(), path: store.mergedProfilePath)
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("节点管理（内置优化分流规则）")
                    .font(.headline)
                Text("自动合并 Shadowrocket 优化分流规则 → \(NodeYamlBuilder.profileName).yaml")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button {
                showImportSheet = true
            } label: {
                Label("导入链接 / 订阅", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isBusy)

            Button {
                showAddManualSheet = true
            } label: {
                Label("手动添加", systemImage: "plus")
            }
            .disabled(store.isBusy)

            if !store.subscriptions.isEmpty {
                Button {
                    Task { await store.refreshAllSubscriptions() }
                } label: {
                    Label("刷新订阅", systemImage: "arrow.clockwise")
                }
                .disabled(store.isBusy)
            }

            Button {
                showYamlPreviewSheet = true
            } label: {
                Label("预览 YAML", systemImage: "doc.text")
            }

            Button {
                Task { await store.applyProfileAndReload() }
            } label: {
                Label("应用配置", systemImage: "checkmark.circle")
            }
            .disabled(store.isBusy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Status Banners

    @ViewBuilder
    private var statusBanners: some View {
        if store.isBusy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在处理节点与订阅...")
                    .font(.subheadline)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.08))
            .cornerRadius(8)
        }

        if let err = store.errorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.red)
                Text(err)
                    .font(.subheadline)
                    .textSelection(.enabled)
                Spacer()
                Button("关闭") { store.errorMessage = nil }
                    .buttonStyle(.borderless)
            }
            .padding(10)
            .background(Color.red.opacity(0.1))
            .cornerRadius(8)
        }

        if let msg = store.statusMessage {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Text(msg)
                    .font(.subheadline)
                Spacer()
                Button("关闭") { store.statusMessage = nil }
                    .buttonStyle(.borderless)
            }
            .padding(10)
            .background(Color.green.opacity(0.1))
            .cornerRadius(8)
        }
    }

    // MARK: - Active Summary Card

    private var activeSummaryCard: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("当前默认出口节点 (PROXY)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let active = store.effectiveSelectedNode {
                    HStack(spacing: 8) {
                        protocolBadgeView(active.protocolBadge())
                        Text(active.name)
                            .font(.title3.weight(.semibold))
                    }
                    Text(active.summary())
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("尚未导入节点（将使用 Default-Direct 占位）")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text("节点总数：\(store.nodes.count)")
                    .font(.subheadline.weight(.medium))
                Text("订阅源：\(store.subscriptions.count)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Subscriptions Section

    private var subscriptionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已保存的订阅链接")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)

            VStack(spacing: 6) {
                ForEach(store.subscriptions) { sub in
                    HStack(spacing: 10) {
                        Image(systemName: "link")
                            .foregroundColor(.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sub.url)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            HStack(spacing: 8) {
                                Text("\(sub.nodeCount) 个节点")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                if let updated = sub.lastUpdated {
                                    Text("更新于 \(updated.formatted(date: .omitted, time: .shortened))")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                if let err = sub.lastError {
                                    Text("失败：\(err)")
                                        .font(.caption2)
                                        .foregroundColor(.red)
                                        .lineLimit(1)
                                }
                            }
                        }
                        Spacer()
                        Button {
                            Task { await store.refreshSubscription(url: sub.url) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("刷新该订阅")

                        Button(role: .destructive) {
                            Task { await store.removeSubscription(url: sub.url, deleteItsNodes: true) }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("删除订阅及其节点")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)
                }
            }
        }
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                TextField("搜索节点名、服务器、协议或传输方式...", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(6)
            .frame(maxWidth: 300)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(protocolFilters, id: \.self) { proto in
                        let isSelected = selectedProtocolFilter == proto
                        Button(proto == "ALL" ? "全部" : proto) {
                            selectedProtocolFilter = proto
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(isSelected ? Color.accentColor : Color(NSColor.controlBackgroundColor))
                        .foregroundColor(isSelected ? .white : .primary)
                        .cornerRadius(5)
                    }
                }
            }
        }
    }

    // MARK: - Nodes List

    private var nodesListSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if filteredNodes.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text(store.nodes.isEmpty ? "还没有导入任何代理节点" : "没有匹配当前筛选条件的节点")
                        .font(.headline)
                    Text("点击右上角「导入链接 / 订阅」，支持直接粘贴 VLESS（含 XHTTP / Reality）、VMess、Trojan、SS、Hysteria2、TUIC、Base64 或 HTTP 订阅链接。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
                .cornerRadius(10)
            } else {
                let activeId = store.effectiveSelectedNode?.id
                LazyVStack(spacing: 6) {
                    ForEach(filteredNodes) { node in
                        let isActive = node.id == activeId
                        nodeRow(node: node, isActive: isActive)
                    }
                }
            }
        }
    }

    private func nodeRow(node: ProxyNode, isActive: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                .foregroundColor(isActive ? .accentColor : .secondary)
                .font(.system(size: 16))

            protocolBadgeView(node.protocolBadge())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(node.name)
                        .font(.subheadline.weight(isActive ? .semibold : .regular))
                        .lineLimit(1)
                    if node.network.lowercased() == "xhttp" {
                        Text("XHTTP")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.18))
                            .foregroundColor(.purple)
                            .cornerRadius(4)
                    }
                }
                Text(node.summary())
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                editingNode = node
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.borderless)
            .help("编辑节点")

            Button(role: .destructive) {
                Task { await store.deleteNode(id: node.id) }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("删除节点")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(isActive ? Color.accentColor.opacity(0.10) : Color(NSColor.controlBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isActive ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await store.selectNode(id: node.id) }
        }
    }

    private func protocolBadgeView(_ badge: String) -> some View {
        Text(badge)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.15))
            .foregroundColor(.accentColor)
            .cornerRadius(4)
    }
}

// MARK: - Import Sheet

private struct NodeImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var inputText = ""
    @State private var isImporting = false
    let onImport: (String) async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("导入节点链接 / 订阅")
                .font(.headline)
            Text("支持一次粘贴多行：vless://（含 XHTTP / Reality）、vmess://、trojan://、ss://、hysteria2://、tuic://、socks5://、Base64 内容、Clash YAML proxies 片段，或 http(s):// 订阅链接。")
                .font(.caption)
                .foregroundColor(.secondary)

            TextEditor(text: $inputText)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 180)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.primary.opacity(0.15), lineWidth: 1)
                )

            HStack {
                Button("从剪贴板粘贴") {
                    if let clip = NSPasteboard.general.string(forType: .string) {
                        inputText = clip
                    }
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isImporting ? "导入中..." : "导入并合并规则") {
                    isImporting = true
                    Task {
                        await onImport(inputText)
                        isImporting = false
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isImporting)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}

// MARK: - Manual Add / Edit Sheet

private struct NodeEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ProxyNode
    @State private var portText: String
    private let isEditing: Bool
    let onSave: (ProxyNode) async -> Void

    private let supportedTypes = ["vless", "vmess", "trojan", "ss", "hysteria2", "tuic", "socks5", "http", "raw"]
    private let supportedNetworks = ["", "ws", "grpc", "h2", "xhttp"]
    private let xhttpModes = ["", "auto", "packet-up", "stream-up", "stream-one"]

    init(node: ProxyNode?, onSave: @escaping (ProxyNode) async -> Void) {
        self.isEditing = node != nil
        let initial = node ?? ProxyNode(name: "", type: "vless", server: "", port: 443, tls: true)
        _draft = State(initialValue: initial)
        _portText = State(initialValue: "\(initial.port)")
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isEditing ? "编辑节点" : "手动添加节点")
                .font(.headline)

            Form {
                TextField("节点名称", text: $draft.name)
                Picker("协议类型", selection: $draft.type) {
                    ForEach(supportedTypes, id: \.self) { t in
                        Text(t.uppercased()).tag(t)
                    }
                }

                if draft.type == "raw" {
                    Section("原始 Clash Proxy YAML") {
                        TextEditor(text: $draft.rawYaml)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(minHeight: 140)
                    }
                } else {
                    TextField("服务器地址", text: $draft.server)
                    TextField("端口", text: $portText)

                    if draft.type == "socks5" || draft.type == "http" || draft.type == "tuic" {
                        TextField(draft.type == "tuic" ? "UUID" : "用户名（可选）", text: $draft.username)
                    }

                    TextField(draft.type == "vless" || draft.type == "vmess" ? "UUID" : "密码", text: $draft.password)

                    if draft.type == "ss" || draft.type == "vmess" {
                        TextField("加密方式 (cipher)", text: $draft.cipher)
                    }

                    if draft.type == "vless" {
                        TextField("Flow（如 xtls-rprx-vision）", text: $draft.flow)
                    }

                    if draft.type != "ss" {
                        Toggle("启用 TLS", isOn: $draft.tls)
                        TextField("SNI / Servername", text: $draft.sni)
                        Toggle("跳过证书校验 (skip-cert-verify)", isOn: $draft.skipCertVerify)
                    }

                    if draft.type == "vless" || draft.type == "vmess" || draft.type == "trojan" {
                        TextField("Client Fingerprint（如 chrome）", text: $draft.fingerprint)
                        Picker("传输协议 (network)", selection: $draft.network) {
                            ForEach(supportedNetworks, id: \.self) { net in
                                Text(net.isEmpty ? "TCP（默认）" : net.uppercased()).tag(net)
                            }
                        }
                        if !draft.network.isEmpty {
                            TextField(draft.network == "grpc" ? "gRPC Service Name" : "Path（如 /）", text: $draft.wsPath)
                            if draft.network != "grpc" {
                                TextField("Host（可选）", text: $draft.wsHost)
                            }
                            if draft.network == "xhttp" {
                                Picker("XHTTP Mode", selection: $draft.xhttpMode) {
                                    ForEach(xhttpModes, id: \.self) { m in
                                        Text(m.isEmpty ? "默认" : m).tag(m)
                                    }
                                }
                            }
                        }
                    }

                    if draft.type == "vless" {
                        TextField("Reality Public Key (pbk)", text: $draft.realityPublicKey)
                        TextField("Reality Short ID (sid)", text: $draft.realityShortId)
                    }

                    if draft.type == "hysteria2" {
                        TextField("Obfs（如 salamander）", text: $draft.obfs)
                        TextField("Obfs Password", text: $draft.obfsPassword)
                    }

                    Toggle("启用 UDP", isOn: $draft.udp)
                }
            }
            .formStyle(.grouped)
            .frame(maxHeight: 420)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    var toSave = draft
                    toSave.port = Int(portText.trimmingCharacters(in: .whitespaces)) ?? 443
                    if toSave.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        toSave.name = "\(toSave.protocolBadge())-\(toSave.server):\(toSave.port)"
                    }
                    Task {
                        await onSave(toSave)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.type != "raw" && draft.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}

// MARK: - YAML Preview Sheet

private struct YamlPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let yaml: String
    let path: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("合并后的配置预览（含内置分流规则）")
                        .font(.headline)
                    Text(path)
                        .font(.caption.monospaced())
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("复制 YAML") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(yaml, forType: .string)
                }
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                Text(yaml)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(NSColor.textBackgroundColor))
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
        .padding(18)
        .frame(width: 720, height: 540)
    }
}
