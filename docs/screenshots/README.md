# Интерфейс TableScribe

В TableScribe 0.2.0 можно вспомнить, чем закончилась прошлая игра, или спросить Летописца о детали из любой сохранённой встречи. На снимках показана демонстрационная компания с вымышленными участниками и репликами.

| Экран | Снимки |
| --- | --- |
| Запуск игры | [Главное окно с «В прошлой серии»](chronicler-launcher.png) · [Выбор голосового канала](discord-channel-picker.png) |
| Перед игрой | [Встречи в хронике](chronicler-home-chronicle.png) · [Вопрос Летописцу](chronicler-home-query.png) · [Чтение хроники без ИИ](chronicler-no-ai.png) |
| Во время записи | [Ответ Летописца с источником](chronicler-session-light.png) · [Хроника рядом с расшифровкой](chronicler-session-chronicle-dark.png) · [Хроника в узком окне](chronicler-session-compact.png) |
| Сессия и живая расшифровка | [Светлая тема](discord-session-light.png) · [Тёмная тема](discord-session-dark.png) |
| Настройки Discord | [Первое подключение](discord-setup-start-light.png) · [Подключённый бот и доступные каналы](discord-setup-ready-dark.png) |
| Настройки приложения | [Компании](settings-campaigns.png) · [Распознавание](settings-recognition.png) · [Архив и обновления](settings-archive.png) |

[Как настроить Летописца](../first-game.md#как-включить-летописца)

## Настройки и диагностика Летописца

Снимки сделаны в тестовой сборке с демонстрационными данными. Время и объём выдачи приведены для примера.

| Состояние | Светлая тема | Тёмная тема |
| --- | --- | --- |
| Общий профиль | [Светлая](chronicler-settings-light.png) | [Тёмная](chronicler-settings-dark.png) |
| Отдельный профиль OpenCode | [Светлая](chronicler-opencode-light.png) | [Тёмная](chronicler-opencode-dark.png) |
| Вопросы отключены | [Светлая](chronicler-settings-empty-light.png) | [Тёмная](chronicler-settings-empty-dark.png) |
| Проверка подключения | [Светлая](chronicler-settings-loading-light.png) | [Тёмная](chronicler-settings-loading-dark.png) |
| Ошибка Codex | [Светлая](chronicler-settings-error-light.png) | [Тёмная](chronicler-settings-error-dark.png) |
| Последний поиск | [Светлая](chronicler-debug-light.png) | [Тёмная](chronicler-debug-dark.png) |
| До первого вопроса | [Светлая](chronicler-debug-empty-light.png) | [Тёмная](chronicler-debug-empty-dark.png) |
| Идёт поиск | [Светлая](chronicler-debug-loading-light.png) | [Тёмная](chronicler-debug-loading-dark.png) |
| Лимит поиска | [Светлая](chronicler-debug-error-light.png) | [Тёмная](chronicler-debug-error-dark.png) |

## Поле вопроса Летописца

| Состояние | Светлая тема | Тёмная тема |
| --- | --- | --- |
| Пустое поле | [Светлая](chronicler-input-idle-light.png) | [Тёмная](chronicler-input-idle-dark.png) |
| Поле в фокусе | [Светлая](chronicler-input-focus-light.png) | [Тёмная](chronicler-input-focus-dark.png) |
| Вопрос в две строки | [Светлая](chronicler-input-multiline-light.png) | [Тёмная](chronicler-input-multiline-dark.png) |

## Действия Летописца и уровень рассуждений

Снимки нативного представления с демонстрационной перепиской и тестовым профилем.

| Состояние | Светлая тема | Тёмная тема |
| --- | --- | --- |
| Строка кампании с кнопками перечитывания и очистки | [Светлая](chronicler-controls-light.png) | [Тёмная](chronicler-controls-dark.png) |
| Выбор уровня рассуждений над кнопкой | [Светлая](chronicler-reasoning-light.png) | [Тёмная](chronicler-reasoning-dark.png) |
| Выбор уровня при многострочном вопросе | [Светлая](chronicler-reasoning-multiline-light.png) | [Тёмная](chronicler-reasoning-multiline-dark.png) |

## Просмотр источников

Снимки интерфейса с демонстрационной перепиской. Нижняя панель не заменяет чат, а открывается поверх него.

| Состояние | Светлая тема | Тёмная тема |
| --- | --- | --- |
| Свёрнутые источники | [Светлая](chronicler-sources-collapsed-light.png) | [Тёмная](chronicler-sources-collapsed-dark.png) |
| Короткий фрагмент | [Светлая](chronicler-sources-short-light.png) | [Тёмная](chronicler-sources-short-dark.png) |
| Длинный фрагмент | [Светлая](chronicler-sources-long-light.png) | [Тёмная](chronicler-sources-long-dark.png) |
| Возврат к ответу | [Светлая](chronicler-sources-returned-light.png) | [Тёмная](chronicler-sources-returned-dark.png) |
| Раскрытый список | [Светлая](chronicler-sources-expanded-light.png) | [Тёмная](chronicler-sources-expanded-dark.png) |


## Ручной анализ сессии

Снимки нативных представлений получены в тестовой сборке. Названия компании, результаты и счётчики приведены для демонстрации.

| Состояние | Светлая тема | Тёмная тема |
| --- | --- | --- |
| Финальный экран, расшифровка готова | [Светлая](session-analysis-final-ready-light.png) | [Тёмная](session-analysis-final-ready-dark.png) |
| Финальный экран, анализ идёт | [Светлая](session-analysis-final-running-light.png) | [Тёмная](session-analysis-final-running-dark.png) |
| Финальный экран, обработка прервана | [Светлая](session-analysis-final-partial-light.png) | [Тёмная](session-analysis-final-partial-dark.png) |
| Финальный экран, анализ завершён | [Светлая](session-analysis-final-done-light.png) | [Тёмная](session-analysis-final-done-dark.png) |
| Хроника, ручной запуск | [Светлая](session-analysis-chronicle-ready-light.png) | [Тёмная](session-analysis-chronicle-ready-dark.png) |
| Хроника, фоновый анализ | [Светлая](session-analysis-chronicle-running-light.png) | [Тёмная](session-analysis-chronicle-running-dark.png) |
| Хроника, продолжение разметки | [Светлая](session-analysis-chronicle-partial-light.png) | [Тёмная](session-analysis-chronicle-partial-dark.png) |
| Хроника, готовая запись | [Светлая](session-analysis-chronicle-done-light.png) | [Тёмная](session-analysis-chronicle-done-dark.png) |
