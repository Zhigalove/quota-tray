# QuotaTray

Нативное macOS-приложение на Swift/SwiftUI для мониторинга 5-часовых и недельных квот AI-провайдеров:
- **Codex**
- **OpenCode Go**
- **Antigravity** (основной профиль `A1` и дополнительный изолированный профиль `A2`)

## Режимы отображения

Переключаются прямо в нижней панели дашборда:
- **T3 виджет** — компактная плавающая капсула внизу окна `T3 Code (Beta)` / `T3CodeWork` (прячется при переключении в другие приложения, перетаскивается мышкой с сохранением позиции для каждого окна, по клику открывает дашборд над собой; в меню-баре остаётся только компактная иконка).
- **Меню-бар** — полная строка с процентами и временем сброса прямо в системном меню-баре.
- **Оба** — одновременно виджет в T3 и полная строка в меню-баре.

## Сборка и запуск

```bash
./scripts/build-app.sh            # собрать .build/QuotaTray.app
./scripts/build-app.sh --install  # собрать, обновить установленный бинарник и перезапустить LaunchAgent
```

## Структура

- `Package.swift` — SwiftPM-пакет (`QuotaTray`, macOS 14+).
- `Sources/QuotaTray/` — исходный код приложения (`DashboardStore`, `T3WindowTracker`, `T3WidgetController`, `MenuBarController`, `DashboardView`, `BrandIcons`, `Models`, `QuotaTrayApp`).
- `scripts/build-app.sh` — сборка release `.app` и деплой.
- `legacy/` — исходный прототип (`collect_quotas.py`, `quota_server.py`, `install.sh`, `CodexBarAgyTray.swift`).
  - Локальный бинарник `legacy/bin/CodexBarCLI` исключён из Git (`.gitignore`).
