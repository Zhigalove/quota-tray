import AppKit
import SwiftUI

@MainActor
final class WidgetPositionModel: ObservableObject {
    @Published var offsetX: Double = 264
    @Published var offsetY: Double = 8
    @Published var defaultSaved: Bool = false

    var onNudge: ((CGFloat, CGFloat) -> Void)?
    var onSetOffset: ((CGFloat, CGFloat) -> Void)?
    var onReset: (() -> Void)?
    var onSaveDefault: (() -> Void)?
    var onDone: (() -> Void)?

    func setX(_ value: Double) {
        let rounded = value.rounded()
        offsetX = rounded
        onSetOffset?(CGFloat(rounded), CGFloat(offsetY.rounded()))
    }

    func setY(_ value: Double) {
        let rounded = value.rounded()
        offsetY = rounded
        onSetOffset?(CGFloat(offsetX.rounded()), CGFloat(rounded))
    }

    func nudge(dx: CGFloat, dy: CGFloat) {
        onNudge?(dx, dy)
    }

    func updateFromController(offset: CGPoint) {
        offsetX = Double(offset.x)
        offsetY = Double(offset.y)
        defaultSaved = false
    }

    func reset() {
        defaultSaved = false
        onReset?()
    }

    func saveDefault() {
        onSaveDefault?()
        defaultSaved = true
    }

    func finish() {
        onDone?()
    }
}

struct WidgetPositionSettingsView: View {
    @ObservedObject var model: WidgetPositionModel

    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.allowsFloats = false
        f.minimum = 0
        f.maximum = 4000
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Позиция виджета")
                .font(.system(size: 13, weight: .semibold))

            Text("Стрелки — шаг 8 pt. Поля X/Y — с точностью до 1 pt. Виджет также можно перетаскивать мышкой.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 4) {
                    arrowButton(systemName: "arrow.up", dx: 0, dy: 8, help: "Вверх на 8 pt")
                    HStack(spacing: 4) {
                        arrowButton(systemName: "arrow.left", dx: -8, dy: 0, help: "Влево на 8 pt")
                        arrowButton(systemName: "arrow.down", dx: 0, dy: -8, help: "Вниз на 8 pt")
                        arrowButton(systemName: "arrow.right", dx: 8, dy: 0, help: "Вправо на 8 pt")
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    coordinateRow(label: "X", value: Binding(
                        get: { model.offsetX },
                        set: { model.setX($0) }
                    ))
                    coordinateRow(label: "Y", value: Binding(
                        get: { model.offsetY },
                        set: { model.setY($0) }
                    ))
                }
            }

            HStack(spacing: 6) {
                Button("По умолчанию") { model.reset() }
                    .controlSize(.small)
                    .help("Вернуть сохранённую позицию по умолчанию")
                Button(model.defaultSaved ? "Сохранено" : "Сохранить как дефолт") { model.saveDefault() }
                    .controlSize(.small)
                    .disabled(model.defaultSaved)
                    .help("Запомнить текущую позицию как позицию по умолчанию")
                Spacer()
                Button("Готово") { model.finish() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 390)
    }

    private func arrowButton(systemName: String, dx: CGFloat, dy: CGFloat, help: String) -> some View {
        Button(action: { model.nudge(dx: dx, dy: dy) }) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 22)
        }
        .buttonStyle(.bordered)
        .help(help)
    }

    private func coordinateRow(label: String, value: Binding<Double>) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 12, alignment: .leading)
            TextField("", value: value, formatter: Self.formatter)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 54)
            Stepper("", value: value, in: 0...4000, step: 1)
                .labelsHidden()
            Text("pt")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }
}
