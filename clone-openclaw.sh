#!/usr/bin/env bash
# clone-openclaw.sh — clone an openclaw install from one user to another.
# Each target user gets its own ~/.nvm, ~/.local/share/pnpm, ~/.openclaw,
# a rewritten openclaw.json (paths + port + fresh gateway token), and a
# per-user start/stop/restart tool at ~/bin/openclaw-ctl.
#
# Usage:  sudo ./clone-openclaw.sh <target-user> [--port N] [--from SRC]
#
#   target-user   Linux user to copy to (created if it does not exist).
#                 If named userN (N=1..9), gateway port defaults to 1878N.
#   --port        Override the gateway port explicitly.
#   --from        Source user whose openclaw to clone (default: $SUDO_USER
#                 or any user with ~/.openclaw/openclaw.json).
set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }
log() { printf '==> %s\n' "$*"; }

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

TARGET=""
PORT_OVERRIDE=""
SOURCE_USER="${SUDO_USER:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --port)  PORT_OVERRIDE="$2"; shift 2;;
    --from)  SOURCE_USER="$2"; shift 2;;
    -h|--help)
      sed -n '2,16p' "$0"; exit 0;;
    -*) die "unknown option: $1";;
    *)
      [[ -z "$TARGET" ]] || die "only one target user can be given"
      TARGET="$1"; shift;;
  esac
done

[[ -n "$TARGET" ]] || { sed -n '2,16p' "$0"; exit 1; }
[[ "$EUID" -eq 0 ]] || die "must run as root (try: sudo $0 $TARGET)"
[[ "$TARGET" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "invalid user name: $TARGET"

# Auto-detect source user if not given / if it's root.
if [[ -z "$SOURCE_USER" || "$SOURCE_USER" == "root" ]]; then
  while IFS=: read -r u _ uid _ _ h _; do
    if (( uid >= 1000 && uid < 65534 )) && [[ -f "$h/.openclaw/openclaw.json" ]]; then
      SOURCE_USER="$u"; break
    fi
  done < <(getent passwd)
fi
[[ -n "$SOURCE_USER" ]] || die "no source user with ~/.openclaw found; pass --from USER"
[[ "$SOURCE_USER" != "$TARGET" ]] || die "source and target users are the same ($TARGET)"

SOURCE_HOME=$(getent passwd "$SOURCE_USER" | cut -d: -f6)
[[ -n "$SOURCE_HOME" && -d "$SOURCE_HOME" ]] || die "source home not found for $SOURCE_USER"
[[ -f "$SOURCE_HOME/.openclaw/openclaw.json" ]] || die "$SOURCE_HOME/.openclaw/openclaw.json missing"
[[ -d "$SOURCE_HOME/.nvm" ]] || die "$SOURCE_HOME/.nvm missing — script assumes nvm-managed node"

# Derive port.
if [[ -n "$PORT_OVERRIDE" ]]; then
  PORT="$PORT_OVERRIDE"
elif [[ "$TARGET" =~ ^user([0-9]+)$ ]]; then
  N="${BASH_REMATCH[1]}"
  (( N >= 1 && N <= 9 )) || die "user number $N outside 1..9 range; pass --port to override"
  PORT=$((18780 + N))
else
  die "cannot derive port for '$TARGET'; pass --port"
fi

# Create target user if missing.
if ! id "$TARGET" >/dev/null 2>&1; then
  log "creating user $TARGET"
  useradd -m -s /bin/bash "$TARGET"
fi
TARGET_HOME=$(getent passwd "$TARGET" | cut -d: -f6)
TARGET_GROUP=$(id -gn "$TARGET")
[[ -d "$TARGET_HOME" ]] || die "target home $TARGET_HOME does not exist"

log "source: $SOURCE_USER ($SOURCE_HOME)"
log "target: $TARGET ($TARGET_HOME)"
log "port:   $PORT"

# --- copy trees -------------------------------------------------------------
# cp -a preserves symlinks/hardlinks/perms. rsync -aAXH is equivalent and resumable.
# --info=stats1 prints a one-block summary at the end instead of per-file progress.
RSYNC_OPTS=(-aAHX --delete --info=stats1)

log "copying .nvm (~$(du -sh "$SOURCE_HOME/.nvm" | cut -f1))"
rsync "${RSYNC_OPTS[@]}" "$SOURCE_HOME/.nvm/" "$TARGET_HOME/.nvm/"

log "copying .local/share/pnpm (~$(du -sh "$SOURCE_HOME/.local/share/pnpm" 2>/dev/null | cut -f1 || echo '?'))"
mkdir -p "$TARGET_HOME/.local/share"
if [[ -d "$SOURCE_HOME/.local/share/pnpm" ]]; then
  rsync "${RSYNC_OPTS[@]}" "$SOURCE_HOME/.local/share/pnpm/" "$TARGET_HOME/.local/share/pnpm/"
fi

log "copying .openclaw"
rsync "${RSYNC_OPTS[@]}" \
  --exclude='openclaw.json.bak*' \
  --exclude='openclaw.json.clobbered.*' \
  --exclude='openclaw.json.ollama' \
  --exclude='logs/' \
  --exclude='gateway.pid' \
  --exclude='gateway.out.log' \
  --exclude='exec-approvals.json' \
  --exclude='update-check.json' \
  "$SOURCE_HOME/.openclaw/" "$TARGET_HOME/.openclaw/"

# --- fix ownership ----------------------------------------------------------
log "chown -> $TARGET:$TARGET_GROUP"
chown -R "$TARGET:$TARGET_GROUP" \
  "$TARGET_HOME/.nvm" \
  "$TARGET_HOME/.local/share/pnpm" \
  "$TARGET_HOME/.openclaw"

# --- rewrite openclaw.json --------------------------------------------------
log "rewriting openclaw.json (paths /home/$SOURCE_USER/ -> /home/$TARGET/, port=$PORT, fresh token)"
CONFIG="$TARGET_HOME/.openclaw/openclaw.json"
python3 - "$CONFIG" "$SOURCE_USER" "$TARGET" "$PORT" <<'PY'
import json, sys, secrets
cfg_path, src, tgt, port = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
src_prefix = f"/home/{src}/"
tgt_prefix = f"/home/{tgt}/"

def rewrite(x):
    if isinstance(x, str):
        return x.replace(src_prefix, tgt_prefix)
    if isinstance(x, list):
        return [rewrite(v) for v in x]
    if isinstance(x, dict):
        return {k: rewrite(v) for k, v in x.items()}
    return x

with open(cfg_path) as f:
    data = json.load(f)
data = rewrite(data)
gw = data.setdefault("gateway", {})
gw["port"] = port
gw["bind"] = gw.get("bind", "loopback")
gw["mode"] = gw.get("mode", "local")
# Token lives at gateway.auth.token. Rotate it so the new instance does not
# share credentials with the source install.
auth = gw.setdefault("auth", {})
auth.setdefault("mode", "token")
auth["token"] = secrets.token_hex(24)
# Clear binding meta so the new instance does not reuse stale ids.
data.pop("meta", None)
with open(cfg_path, "w") as f:
    json.dump(data, f, indent=2)
PY
chown "$TARGET:$TARGET_GROUP" "$CONFIG"
chmod 600 "$CONFIG"

# --- inject env into target shell init files ------------------------------
# Written to a standalone file and sourced from both .profile (login shells,
# incl. `sudo -iu user cmd` which is non-interactive — Ubuntu's default
# .bashrc returns early there) and .bashrc (interactive shells, for
# completions). A single source-of-truth file keeps the two in sync.
ENV_FILE="$TARGET_HOME/.openclaw-env.sh"
log "writing env to $ENV_FILE"
cat > "$ENV_FILE" <<'EOF'
# Managed by openclaw-transfer. Source this to get nvm + pnpm + openclaw on PATH.
export NVM_DIR="$HOME/.nvm"
# shellcheck disable=SC1091
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
export PNPM_HOME="$HOME/.local/share/pnpm"
case ":$PATH:" in *":$PNPM_HOME:"*) ;; *) export PATH="$PNPM_HOME:$PATH";; esac
case ":$PATH:" in *":$HOME/bin:"*) ;; *) export PATH="$HOME/bin:$PATH";; esac
EOF

link_into() {
  local rc="$1" marker='# >>> openclaw env >>>'
  [[ -f "$rc" ]] || cp /etc/skel/"$(basename "$rc")" "$rc" 2>/dev/null || : > "$rc"
  if ! grep -qF "$marker" "$rc"; then
    log "linking env + completions into $rc"
    cat >> "$rc" <<'EOF'

# >>> openclaw env >>>
[ -f "$HOME/.openclaw-env.sh" ] && . "$HOME/.openclaw-env.sh"
# bash completion is only useful in interactive shells.
if [ -n "$BASH_VERSION" ] && [ -n "$PS1" ]; then
  [ -s "$NVM_DIR/bash_completion" ] && . "$NVM_DIR/bash_completion"
  [ -f "$HOME/.openclaw/completions/openclaw.bash" ] && . "$HOME/.openclaw/completions/openclaw.bash"
fi
# <<< openclaw env <<<
EOF
  else
    log "env block already present in $rc (skipped)"
  fi
}

link_into "$TARGET_HOME/.profile"
link_into "$TARGET_HOME/.bashrc"
chown "$TARGET:$TARGET_GROUP" "$ENV_FILE" "$TARGET_HOME/.profile" "$TARGET_HOME/.bashrc"

# --- install control tool ---------------------------------------------------
log "installing ~/bin/openclaw-ctl"
mkdir -p "$TARGET_HOME/bin"
install -m 755 "$SCRIPT_DIR/openclaw-ctl.sh" "$TARGET_HOME/bin/openclaw-ctl"
chown -R "$TARGET:$TARGET_GROUP" "$TARGET_HOME/bin"

# --- summary ----------------------------------------------------------------
cat <<EOF

done.
  user    : $TARGET
  home    : $TARGET_HOME
  port    : $PORT
  config  : $TARGET_HOME/.openclaw/openclaw.json
  control : $TARGET_HOME/bin/openclaw-ctl  (start|stop|restart|status|logs)

next:
  sudo -iu $TARGET openclaw-ctl start
  sudo -iu $TARGET openclaw-ctl status
EOF
