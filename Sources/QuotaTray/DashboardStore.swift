import AppKit
import Foundation

extension Notification.Name {
    static let quotaDataDidUpdate = Notification.Name("local.quotatray.dataDidUpdate")
    static let displayModeDidChange = Notification.Name("local.quotatray.displayModeDidChange")
}

@MainActor
final class DashboardStore: ObservableObject {
    @Published var accounts: [AccountDashboardItem] = []
    @Published var updatedTimeText: String = "--:--"
    @Published var frequencyBadge: String = "1m"
    @Published var isCollecting: Bool = false
    @Published var displayMode: DisplayMode {
        didSet {
            UserDefaults.standard.set(displayMode.rawValue, forKey: Self.displayModeKey)
            NotificationCenter.default.post(name: .displayModeDidChange, object: nil)
        }
    }

    func widgetOffset(for bundleID: String?) -> CGPoint {
        let defaults = UserDefaults.standard
        if let bundleID,
           let x = defaults.object(forKey: "\(Self.widgetOffsetXKey).\(bundleID)") as? Double,
           let y = defaults.object(forKey: "\(Self.widgetOffsetYKey).\(bundleID)") as? Double {
            return CGPoint(x: x, y: y)
        }
        let x = defaults.object(forKey: Self.widgetOffsetXKey) as? Double ?? 284.0
        let y = defaults.object(forKey: Self.widgetOffsetYKey) as? Double ?? 22.0
        return CGPoint(x: x, y: y)
    }

    func setWidgetOffset(_ offset: CGPoint, for bundleID: String?) {
        let defaults = UserDefaults.standard
        if let bundleID {
            defaults.set(Double(offset.x), forKey: "\(Self.widgetOffsetXKey).\(bundleID)")
            defaults.set(Double(offset.y), forKey: "\(Self.widgetOffsetYKey).\(bundleID)")
        } else {
            defaults.set(Double(offset.x), forKey: Self.widgetOffsetXKey)
            defaults.set(Double(offset.y), forKey: Self.widgetOffsetYKey)
        }
    }

    private static let displayModeKey = "quotaTray.displayMode"
    private static let widgetOffsetXKey = "quotaTray.t3WidgetOffsetX"
    private static let widgetOffsetYKey = "quotaTray.t3WidgetOffsetY"

    private var agyEmails: [String: String] = [:]
    private let baseDir: URL
    private let snapshotURL: URL
    private var stateDirFD: CInt = -1
    private var dirSource: DispatchSourceFileSystemObject?
    private var fallbackTimer: Timer?

    init() {
        let homeURL = FileManager.default.homeDirectoryForCurrentUser
        self.baseDir = homeURL.appendingPathComponent(".local/share/codexbar-acp")
        self.snapshotURL = self.baseDir.appendingPathComponent("state/snapshot.json")

        let savedMode = UserDefaults.standard.string(forKey: Self.displayModeKey)
            .flatMap(DisplayMode.init(rawValue:))
        self.displayMode = savedMode ?? .t3Widget

        self.reloadSnapshot()
        self.refreshAgyEmails()
        self.startWatchingStateDir()

        self.fallbackTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadSnapshot()
            }
        }
    }

    func resetWidgetPosition() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.widgetOffsetXKey)
        defaults.removeObject(forKey: Self.widgetOffsetYKey)
        for bundleID in T3WindowTracker.targetBundleIDs {
            defaults.removeObject(forKey: "\(Self.widgetOffsetXKey).\(bundleID)")
            defaults.removeObject(forKey: "\(Self.widgetOffsetYKey).\(bundleID)")
        }
        NotificationCenter.default.post(name: .displayModeDidChange, object: nil)
    }

    private func resolveAgyHomes() -> [(id: String, home: String)] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fm = FileManager.default
        let a1Candidate = "\(home)/.local/share/codexbar-acp/account.t5UHGXFf"
        let a2Candidate = "\(home)/.local/share/codexbar-acp/account.QwPCusBw"

        let a1 = fm.fileExists(atPath: a1Candidate) ? a1Candidate : home
        let a2 = fm.fileExists(atPath: a2Candidate) ? a2Candidate : "\(home)/.local/share/codexbar-acp/second-home"
        return [("A1", a1), ("A2", a2)]
    }

    func refreshAgyEmails() {
        let homes = self.resolveAgyHomes()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var resolved: [String: String] = [:]
            for item in homes {
                if let email = Self.readAgyEmail(homeDir: item.home) {
                    resolved[item.id] = email
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.agyEmails = resolved
                self.reloadSnapshot()
            }
        }
    }

    private nonisolated static func readAgyEmail(homeDir: String) -> String? {
        let proc = Process()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        proc.executableURL = URL(fileURLWithPath: "\(home)/.local/bin/agy")
        proc.arguments = ["login", "--status"]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = homeDir
        env["LANG"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        env["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
        env["AGY_ACP_FORCE_FILE_STORAGE"] = "1"
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8) else { return nil }
        if let range = output.range(of: #"Signed in as\s+([^\s]+)"#, options: .regularExpression) {
            let matched = String(output[range])
            let parts = matched.split(whereSeparator: { $0.isWhitespace })
            if let last = parts.last {
                return String(last).lowercased()
            }
        }
        return nil
    }

    func reloadSnapshot() {
        var decoded: SnapshotFile?
        if let data = try? Data(contentsOf: self.snapshotURL) {
            decoded = try? JSONDecoder().decode(SnapshotFile.self, from: data)
        }

        let freqRaw = decoded?.refreshFrequency
            ?? UserDefaults(suiteName: "com.steipete.codexbar")?.string(forKey: "refreshFrequency")
            ?? "oneMinute"
        self.frequencyBadge = Self.formatFrequencyBadge(freqRaw)

        if let genAt = decoded?.generatedAt, let genDate = Self.parseISO(genAt) {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm"
            self.updatedTimeText = fmt.string(from: genDate)
        }

        self.accounts = ProviderKind.allCases.map { kind in
            let entry = decoded?.accounts?[kind.rawValue]
            let payload = entry?.payload
            let fiveH = Self.extractFiveHour(from: payload)
            let week = Self.extractWeekly(from: payload)

            let subtitle: String? = switch kind {
            case .agyA1: self.agyEmails["A1"]
            case .agyA2: self.agyEmails["A2"]
            case .codex, .opencodego: nil
            }

            return AccountDashboardItem(
                id: kind.rawValue,
                kind: kind,
                title: kind.displayName,
                subtitle: subtitle,
                fiveHour: fiveH,
                weekly: week,
                lastError: entry?.lastError
            )
        }

        NotificationCenter.default.post(name: .quotaDataDidUpdate, object: nil)
    }

    func pollNow() {
        guard !self.isCollecting else { return }
        self.isCollecting = true
        let collectorPath = self.baseDir.appendingPathComponent("bin/collect_quotas.py").path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            let pythonPath = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/python3")
                ? "/opt/homebrew/bin/python3"
                : "/usr/bin/python3"
            proc.executableURL = URL(fileURLWithPath: pythonPath)
            proc.arguments = [collectorPath, "--force"]
            try? proc.run()
            proc.waitUntilExit()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isCollecting = false
                self.reloadSnapshot()
                self.refreshAgyEmails()
            }
        }
    }

    private func startWatchingStateDir() {
        let dirPath = self.baseDir.appendingPathComponent("state").path
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }
        self.stateDirFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadSnapshot()
            }
        }
        source.setCancelHandler { [weak self] in
            Task { @MainActor [weak self] in
                if let fd = self?.stateDirFD, fd >= 0 {
                    close(fd)
                    self?.stateDirFD = -1
                }
            }
        }
        source.resume()
        self.dirSource = source
    }

    private static func extractFiveHour(from payload: AccountQuotaPayload?) -> WindowSummary? {
        guard let payload else { return nil }
        let win: RateWindowPayload?
        if let p = payload.primary, p.windowMinutes == 300 {
            win = p
        } else if let s = payload.secondary, s.windowMinutes == 300 {
            win = s
        } else {
            win = payload.primary
        }
        guard let win else { return nil }
        return makeWindowSummary(id: "5h", label: "5ч", win: win)
    }

    private static func extractWeekly(from payload: AccountQuotaPayload?) -> WindowSummary? {
        guard let payload else { return nil }
        let win: RateWindowPayload?
        if let s = payload.secondary, s.windowMinutes == 10080 {
            win = s
        } else if let p = payload.primary, p.windowMinutes == 10080 {
            win = p
        } else {
            win = payload.secondary
        }
        guard let win else { return nil }
        return makeWindowSummary(id: "weekly", label: "Нед.", win: win)
    }

    private static func makeWindowSummary(id: String, label: String, win: RateWindowPayload) -> WindowSummary {
        let rem = max(0.0, min(100.0, 100.0 - win.usedPercent))
        let shortReset = formatReset(win.resetsAt, compactNonToday: true)
        let fullReset = formatReset(win.resetsAt, compactNonToday: false)
        return WindowSummary(
            id: id,
            label: label,
            remainingPercent: rem,
            resetShort: shortReset,
            resetFull: fullReset
        )
    }

    private static func formatReset(_ iso: String?, compactNonToday: Bool) -> String? {
        guard let date = parseISO(iso) else { return nil }
        let fmt = DateFormatter()
        fmt.locale = Locale.current
        fmt.timeZone = TimeZone.current
        if Calendar.current.isDateInToday(date) {
            fmt.dateFormat = "HH:mm"
        } else {
            fmt.dateFormat = compactNonToday ? "dd.MM" : "dd.MM HH:mm"
        }
        return fmt.string(from: date)
    }

    private static func parseISO(_ iso: String?) -> Date? {
        guard let iso, !iso.isEmpty else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = parser.date(from: iso) { return d }
        parser.formatOptions = [.withInternetDateTime]
        return parser.date(from: iso)
    }

    private static func formatFrequencyBadge(_ raw: String) -> String {
        switch raw {
        case "oneMinute": "1m"
        case "twoMinutes": "2m"
        case "fiveMinutes": "5m"
        case "fifteenMinutes": "15m"
        case "thirtyMinutes": "30m"
        case "manual": "manual"
        case "adaptive", "adaptiveAgentAware": "auto"
        default: raw
        }
    }
}
