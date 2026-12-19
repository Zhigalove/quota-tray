import AppKit
import SwiftUI

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let store: DashboardStore
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let hostingView: NSHostingView<QuotaDashboardView>
    private let menuItem = NSMenuItem()

    init(store: DashboardStore) {
        self.store = store
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.hostingView = NSHostingView(rootView: QuotaDashboardView(store: store))
        super.init()

        self.statusItem.autosaveName = "quotatray-main-item"
        self.menu.delegate = self

        self.hostingView.autoresizingMask = [.width]
        self.menuItem.view = self.hostingView
        self.menu.addItem(self.menuItem)
        self.statusItem.menu = self.menu

        if let button = self.statusItem.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.setAccessibilityTitle("QuotaTray")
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

    private func applyThemeAppearance() {
        let appearance = store.themeAppearance
        menu.appearance = appearance
        // The menu window already exists when switching themes during tracking.
        hostingView.window?.appearance = appearance
        hostingView.appearance = appearance
        hostingView.window?.displayIfNeeded()
    }

    func showDashboard(above pill: NSWindow) {
        store.reloadSnapshot()
        syncHostingSize()
        let frame = pill.frame
        let size = menu.size
        let visible = pill.screen?.visibleFrame ?? frame
        let x = max(visible.minX, min(frame.minX, visible.maxX - size.width))
        let top = frame.maxY + 8 + size.height
        let y = top <= visible.maxY ? top : frame.minY - 8
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: y), in: nil)
    }

    func dismissDashboard() {
        menu.cancelTracking()
    }

    func menuWillOpen(_ menu: NSMenu) {
        self.store.reloadSnapshot()
        self.syncHostingSize()
    }

    private func syncHostingSize() {
        let targetWidth: CGFloat = 312
        self.menu.minimumWidth = targetWidth
        self.hostingView.frame = NSRect(origin: .zero, size: NSSize(width: targetWidth, height: 100))
        self.hostingView.layoutSubtreeIfNeeded()
        let size = self.hostingView.fittingSize
        self.hostingView.frame = NSRect(origin: .zero, size: NSSize(width: targetWidth, height: size.height))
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

        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let resetFont = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .regular)
        let pctAttrs: [NSAttributedString.Key: Any] = [
            .font: pctFont,
            .foregroundColor: NSColor.black,
        ]
        let resetAttrs: [NSAttributedString.Key: Any] = [
            .font: resetFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.72),
        ]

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
                BrandIcons.draw(kind: seg.iconKind, in: NSRect(x: x, y: iconY, width: iconSize, height: iconSize))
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
        statusImage.isTemplate = true

        button.attributedTitle = NSAttributedString()
        button.title = ""
        button.image = statusImage
        button.imagePosition = .imageOnly
        self.statusItem.length = ceil(totalWidth)
    }
}
