import AppKit
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let store: DashboardStore
    private let statusItem: NSStatusItem
    private let hostingView: NSHostingView<QuotaDashboardView>
    private let dashboardPanel: FloatingOverlayPanel
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var anchorPillFrame: NSRect?
    private var lastDismissUptime: TimeInterval = 0
    var onDashboardDismiss: (() -> Void)?

    init(store: DashboardStore) {
        self.store = store
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.hostingView = NSHostingView(rootView: QuotaDashboardView(store: store))

        let panel = FloatingOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: QuotaDashboardLayout.width, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
            allowsKey: true
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = self.hostingView
        self.dashboardPanel = panel

        super.init()

        self.statusItem.autosaveName = "quotatray-main-item"
        if let button = self.statusItem.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.setAccessibilityTitle("QuotaTray")
            button.target = self
            button.action = #selector(self.statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp])
        }

        self.applyThemeAppearance()
        self.renderStatusBar()

        NotificationCenter.default.addObserver(
            forName: .quotaDataDidUpdate,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.renderStatusBar()
                self?.syncHostingSize()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .displayModeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.renderStatusBar()
                self?.syncHostingSize()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .themeModeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyThemeAppearance()
            }
        }
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if self.dashboardPanel.isVisible {
            self.dismissDashboard()
            return
        }
        // A click on the status item can dismiss the panel via the click monitor
        // on mouseDown before this action runs on mouseUp. Treat that as the
        // closing click instead of reopening the panel.
        if ProcessInfo.processInfo.systemUptime - self.lastDismissUptime < 0.3 {
            self.lastDismissUptime = 0
            return
        }
        self.showDashboard(above: nil)
    }

    private func applyThemeAppearance() {
        let appearance = store.themeAppearance
        dashboardPanel.appearance = appearance
        hostingView.appearance = appearance
        hostingView.window?.appearance = appearance
        hostingView.window?.displayIfNeeded()
    }

    func showDashboard(above pill: NSWindow?) {
        store.reloadSnapshot()
        syncHostingSize()
        applyThemeAppearance()

        let margin = QuotaDashboardLayout.panelMargin
        let visible = (pill?.screen ?? statusItem.button?.window?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let availableSize = NSSize(
            width: max(1, visible.width - margin * 2),
            height: max(1, visible.height - margin * 2)
        )
        let size = NSSize(
            width: min(QuotaDashboardLayout.width, availableSize.width),
            height: min(ceil(hostingView.fittingSize.height), availableSize.height)
        )

        let origin: NSPoint
        if let pill {
            let frame = pill.frame
            let x = max(visible.minX + margin, min(frame.minX, visible.maxX - size.width - margin))
            let aboveY = frame.maxY + margin
            let y = aboveY + size.height <= visible.maxY - margin
                ? aboveY
                : max(visible.minY + margin, frame.minY - size.height - margin)
            origin = NSPoint(x: x, y: y)
            self.anchorPillFrame = frame
        } else {
            let buttonFrame = self.statusItemScreenFrame() ?? NSRect(
                x: visible.maxX - size.width,
                y: visible.maxY,
                width: size.width,
                height: 24
            )
            let centeredX = buttonFrame.midX - size.width / 2
            let x = max(visible.minX + margin, min(centeredX, visible.maxX - size.width - margin))
            let y = max(visible.minY + margin, visible.maxY - size.height - margin)
            origin = NSPoint(x: x, y: y)
            self.anchorPillFrame = nil
        }

        dashboardPanel.setFrame(NSRect(origin: origin, size: size), display: true)
        dashboardPanel.invalidateShadow()
        dashboardPanel.orderFrontRegardless()
        dashboardPanel.makeKey()
        installDismissMonitors()
    }

    func dismissDashboard() {
        guard dashboardPanel.isVisible else { return }
        self.lastDismissUptime = ProcessInfo.processInfo.systemUptime
        removeDismissMonitors()
        dashboardPanel.orderOut(nil)
        self.anchorPillFrame = nil
        onDashboardDismiss?()
    }

    private func statusItemScreenFrame() -> NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        let rectInWindow = button.convert(button.bounds, to: nil)
        return window.convertToScreen(rectInWindow)
    }

    private func syncHostingSize() {
        let targetWidth = QuotaDashboardLayout.width
        hostingView.frame = NSRect(origin: .zero, size: NSSize(width: targetWidth, height: 100))
        hostingView.layoutSubtreeIfNeeded()
        let size = NSSize(width: targetWidth, height: max(1, ceil(hostingView.fittingSize.height)))
        hostingView.frame = NSRect(origin: .zero, size: size)

        if dashboardPanel.isVisible {
            let old = dashboardPanel.frame
            let newFrame = NSRect(
                x: old.minX,
                y: old.maxY - size.height,
                width: size.width,
                height: size.height
            )
            dashboardPanel.setFrame(newFrame, display: true)
            dashboardPanel.invalidateShadow()
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let pt = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.dashboardPanel.isVisible else { return }
                if let statusFrame = self.statusItemScreenFrame(), statusFrame.insetBy(dx: -4, dy: -4).contains(pt) { return }
                if let pillFrame = self.anchorPillFrame, pillFrame.contains(pt) { return }
                self.dismissDashboard()
            }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let pt = NSEvent.mouseLocation
            let eventWindow = event.window
            Task { @MainActor [weak self] in
                guard let self, self.dashboardPanel.isVisible else { return }
                if eventWindow === self.dashboardPanel { return }
                if eventWindow === self.statusItem.button?.window { return }
                if self.dashboardPanel.frame.contains(pt) { return }
                if let pillFrame = self.anchorPillFrame, pillFrame.contains(pt) { return }
                if let statusFrame = self.statusItemScreenFrame(), statusFrame.insetBy(dx: -4, dy: -4).contains(pt) { return }
                self.dismissDashboard()
            }
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in
                    self?.dismissDashboard()
                }
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            self.globalClickMonitor = nil
        }
        if let monitor = localClickMonitor {
            NSEvent.removeMonitor(monitor)
            self.localClickMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            self.localKeyMonitor = nil
        }
    }

    private func renderStatusBar() {
        guard let button = self.statusItem.button else { return }

        if self.store.displayMode == .t3Widget {
            // Compact 1-icon indicator in menu bar (no wide string)
            button.attributedTitle = NSAttributedString()
            button.title = ""
            button.image = BrandIcons.compactTrayIcon()
            button.imagePosition = .imageOnly
            self.statusItem.length = 24
            return
        }

        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let normalTextColor: NSColor = isDark
            ? NSColor(calibratedWhite: 1.0, alpha: 0.92)
            : NSColor(calibratedWhite: 0.0, alpha: 0.86)
        let iconColor: NSColor = isDark
            ? NSColor(calibratedWhite: 1.0, alpha: 0.85)
            : NSColor(calibratedWhite: 0.0, alpha: 0.75)
        let resetColor: NSColor = isDark
            ? NSColor(calibratedWhite: 1.0, alpha: 0.70)
            : NSColor(calibratedWhite: 0.0, alpha: 0.68)
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let resetFont = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .regular)
        let resetAttrs: [NSAttributedString.Key: Any] = [
            .font: resetFont,
            .foregroundColor: resetColor,
        ]

        func pctColor(for item: AccountDashboardItem) -> NSColor {
            guard let pct = item.colorBasisPercent else {
                return isDark
                    ? NSColor(calibratedWhite: 1.0, alpha: 0.45)
                    : NSColor(calibratedWhite: 0.0, alpha: 0.45)
            }
            if pct <= 10 {
                return isDark
                    ? NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.45, alpha: 1.0)
                    : NSColor(calibratedRed: 0.80, green: 0.15, blue: 0.15, alpha: 1.0)
            }
            if pct <= 25 {
                return isDark
                    ? NSColor(calibratedRed: 1.0, green: 0.76, blue: 0.36, alpha: 1.0)
                    : NSColor(calibratedRed: 0.78, green: 0.40, blue: 0.02, alpha: 1.0)
            }
            return normalTextColor
        }

        let iconSize: CGFloat = 14.0
        let iconTextGap: CGFloat = 2.0
        let pctResetGap: CGFloat = 2.5
        let itemGap: CGFloat = 8.5
        let barHeight: CGFloat = 18.0

        struct Segment {
            let iconKind: ProviderIconKind
            let pct: NSAttributedString
            let reset: NSAttributedString?
        }

        var segments: [Segment] = []
        var totalWidth: CGFloat = 2.0

        for item in self.store.accounts {
            let pctText: String
            if let pct = item.effectivePercent {
                pctText = "\(Int(pct.rounded()))%"
            } else {
                pctText = "--%"
            }
            let resetText = item.effectiveResetShort

            let pctAttrs: [NSAttributedString.Key: Any] = [
                .font: pctFont,
                .foregroundColor: pctColor(for: item),
            ]
            let pctAttr = NSAttributedString(string: pctText, attributes: pctAttrs)
            let resetAttr = resetText.map { NSAttributedString(string: $0, attributes: resetAttrs) }

            var segWidth = iconSize + iconTextGap + ceil(pctAttr.size().width)
            if let resetAttr {
                segWidth += pctResetGap + ceil(resetAttr.size().width)
            }
            segments.append(Segment(iconKind: item.iconKind, pct: pctAttr, reset: resetAttr))
            totalWidth += segWidth
        }

        if segments.count > 1 {
            totalWidth += itemGap * CGFloat(segments.count - 1)
        }
        totalWidth += 2.0

        let statusImage = NSImage(size: NSSize(width: ceil(totalWidth), height: barHeight), flipped: true) { _ in
            var x: CGFloat = 2.0
            for (idx, seg) in segments.enumerated() {
                if idx > 0 {
                    x += itemGap
                }

                let iconY = ((barHeight - iconSize) / 2.0).rounded()
                BrandIcons.draw(kind: seg.iconKind, in: NSRect(x: x, y: iconY, width: iconSize, height: iconSize), color: iconColor)
                x += iconSize + iconTextGap

                let pctSize = seg.pct.size()
                let pctY = ((barHeight - pctSize.height) / 2.0).rounded()
                seg.pct.draw(at: NSPoint(x: x, y: pctY))
                x += ceil(pctSize.width)

                if let reset = seg.reset {
                    x += pctResetGap
                    let resetSize = reset.size()
                    let resetY = ((barHeight - resetSize.height) / 2.0).rounded() + 0.5
                    reset.draw(at: NSPoint(x: x, y: resetY))
                    x += ceil(resetSize.width)
                }
            }
            return true
        }
        statusImage.isTemplate = false

        button.attributedTitle = NSAttributedString()
        button.title = ""
        button.image = statusImage
        button.imagePosition = .imageOnly
        self.statusItem.length = ceil(totalWidth)
    }
}
