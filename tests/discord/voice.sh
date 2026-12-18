#!/bin/bash
set -euo pipefail

if [[ "${1:-}" == --help ]]; then
    printf '%s\n' 'npm --prefix tests/discord run voice -- [ID_голосового_канала]' \
        'Если доступен только один голосовой канал, его ID указывать не нужно.' \
        'Бот выйдет из канала через 45 секунд или по Ctrl+C.'
    exit 0
fi

if (( $# > 1 )) || { (( $# == 1 )) && [[ ! "$1" =~ ^[0-9]{17,20}$ ]]; }; then
    printf '%s\n' 'Укажите ID голосового канала или запустите команду с --help.' >&2
    exit 1
fi

if [[ ! -t 0 ]]; then
    printf '%s\n' 'Для скрытого ввода токена запустите команду в терминале.' >&2
    exit 1
fi

printf '%s' 'Токен TableScribe Bot (ввод скрыт): ' >&2
IFS= read -rs bot_token
printf '\n' >&2
printf '%s\n' "$bot_token" | node voice-probe.mjs "$@"
