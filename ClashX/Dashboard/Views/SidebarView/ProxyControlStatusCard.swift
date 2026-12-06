//
//  ProxyControlStatusCard.swift
//  ClashX Meta (Personal Enhanced)
//
//  Always-visible proxy takeover status & one-click ON/OFF control card pinned
//  at the bottom of the Dashboard sidebar.
//

import SwiftUI

struct ProxyControlStatusCard: View {
    @ObservedObject private var proxyManager = ProxyManager.shared
    @State private var isToggling = false
    @State private var currentMode: ClashProxyMode = ConfigOverride.shared.mode
    @State private var kernelOperational: Bool = ConfigManager.shared.kernelState.isOperational

    private var isTakingOver: Bool {
        proxyManager.runtimeSystemProxyActive || proxyManager.runtimeTunActive
    }

    private var statusColor: Color {
        if !kernelOperational { return .red }
        if isTakingOver { return .green }
        if proxyManager.runtimeSystemProxySetByOther { return .orange }
        return .secondary
    }

    private var statusTitle: String {
        if !kernelOperational { return "内核未运行" }
        if isTakingOver { return "代理已开启" }
        if proxyManager.runtimeSystemProxySetByOther { return "其他代理占用" }
        return "代理已关闭"
    }

    private var statusSubtitle: String {
        if !kernelOperational { return "请检查内核或配置" }
        switch (proxyManager.runtimeTunActive, proxyManager.runtimeSystemProxyActive) {
        case (true, true):
            return "TUN + 系统代理（混合接管）"
        case (true, false):
            return "TUN 全局虚拟网卡"
        case (false, true):
            return "系统 HTTP/SOCKS 代理"
        case (false, false):
            if proxyManager.runtimeSystemProxySetByOther {
                return "请先退掉其他代理再开启"
            }
            return "内核待命中，未接管流量"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            statusHeader
            masterButton
            granularSwitches
            modePicker
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.85))
        .cornerRadius(9)
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(statusColor.opacity(isTakingOver ? 0.45 : 0.15), lineWidth: 1)
        )
        .onAppear {
            syncLocalState()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ClashKernelStateChanged"))) { _ in
            syncLocalState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .reloadDashboard)) { _ in
            syncLocalState()
        }
    }

    private var statusHeader: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(statusTitle)
                    .font(.caption.weight(.semibold))
                Text(statusSubtitle)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var masterButton: some View {
        Button {
            Task { await toggleMasterProxy() }
        } label: {
            HStack(spacing: 5) {
                if isToggling {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: isTakingOver ? "stop.circle.fill" : "play.circle.fill")
                }
                Text(isTakingOver ? "停止代理" : "开启代理")
                    .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(isTakingOver ? .red : .accentColor)
        .controlSize(.small)
        .disabled(isToggling || !kernelOperational)
    }

    private var systemProxyBinding: Binding<Bool> {
        Binding(
            get: { proxyManager.runtimeSystemProxyActive },
            set: { enabled in
                Task {
                    isToggling = true
                    await proxyManager.setSystemProxyEnabled(enabled)
                    isToggling = false
                }
            }
        )
    }

    private var tunBinding: Binding<Bool> {
        Binding(
            get: { proxyManager.runtimeTunActive },
            set: { enabled in
                Task {
                    isToggling = true
                    await proxyManager.setTunEnabled(enabled)
                    isToggling = false
                }
            }
        )
    }

    private var granularSwitches: some View {
        VStack(spacing: 4) {
            HStack {
                Text("系统代理")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Toggle("", isOn: systemProxyBinding)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .disabled(isToggling || !kernelOperational)
            }

            HStack {
                Text("TUN 全局")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Toggle("", isOn: tunBinding)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .disabled(isToggling || !kernelOperational)
            }
        }
    }

    private var modePicker: some View {
        Picker("模式", selection: $currentMode) {
            Text("规则").tag(ClashProxyMode.rule)
            Text("全局").tag(ClashProxyMode.global)
            Text("直连").tag(ClashProxyMode.direct)
        }
        .pickerStyle(.segmented)
        .controlSize(.mini)
        .labelsHidden()
        .onChange(of: currentMode) { newMode in
            guard ConfigOverride.shared.mode != newMode else { return }
            ConfigOverride.shared.mode = newMode
            Task {
                await ConfigReloadManager.shared.selectOutBoundModeWithMenory()
                WidgetSnapshotPublisher.shared.publishSnapshot(forceReloadTimeline: true)
            }
        }
    }

    private func syncLocalState() {
        kernelOperational = ConfigManager.shared.kernelState.isOperational
        currentMode = ConfigOverride.shared.mode
        proxyManager.syncSystemProxyState()
    }

    private func toggleMasterProxy() async {
        isToggling = true
        defer { isToggling = false }

        if isTakingOver {
            if proxyManager.runtimeSystemProxyActive {
                await proxyManager.setSystemProxyEnabled(false)
            }
            if proxyManager.runtimeTunActive {
                await proxyManager.setTunEnabled(false)
            }
        } else {
            await proxyManager.setSystemProxyEnabled(true)
            await proxyManager.setTunEnabled(true)
        }
    }
}
