# Quota Tray

Компактная строка в меню-баре macOS и выпадающий дашборд для отслеживания 5-часовых и недельных квот:
- **Codex**
- **OpenCode Go**
- **Antigravity AN** (основной профиль)
- **Antigravity A2** (второй изолированный профиль)

## Требования

- macOS
- Установленный `agy` CLI (`~/.local/bin/agy`)
- Xcode Command Line Tools (`xcode-select --install`, нужен для `swiftc`)
- Авторизованные `codex` и `opencodego` (если используются)

## Установка

1. Распакуйте архив и запустите установщик:

```bash
tar -xzf quota-tray-bundle.tar.gz
cd quota-tray-bundle
./install.sh
```

Скрипт:
- установит компоненты в `~/.local/share/codexbar-acp`
- скомпилирует `CodexBarAgyTray.app`
- создаст и запустит 3 `LaunchAgent` (`collector`, `server`, `tray`)

2. Авторизуйте аккаунты Antigravity (без копирования токенов):

- **Antigravity AN (основной):**
  ```bash
  agy login
  ```
- **Antigravity A2 (второй, в изолированном профиле):**
  ```bash
  HOME="$HOME/.local/share/codexbar-acp/second-home" agy acp --login --gemini-dir "$HOME/.local/share/codexbar-acp/second-home/.gemini" --app-data-dir antigravity-cli
  ```

3. Запустите первый сбор квот:

```bash
/usr/bin/python3 "$HOME/.local/share/codexbar-acp/bin/collect_quotas.py" --force
```

## Полезные команды

- Принудительное обновление:
  ```bash
  /usr/bin/python3 "$HOME/.local/share/codexbar-acp/bin/collect_quotas.py" --force
  ```
- Логи: `~/.local/share/codexbar-acp/logs/`
