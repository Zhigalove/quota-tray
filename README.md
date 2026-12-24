# QuotaTray

Нативное macOS-приложение на Swift/SwiftUI для мониторинга 5-часовых, недельных и месячных квот AI-провайдеров:
- **Antigravity** (любое количество аккаунтов через изолированные профили `agy`)
- **Codex**, **OpenCode Go** и любые другие провайдеры, поддерживаемые `codexbar` CLI (`claude`, `cursor`, `gemini` и т.д.)

Всё настраивается через один локальный файл `~/.config/quotatray/config.json` — без правки кода.

## Режимы отображения

Переключаются прямо в нижней панели дашборда:
- **T3 виджет** — компактная плавающая капсула поверх указанных окон (`targetApps`, по умолчанию `T3 Code`), автоматически прячется в других приложениях, перетаскивается мышкой с сохранением позиции для каждого окна, по клику открывает дашборд над собой; в меню-баре остаётся компактная иконка.
- **Меню-бар** — полная строка с процентами и временем сброса прямо в системном меню-баре.
- **Оба** — одновременно плавающий виджет и полная строка в меню-баре.

---

## Быстрая установка (и инструкция для AI-агента)

Если ты устанавливаешь этот репозиторий пользователю с помощью AI-агента (Claude Code / Codex / Antigravity / T3 Code), выполни 4 шага:

### 1. Проверь окружение
- macOS 14+, Xcode Command Line Tools (`swift --version`), Python 3.9+
- Какие CLI есть на машине: `which agy codexbar codex opencode`
  - Для аккаунтов `type: "antigravity"` нужен `agy` CLI (`~/.local/bin/agy` или в `PATH`).
  - Для `type: "codex"`, `"opencodego"` и других провайдеров используется `codexbar` CLI (если его нет, установи `brew install --cask codexbar` или убери ненужные провайдеры из `accounts`).

### 2. Создай `~/.config/quotatray/config.json`
Спроси у пользователя (или возьми из контекста):
- Какие провайдеры и сколько аккаунтов Antigravity отслеживать.
- В каких приложениях показывать плавающий виджет (`targetApps` — массив `CFBundleIdentifier`, например `"com.t3tools.t3code"`).
- Какой режим по умолчанию (`"t3Widget"`, `"menuBarFull"` или `"both"`).

Запиши `~/.config/quotatray/config.json` по образцу [config.example.json](config.example.json):
```json
{
  "refreshIntervalSeconds": 60,
  "displayMode": "t3Widget",
  "targetApps": [
    "com.t3tools.t3code"
  ],
  "accounts": [
    { "id": "codex", "type": "codex", "title": "Codex" },
    { "id": "opencodego", "type": "opencodego", "title": "OpenCode Go" },
    { "id": "agy-1", "type": "antigravity", "title": "Antigravity 1", "badge": "1", "profileDir": "~/.local/share/quotatray/profiles/agy-1" }
  ]
}
```
- **Поля аккаунта:**
  - `id` — уникальный ID (используется как ключ в `snapshot.json`).
  - `type` — `"antigravity"`, `"codex"`, `"opencodego"` или любой провайдер `codexbar` CLI (для кастомных можно указать `"provider"`).
  - `title` — отображаемое название карточки.
  - `badge` — короткая метка 1–2 символа на иконке (например `"1"`, `"2"` для Antigravity).
  - `profileDir` — только для `antigravity`: путь к изолированному `HOME` профиля (`"~"` для основного `agy` или `"~/.local/share/quotatray/profiles/<id>"` для отдельного).

### 3. Авторизуй изолированные профили Antigravity (если их несколько)
Для каждого дополнительного `profileDir` (отличного от `~`) пользователь должен один раз залогиниться в браузере:
```bash
mkdir -p "$HOME/.local/share/quotatray/profiles/agy-2"
HOME="$HOME/.local/share/quotatray/profiles/agy-2" \
  agy acp --login \
  --gemini-dir "$HOME/.local/share/quotatray/profiles/agy-2/.gemini" \
  --app-data-dir antigravity-cli
```
*Важно:* `collect_quotas.py` и `QuotaTray` автоматически передают `AGY_ACP_FORCE_FILE_STORAGE=1` (для `agy`) и `CODEXBAR_DISABLE_KEYCHAIN_ACCESS=1` (для `codexbar`), чтобы не вылезали системные окна macOS Keychain. `AGY_CLI_FORCE_FILE_TOKEN_STORAGE` не передаётся: с ним `agy` не видит текущее хранилище токена и возвращает `not_signed_in`.

### 4. Установи и проверь
```bash
./scripts/install.sh
python3 "$HOME/.local/share/quotatray/bin/collect_quotas.py" --force
```
Убедись, что вывелось `collected ok=N/N` и `pgrep -fl QuotaTray` показывает запущенный процесс.

---

## Разработка и структура

```bash
./scripts/build-app.sh            # собрать .build/QuotaTray.app
./scripts/build-app.sh --install  # пересобрать и перезапустить установленный LaunchAgent
```

- `config.example.json` — шаблон пользовательского конфига.
- `Package.swift` — SwiftPM-пакет (`QuotaTray`, macOS 14+).
- `Sources/QuotaTray/` — исходный код macOS-приложения.
- `scripts/collect_quotas.py` — stdlib-only сборщик квот по `config.json`.
- `scripts/install.sh` / `scripts/build-app.sh` — сборка и установка `LaunchAgents` (`local.quotatray.collector`, `local.quotatray.tray`).
- `legacy/` — исходный прототип-бандл (для истории).
