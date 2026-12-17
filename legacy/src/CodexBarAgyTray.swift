import AppKit
import Foundation
import SwiftUI

// MARK: - Snapshot Models

struct RateWindowPayload: Decodable {
    let title: String?
    let usedPercent: Double
    let windowMinutes: Int?
    let resetsAt: String?
}

struct AccountQuotaPayload: Decodable {
    let primary: RateWindowPayload?
    let secondary: RateWindowPayload?
}

struct SnapshotAccountEntry: Decodable {
    let updatedAt: String?
    let lastAttemptAt: String?
    let lastError: String?
    let payload: AccountQuotaPayload?
}

struct SnapshotFile: Decodable {
    let version: Int?
    let generatedAt: String?
    let refreshFrequency: String?
    let accounts: [String: SnapshotAccountEntry]?
}

// MARK: - UI Models

enum ProviderKind: String {
    case codex
    case opencodego
    case agyA1 = "A1"
    case agyA2 = "A2"

    var displayName: String {
        switch self {
        case .codex: "Codex"
        case .opencodego: "OpenCode Go"
        case .agyA1: "Antigravity AN"
        case .agyA2: "Antigravity A2"
        }
    }
}

struct WindowSummary: Identifiable {
    let id: String
    let label: String
    let remainingPercent: Double
    let resetShort: String?
    let resetFull: String?
}

struct AccountDashboardItem: Identifiable {
    let id: String
    let kind: ProviderKind
    let title: String
    let subtitle: String?
    let fiveHour: WindowSummary?
    let weekly: WindowSummary?
    let lastError: String?
}

// MARK: - Observable Dashboard Store

@MainActor
final class DashboardModel: ObservableObject {
    @Published var accounts: [AccountDashboardItem] = []
    @Published var updatedTimeText: String = "--:--"
    @Published var frequencyBadge: String = "1m"
    @Published var isCollecting: Bool = false

    private var agyEmails: [String: String] = [:]
    private let snapshotURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/share/codexbar-acp/state/snapshot.json")

    private let agyHomes: [(id: String, home: String)] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            ("A1", home),
            ("A2", "\(home)/.local/share/codexbar-acp/second-home"),
        ]
    }()

    init() {
        self.reloadSnapshot()
        self.refreshAgyEmails()
    }

    func refreshAgyEmails() {
        let homes = self.agyHomes
        DispatchQueue.global(qos: .utility).async {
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
        let freqRaw = UserDefaults(suiteName: "com.steipete.codexbar")?.string(forKey: "refreshFrequency") ?? "oneMinute"
        self.frequencyBadge = Self.formatFrequencyBadge(freqRaw)

        var decoded: SnapshotFile?
        if let data = try? Data(contentsOf: self.snapshotURL) {
            decoded = try? JSONDecoder().decode(SnapshotFile.self, from: data)
        }

        if let genAt = decoded?.generatedAt, let genDate = Self.parseISO(genAt) {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm"
            self.updatedTimeText = fmt.string(from: genDate)
        }

        let order: [ProviderKind] = [.codex, .opencodego, .agyA1, .agyA2]
        self.accounts = order.map { kind in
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
    }

    func pollNow() {
        guard !self.isCollecting else { return }
        self.isCollecting = true
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            let pythonPath = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/python3")
                ? "/opt/homebrew/bin/python3"
                : "/usr/bin/python3"
            proc.executableURL = URL(fileURLWithPath: pythonPath)
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            proc.arguments = ["\(home)/.local/share/codexbar-acp/bin/collect_quotas.py", "--force"]
            try? proc.run()
            proc.waitUntilExit()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isCollecting = false
                self.reloadSnapshot()
                self.refreshAgyEmails()
                NotificationCenter.default.post(name: .unifiedTrayNeedsUpdate, object: nil)
            }
        }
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

// MARK: - Template Brand Icons (100% Monochrome Vector)

enum BrandIcons {
    private static let codexSVGPath =
        "M83.7733 42.8087C84.6678 40.1149 84.9771 37.2613 84.6807 34.4385C84.3843 31.6156 83.489 28.8885 82.0544 26.4394C77.6908 18.8436 68.9203 14.9365 60.3548 16.7725C57.9831 14.1344 54.9591 12.1668 51.5864 11.0673C48.2137 9.96772 44.611 9.77498 41.1402 10.5084C37.6694 11.2418 34.4527 12.8755 31.8132 15.2455C29.1736 17.6155 27.204 20.6383 26.1024 24.0103C23.3212 24.5806 20.6938 25.738 18.3958 27.405C16.0977 29.0721 14.1819 31.2104 12.7765 33.6772C8.36538 41.2609 9.3669 50.8267 15.2527 57.3327C14.3549 60.0251 14.0424 62.8782 14.3361 65.7012C14.6298 68.5241 15.523 71.2518 16.9558 73.7017C21.325 81.3002 30.1011 85.207 38.6712 83.3686C40.5554 85.4904 42.8707 87.1858 45.4623 88.3416C48.0539 89.4975 50.8622 90.0871 53.6999 90.0713C62.4793 90.079 70.2575 84.4114 72.9393 76.0515C75.7201 75.4802 78.347 74.3225 80.6449 72.6555C82.9427 70.9886 84.8587 68.8507 86.2649 66.3846C90.6227 58.8145 89.6172 49.3005 83.7733 42.8087ZM53.6999 84.8356C50.1955 84.8411 46.801 83.6129 44.1116 81.3661L44.5848 81.098L60.5123 71.9043C60.9087 71.6718 61.2379 71.3402 61.4674 70.942C61.6969 70.5439 61.8189 70.0929 61.8215 69.6333V47.1769L68.5553 51.072C68.6225 51.1063 68.6694 51.1707 68.6814 51.2456V69.854C68.6641 78.1208 61.9667 84.8183 53.6999 84.8356ZM21.4977 71.0843C19.7402 68.0497 19.1092 64.4925 19.7156 61.0386L20.1885 61.3225L36.1321 70.5165C36.5266 70.748 36.9757 70.87 37.4331 70.87C37.8905 70.87 38.3396 70.748 38.7341 70.5165L58.21 59.2883V67.0628C58.2081 67.1031 58.1973 67.1424 58.1782 67.1779C58.1591 67.2134 58.1322 67.2441 58.0996 67.2678L41.9671 76.5722C34.798 80.7022 25.6388 78.2463 21.4977 71.0843ZM17.3026 36.3898C19.0723 33.3357 21.8655 31.0062 25.1878 29.8138V48.7376C25.1818 49.1949 25.2986 49.6453 25.5261 50.042C25.7535 50.4387 26.0833 50.7671 26.4809 50.9928L45.8622 62.1739L39.1283 66.069C39.0919 66.0883 39.0513 66.0984 39.0101 66.0984C38.9689 66.0984 38.9283 66.0883 38.8919 66.069L22.7908 56.7809C15.6359 52.6337 13.1822 43.4816 17.3026 36.3112V36.3898ZM72.624 49.2426L53.1792 37.9512L59.8976 34.0718C59.9341 34.0524 59.9747 34.0423 60.016 34.0423C60.0573 34.0423 60.0979 34.0524 60.1344 34.0718L76.2355 43.3761C78.6973 44.7966 80.7043 46.8882 82.0221 49.4065C83.3398 51.9249 83.914 54.7661 83.6775 57.5985C83.4411 60.431 82.4038 63.1377 80.6867 65.4027C78.9696 67.6677 76.6436 69.3975 73.9803 70.3901V51.466C73.9663 51.0096 73.834 50.5647 73.5962 50.1749C73.3584 49.7851 73.0234 49.4638 72.624 49.2426ZM79.3261 39.1657L78.8529 38.8815L62.9411 29.6089C62.5442 29.376 62.0924 29.2532 61.6322 29.2532C61.172 29.2532 60.7202 29.376 60.3233 29.6089L40.8629 40.8374V33.0628C40.8587 33.0233 40.8654 32.9834 40.882 32.9473C40.8987 32.9113 40.9248 32.8803 40.9575 32.8579L57.0586 23.5692C59.5263 22.1476 62.3478 21.458 65.193 21.5811C68.0382 21.7042 70.7896 22.6348 73.1253 24.2642C75.461 25.8936 77.2845 28.1543 78.3825 30.782C79.4806 33.4097 79.8077 36.2957 79.3257 39.1025V39.1657H79.3261ZM37.1888 52.9484L30.455 49.069C30.4213 49.0487 30.3925 49.0212 30.3707 48.9884C30.3488 48.9557 30.3345 48.9186 30.3286 48.8797V30.3188C30.3323 27.4714 31.1466 24.6839 32.6761 22.2822C34.2057 19.8805 36.3874 17.9639 38.9661 16.7564C41.5448 15.549 44.4139 15.1005 47.2381 15.4636C50.0622 15.8267 52.7247 16.9862 54.9141 18.8067L54.4409 19.0748L38.5134 28.2686C38.117 28.5011 37.7879 28.8327 37.5584 29.2308C37.329 29.629 37.207 30.0799 37.2045 30.5395L37.1888 52.9487V52.9484ZM40.8472 45.0632L49.5209 40.0643L58.21 45.0635V55.0615L49.5523 60.0608L40.8632 55.0615L40.8472 45.0632Z"

    private static let antigravitySVGPath =
        "M85.2843 88.0301C90.1329 91.6664 97.4057 89.2422 90.7389 82.5755C70.7389 63.1816 74.9813 9.84827 50.1329 9.84827C25.2843 9.84827 29.5267 63.1816 9.52673 82.5755C2.25402 89.8483 10.1328 91.6664 14.9813 88.0301C33.7692 75.3028 32.5571 52.8786 50.1329 52.8786C67.7086 52.8786 66.4965 75.3028 85.2843 88.0301Z"

    static func cardIcon(for kind: ProviderKind) -> NSImage {
        let size: CGFloat = 14
        let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            draw(kind: kind, in: NSRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        img.isTemplate = true
        return img
    }

    static func draw(kind: ProviderKind, in rect: NSRect) {
        NSColor.black.setFill()
        switch kind {
        case .codex:
            let path = parseSVGPath(codexSVGPath, scale: rect.width / 100.0, offset: rect.origin)
            path.fill()
        case .opencodego:
            let s = rect.width / 100.0
            let path = NSBezierPath()
            path.windingRule = .evenOdd
            path.appendRect(NSRect(x: rect.minX + 20 * s, y: rect.minY + 12 * s, width: 60 * s, height: 76 * s))
            path.appendRect(NSRect(x: rect.minX + 35 * s, y: rect.minY + 27 * s, width: 30 * s, height: 45 * s))
            path.fill()
        case .agyA1:
            drawAntigravity(in: rect, badgeDigit: "1")
        case .agyA2:
            drawAntigravity(in: rect, badgeDigit: "2")
        }
    }

    private static func drawAntigravity(in rect: NSRect, badgeDigit: String) {
        let scale = (rect.width * 0.80) / 100.0
        let offset = NSPoint(x: rect.minX, y: rect.minY + rect.height * 0.12)
        let path = parseSVGPath(antigravitySVGPath, scale: scale, offset: offset)
        path.fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: rect.width * 0.50, weight: .bold),
            .foregroundColor: NSColor.black,
        ]
        NSString(string: badgeDigit).draw(
            at: NSPoint(x: rect.minX + rect.width * 0.66, y: rect.minY - rect.height * 0.05),
            withAttributes: attrs
        )
    }

    private static func parseSVGPath(_ d: String, scale: CGFloat, offset: NSPoint) -> NSBezierPath {
        let path = NSBezierPath()
        var tokens: [String] = []
        var i = d.startIndex
        while i < d.endIndex {
            let ch = d[i]
            if ch.isLetter {
                tokens.append(String(ch))
                i = d.index(after: i)
            } else if ch == "-" || ch == "." || ch.isNumber {
                var end = d.index(after: i)
                var hasDot = (ch == ".")
                while end < d.endIndex {
                    let c = d[end]
                    if c.isNumber {
                        end = d.index(after: end)
                    } else if c == "." && !hasDot {
                        hasDot = true
                        end = d.index(after: end)
                    } else {
                        break
                    }
                }
                tokens.append(String(d[i..<end]))
                i = end
            } else {
                i = d.index(after: i)
            }
        }

        func pt(_ x: Double, _ y: Double) -> NSPoint {
            NSPoint(x: offset.x + CGFloat(x) * scale, y: offset.y + CGFloat(y) * scale)
        }

        var idx = 0
        var cmd = ""
        var cur = NSPoint.zero
        func nextNum() -> Double {
            guard idx < tokens.count else { return 0 }
            let v = Double(tokens[idx]) ?? 0
            idx += 1
            return v
        }

        while idx < tokens.count {
            if tokens[idx].first?.isLetter == true {
                cmd = tokens[idx]
                idx += 1
                if cmd == "Z" || cmd == "z" {
                    path.close()
                    continue
                }
            }
            switch cmd {
            case "M":
                let p = pt(nextNum(), nextNum())
                path.move(to: p)
                cur = p
                cmd = "L"
            case "L":
                let p = pt(nextNum(), nextNum())
                path.line(to: p)
                cur = p
            case "H":
                let x = offset.x + CGFloat(nextNum()) * scale
                let p = NSPoint(x: x, y: cur.y)
                path.line(to: p)
                cur = p
            case "V":
                let y = offset.y + CGFloat(nextNum()) * scale
                let p = NSPoint(x: cur.x, y: y)
                path.line(to: p)
                cur = p
            case "C":
                let c1 = pt(nextNum(), nextNum())
                let c2 = pt(nextNum(), nextNum())
                let p = pt(nextNum(), nextNum())
                path.curve(to: p, controlPoint1: c1, controlPoint2: c2)
                cur = p
            default:
                idx += 1
            }
        }
        return path
    }
}

// MARK: - SwiftUI Compact Dashboard

struct QuotaDashboardView: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("Лимиты")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("· \(model.updatedTimeText) · \(model.frequencyBadge)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: { model.pollNow() }) {
                    if model.isCollecting {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .frame(width: 18, height: 18)
                .disabled(model.isCollecting)
                .help("Обновить сейчас")
            }
            .padding(.horizontal, 2)

            ForEach(model.accounts) { item in
                AccountCardView(item: item)
            }
        }
        .padding(10)
        .frame(minWidth: 300, maxWidth: .infinity, alignment: .leading)
    }
}

struct AccountCardView: View {
    let item: AccountDashboardItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(nsImage: BrandIcons.cardIcon(for: item.kind))
                    .renderingMode(.template)
                    .foregroundStyle(.primary)
                    .frame(width: 14, height: 14)
                Text(item.title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let fiveH = item.fiveHour {
                if let weekly = item.weekly, weekly.remainingPercent <= 0 {
                    QuotaBarRow(window: WindowSummary(
                        id: fiveH.id,
                        label: fiveH.label,
                        remainingPercent: 0,
                        resetShort: weekly.resetShort,
                        resetFull: weekly.resetFull
                    ))
                } else {
                    QuotaBarRow(window: fiveH)
                }
            }
            if let weekly = item.weekly {
                QuotaBarRow(window: weekly)
            }

            if item.fiveHour == nil && item.weekly == nil {
                Text("Нет данных")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            if let err = item.lastError, !err.isEmpty {
                Text("Ошибка обновления: \(err)")
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

struct QuotaBarRow: View {
    let window: WindowSummary

    private var barColor: Color {
        if window.remainingPercent <= 10 { return .red }
        if window.remainingPercent <= 25 { return .orange }
        return .accentColor
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(window.label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(2, geo.size.width * CGFloat(window.remainingPercent / 100.0)))
                }
            }
            .frame(height: 5)

            Text("\(Int(window.remainingPercent.rounded()))%")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .frame(width: 34, alignment: .trailing)

            Text(window.resetFull ?? "—")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 66, alignment: .trailing)
                .lineLimit(1)
        }
    }
}

// MARK: - Single Status Bar Controller

extension Notification.Name {
    static let unifiedTrayNeedsUpdate = Notification.Name("local.codexbar-acp.unifiedTrayNeedsUpdate")
}

@MainActor
final class UnifiedTrayController: NSObject, NSMenuDelegate {
    private let model = DashboardModel()
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let hostingView: NSHostingView<QuotaDashboardView>
    private let menuItem = NSMenuItem()
    private var fallbackTimer: Timer?
    private var stateDirFD: CInt = -1
    private var dirSource: DispatchSourceFileSystemObject?

    override init() {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.hostingView = NSHostingView(rootView: QuotaDashboardView(model: self.model))
        super.init()

        self.statusItem.autosaveName = "codexbar-unified-quotas"
        self.menu.delegate = self

        self.hostingView.autoresizingMask = [.width]
        self.menuItem.view = self.hostingView
        self.menu.addItem(self.menuItem)
        self.statusItem.menu = self.menu

        if let button = self.statusItem.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.setAccessibilityTitle("Quotas summary")
        }

        self.renderStatusBarTitle()
        self.startWatchingStateDir()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleUpdateNotification),
            name: .unifiedTrayNeedsUpdate,
            object: nil
        )

        self.fallbackTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshFromDisk()
            }
        }
    }

    @objc private func handleUpdateNotification() {
        self.refreshFromDisk()
    }

    func menuWillOpen(_ menu: NSMenu) {
        self.model.reloadSnapshot()
        self.syncHostingSize()
    }

    private func refreshFromDisk() {
        self.model.reloadSnapshot()
        self.renderStatusBarTitle()
        self.syncHostingSize()
    }

    private func syncHostingSize() {
        let buttonWidth = ceil(self.statusItem.button?.bounds.width ?? 0)
        let targetWidth = max(300, buttonWidth)
        self.menu.minimumWidth = targetWidth
        self.hostingView.frame = NSRect(origin: .zero, size: NSSize(width: targetWidth, height: 100))
        self.hostingView.layoutSubtreeIfNeeded()
        let size = self.hostingView.fittingSize
        self.hostingView.frame = NSRect(origin: .zero, size: NSSize(width: targetWidth, height: size.height))
    }

    private func renderStatusBarTitle() {
        guard let button = self.statusItem.button else { return }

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
            let kind: ProviderKind
            let pct: NSAttributedString
            let reset: NSAttributedString?
            let totalWidth: CGFloat
        }

        var segments: [Segment] = []
        var totalWidth: CGFloat = 2.0

        for item in self.model.accounts {
            let pctText: String
            let resetText: String?
            if let weekly = item.weekly, weekly.remainingPercent <= 0 {
                pctText = "0%"
                resetText = (weekly.resetShort?.isEmpty == false) ? weekly.resetShort : nil
            } else if let fiveH = item.fiveHour {
                pctText = "\(Int(fiveH.remainingPercent.rounded()))%"
                resetText = (fiveH.resetShort?.isEmpty == false) ? fiveH.resetShort : nil
            } else {
                pctText = "--%"
                resetText = nil
            }

            let pctAttr = NSAttributedString(string: pctText, attributes: pctAttrs)
            let resetAttr = resetText.map { NSAttributedString(string: $0, attributes: resetAttrs) }

            var segWidth = iconSize + iconTextGap + ceil(pctAttr.size().width)
            if let resetAttr {
                segWidth += pctResetGap + ceil(resetAttr.size().width)
            }
            segments.append(Segment(kind: item.kind, pct: pctAttr, reset: resetAttr, totalWidth: segWidth))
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
                BrandIcons.draw(kind: seg.kind, in: NSRect(x: x, y: iconY, width: iconSize, height: iconSize))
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

    private func startWatchingStateDir() {
        let dirPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/codexbar-acp/state").path
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }
        self.stateDirFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.refreshFromDisk()
        }
        source.setCancelHandler { [weak self] in
            if let fd = self?.stateDirFD, fd >= 0 {
                close(fd)
                self?.stateDirFD = -1
            }
        }
        source.resume()
        self.dirSource = source
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: UnifiedTrayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        self.controller = UnifiedTrayController()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
