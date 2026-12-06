//
//  StatusMenuOrganizer.swift
//  ClashX Meta (Personal Enhanced)
//
//  Simplifies the top-level macOS menu bar dropdown into a clean Shadowrocket-like
//  layout, moving secondary/advanced controls into a neatly grouped "更多" submenu
//  without breaking any Storyboard IBOutlets/IBActions or MenuItemFactory indices.
//

import Cocoa
import RxSwift

@MainActor
final class StatusMenuOrganizer: NSObject {
    static let shared = StatusMenuOrganizer()

    private var installed = false
    private var masterProxyItem: NSMenuItem?
    private var isToggling = false
    private let disposeBag = DisposeBag()

    private override init() {
        super.init()
    }

    func installIfNeeded(on app: AppDelegate) {
        guard !installed, let statusMenu = app.statusMenu else { return }
        installed = true

        // 1. Identify anchor items that MUST stay at top-level
        let topKeepSet: Set<ObjectIdentifier> = [
            ObjectIdentifier(app.proxyModeMenuItem),
            ObjectIdentifier(app.separatorLineTop),
            ObjectIdentifier(app.sepatatorLineEndProxySelect),
            ObjectIdentifier(app.dashboardMenuItem),
        ]

        // Locate Quit item (last non-separator item with terminate: action)
        let quitItem = statusMenu.items.last(where: { !$0.isSeparatorItem })

        // Collect every item AFTER sepatatorLineEndProxySelect (excluding dashboard & quit)
        guard let afterProxySepIdx = statusMenu.items.firstIndex(of: app.sepatatorLineEndProxySelect) else {
            return
        }

        var secondaryItems: [NSMenuItem] = []
        var itemsToRemove: [NSMenuItem] = []

        for idx in (afterProxySepIdx + 1)..<statusMenu.items.count {
            let item = statusMenu.items[idx]
            if topKeepSet.contains(ObjectIdentifier(item)) {
                continue
            }
            if let quitItem, item === quitItem {
                continue
            }
            itemsToRemove.append(item)
            secondaryItems.append(item)
        }

        // Remove moved items from top-level menu
        for item in itemsToRemove {
            statusMenu.removeItem(item)
        }

        // Trim leading/trailing/duplicate separators inside "更多"
        let cleanedSecondary = cleanSeparators(secondaryItems)

        // Build "更多" submenu
        let moreMenu = NSMenu(title: "更多")
        for item in cleanedSecondary {
            moreMenu.addItem(item)
        }
        let moreItem = NSMenuItem(title: "更多", action: nil, keyEquivalent: "")
        moreItem.submenu = moreMenu

        // Insert "更多" right after Dashboard, followed by a crisp separator before Quit
        if let dashIdx = statusMenu.items.firstIndex(of: app.dashboardMenuItem) {
            statusMenu.insertItem(moreItem, at: dashIdx + 1)
            if let quitItem, let qIdx = statusMenu.items.firstIndex(of: quitItem),
               qIdx > 0, !statusMenu.items[qIdx - 1].isSeparatorItem {
                statusMenu.insertItem(.separator(), at: qIdx)
            }
        } else {
            statusMenu.addItem(moreItem)
        }

        // 2. Insert one-click Master Proxy ON/OFF item at the very top (index 0)
        let masterItem = NSMenuItem(
            title: "代理已关闭 · 点击开启",
            action: #selector(handleMasterProxyToggle),
            keyEquivalent: ""
        )
        masterItem.target = self
        statusMenu.insertItem(masterItem, at: 0)
        self.masterProxyItem = masterItem

        // 3. Observe live proxy & kernel state changes
        ProxyManager.shared.stateDidChange
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] _ in
                self?.refreshMasterItem()
            })
            .disposed(by: disposeBag)

        NotificationCenter.default.addObserver(
            forName: Notification.Name("ClashKernelStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshMasterItem()
            }
        }

        refreshMasterItem()
    }

    func refreshMasterItem() {
        guard let item = masterProxyItem else { return }
        let coreRunning = ConfigManager.shared.kernelState.isOperational
        let pm = ProxyManager.shared
        let tunOn = pm.runtimeTunActive
        let sysOn = pm.runtimeSystemProxyActive
        let takingOver = tunOn || sysOn

        if isToggling {
            item.title = "正在切换代理状态..."
            item.isEnabled = false
            item.image = statusDotImage(color: .systemOrange)
            return
        }

        item.isEnabled = coreRunning
        if !coreRunning {
            item.title = "内核未运行"
            item.image = statusDotImage(color: .systemRed)
        } else if takingOver {
            let modeDesc: String
            switch (tunOn, sysOn) {
            case (true, true): modeDesc = "TUN + 系统代理"
            case (true, false): modeDesc = "TUN"
            case (false, true): modeDesc = "系统代理"
            default: modeDesc = ""
            }
            item.title = "代理已开启 (\(modeDesc)) · 点击停止"
            item.image = statusDotImage(color: .systemGreen)
        } else if pm.runtimeSystemProxySetByOther {
            item.title = "其他代理占用中 · 点击接管"
            item.image = statusDotImage(color: .systemOrange)
        } else {
            item.title = "代理已关闭 · 点击开启"
            item.image = statusDotImage(color: .secondaryLabelColor)
        }
    }

    @objc private func handleMasterProxyToggle() {
        guard !isToggling else { return }
        isToggling = true
        refreshMasterItem()

        Task { @MainActor in
            defer {
                self.isToggling = false
                self.refreshMasterItem()
            }
            let pm = ProxyManager.shared
            let takingOver = pm.runtimeTunActive || pm.runtimeSystemProxyActive
            if takingOver {
                if pm.runtimeSystemProxyActive {
                    await pm.setSystemProxyEnabled(false)
                }
                if pm.runtimeTunActive {
                    await pm.setTunEnabled(false)
                }
            } else {
                await pm.setSystemProxyEnabled(true)
                await pm.setTunEnabled(true)
            }
        }
    }

    private func cleanSeparators(_ items: [NSMenuItem]) -> [NSMenuItem] {
        var result: [NSMenuItem] = []
        for item in items {
            if item.isSeparatorItem {
                if result.isEmpty || result.last?.isSeparatorItem == true {
                    continue
                }
            }
            result.append(item)
        }
        while result.last?.isSeparatorItem == true {
            result.removeLast()
        }
        return result
    }

    private func statusDotImage(color: NSColor) -> NSImage? {
        let size = NSSize(width: 9, height: 9)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
