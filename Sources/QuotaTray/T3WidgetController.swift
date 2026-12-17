import AppKit
import SwiftUI

// MARK: - Compact Pill View for T3 Code

struct T3PillWidgetView: View {
    @ObservedObject var store: DashboardStore
    let isPopoverOpen: Bool
    let isHovered: Bool

    var body: some View {
        HStack(spacing: 8) {
            ForEach(store.accounts) { item in
                HStack(spacing: 3) {
                    Image(nsImage: BrandIcons.cardIcon(for: item.iconKind, size: 12))
                        .renderingMode(.template)
                        .foregroundStyle(iconColor(for: item))
                        .frame(width: 12, height: 12)

                    Text(percentText(for: item))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(textColor(for: item))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(backgroundFillColor)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    borderColor,
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(isHovered ? 0.45 : 0.35), radius: isHovered ? 10 : 8, x: 0, y: 2)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .animation(.easeOut(duration: 0.12), value: isPopoverOpen)
        .contentShape(Capsule())
    }

    private var backgroundFillColor: Color {
        if isPopoverOpen {
            return Color(nsColor: NSColor(calibratedRed: 0.15, green: 0.15, blue: 0.18, alpha: 0.97))
        }
        if isHovered {
            return Color(nsColor: NSColor(calibratedRed: 0.15, green: 0.15, blue: 0.18, alpha: 0.94))
        }
        return Color(nsColor: NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.13, alpha: 0.88))
    }

    private var borderColor: Color {
        if isPopoverOpen { return Color.white.opacity(0.28) }
        if isHovered { return Color.white.opacity(0.24) }
        return Color.white.opacity(0.12)
    }

    private func percentText(for item: AccountDashboardItem) -> String {
        guard let pct = item.effectivePercent else { return "--" }
        return "\(Int(pct.rounded()))%"
    }

    private func iconColor(for item: AccountDashboardItem) -> Color {
        guard let pct = item.effectivePercent else { return .white.opacity(0.45) }
        if pct <= 10 { return Color(red: 1.0, green: 0.36, blue: 0.36) }
        if pct <= 25 { return Color(red: 1.0, green: 0.68, blue: 0.25) }
        return .white.opacity(0.85)
    }

    private func textColor(for item: AccountDashboardItem) -> Color {
        guard let pct = item.effectivePercent else { return .white.opacity(0.45) }
        if pct <= 10 { return Color(red: 1.0, green: 0.45, blue: 0.45) }
        if pct <= 25 { return Color(red: 1.0, green: 0.76, blue: 0.36) }
        return .white.opacity(0.92)
    }
}

// MARK: - Interactive Draggable / Clickable Hosting View

final class InteractivePillContainerView: NSView {
    var onClick: (() -> Void)?
    var onDragDelta: ((CGSize) -> Void)?
    var onDragEnd: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?

    private var mouseDownScreenPoint: NSPoint?
    private var lastDragScreenPoint: NSPoint?
    private var didDrag = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Intercept all pointer events directly so child NSHostingView never swallows the first click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = self.convert(point, from: self.superview)
        return self.bounds.contains(localPoint) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = self.trackingArea {
            self.removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: self.bounds,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        self.addTrackingArea(area)
        self.trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        self.isHovered = true
        NSCursor.pointingHand.set()
        self.onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        self.isHovered = false
        NSCursor.arrow.set()
        self.onHoverChange?(false)
    }

    override func cursorUpdate(with event: NSEvent) {
        if self.isHovered {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        self.addCursorRect(self.bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = NSEvent.mouseLocation
        self.mouseDownScreenPoint = pt
        self.lastDragScreenPoint = pt
        self.didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = self.mouseDownScreenPoint, let last = self.lastDragScreenPoint else { return }
        let current = NSEvent.mouseLocation
        if !self.didDrag {
            let totalDist = hypot(current.x - start.x, current.y - start.y)
            if totalDist > 5.0 {
                self.didDrag = true
                NSCursor.closedHand.set()
            }
        }
        if self.didDrag {
            let dx = current.x - last.x
            let dy = current.y - last.y
            self.lastDragScreenPoint = current
            self.onDragDelta?(CGSize(width: dx, height: dy))
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            self.mouseDownScreenPoint = nil
            self.lastDragScreenPoint = nil
            if self.isHovered {
                NSCursor.pointingHand.set()
            }
        }
        if self.didDrag {
            self.didDrag = false
            self.onDragEnd?()
        } else {
            self.onClick?()
        }
    }
}

// MARK: - Borderless Floating Panel

final class FloatingOverlayPanel: NSPanel {
    private let allowsKey: Bool

    init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool,
        allowsKey: Bool
    ) {
        self.allowsKey = allowsKey
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
    }

    override var canBecomeKey: Bool { self.allowsKey }
    override var canBecomeMain: Bool { false }
}

// MARK: - T3 Widget Controller

@MainActor
final class T3WidgetController {
    private let store: DashboardStore
    private let tracker = T3WindowTracker()

    private let pillPanel: FloatingOverlayPanel
    private let pillContainer: InteractivePillContainerView
    private var pillHostingView: NSHostingView<T3PillWidgetView>

    private let popoverPanel: FloatingOverlayPanel
    private let popoverHostingView: NSHostingView<QuotaDashboardView>

    private var lastTargetFrame: NSRect?
    private var lastTargetBundleID: String?
    private var isTargetActive: Bool = false
    private var isPopoverOpen: Bool = false
    private var isPillHovered: Bool = false
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    init(store: DashboardStore) {
        self.store = store

        // Pill panel
        self.pillPanel = FloatingOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 32),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
            allowsKey: false
        )
        self.pillPanel.level = .floating
        self.pillPanel.isOpaque = false
        self.pillPanel.backgroundColor = .clear
        self.pillPanel.hasShadow = false
        self.pillPanel.hidesOnDeactivate = false
        self.pillPanel.acceptsMouseMovedEvents = true
        self.pillPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.pillPanel.appearance = NSAppearance(named: .darkAqua)

        self.pillContainer = InteractivePillContainerView(frame: .zero)
        self.pillHostingView = NSHostingView(rootView: T3PillWidgetView(store: store, isPopoverOpen: false, isHovered: false))
        self.pillHostingView.translatesAutoresizingMaskIntoConstraints = false
        self.pillContainer.addSubview(self.pillHostingView)
        NSLayoutConstraint.activate([
            self.pillHostingView.leadingAnchor.constraint(equalTo: self.pillContainer.leadingAnchor),
            self.pillHostingView.trailingAnchor.constraint(equalTo: self.pillContainer.trailingAnchor),
            self.pillHostingView.topAnchor.constraint(equalTo: self.pillContainer.topAnchor),
            self.pillHostingView.bottomAnchor.constraint(equalTo: self.pillContainer.bottomAnchor),
        ])
        self.pillPanel.contentView = self.pillContainer

        // Popover panel (opens directly above the pill)
        self.popoverPanel = FloatingOverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 312, height: 280),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
            allowsKey: true
        )
        self.popoverPanel.level = .popUpMenu
        self.popoverPanel.isOpaque = false
        self.popoverPanel.backgroundColor = .clear
        self.popoverPanel.hasShadow = true
        self.popoverPanel.hidesOnDeactivate = false
        self.popoverPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.popoverPanel.appearance = NSAppearance(named: .darkAqua)

        self.popoverHostingView = NSHostingView(
            rootView: QuotaDashboardView(store: store, showChromeBackground: true)
        )
        self.popoverPanel.contentView = self.popoverHostingView

        self.bindInteractions()
        self.observeNotifications()

        self.tracker.targetBundleIDs = store.targetBundleIDs
        self.tracker.onStateChange = { [weak self] state in
            self?.handleTrackerState(state)
        }
        self.tracker.start()
    }

    private func bindInteractions() {
        self.pillContainer.onClick = { [weak self] in
            Task { @MainActor [weak self] in
                self?.togglePopover()
            }
        }
        self.pillContainer.onDragDelta = { [weak self] delta in
            Task { @MainActor [weak self] in
                self?.handleDrag(delta: delta)
            }
        }
        self.pillContainer.onDragEnd = { [weak self] in
            Task { @MainActor [weak self] in
                self?.persistCurrentOffset()
            }
        }
        self.pillContainer.onHoverChange = { [weak self] hovered in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPillHovered = hovered
                self.updatePillView()
            }
        }
    }

    private func updatePillView() {
        self.pillHostingView.rootView = T3PillWidgetView(
            store: self.store,
            isPopoverOpen: self.isPopoverOpen,
            isHovered: self.isPillHovered
        )
    }

    private func observeNotifications() {
        NotificationCenter.default.addObserver(
            forName: .quotaDataDidUpdate,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSizesAndPosition()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .displayModeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyVisibility()
            }
        }

        NotificationCenter.default.addObserver(
            forName: .configDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.tracker.targetBundleIDs = self.store.targetBundleIDs
                self.tracker.evaluateNow()
            }
        }
    }

    private var shouldShowWidgetForMode: Bool {
        self.store.displayMode == .t3Widget || self.store.displayMode == .both
    }

    private func handleTrackerState(_ state: T3WindowTracker.TargetState) {
        self.isTargetActive = state.isActive
        self.lastTargetBundleID = state.bundleID
        self.lastTargetFrame = state.windowFrame
        self.applyVisibility()
    }

    private func applyVisibility() {
        guard self.shouldShowWidgetForMode, self.isTargetActive, self.lastTargetFrame != nil else {
            self.closePopover()
            self.pillPanel.orderOut(nil)
            return
        }

        self.refreshSizesAndPosition()
        if !self.pillPanel.isVisible {
            self.pillPanel.orderFrontRegardless()
        }
    }

    private func refreshSizesAndPosition() {
        guard let targetFrame = self.lastTargetFrame else { return }

        self.updatePillView()
        self.pillHostingView.layoutSubtreeIfNeeded()
        let pillSize = self.pillHostingView.fittingSize
        let width = max(140, ceil(pillSize.width))
        let height = max(28, ceil(pillSize.height))

        let offset = self.store.widgetOffset(for: self.lastTargetBundleID)
        let clampedX = min(
            max(targetFrame.minX + 8, targetFrame.minX + offset.x),
            max(targetFrame.minX + 8, targetFrame.maxX - width - 8)
        )
        let clampedY = min(
            max(targetFrame.minY + 8, targetFrame.minY + offset.y),
            max(targetFrame.minY + 8, targetFrame.maxY - height - 8)
        )

        self.pillPanel.setFrame(NSRect(x: clampedX, y: clampedY, width: width, height: height), display: true)

        if self.isPopoverOpen {
            self.positionPopoverAbovePill()
        }
    }

    private func handleDrag(delta: CGSize) {
        var frame = self.pillPanel.frame
        frame.origin.x += delta.width
        frame.origin.y += delta.height
        self.pillPanel.setFrame(frame, display: true)
        if self.isPopoverOpen {
            self.positionPopoverAbovePill()
        }
    }

    private func persistCurrentOffset() {
        guard let targetFrame = self.lastTargetFrame else { return }
        let frame = self.pillPanel.frame
        let newOffset = CGPoint(
            x: max(8, frame.minX - targetFrame.minX),
            y: max(8, frame.minY - targetFrame.minY)
        )
        self.store.setWidgetOffset(newOffset, for: self.lastTargetBundleID)
    }

    private func togglePopover() {
        if self.isPopoverOpen {
            self.closePopover()
        } else {
            self.openPopover()
        }
    }

    private func openPopover() {
        self.store.reloadSnapshot()
        self.isPopoverOpen = true
        self.updatePillView()
        self.positionPopoverAbovePill()
        self.popoverPanel.orderFrontRegardless()
        self.installDismissMonitors()
    }

    private func closePopover() {
        guard self.isPopoverOpen else { return }
        self.isPopoverOpen = false
        self.updatePillView()
        self.popoverPanel.orderOut(nil)
        self.removeDismissMonitors()
    }

    private func positionPopoverAbovePill() {
        self.popoverHostingView.layoutSubtreeIfNeeded()
        let size = self.popoverHostingView.fittingSize
        let width = max(312, ceil(size.width))
        let height = max(200, ceil(size.height))

        let pillFrame = self.pillPanel.frame
        var x = pillFrame.minX
        var y = pillFrame.maxY + 8.0

        if let screen = self.pillPanel.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            x = min(max(visible.minX + 8, x), visible.maxX - width - 8)
            if y + height > visible.maxY - 8 {
                y = max(visible.minY + 8, pillFrame.minY - height - 8)
            }
        }

        self.popoverPanel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    private func installDismissMonitors() {
        self.removeDismissMonitors()

        self.globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPopoverOpen else { return }
                let pt = NSEvent.mouseLocation
                if !self.popoverPanel.frame.contains(pt) && !self.pillPanel.frame.contains(pt) {
                    self.closePopover()
                }
            }
        }

        self.localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor [weak self] in
                    self?.closePopover()
                }
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let monitor = self.globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            self.globalClickMonitor = nil
        }
        if let monitor = self.localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            self.localKeyMonitor = nil
        }
    }
}
