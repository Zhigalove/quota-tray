import Foundation

// MARK: - User Config (~/.config/quotatray/config.json)

struct AccountConfig: Codable, Equatable, Identifiable {
    let id: String
    let type: String
    let title: String
    let subtitle: String?
    let badge: String?
    let profileDir: String?
    let provider: String?

    var resolvedProviderType: String {
        self.type.lowercased()
    }

    var resolvedProfilePath: String? {
        guard let profileDir, !profileDir.isEmpty else { return nil }
        return (profileDir as NSString).expandingTildeInPath
    }
}

struct AppConfig: Codable, Equatable {
    var refreshIntervalSeconds: Int?
    var displayMode: String?
    var theme: String?
    var targetApps: [String]?
    var accounts: [AccountConfig]?

    static let defaultConfig = AppConfig(
        refreshIntervalSeconds: 60,
        displayMode: DisplayMode.t3Widget.rawValue,
        theme: ThemeMode.auto.rawValue,
        targetApps: ["com.t3tools.t3code"],
        accounts: [
            AccountConfig(id: "codex", type: "codex", title: "Codex", subtitle: nil, badge: nil, profileDir: nil, provider: nil),
            AccountConfig(id: "opencodego", type: "opencodego", title: "OpenCode Go", subtitle: nil, badge: nil, profileDir: nil, provider: nil),
            AccountConfig(id: "agy-1", type: "antigravity", title: "Antigravity 1", subtitle: nil, badge: "1", profileDir: "~", provider: nil),
        ]
    )
}

// MARK: - Snapshot JSON Models

struct RateWindowPayload: Decodable {
    let title: String?
    let usedPercent: Double
    let windowMinutes: Int?
    let resetsAt: String?
}

struct PacePayload: Decodable {
    let expectedUsedPercent: Double?
    let deltaPercent: Double?
    let etaSeconds: Double?
    let willLastToReset: Bool?
    let stage: String?
    let summary: String?
}

struct AccountQuotaPayload: Decodable {
    let primary: RateWindowPayload?
    let secondary: RateWindowPayload?
    let tertiary: RateWindowPayload?
    let pace: [String: PacePayload]?
    let accountEmail: String?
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

enum ProviderIconKind: Equatable {
    case codex
    case opencodego
    case antigravity(badge: String)
    case generic(label: String)

    static func from(account: AccountConfig) -> ProviderIconKind {
        switch account.resolvedProviderType {
        case "codex":
            return .codex
        case "opencodego":
            return .opencodego
        case "antigravity", "agy":
            return .antigravity(badge: account.badge ?? "")
        default:
            let fallback = account.badge ?? String(account.title.prefix(1)).uppercased()
            return .generic(label: fallback.isEmpty ? "?" : fallback)
        }
    }
}

struct WindowSummary: Identifiable {
    let id: String
    let label: String
    let remainingPercent: Double
    let resetShort: String?
    let resetFull: String?
    let forecast: String?
    var forecastIsDeficit: Bool = false
}

struct AccountDashboardItem: Identifiable {
    let id: String
    let iconKind: ProviderIconKind
    let title: String
    let subtitle: String?
    let fiveHour: WindowSummary?
    let weekly: WindowSummary?
    let monthly: WindowSummary?
    let lastError: String?

    var effectivePercent: Double? {
        if let weekly, weekly.remainingPercent <= 0 {
            return 0
        }
        if let monthly, monthly.remainingPercent <= 0 {
            return 0
        }
        return fiveHour?.remainingPercent
    }

    /// Most constrained quota window (5h, weekly or monthly) used for warning colors.
    var colorBasisPercent: Double? {
        [fiveHour?.remainingPercent, weekly?.remainingPercent, monthly?.remainingPercent]
            .compactMap { $0 }
            .min()
    }

    var effectiveResetShort: String? {
        if let weekly, weekly.remainingPercent <= 0 {
            return (weekly.resetShort?.isEmpty == false) ? weekly.resetShort : nil
        }
        if let fiveHour {
            return (fiveHour.resetShort?.isEmpty == false) ? fiveHour.resetShort : nil
        }
        return nil
    }
}

enum DisplayMode: String, CaseIterable, Identifiable {
    case t3Widget
    case menuBarFull
    case both

    var id: String { rawValue }

    var label: String {
        switch self {
        case .t3Widget: "T3 виджет"
        case .menuBarFull: "Меню-бар"
        case .both: "Оба"
        }
    }
}

enum ThemeMode: String, CaseIterable, Identifiable {
    case auto
    case light
    case dark

    var id: String { rawValue }

    var next: ThemeMode {
        switch self {
        case .auto: .light
        case .light: .dark
        case .dark: .auto
        }
    }

    var iconName: String {
        switch self {
        case .auto: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    var helpText: String {
        switch self {
        case .auto: "Тема: Системная (нажмите для смены)"
        case .light: "Тема: Светлая (нажмите для смены)"
        case .dark: "Тема: Тёмная (нажмите для смены)"
        }
    }
}
