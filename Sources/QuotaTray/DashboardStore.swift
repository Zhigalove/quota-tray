import AppKit
import Foundation

extension Notification.Name {
    static let quotaDataDidUpdate = Notification.Name("local.quotatray.dataDidUpdate")
    static let displayModeDidChange = Notification.Name("local.quotatray.displayModeDidChange")
    static let themeModeDidChange = Notification.Name("local.quotatray.themeModeDidChange")
    static let configDidChange = Notification.Name("local.quotatray.configDidChange")
    static let repositionWidgetRequested = Notification.Name("local.quotatray.repositionWidgetRequested")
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
    @Published var themeMode: ThemeMode {
        didSet {
            UserDefaults.standard.set(themeMode.rawValue, forKey: Self.themeModeKey)
            NotificationCenter.default.post(name: .themeModeDidChange, object: nil)
        }
    }

    private(set) var config: AppConfig = .defaultConfig

    var targetBundleIDs: Set<String> {
        let list = self.config.targetApps ?? AppConfig.defaultConfig.targetApps ?? []
        return Set(list.filter { !$0.isEmpty })
    }

    static let defaultWidgetOffset = CGPoint(x: 264, y: 8)

    var savedDefaultWidgetOffset: CGPoint {
        let defaults = UserDefaults.standard
        let x = defaults.object(forKey: Self.defaultOffsetXKey) as? Double ?? Double(Self.defaultWidgetOffset.x)
        let y = defaults.object(forKey: Self.defaultOffsetYKey) as? Double ?? Double(Self.defaultWidgetOffset.y)
        return CGPoint(x: x, y: y)
    }

    func setDefaultWidgetOffset(_ offset: CGPoint) {
        let defaults = UserDefaults.standard
        defaults.set(Double(offset.x), forKey: Self.defaultOffsetXKey)
        defaults.set(Double(offset.y), forKey: Self.defaultOffsetYKey)
    }

    func widgetOffset(for bundleID: String?) -> CGPoint {
        let defaults = UserDefaults.standard
        if let bundleID,
           let x = defaults.object(forKey: "\(Self.widgetOffsetXKey).\(bundleID)") as? Double,
           let y = defaults.object(forKey: "\(Self.widgetOffsetYKey).\(bundleID)") as? Double {
            return CGPoint(x: x, y: y)
        }
        let fallback = self.savedDefaultWidgetOffset
        let x = defaults.object(forKey: Self.widgetOffsetXKey) as? Double ?? Double(fallback.x)
        let y = defaults.object(forKey: Self.widgetOffsetYKey) as? Double ?? Double(fallback.y)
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
    private static let themeModeKey = "quotaTray.themeMode"
    private static let widgetOffsetXKey = "quotaTray.t3WidgetOffsetX"
    private static let widgetOffsetYKey = "quotaTray.t3WidgetOffsetY"
    private static let defaultOffsetXKey = "quotaTray.defaultWidgetOffsetX"
    private static let defaultOffsetYKey = "quotaTray.defaultWidgetOffsetY"

    private var agyEmails: [String: String] = [:]
    private let configURL: URL
    private let baseDir: URL
    private let snapshotURL: URL
    private var stateDirFD: CInt = -1
    private var dirSource: DispatchSourceFileSystemObject?
    private var fallbackTimer: Timer?

    init() {
        let homeURL = FileManager.default.homeDirectoryForCurrentUser
        self.configURL = homeURL.appendingPathComponent(".config/quotatray/config.json")
        self.baseDir = homeURL.appendingPathComponent(".local/share/quotatray")
        self.snapshotURL = self.baseDir.appendingPathComponent("state/snapshot.json")

        let loadedConfig = Self.loadConfig(from: self.configURL)
        self.config = loadedConfig

        let savedMode = UserDefaults.standard.string(forKey: Self.displayModeKey)
            .flatMap(DisplayMode.init(rawValue:))
        let configMode = loadedConfig.displayMode.flatMap(DisplayMode.init(rawValue:))
        self.displayMode = savedMode ?? configMode ?? .t3Widget

        let savedTheme = UserDefaults.standard.string(forKey: Self.themeModeKey)
            .flatMap(ThemeMode.init(rawValue:))
        let configTheme = loadedConfig.theme.flatMap(ThemeMode.init(rawValue:))
        self.themeMode = savedTheme ?? configTheme ?? .auto

        self.reloadSnapshot()
        self.refreshAgyEmails()
        self.startWatchingStateDir()

        self.fallbackTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadSnapshot()
            }
        }
    }

    var themeAppearance: NSAppearance? {
        switch themeMode {
        case .auto: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    func cycleThemeMode() {
        self.themeMode = self.themeMode.next
    }

    func resetWidgetPosition() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.widgetOffsetXKey)
        defaults.removeObject(forKey: Self.widgetOffsetYKey)
        for bundleID in self.targetBundleIDs {
            defaults.removeObject(forKey: "\(Self.widgetOffsetXKey).\(bundleID)")
            defaults.removeObject(forKey: "\(Self.widgetOffsetYKey).\(bundleID)")
        }
        NotificationCenter.default.post(name: .displayModeDidChange, object: nil)
    }

    private static func loadConfig(from url: URL) -> AppConfig {
        guard let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode(AppConfig.self, from: data)
        else {
            return .defaultConfig
        }
        return parsed
    }

    private func reloadConfigIfNeeded() {
        let fresh = Self.loadConfig(from: self.configURL)
        if fresh != self.config {
            self.config = fresh
            NotificationCenter.default.post(name: .configDidChange, object: nil)
        }
    }

    func refreshAgyEmails() {
        let configured = (self.config.accounts ?? AppConfig.defaultConfig.accounts ?? [])
            .filter { $0.resolvedProviderType == "antigravity" || $0.resolvedProviderType == "agy" }
            .compactMap { acc -> (id: String, home: String)? in
                let path = acc.resolvedProfilePath ?? FileManager.default.homeDirectoryForCurrentUser.path
                return (acc.id, path)
            }

        guard !configured.isEmpty else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var resolved: [String: String] = [:]
            for item in configured {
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

    private nonisolated static func resolveAgyBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private nonisolated static func readAgyEmail(homeDir: String) -> String? {
        guard let agyBin = resolveAgyBinary() else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: agyBin)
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
        self.reloadConfigIfNeeded()

        var decoded: SnapshotFile?
        if let data = try? Data(contentsOf: self.snapshotURL) {
            decoded = try? JSONDecoder().decode(SnapshotFile.self, from: data)
        }

        if let freqRaw = decoded?.refreshFrequency, !freqRaw.isEmpty {
            self.frequencyBadge = Self.formatFrequencyBadge(freqRaw)
        } else {
            let sec = self.config.refreshIntervalSeconds ?? 60
            self.frequencyBadge = sec >= 60 ? "\(sec / 60)m" : "\(sec)s"
        }

        if let genAt = decoded?.generatedAt, let genDate = Self.parseISO(genAt) {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm"
            self.updatedTimeText = fmt.string(from: genDate)
        }

        let configuredAccounts = self.config.accounts ?? AppConfig.defaultConfig.accounts ?? []
        self.accounts = configuredAccounts.map { acc in
            let entry = decoded?.accounts?[acc.id]
            let payload = entry?.payload
            let fiveH = Self.extractFiveHour(from: payload)
            let week = Self.extractWeekly(from: payload)
            let month = Self.extractMonthly(from: payload)

            let subtitle: String?
            if let explicit = acc.subtitle, !explicit.isEmpty {
                subtitle = explicit
            } else if let payloadEmail = payload?.accountEmail, !payloadEmail.isEmpty {
                subtitle = payloadEmail
            } else if acc.resolvedProviderType == "antigravity" || acc.resolvedProviderType == "agy" {
                subtitle = self.agyEmails[acc.id]
            } else {
                subtitle = nil
            }

            return AccountDashboardItem(
                id: acc.id,
                iconKind: ProviderIconKind.from(account: acc),
                title: acc.title,
                subtitle: subtitle,
                fiveHour: fiveH,
                weekly: week,
                monthly: month,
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
        let dirURL = self.baseDir.appendingPathComponent("state")
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let fd = open(dirURL.path, O_EVTONLY)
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
        return makeWindowSummary(id: "5h", label: "5ч", win: win, pace: payload.pace?["primary"])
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
        return makeWindowSummary(id: "weekly", label: "Нед.", win: win, pace: payload.pace?["secondary"])
    }

    private static func extractMonthly(from payload: AccountQuotaPayload?) -> WindowSummary? {
        guard let payload else { return nil }
        let win: RateWindowPayload?
        if let t = payload.tertiary, t.windowMinutes == 43200 {
            win = t
        } else if let t = payload.tertiary, (t.windowMinutes ?? 0) >= 28000 {
            win = t
        } else if let s = payload.secondary, s.windowMinutes == 43200 {
            win = s
        } else if let p = payload.primary, p.windowMinutes == 43200 {
            win = p
        } else {
            win = payload.tertiary
        }
        guard let win else { return nil }
        return makeWindowSummary(id: "monthly", label: "Мес.", win: win, pace: payload.pace?["tertiary"])
    }

    private static func makeWindowSummary(
        id: String,
        label: String,
        win: RateWindowPayload,
        pace: PacePayload?
    ) -> WindowSummary {
        let rem = max(0.0, min(100.0, 100.0 - win.usedPercent))
        let shortReset = formatReset(win.resetsAt, compactNonToday: true)
        let fullReset = formatReset(win.resetsAt, compactNonToday: false)
        let hasForecast = rem >= 0.5 && win.usedPercent > 0 && win.usedPercent < 100
        return WindowSummary(
            id: id,
            label: label,
            remainingPercent: rem,
            resetShort: shortReset,
            resetFull: fullReset,
            forecast: hasForecast ? formatForecast(pace) : nil,
            forecastIsDeficit: hasForecast && (pace?.deltaPercent ?? 0) > 0.5
        )
    }

    private static func formatForecast(_ pace: PacePayload?) -> String? {
        guard let pace else { return nil }
        guard let delta = pace.deltaPercent else {
            return pace.summary
        }
        let magnitude = Int(abs(delta).rounded())
        let lead: String
        if delta > 0.5 {
            lead = "дефицит \(magnitude)%"
        } else if delta < -0.5 {
            lead = "запас \(magnitude)%"
        } else {
            lead = "ровно по плану"
        }
        if delta > 0.5, let eta = pace.etaSeconds, eta > 0 {
            let endDate = Date().addingTimeInterval(eta)
            let fmt = DateFormatter()
            fmt.locale = Locale.current
            fmt.timeZone = TimeZone.current
            fmt.dateFormat = Calendar.current.isDateInToday(endDate) ? "HH:mm" : "dd.MM HH:mm"
            return "\(lead) · примерно до \(fmt.string(from: endDate))"
        }
        return lead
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
