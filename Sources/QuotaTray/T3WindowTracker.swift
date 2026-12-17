import AppKit
import CoreGraphics

@MainActor
final class T3WindowTracker {
    struct TargetState: Equatable {
        let isActive: Bool
        let bundleID: String?
        let windowFrame: NSRect?
    }

    static let targetBundleIDs: Set<String> = [
        "com.t3tools.t3code",
        "local.eugene.t3code.work.v2",
    ]

    var onStateChange: ((TargetState) -> Void)?

    private var lastState = TargetState(isActive: false, bundleID: nil, windowFrame: nil)
    private var lastActiveBundleID: String?
    private var pollTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ]
        for name in names {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.evaluateNow()
                }
            }
            self.workspaceObservers.append(obs)
        }

        // Light polling while running so window drag/resize stays snapped smoothly
        self.pollTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateNow()
            }
        }
        self.evaluateNow()
    }

    func stop() {
        self.pollTimer?.invalidate()
        self.pollTimer = nil
        let nc = NSWorkspace.shared.notificationCenter
        for obs in self.workspaceObservers {
            nc.removeObserver(obs)
        }
        self.workspaceObservers.removeAll()
    }

    func evaluateNow(keepActiveIfSelfFocused: Bool = true) {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            self.emit(TargetState(isActive: false, bundleID: nil, windowFrame: nil))
            return
        }

        let frontBundle = frontApp.bundleIdentifier ?? ""
        let selfPID = ProcessInfo.processInfo.processIdentifier

        let targetApp: NSRunningApplication?
        if Self.targetBundleIDs.contains(frontBundle) {
            targetApp = frontApp
            self.lastActiveBundleID = frontBundle
        } else if keepActiveIfSelfFocused && frontApp.processIdentifier == selfPID {
            // Keep widget visible on whichever target window was active before opening our popover
            let preferredBundle = self.lastActiveBundleID
            targetApp = NSWorkspace.shared.runningApplications.first(where: {
                $0.bundleIdentifier == preferredBundle
            }) ?? NSWorkspace.shared.runningApplications.first(where: {
                Self.targetBundleIDs.contains($0.bundleIdentifier ?? "")
            })
        } else {
            targetApp = nil
        }

        guard let app = targetApp,
              let bundleID = app.bundleIdentifier,
              let frame = Self.largestWindowFrame(for: app.processIdentifier)
        else {
            self.emit(TargetState(isActive: false, bundleID: nil, windowFrame: nil))
            return
        }

        self.emit(TargetState(isActive: true, bundleID: bundleID, windowFrame: frame))
    }

    private func emit(_ state: TargetState) {
        guard state != self.lastState else { return }
        self.lastState = state
        self.onStateChange?(state)
    }

    private static func largestWindowFrame(for pid: pid_t) -> NSRect? {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        guard primaryHeight > 0 else { return nil }

        var bestRect: NSRect?
        var bestArea: CGFloat = 0

        for info in infoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid
            else {
                continue
            }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            guard layer == 0 else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary)
            else {
                continue
            }

            // Ignore tiny helper/invisible windows
            guard cgRect.width >= 400, cgRect.height >= 250 else { continue }

            let area = cgRect.width * cgRect.height
            if area > bestArea {
                bestArea = area
                let appKitY = primaryHeight - (cgRect.origin.y + cgRect.size.height)
                bestRect = NSRect(
                    x: cgRect.origin.x,
                    y: appKitY,
                    width: cgRect.size.width,
                    height: cgRect.size.height
                )
            }
        }

        return bestRect
    }
}
