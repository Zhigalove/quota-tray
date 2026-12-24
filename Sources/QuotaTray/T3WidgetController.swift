import AppKit
import SwiftUI

// MARK: - Compact Pill View for T3 Code

struct T3PillWidgetView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var store: DashboardStore
    let isPopoverOpen: Bool
    let isHovered: Bool
    var isRepositioning: Bool = false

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
        .background(Capsule(style: .continuous).fill(backgroundTintColor))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(isRepositioning ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .animation(.easeOut(duration: 0.12), value: isPopoverOpen)
        .contentShape(Capsule())
    }

    private var isDark: Bool {
        colorScheme == .dark
    }

    private var backgroundTintColor: Color {
        if isDark {
            if isPopoverOpen { return Color(white: 0.26).opacity(0.96) }
            if isHovered { return Color(white: 0.22).opacity(0.96) }
            return Color(white: 0.17).opacity(0.94)
        } else {
            if isPopoverOpen { return Color(white: 0.90).opacity(0.96) }
            if isHovered { return Color(white: 0.93).opacity(0.96) }
            return Color(white: 0.965).opacity(0.94)
        }
    }

    private func percentText(for item: AccountDashboardItem) -> String {
        guard let pct = item.effectivePercent else { return "--" }
        return "\(Int(pct.rounded()))%"
    }

    private func iconColor(for item: AccountDashboardItem) -> Color {
        guard let pct = item.colorBasisPercent else {
            return isDark ? .white.opacity(0.45) : .black.opacity(0.35)
        }
        if pct <= 10 {
            return isDark ? Color(red: 1.0, green: 0.36, blue: 0.36) : Color(red: 0.84, green: 0.18, blue: 0.18)
        }
        if pct <= 25 {
            return isDark ? Color(red: 1.0, green: 0.68, blue: 0.25) : Color(red: 0.84, green: 0.45, blue: 0.04)
        }
        return isDark ? .white.opacity(0.85) : .black.opacity(0.75)
    }

    private func textColor(for item: AccountDashboardItem) -> Color {
        guard let pct = item.colorBasisPercent else {
            return isDark ? .white.opacity(0.45) : .black.opacity(0.40)
        }
        if pct <= 10 {
            return isDark ? Color(red: 1.0, green: 0.45, blue: 0.45) : Color(red: 0.80, green: 0.15, blue: 0.15)
        }
        if pct <= 25 {
            return isDark ? Color(red: 1.0, green: 0.76, blue: 0.36) : Color(red: 0.78, green: 0.40, blue: 0.02)
        }
        return isDark ? .white.opacity(0.92) : .black.opacity(0.86)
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
    var allowsKey: Bool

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

    private let positionModel: WidgetPositionModel
    private let settingsPanel: NSPanel

    private let tray: MenuBarController

    private var lastTargetFrame: NSRect?
    private var lastTargetBundleID: String?
    private var isTargetActive: Bool = false
    private var isPopoverOpen: Bool = false
    private var isPillHovered: Bool = false
    private var isRepositioning: Bool = false

    init(store: DashboardStore, tray: MenuBarController) {
        self.tray = tray
        self.store = store

        self.positionModel = WidgetPositionModel()
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 150),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Позиция виджета"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let settingsHosting = NSHostingView(rootView: WidgetPositionSettingsView(model: self.positionModel))
        settingsHosting.layoutSubtreeIfNeeded()
        let settingsSize = settingsHosting.fittingSize
        settingsHosting.frame = NSRect(origin: .zero, size: settingsSize)
        panel.contentView = settingsHosting
        panel.setContentSize(settingsSize)
        self.settingsPanel = panel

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

        self.applyThemeAppearance()
        self.bindInteractions()
        self.observeNotifications()

        self.tracker.targetBundleIDs = store.targetBundleIDs
        self.tracker.onStateChange = { [weak self] state in
            self?.handleTrackerState(state)
        }
        self.tray.onDashboardDismiss = { [weak self] in
            guard let self else { return }
            self.isPopoverOpen = false
            self.updatePillView()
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
        self.positionModel.onNudge = { [weak self] dx, dy in
            Task { @MainActor [weak self] in
                self?.nudgeWidget(dx: dx, dy: dy)
            }
        }
        self.positionModel.onSetOffset = { [weak self] x, y in
            Task { @MainActor [weak self] in
                self?.applyOffset(CGPoint(x: x, y: y))
            }
        }
        self.positionModel.onReset = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyOffset(self.store.savedDefaultWidgetOffset)
            }
        }
        self.positionModel.onSaveDefault = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let offset = self.currentOffset else { return }
                self.store.setDefaultWidgetOffset(offset)
            }
        }
        self.positionModel.onDone = { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishPositioning(reactivateTarget: true)
            }
        }
    }

    private func updatePillView() {
        self.pillHostingView.rootView = T3PillWidgetView(
            store: self.store,
            isPopoverOpen: self.isPopoverOpen,
            isHovered: self.isPillHovered,
            isRepositioning: self.isRepositioning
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
            forName: .themeModeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyThemeAppearance()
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

        NotificationCenter.default.addObserver(
            forName: .repositionWidgetRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tray.dismissDashboard()
                self.showPositionSettings()
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: self.settingsPanel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.finishPositioning(reactivateTarget: false)
            }
        }
    }

    private func showPositionSettings() {
        guard self.shouldShowWidgetForMode, self.pillPanel.isVisible, self.lastTargetFrame != nil else { return }
        if self.isRepositioning {
            NSApp.activate(ignoringOtherApps: true)
            self.settingsPanel.makeKeyAndOrderFront(nil)
            return
        }

        self.isRepositioning = true
        self.updatePillView()
        let offset = self.currentOffset ?? self.store.widgetOffset(for: self.lastTargetBundleID)
        self.positionModel.updateFromController(offset: offset)

        let size = self.settingsPanel.frame.size
        let visible = self.pillPanel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var originX = self.pillPanel.frame.minX
        var originY = self.pillPanel.frame.minY - size.height - 10
        if originY < visible.minY + 8 {
            originY = self.pillPanel.frame.maxY + 10
        }
        originX = max(visible.minX + 8, min(originX, visible.maxX - size.width - 8))
        originY = max(visible.minY + 8, min(originY, visible.maxY - size.height - 8))
        self.settingsPanel.setFrameOrigin(NSPoint(x: originX, y: originY))
        self.settingsPanel.appearance = self.store.themeAppearance

        self.settingsPanel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        self.settingsPanel.makeKeyAndOrderFront(nil)
    }

    private func finishPositioning(reactivateTarget: Bool) {
        guard self.isRepositioning else { return }
        self.persistCurrentOffset()
        self.isRepositioning = false
        self.settingsPanel.orderOut(nil)
        self.updatePillView()
        if reactivateTarget, let bundleID = self.lastTargetBundleID {
            NSWorkspace.shared.runningApplications
                .first(where: { $0.bundleIdentifier == bundleID })?
                .activate(options: [])
        }
    }

    private func applyThemeAppearance() {
        self.pillPanel.appearance = store.themeAppearance
        self.settingsPanel.appearance = store.themeAppearance
        self.updatePillView()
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
            if self.isPopoverOpen { self.tray.dismissDashboard() }
            self.finishPositioning(reactivateTarget: false)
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
        let origin = self.clampedOrigin(
            for: offset,
            targetFrame: targetFrame,
            size: CGSize(width: width, height: height)
        )
        self.pillPanel.setFrame(NSRect(origin: origin, size: CGSize(width: width, height: height)), display: true)
        if self.isRepositioning {
            self.positionModel.updateFromController(offset: CGPoint(
                x: origin.x - targetFrame.minX,
                y: origin.y - targetFrame.minY
            ))
        }
    }

    private var currentOffset: CGPoint? {
        guard let targetFrame = self.lastTargetFrame else { return nil }
        let frame = self.pillPanel.frame
        return CGPoint(x: frame.minX - targetFrame.minX, y: frame.minY - targetFrame.minY)
    }

    private func clampedOrigin(for offset: CGPoint, targetFrame: NSRect, size: CGSize) -> NSPoint {
        let clampedX = min(
            max(targetFrame.minX + 8, targetFrame.minX + offset.x),
            max(targetFrame.minX + 8, targetFrame.maxX - size.width - 8)
        )
        let clampedY = min(
            max(targetFrame.minY + 8, targetFrame.minY + offset.y),
            max(targetFrame.minY + 8, targetFrame.maxY - size.height - 8)
        )
        return NSPoint(x: clampedX, y: clampedY)
    }

    private func applyOffset(_ offset: CGPoint) {
        guard let targetFrame = self.lastTargetFrame else { return }
        let size = self.pillPanel.frame.size
        let origin = self.clampedOrigin(for: offset, targetFrame: targetFrame, size: size)
        self.pillPanel.setFrameOrigin(origin)
        let actual = CGPoint(x: origin.x - targetFrame.minX, y: origin.y - targetFrame.minY)
        self.store.setWidgetOffset(actual, for: self.lastTargetBundleID)
        self.positionModel.updateFromController(offset: actual)
    }

    private func nudgeWidget(dx: CGFloat, dy: CGFloat) {
        guard let current = self.currentOffset else { return }
        self.applyOffset(CGPoint(x: current.x + dx, y: current.y + dy))
    }

    private func handleDrag(delta: CGSize) {
        guard let targetFrame = self.lastTargetFrame else { return }
        let frame = self.pillPanel.frame
        let proposed = CGPoint(
            x: frame.minX - targetFrame.minX + delta.width,
            y: frame.minY - targetFrame.minY + delta.height
        )
        let origin = self.clampedOrigin(for: proposed, targetFrame: targetFrame, size: frame.size)
        self.pillPanel.setFrameOrigin(origin)
        if self.isRepositioning {
            self.positionModel.updateFromController(offset: CGPoint(
                x: origin.x - targetFrame.minX,
                y: origin.y - targetFrame.minY
            ))
        }
    }

    private func persistCurrentOffset() {
        guard let offset = self.currentOffset else { return }
        self.store.setWidgetOffset(offset, for: self.lastTargetBundleID)
        self.positionModel.updateFromController(offset: offset)
    }

    private func togglePopover() {
        if isPopoverOpen {
            tray.dismissDashboard()
            return
        }
        if self.isRepositioning { return }
        isPopoverOpen = true
        updatePillView()
        tray.showDashboard(above: pillPanel)
    }
}
