#!/bin/bash
# Распознаёт сохранённую аудиозапись при повторном анализе сессии.
set -uo pipefail
umask 077

if [ "$#" -ne 2 ]; then
  echo "usage: transcribe-file.sh <audio> <result.txt>" >&2
  exit 2
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
export LC_CTYPE=UTF-8
export LANG="${LANG:-en_US.UTF-8}"
unset LC_ALL

# ---------- настройки ----------
BUNDLE_WHISPER="$SCRIPT_DIR/whisper"

WHISPER_CLI_BIN="${WHISPER_CLI_BIN:-${WHISPER_BIN:-}}"
if [ -z "$WHISPER_CLI_BIN" ]; then
  if [ -x "$BUNDLE_WHISPER/bin/whisper-cli" ]; then
    WHISPER_CLI_BIN="$BUNDLE_WHISPER/bin/whisper-cli"
  else
    WHISPER_CLI_BIN="whisper-cli"
  fi
fi

WHISPER_MODEL="${WHISPER_MODEL:-$HOME/.local/share/whisper/ggml-large-v3-turbo-q5_0.bin}"

WHISPER_VAD_MODEL="${WHISPER_VAD_MODEL:-}"
if [ -z "$WHISPER_VAD_MODEL" ]; then
  if [ -f "$BUNDLE_WHISPER/models/ggml-silero-v5.1.2.bin" ]; then
    WHISPER_VAD_MODEL="$BUNDLE_WHISPER/models/ggml-silero-v5.1.2.bin"
  else
    WHISPER_VAD_MODEL="$HOME/.local/share/whisper/ggml-silero-v5.1.2.bin"
  fi
fi

WHISPER_LANG="${WHISPER_LANG:-ru}"
WHISPER_THREADS="${WHISPER_THREADS:-8}"
WHISPER_PROMPT="${WHISPER_PROMPT:-}"

WHISPER_SERVER_BIN="${WHISPER_SERVER_BIN:-}"
if [ -z "$WHISPER_SERVER_BIN" ]; then
  if [ -x "$BUNDLE_WHISPER/bin/whisper-server" ]; then
    WHISPER_SERVER_BIN="$BUNDLE_WHISPER/bin/whisper-server"
  else
    WHISPER_SERVER_BIN="whisper-server"
  fi
fi
WHISPER_SERVER_PORT="${WHISPER_SERVER_PORT:-18879}"

STATE="${DICTATE_STATE_DIR:-${TMPDIR:-/tmp}/tablescribe-transcription}"
mkdir -p "$STATE"
chmod 700 "$STATE" 2>/dev/null || true
LOG="$STATE/dictate.log"
WHISPER_SERVER_PID="$STATE/whisper-server.pid"
WHISPER_SERVER_MODEL="$STATE/whisper-server.model"

log() { printf '%s  %s\n' "$(date '+%H:%M:%S')" "$*" >> "$LOG"; }

# ---- Whisper-server: модель держится в памяти (экономит ~0.5 с на запуск) ----
whisper_url() { echo "http://127.0.0.1:$WHISPER_SERVER_PORT"; }
whisper_up() { curl -s -o /dev/null --max-time 1 "$(whisper_url)/" 2>/dev/null; }
whisper_server_pid() { cat "$WHISPER_SERVER_PID" 2>/dev/null || true; }
whisper_server_matches() {
  [ -f "$WHISPER_SERVER_MODEL" ] && \
    [ "$(cat "$WHISPER_SERVER_MODEL" 2>/dev/null)" = "$WHISPER_MODEL|$WHISPER_SERVER_BIN" ]
}

whisper_stop_server() {
  local pid; pid="$(whisper_server_pid)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 30); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$WHISPER_SERVER_PID" "$WHISPER_SERVER_MODEL"
}

whisper_ensure() {
  # Горячий путь: один HTTP-запрос вместо двух проверок уже готового сервера.
  if whisper_server_matches && whisper_up; then return 0; fi
  # Если сервер уже стартует (pid есть, HTTP ещё не отвечает) — подождать его,
  # чтобы не запустить второй процесс на тот же порт.
  local starting; starting="$(whisper_server_pid)"
  if [ -n "$starting" ] && kill -0 "$starting" 2>/dev/null; then
    for _ in $(seq 1 80); do
      whisper_up && break
      kill -0 "$starting" 2>/dev/null || break
      sleep 0.25
    done
  fi

  if whisper_up; then
    if whisper_server_matches; then return 0; fi

    # Сервер мог быть запущен до появления маркера (или другим способом).
    # Если он уже использует нужную модель — просто запоминаем его pid.
    local running; running="$(/usr/sbin/lsof -ti "tcp:$WHISPER_SERVER_PORT" -sTCP:LISTEN 2>/dev/null | head -1)"
    if [ -n "$running" ]; then
      local cmd; cmd="$(ps -p "$running" -o command= 2>/dev/null || true)"
      if printf '%s' "$cmd" | grep -qF -- "$WHISPER_MODEL"; then
        printf '%s' "$running" > "$WHISPER_SERVER_PID"
        printf '%s|%s' "$WHISPER_MODEL" "$WHISPER_SERVER_BIN" > "$WHISPER_SERVER_MODEL"
        log "whisper: использую запущенный сервер pid=$running"
        return 0
      fi
    fi

    # Порт занят сервером с другой моделью. Свой процесс перезапускаем,
    # чужой (например, старый LaunchAgent) не трогаем — уходим в whisper-cli.
    if [ -n "$(whisper_server_pid)" ]; then
      log "whisper: модель изменилась — перезапускаю сервер"
      whisper_stop_server
      sleep 0.2
    fi
    if whisper_up; then
      log "whisper: порт $WHISPER_SERVER_PORT занят другим сервером — whisper-cli"
      return 1
    fi
  fi

  if [ ! -x "$WHISPER_SERVER_BIN" ] && ! command -v "$WHISPER_SERVER_BIN" >/dev/null 2>&1; then
    return 1
  fi

  local vad=(); [ -f "$WHISPER_VAD_MODEL" ] && vad=(--vad -vm "$WHISPER_VAD_MODEL")
  nohup "$WHISPER_SERVER_BIN" -m "$WHISPER_MODEL" "${vad[@]}" \
    --host 127.0.0.1 --port "$WHISPER_SERVER_PORT" -t "$WHISPER_THREADS" \
    >>"$STATE/whisper-server.log" 2>&1 &
  local pid=$!
  printf '%s' "$pid" > "$WHISPER_SERVER_PID"
  printf '%s|%s' "$WHISPER_MODEL" "$WHISPER_SERVER_BIN" > "$WHISPER_SERVER_MODEL"
  for _ in $(seq 1 160); do
    whisper_up && return 0
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.25
  done
  whisper_stop_server
  return 1
}

transcribe_file() {
  local src="$1" out="$2"
  if [ -z "$out" ]; then
    log "import: не задан выходной файл"
    return 1
  fi
  local errf="${out}.err" wav="${out}.wav" child="" text="" rc=0
  rm -f "$out" "$errf" "$wav" "${out}.json" "${out}.stt" "${out}.stt.txt"

  fail() {
    printf '%s' "$1" > "$errf"
    log "import: $1"
    return 1
  }

  if [ -z "$src" ] || [ ! -f "$src" ]; then
    fail "Файл не найден."
    return 1
  fi
  if [ ! -f "$WHISPER_MODEL" ]; then
    fail "Модель Whisper не найдена — выберите её в Настройки → Распознавание."
    return 1
  fi
  if ! command -v ffmpeg >/dev/null 2>&1; then
    fail "Не найден ffmpeg — без него нельзя прочитать аудиофайл."
    return 1
  fi

  cleanup() {
    [ -n "$child" ] && kill -TERM "$child" 2>/dev/null
    rm -f "$wav" "${out}.json" "${out}.stt" "${out}.stt.txt"
  }
  trap 'cleanup; exit 130' TERM INT

  log "import: start file=$(basename "$src")"
  ffmpeg -hide_banner -loglevel error -nostdin -y -i "$src" \
    -vn -ar 16000 -ac 1 -c:a pcm_s16le "$wav" 2>>"$LOG" &
  child=$!
  if ! wait "$child"; then
    child=""
    trap - TERM INT
    cleanup
    fail "Не удалось прочитать аудиофайл. Поддерживаются WAV, MP3, M4A, FLAC, OGG и другие форматы ffmpeg."
    return 1
  fi
  child=""

  if whisper_ensure; then
    log "import: whisper-server model=$(basename "$WHISPER_MODEL")"
    local json="${out}.json"
    curl -s --max-time 7200 -F "file=@$wav" -F "language=$WHISPER_LANG" \
      -F "response_format=json" --form-string "prompt=$WHISPER_PROMPT" "$(whisper_url)/inference" > "$json" 2>>"$LOG" &
    child=$!
    wait "$child"; rc=$?
    child=""
    if [ "$rc" -eq 0 ]; then
      text="$(jq -r '.text // empty' "$json" 2>>"$LOG")"
    fi
  else
    log "import: whisper-cli (сервер недоступен)"
    local v=(); [ -f "$WHISPER_VAD_MODEL" ] && v=(--vad -vm "$WHISPER_VAD_MODEL")
    "$WHISPER_CLI_BIN" -m "$WHISPER_MODEL" "${v[@]}" -l "$WHISPER_LANG" \
      -t "$WHISPER_THREADS" -nt --prompt "$WHISPER_PROMPT" -otxt -of "${out}.stt" "$wav" >/dev/null 2>&1 &
    child=$!
    wait "$child"; rc=$?
    child=""
    [ "$rc" -eq 0 ] && text="$(cat "${out}.stt.txt" 2>/dev/null)"
  fi

  trap - TERM INT
  cleanup

  text="$(printf '%s' "$text" | tr '\n' ' ' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  if [ -z "$text" ]; then
    fail "Речь не распознана — возможно, в файле тишина или музыка."
    return 1
  fi
  printf '%s' "$text" > "$out"
  log "import: done chars=${#text}"
  return 0
}

transcribe_file "$1" "$2"
