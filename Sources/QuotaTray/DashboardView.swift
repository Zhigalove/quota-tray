import AppKit
import SwiftUI

enum QuotaDashboardLayout {
    static let width: CGFloat = 312
    static let padding: CGFloat = 10
    static let panelMargin: CGFloat = 8
}

struct QuotaDashboardView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var store: DashboardStore
    var onClose: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("Лимиты")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("· \(store.updatedTimeText) · \(store.frequencyBadge)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: { store.pollNow() }) {
                    if store.isCollecting {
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
                .disabled(store.isCollecting)
                .help("Обновить сейчас")
            }
            .padding(.horizontal, 2)

            ForEach(store.accounts) { item in
                AccountCardView(item: item)
            }

            Divider()
                .opacity(0.35)
                .padding(.top, 1)

            HStack(spacing: 6) {
                Picker("", selection: $store.displayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)

                if store.displayMode != .menuBarFull {
                    Button(action: {
                        NotificationCenter.default.post(name: .repositionWidgetRequested, object: nil)
                    }) {
                        Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .frame(width: 18, height: 18)
                    .help("Переместить виджет (стрелки или перетаскивание, Esc — завершить)")

                    Button(action: { store.resetWidgetPosition() }) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .frame(width: 18, height: 18)
                    .help("Сбросить позицию виджета")
                }

                Button(action: { store.cycleThemeMode() }) {
                    Image(systemName: store.themeMode.iconName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .frame(width: 18, height: 18)
                .help(store.themeMode.helpText)

                Button(action: { NSApp.terminate(nil) }) {
                    Image(systemName: "power")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .frame(width: 18, height: 18)
                .help("Выйти из QuotaTray")
            }
        }
        .padding(QuotaDashboardLayout.padding)
        .frame(width: QuotaDashboardLayout.width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10), lineWidth: 0.5)
        )
    }
}

struct AccountCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: AccountDashboardItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(nsImage: BrandIcons.cardIcon(for: item.iconKind))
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
                        resetFull: weekly.resetFull,
                        forecast: nil,
                        forecastIsDeficit: false
                    ))
                } else {
                    QuotaBarRow(window: fiveH)
                }
            }
            if let weekly = item.weekly {
                QuotaBarRow(window: weekly)
            }
            if let monthly = item.monthly {
                QuotaBarRow(window: monthly)
            }

            if item.fiveHour == nil && item.weekly == nil && item.monthly == nil {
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
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.045),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.black.opacity(colorScheme == .dark ? 0 : 0.06), lineWidth: 0.5)
        )
    }
}

struct QuotaBarRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let window: WindowSummary

    private var barColor: Color {
        if window.remainingPercent <= 10 { return .red }
        if window.remainingPercent <= 25 { return .orange }
        return .accentColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(window.label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .leading)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10))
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

            if let forecast = window.forecast, !forecast.isEmpty {
                Text(forecast)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(forecastColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.leading, 36)
            }
        }
    }

    private var forecastColor: Color {
        window.forecastIsDeficit ? .orange : .secondary
    }
}
