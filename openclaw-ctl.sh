#!/usr/bin/env bash
# openclaw-ctl — per-user start/stop/restart/status/logs for openclaw gateway.
# Installed to ~/bin/openclaw-ctl by clone-openclaw.sh. Port is taken from
# ~/.openclaw/openclaw.json so each user keeps its own.
set -euo pipefail

# Load nvm + pnpm, since this script may be invoked from a non-interactive
# shell (e.g. `sudo -iu userN openclaw-ctl start`) where .bashrc would be
# skipped. Sourcing nvm.sh is what makes `node`/`openclaw` visible.
export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
# shellcheck disable=SC1091
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh" >/dev/null
export PNPM_HOME="${PNPM_HOME:-$HOME/.local/share/pnpm}"
case ":$PATH:" in *":$PNPM_HOME:"*) ;; *) export PATH="$PNPM_HOME:$PATH";; esac

CONFIG="$HOME/.openclaw/openclaw.json"
PID_FILE="$HOME/.openclaw/gateway.pid"
LOG_FILE="$HOME/.openclaw/gateway.out.log"

[[ -f "$CONFIG" ]] || { echo "openclaw-ctl: $CONFIG not found" >&2; exit 1; }
command -v openclaw >/dev/null || {
  echo "openclaw-ctl: 'openclaw' not on PATH — is nvm set up?" >&2; exit 1; }

PORT=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["gateway"]["port"])' "$CONFIG")

is_running() {
  [[ -f "$PID_FILE" ]] || return 1
  local pid; pid=$(cat "$PID_FILE" 2>/dev/null) || return 1
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

do_start() {
  if is_running; then
    echo "already running (pid $(cat "$PID_FILE"), port $PORT)"; return 0
  fi
  # --force here cleans a stale listener left by a crashed run.
  nohup openclaw gateway run --port "$PORT" --force \
    </dev/null >>"$LOG_FILE" 2>&1 &
  local pid=$!
  echo "$pid" > "$PID_FILE"
  # Give it a moment to bind the port / fail fast.
  for _ in $(seq 1 20); do
    kill -0 "$pid" 2>/dev/null || break
    if openclaw health >/dev/null 2>&1; then break; fi
    sleep 0.25
  done
  if is_running; then
    echo "started (pid $pid, port $PORT, log $LOG_FILE)"
  else
    rm -f "$PID_FILE"
    echo "failed to start; tail $LOG_FILE:" >&2
    tail -n 20 "$LOG_FILE" >&2 || true
    return 1
  fi
}

do_stop() {
  if ! is_running; then
    echo "not running"
    rm -f "$PID_FILE"
    return 0
  fi
  local pid; pid=$(cat "$PID_FILE")
  kill "$pid" 2>/dev/null || true
  for _ in $(seq 1 20); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.25
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$PID_FILE"
  echo "stopped"
}

case "${1:-status}" in
  start)   do_start;;
  stop)    do_stop;;
  restart) do_stop; do_start;;
  status)
    if is_running; then
      echo "running (pid $(cat "$PID_FILE"), port $PORT)"
    else
      echo "not running (configured port $PORT)"
      exit 3
    fi
    ;;
  logs)
    [[ -f "$LOG_FILE" ]] || { echo "no log yet at $LOG_FILE"; exit 0; }
    tail -n "${2:-50}" -f "$LOG_FILE"
    ;;
  port) echo "$PORT";;
  *) echo "usage: openclaw-ctl {start|stop|restart|status|logs|port}" >&2; exit 2;;
esac
