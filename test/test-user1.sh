#!/usr/bin/env bash
# End-to-end test: create user1 (if missing) and clone openclaw into it.
# Verifies port, env wiring, and that the gateway starts + stops cleanly.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
TARGET=user1
EXPECTED_PORT=18781

pass() { printf '  \033[32mpass\033[0m  %s\n' "$*"; }
fail() { printf '  \033[31mfail\033[0m  %s\n' "$*"; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

[[ "$EUID" -eq 0 ]] || { echo "run as root: sudo $0"; exit 1; }

step "ensure $TARGET exists"
if ! id "$TARGET" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "$TARGET"
  pass "created $TARGET"
else
  pass "$TARGET already exists"
fi

step "run clone-openclaw.sh"
"$REPO_DIR/clone-openclaw.sh" "$TARGET"

step "verify openclaw.json"
CONFIG="/home/$TARGET/.openclaw/openclaw.json"
[[ -f "$CONFIG" ]] || fail "config missing at $CONFIG"
port=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["gateway"]["port"])' "$CONFIG")
[[ "$port" == "$EXPECTED_PORT" ]] && pass "gateway.port = $port" || fail "gateway.port = $port (expected $EXPECTED_PORT)"

if python3 -c '
import json,sys
d = json.load(open(sys.argv[1]))
s = json.dumps(d)
assert "/home/user1/" in s, "no /home/user1/ paths found"
assert "/home/tang/" not in s and "/home/ubuntu/" not in s, "stale source paths remain"
' "$CONFIG"; then
  pass "paths rewritten to /home/$TARGET/"
else
  fail "path rewrite incomplete"
fi

step "verify env as $TARGET"
sudo -iu "$TARGET" bash -c 'command -v openclaw && node --version && openclaw-ctl port' \
  && pass "openclaw + node visible, openclaw-ctl works" \
  || fail "env not wired"

step "start gateway"
sudo -iu "$TARGET" openclaw-ctl start
sleep 2
sudo -iu "$TARGET" openclaw-ctl status && pass "gateway running" || fail "status says not running"

step "probe health"
if sudo -iu "$TARGET" bash -c "ss -ltn 'sport = :$EXPECTED_PORT' | grep -q :$EXPECTED_PORT"; then
  pass "port $EXPECTED_PORT is listening"
else
  # Fallback: the health RPC returns 0 only when reachable.
  sudo -iu "$TARGET" bash -c 'openclaw health >/dev/null 2>&1' \
    && pass "gateway health OK" \
    || fail "port $EXPECTED_PORT not listening"
fi

step "stop gateway"
sudo -iu "$TARGET" openclaw-ctl stop
sleep 1
if sudo -iu "$TARGET" openclaw-ctl status >/dev/null 2>&1; then
  fail "still running after stop"
else
  pass "stopped cleanly"
fi

step "restart cycle"
sudo -iu "$TARGET" openclaw-ctl restart
sleep 2
sudo -iu "$TARGET" openclaw-ctl status && pass "restart OK" || fail "restart failed"
sudo -iu "$TARGET" openclaw-ctl stop >/dev/null

echo
echo "ALL TESTS PASSED"
