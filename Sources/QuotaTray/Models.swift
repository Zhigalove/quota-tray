import Foundation

// MARK: - Snapshot JSON Models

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

enum ProviderKind: String, CaseIterable {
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

    /// Effective remaining percentage shown in compact indicators.
    var effectivePercent: Double? {
        if let weekly, weekly.remainingPercent <= 0 {
            return 0
        }
        return fiveHour?.remainingPercent
    }

    /// Effective short reset text shown in compact indicators.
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
