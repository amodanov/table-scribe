# TableScribe

При изменении баннера проверок подключений, повторных проверок Discord и AI или состава баннера используйте [правила баннера](.codex/skills/connection-banners/SKILL.md).

Для работы с таблицами AppKit используйте [.codex/skills/table-design-rule/SKILL.md](.codex/skills/table-design-rule/SKILL.md). Общие компоненты таблиц и бокового меню находятся в `Sources/TableScribe/UI/SettingsComponents.swift`.

При проектировании новых экранов используйте [.codex/skills/ui-mockup-first/SKILL.md](.codex/skills/ui-mockup-first/SKILL.md). Основной интерфейс использует нативные элементы macOS. Записью сессии Discord управляют из главного окна.

Используйте пользовательский скилл `$design-taste-frontend` только по явной просьбе пользователя использовать Taste Skill, Taste Design Skill или `$design-taste-frontend`. Скилл устанавливается в `$CODEX_HOME/skills/design-taste-frontend` (по умолчанию `~/.codex/skills/design-taste-frontend`). Для проекта использовалась версия 2.5.1 из [leonxlnx/taste-skill](https://github.com/leonxlnx/taste-skill) на коммите `952435f63acece7d2fcb4b4d3c1786c1c43603e0`. Для нативного AppKit применяйте визуальные принципы с учётом правил TableScribe. Веб-шаблоны и браузерные проверки применяйте к HTML-макетам в каталоге макета.

Проверки архива, обновлений и обработки реплик Discord запускаются командой `./scripts/test-session.sh`. Определение границ фраз проверяет `node tests/discord/speech.mjs`. Билд приложения для Apple Silicon собирается командой `./scripts/build-app.sh`.
