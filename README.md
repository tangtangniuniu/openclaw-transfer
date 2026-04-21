# openclaw-transfer

One-shot tool for cloning an existing [OpenClaw](https://openclaw.ai) install
(and its `nvm`/`pnpm` environment) from one Linux user to another, so several
users on the same host can each run their own gateway side-by-side on
different ports.

Each target user gets:

- its own `~/.nvm` (node, openclaw binary, everything on the same version as the source),
- its own `~/.local/share/pnpm`,
- its own `~/.openclaw` config + workspace, with:
  - every `/home/<source>/...` path rewritten to `/home/<target>/...`,
  - `gateway.port` set per the scheme below,
  - a freshly generated `gateway.token`,
- the matching `NVM_DIR` / `PNPM_HOME` env wired into `~/.bashrc`,
- `~/bin/openclaw-ctl` for `start` / `stop` / `restart` / `status` / `logs`.

## Port scheme

`userN` → port `1878N`, so:

| user  | port  |
|-------|-------|
| user1 | 18781 |
| user2 | 18782 |
| …     | …     |
| user9 | 18789 |

Pass `--port N` to override for any other user name.

## Usage

```bash
# Clone source user's openclaw into user1 (user1 is created if missing).
sudo ./clone-openclaw.sh user1

# Explicit overrides.
sudo ./clone-openclaw.sh bob --port 18795 --from alice
```

The source user is auto-detected from `$SUDO_USER`, falling back to the first
account with `~/.openclaw/openclaw.json`. Pass `--from` to pick one explicitly.

## Running the gateway as the new user

```bash
sudo -iu user1 openclaw-ctl start    # background, nohup + PID file
sudo -iu user1 openclaw-ctl status
sudo -iu user1 openclaw-ctl logs
sudo -iu user1 openclaw-ctl stop
sudo -iu user1 openclaw-ctl restart
```

`openclaw-ctl` sources `nvm.sh` itself, so it works even under
non-interactive `sudo -iu` invocations where `~/.bashrc` would be skipped.

## Files

| path                   | role                                                        |
|------------------------|-------------------------------------------------------------|
| `clone-openclaw.sh`    | migration tool — run as root, once per new user             |
| `openclaw-ctl.sh`      | template for the per-user control script (`~/bin/openclaw-ctl`) |
| `test/test-user1.sh`   | end-to-end test: creates `user1` and clones into it         |

## Test

```bash
sudo ./test/test-user1.sh
```

Creates `user1` (via `useradd`) if missing, runs the migration, verifies the
port, starts the gateway, probes health, stops it.

## Requirements

- Linux, bash, root (for `useradd` + `chown`)
- `rsync`, `python3`, `openclaw`, `node` (via nvm) on the source user
- About 3–4 GB free per target user (nvm + pnpm + workspace)
