# smstools3_handler

**SMS handler for work with SMS Server Tools 3 (`smstools3`)**

A set of scripts for executing commands on a server via SMS messages. Designed as a reliable out-of-band solution for basic monitoring and management when SSH or internet access is unavailable (e.g., during network failures).

---

## Table of Contents

- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Configuration](#configuration)
- [Usage](#usage)
- [OPNsense Dashboard Widget](#opnsense-dashboard-widget)
- [Security](#security)
- [Logging](#logging)
- [Troubleshooting](#troubleshooting)
- [License](#license)
- [Important Disclaimer](#important-disclaimer)

---

## Features

### Core Functionality

- Execute predefined commands on a server via SMS
- Automatic SMS reply with command execution results
- Full UCS2-BE decoding support for Cyrillic and other alphabets (both for command parsing and secret redaction)
- OPNsense Dashboard Widget for visual monitoring of SMS history and modem status

### Security and Reliability

- **Privilege separation:** `smsd` and `sms_event.pl` run as `uucp:dialer` (the FreeBSD default for `smstools3`), not as `root`. `smsd-init.sh` sets ownership on spool and log files at boot.
- **Whitelist-only command execution:** SMS commands are validated against `@ALLOWED_COMMANDS` in `sms_event.pl` and against a `case` whitelist in `smstools_configd_wrapper.sh`. There is no `"ALL"` mode — arbitrary command execution from SMS is incompatible with privilege separation.
- **configd + sudo bridge on OPNsense:** `sms_event.pl` executes whitelisted commands via `sudo -n configctl smstools execute_<cmd>`. The `sudoers` file allows `uucp` to run only those specific `configd` actions.
- **No `wwwonly` access to SMS data:** The WebGUI user has no direct read access to `/var/log/smstools/sms.log`, `/var/log/smstools/stats/status`, or internal logs. The dashboard widget reads them through OPNsense `configd` (`Backend()->configdRun('smstools raw_status')`), which runs as `root` and is auditable.
- **Phone number whitelist:** Only trusted numbers can trigger commands.
- **Command secret:** Prevents command execution even if the sender ID is spoofed.
- **Secret redaction in logs:** The command secret is replaced with `[REDACTED]` in the widget-readable log (after UCS2 decoding) and in command output.
- **Rate limiting:** Per-phone-number throttling to prevent flooding.
- **Execution timeouts:** 60 seconds for regular commands, 30 seconds for network commands, with process tree cleanup.
- **Detailed logging:** All operations are recorded in three separate logs (`/var/log/smstools/smsctrl.log`, `/var/log/smstools/sms_commands.log`, `/var/log/smstools/sms.log`).
- **Automatic log rotation:** Configurable size threshold and optional gzip compression (cross-platform file size check for both Linux and FreeBSD/OPNsense).

> **Note on `configd` limitations:** `type:script_output` actions do **not** pass parameters (`%s`) to the command. Therefore, SMS commands are exposed as separate `configd` actions (`execute_date`, `execute_uptime`, `execute_reboot`) with fixed arguments in `command:`. Adding a new SMS command requires four edits: `actions_smstools.conf`, `sudoers.d/smstools`, `@ALLOWED_COMMANDS` in `sms_event.pl`, and the `case` branch in `smstools_configd_wrapper.sh`.

---

## Requirements

- **smstools3** installed and configured
- **`sendsms` binary** available (usually `/usr/local/bin/sendsms`)
- **Perl 5** with core modules
- **OPNsense 24.x+** (optional) — required only for the OPNsense Dashboard Widget (see [`opnsense-widget/README.md`](opnsense-widget/README.md))
- **For OPNsense privilege separation:** `configd` (built-in), `sudo`, `uucp:dialer` system user/group (FreeBSD base), and the `wwwonly` user (OPNsense WebGUI)

> **Platform tested:** OPNsense 27.x on FreeBSD/amd64.

---

## Installation

### 1. Install Dependencies

**Debian/Ubuntu:**

```bash
apt-get update
apt-get install -y smstools perl
```

**FreeBSD/OPNsense:**

```bash
pkg install smstools3
```

### 2. Set Up Permissions

On OPNsense, permissions are configured automatically:

- `opnsense-widget/install.sh` sets them on first install
- `/usr/local/bin/smsd-init.sh` (called from `/usr/local/etc/rc.syshook.d/early/50-smsd-init`) re-applies them at every boot

**Resulting permission model:**

| Path | Owner:Group | Mode |
|---|---|---|
| `/var/spool/sms` | `uucp:dialer` | — |
| `/var/log/smstools/sms.log` | `uucp:dialer` | `0600` |
| `/var/log/smstools/smsctrl.log` | `uucp:dialer` | `0600` |
| `/var/log/smstools/sms_commands.log` | `uucp:dialer` | `0600` |
| `/var/log/smstools/stats` | `uucp:dialer` | `0750` |
| `/var/log/smstools/stats/*` | `uucp:dialer` | `0644` |
| `/var/log/smstools/rate` | `uucp:dialer` | `0700` |
| `/usr/local/etc/smsd.secret` | `uucp:dialer` | `0600` |

`wwwonly` (the WebGUI user) has no direct access to any of these files — the dashboard widget reads them through OPNsense `configd` (which runs as `root`).

On Linux (no `configd`), `sms_event.pl` runs as the same user as `smsd` (typically `root`). Create directories and files manually:

```bash
mkdir -p /var/spool/sms/{incoming,outgoing,checked,failed,sent}
chown -R smsd:smsd /var/spool/sms 2>/dev/null || chown -R root:root /var/spool/sms

mkdir -p /var/log/smstools/rate
chmod 0700 /var/log/smstools/rate

mkdir -p /var/log/smstools/stats
chmod 0750 /var/log/smstools/stats

touch /var/log/smstools/sms.log /var/log/smstools/smsctrl.log /var/log/smstools/sms_commands.log
chmod 0600 /var/log/smstools/sms.log /var/log/smstools/smsctrl.log /var/log/smstools/sms_commands.log
```

### 3. Install Scripts

On OPNsense, use the included installer:

```bash
cd opnsense-widget/
./install.sh
```

This copies:

- `/usr/local/bin/sms_event.pl` — incoming SMS handler
- `/usr/local/bin/smstools_configd_wrapper.sh` — `configd` action dispatcher
- `/usr/local/bin/smsd-init.sh` — boot-time permissions hook
- `/usr/local/etc/rc.syshook.d/early/50-smsd-init` — boot hook
- `/usr/local/etc/rc.conf.d/smsd` — run `smsd` as `uucp:dialer` (only if not already present)
- `/usr/local/etc/sudoers.d/smstools` — allow `uucp` to invoke `configctl smstools execute_<cmd>`
- `/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf` — `configd` actions
- `/usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php` — widget backend
- `/usr/local/opnsense/www/js/widgets/SmsTools.js` and `/usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml` — widget UI

`install.sh` then reloads `configd` and restarts `smsd`.

On Linux (no `configd`), only `sms_event.pl` is needed:

```bash
cp sms_event.pl /usr/local/bin/
chown root:root /usr/local/bin/sms_event.pl
chmod 0755 /usr/local/bin/sms_event.pl
```

### 4. Configure Secret (Optional, Strongly Recommended)

```bash
SECRET=$(openssl rand -hex 16)
echo "$SECRET" > /usr/local/etc/smsd.secret
chmod 0600 /usr/local/etc/smsd.secret

# OPNsense (privilege separation):
chown uucp:dialer /usr/local/etc/smsd.secret

# Linux (smsd runs as root):
# chown root:root /usr/local/etc/smsd.secret
```

Use it in SMS commands like: `#<secret> date`

### 5. Configure `smsd.conf` and the `smsd` User

Edit `/usr/local/etc/smsd.conf` (or `/etc/smsd.conf` on Linux):

```ini
devices = Huawei_E1550
loglevel = 5
PIDFILE = /var/spool/sms/smsd.pid
eventhandler = /usr/local/bin/sms_event.pl

# Optional: write smsd stats (signal, status) for the dashboard widget
stats = /var/log/smstools/stats
stats_interval = 31536000

[Huawei_E1550]
device = /dev/cuaU0.0
baudrate = 115200
```

On OPNsense, `smsd` is started as `uucp:dialer` via `/etc/rc.conf.d/smsd`:

```sh
smsd_enable="YES"
smsd_user="uucp"
smsd_group="dialer"
```

`install.sh` creates this file if it does not exist and leaves an existing one untouched. Restart `smsd` to apply:

```bash
service smsd stop && sleep 2 && service smsd start
ps -o pid,user,group,command -p $(pgrep -f 'smsd.*smsd' | head -1)
```

Expected output: `uucp:dialer`.

---

## Configuration

### `smsd.conf`

Add the event handler to `/usr/local/etc/smsd.conf` (or `/etc/smsd.conf` on Linux). If you want the dashboard widget to show modem status and signal strength, also configure `stats`:

```ini
# Global section (before any [ModemName] section)
devices = Huawei_E1550
loglevel = 5
PIDFILE = /var/spool/sms/smsd.pid
eventhandler = /usr/local/bin/sms_event.pl

# Optional: modem status for the OPNsense widget (see opnsense-widget/)
stats = /var/log/smstools/stats
stats_interval = 31536000

[Huawei_E1550]
device = /dev/cuaU0.0
baudrate = 115200
report_device_details = yes
```

> **Important:** `stats` and `stats_interval` must be in the global section (before the first `[ModemName]`). `report_device_details = yes` goes inside the modem section.

### Script Configuration

Edit the top of `/usr/local/bin/sms_event.pl`:

```perl
# Phone numbers allowed to trigger commands (without '+', digits only).
my @ALLOW_PHONES = ("79991234567", "79991234568");

# Prefix character that starts a command in the SMS body.
my $COMMAND_CHAR = "#";

# Single source of truth for SMS-triggerable commands.
# Must match the case branches in smstools_configd_wrapper.sh and the
# execute_<cmd> actions in actions_smstools.conf / sudoers.d/smstools.
my @ALLOWED_COMMANDS = ("date", "uptime", "reboot");

# Send the command output back via SMS.
my $SEND_BACK_REPORT = "YES";
```

### Command Secret

The secret is read from `/usr/local/etc/smsd.secret` at startup. If the file exists and is non-empty, the parser requires the SMS body to match `#<secret> <command>`. If the file is missing, the parser falls back to legacy no-secret mode (any authorized phone number can trigger a whitelisted command) and logs a warning at boot.

Create the secret:

```bash
openssl rand -hex 16 | sudo tee /usr/local/etc/smsd.secret > /dev/null

# OPNsense:
sudo chown uucp:dialer /usr/local/etc/smsd.secret

# Linux:
# sudo chown root:root /usr/local/etc/smsd.secret

sudo chmod 0600 /usr/local/etc/smsd.secret
```

Restart `smsd` after editing.

The secret itself is redacted (`[REDACTED]`) from `/var/log/smstools/sms.log` and from the SMS reply before being written to disk.

### Command Modes

There is only one mode: **whitelist**. The `@ALLOWED_COMMANDS` list in `sms_event.pl` is the final gate. There is no `"ALL"` mode — arbitrary command execution from SMS is incompatible with privilege separation, and on OPNsense `configd` actions must be declared in `actions_smstools.conf` anyway (see *Adding a new SMS command* in [`opnsense-widget/README.md`](opnsense-widget/README.md)).

### Rate Limiting

Configured in `sms_event.pl`:

```perl
my $RATE_DIR = "/var/log/smstools/rate";
my $RATE_MAX = 20;           # max commands per window
my $RATE_WINDOW = 3600;      # window in seconds (1 hour)
my $RATE_MIN_INTERVAL = 2;   # min seconds between commands
```

### Log Rotation

Configured in `sms_event.pl`:

```perl
my $MAX_LOG_SIZE_KB = 512;
my $LOG_BACKUP_COUNT = 7;
my $USE_GZIP = "NO";   # set to "YES" to gzip rotated logs
```

### OPNsense: Signal Strength (Optional)

The widget reads `/var/log/smstools/stats/status` through `configd` (action `raw_status`). `smsd` writes that file when `stats` and `stats_interval` are set in `smsd.conf`. No extra configuration is needed — the widget picks it up automatically.

---

## Usage

Send an SMS from a number in `@ALLOW_PHONES`. The SMS body must start with `#` (the `$COMMAND_CHAR`).

### With Command Secret (Recommended)

```text
#<secret> <command>
```

Example:

```text
#mysupersecret date
```

### Without Command Secret (Legacy Mode)

If `/usr/local/etc/smsd.secret` is missing or empty:

```text
#<command>
```

Example:

```text
#date
```

The command is matched **exactly** against `@ALLOWED_COMMANDS`. If the match fails, the SMS is logged as a security event and ignored — no reply is sent.

### What Happens on a Valid Command

1. `smsd` invokes `sms_event.pl RECEIVED <file>`.
2. `sms_event.pl` parses the SMS, checks the sender, validates the secret, checks the rate limit, and matches `$command` against `@ALLOWED_COMMANDS`.
3. On OPNsense, `sms_event.pl` calls `sudo -n configctl smstools execute_<command>`. `configd` runs the wrapper (`smstools_configd_wrapper.sh execute <command>`), which re-checks the `case` whitelist and runs the command.
4. The output is written to `/var/log/smstools/sms_commands.log`, sent back via `sendsms` as an SMS reply, and appended to `/var/log/smstools/sms.log` (the widget shows the incoming SMS, not the outgoing reply).
5. `smsctrl.log` records `Authorized SMS from ...`, `Reply sent to ...`, and `Completed status=RECEIVED`.

### What Happens on an Invalid Command

Any of the following means "ignore, log, no reply":

| Situation | Log entry in `smsctrl.log` |
|---|---|
| Sender not in `@ALLOW_PHONES` | `BLOCKED: unauthorized sender <num>` |
| Secret missing or wrong | `SECURITY: bad/missing command secret from <num>` |
| Empty command | `WARN: no command in SMS from <num>` |
| Rate limit exceeded | `RATE LIMIT: <num>` |
| Command not in `@ALLOWED_COMMANDS` | `SECURITY: blocked command '<cmd>' from <num>` |
| UCS2 decode failed | `ERROR: UCS2 decode failed for SMS from <num>` |

### Example Reply

Input:

```text
#mysupersecret date
```

Reply (returned via `sendsms`):

```text
Thu Dec 17 04:04:29 MSK 2026
```

### Command Output Size & Time Limits

- `MAX_SMS_LENGTH` (900 chars): reply is truncated with `... [truncated]` if longer.
- `MAX_LOG_LENGTH` (2000 chars): `sms_commands.log` entry is truncated if longer.
- `MAX_OUTPUT_BYTES` (65536 bytes): stdout/stderr capture is capped; process is killed if it exceeds the limit.
- **Execution timeouts:** 60 seconds for regular commands, 30 seconds for network commands (`ping`, `curl`, `wget`, `nc`).

---

## OPNsense Dashboard Widget

A dashboard widget for OPNsense that shows the last 10 incoming SMS messages and real-time modem status (model, state, signal bars, dBm, quality). Tested with Huawei E1550.

The widget lives in [`opnsense-widget/`](opnsense-widget/) and has its own [`opnsense-widget/README.md`](opnsense-widget/README.md).

### How It Reads Data

The widget does **not** read SMS files directly as `wwwonly`. All reads go through OPNsense `configd`:

```text
Browser (wwwonly via PHP)
 └─> ServiceController::getAction()
      ├─> Backend()->configdRun('smstools raw_status')
      │    └─> configd (root)
      │         └─> /usr/local/bin/smstools_configd_wrapper.sh raw_status
      │              └─> cat /var/log/smstools/stats/status (uucp:dialer 0644)
      └─> Backend()->configdRun('smstools raw_sms_log')
           └─> configd (root)
                └─> /usr/local/bin/smstools_configd_wrapper.sh raw_sms_log
                     └─> tail -n 200 /var/log/smstools/sms.log (uucp:dialer 0600)
```

**Consequences:**

- A file-read vulnerability in the WebGUI does not expose SMS content — the files are not readable by `wwwonly` on disk.
- All data access is auditable through `configd`.
- `smsd` and `sms_event.pl` run as `uucp:dialer`; `sms_event.pl` no longer calls `chown`/`chmod` on logs.

### Prerequisites

- OPNsense 24.x+ with **Strict security** enabled (*System → Settings → Administration → Strict security*). The `wwwonly` user must exist for the WebGUI to function, but it does not read SMS files directly after migration.
- `smsd` running as `uucp:dialer` — `/etc/rc.conf.d/smsd`:

  ```sh
  smsd_enable="YES"
  smsd_user="uucp"
  smsd_group="dialer"
  ```

- `smsd.conf` with `stats` and `stats_interval` in the global section, and `report_device_details = yes` in the modem section (for signal strength).
- `configd` actions installed: `/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf` containing `widget_status`, `widget_messages`, `raw_status`, `raw_sms_log`, `execute_date`, `execute_uptime`, `execute_reboot`.
- `sudoers` entry for `uucp`: `/usr/local/etc/sudoers.d/smstools` allowing `configctl smstools execute_<cmd>`.

All of the above is installed by `opnsense-widget/install.sh`.

### Widget Installation

```bash
cd opnsense-widget/
./install.sh
```

`install.sh` is idempotent and performs the following steps:

1. Copies `usr/` into `/usr/` (widget PHP/JS/XML, `configd` actions, handler files, `sudoers`, boot hook).
2. Creates `/etc/rc.conf.d/smsd` if it does not exist (does not overwrite).
3. Sets ownership:
   - `root:wheel 0755` — `/usr/local/bin/smsd-init.sh`, `/usr/local/bin/smstools_configd_wrapper.sh`, `/usr/local/bin/sms_event.pl`, `/usr/local/etc/rc.syshook.d/early/50-smsd-init`
   - `root:wheel 0440` — `/usr/local/etc/sudoers.d/smstools`
   - `uucp:dialer` — `/var/log/smstools/sms.log` (`0600`), `/var/log/smstools/stats` (`0750`), `/var/log/smstools/smsctrl.log` (`0600`), `/var/log/smstools/sms_commands.log` (`0600`), `/var/log/smstools/rate` (`0700`), `/var/spool/sms` (all subdirs)
4. Reloads `configd`, restarts `smsd`, and reloads WebGUI.

**After installation:**

1. Log out of the WebGUI and log back in (ACL reload).
2. Go to **Lobby → Dashboard → Add widget (+) → "SMS Tools (Last 10)"**.

### What the Widget Shows

- Signal bar with modem model, state, dBm, and quality (`Status: ... Huawei_E1550: Idle, ssi: -79 dBm (Good)`).
- Table of the last 10 SMS messages: received time, sender, body.
- Auto-refresh every 10 seconds.
- Built-in XSS protection and dark-theme compatibility.

### Installed Files

| Path | Purpose |
|---|---|
| `/usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php` | Widget backend (calls `configd`) |
| `/usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/ACL/ACL.xml` | ACL for `/api/smstools/*` |
| `/usr/local/opnsense/www/js/widgets/SmsTools.js` | Widget JS |
| `/usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml` | Widget metadata |
| `/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf` | `configd` actions |
| `/usr/local/bin/smstools_configd_wrapper.sh` | `configd` action dispatcher |
| `/usr/local/etc/sudoers.d/smstools` | `sudoers` for `uucp` → `configctl` |

---

## Security

The handler uses a **privilege-separated** model. `smsd`, `sms_event.pl`, and `smstools_configd_wrapper.sh` (when invoked via `configd`) run as `uucp:dialer` on FreeBSD/OPNsense. The WebGUI user (`wwwonly`) never has direct read access to SMS data on disk.

### Threat Model

| Adversary | Capabilities | Mitigations |
|---|---|---|
| Unauthorized SMS sender | Sends SMS to the modem | `@ALLOW_PHONES` whitelist; command secret |
| Spoofed sender ID (anyone in `@ALLOW_PHONES`) | Sends SMS that appears from a trusted number | Command secret (`/usr/local/etc/smsd.secret`): required in addition to the phone whitelist |
| Secret leaked, no spoofing | Knows the secret, sends from own number | `@ALLOW_PHONES`: number must be whitelisted |
| Secret leaked + spoofed sender ID | Knows the secret, can forge a whitelisted sender | **Both barriers fall** — protect the secret and the modem's SIM |
| Compromised `wwwonly` (WebGUI) | Runs arbitrary code as `wwwonly` | No direct read access to SMS files (`uucp:dialer 0600`); all reads via `configd` (`root`) |
| Compromised `uucp` (SMS handler) | Runs arbitrary code as `uucp` | Cannot modify `smsd.conf`, `smsd`, `sendsms`, `sms_event.pl`, wrapper, `rc.conf.d`, `sudoers` (all `root:wheel 0755`); whitelist gates command execution; `configd` actions are `execute_<cmd>` without `%s`, so arbitrary arguments are dropped before reaching the wrapper |
| Local `root` | — | Outside scope (`root` has full system privileges) |

### Phone Number Whitelist

Edit `@ALLOW_PHONES` in `/usr/local/bin/sms_event.pl`:

```perl
my @ALLOW_PHONES = ("79991234567", "79991234568");
```

Numbers are normalized (`+` stripped) before comparison. SMS from any other number are logged (`BLOCKED: unauthorized sender ...`) and ignored.

### Secret Validation & Redaction

Create `/usr/local/etc/smsd.secret`:

```bash
openssl rand -hex 16 | sudo tee /usr/local/etc/smsd.secret > /dev/null

# OPNsense:
sudo chown uucp:dialer /usr/local/etc/smsd.secret

# Linux:
# sudo chown root:root /usr/local/etc/smsd.secret

sudo chmod 0600 /usr/local/etc/smsd.secret
```

SMS commands then require the format `#<secret> <command>`. The secret is read once at startup and compared directly using Perl's `eq` operator (not `=~`), preventing any regex-injection from the SMS body.

If `/usr/local/etc/smsd.secret` is missing or empty, `sms_event.pl` falls back to legacy no-secret mode and logs a warning at boot. This weakens the security model (sender-ID spoofing becomes possible). Always set the secret in production.

The secret is redacted (`[REDACTED]`) before being written to `/var/log/smstools/sms.log`, `/var/log/smstools/sms_commands.log`, and the SMS reply.

### Whitelist-Only Command Execution

There is exactly one path to executing an SMS command:

1. `sms_event.pl` checks `$command eq $c` for every `$c` in `@ALLOWED_COMMANDS`. No match → `SECURITY: blocked command ...`, no reply.
2. On OPNsense, `sms_event.pl` calls `sudo -n configctl smstools execute_<command>`. The `sudoers` file (`/usr/local/etc/sudoers.d/smstools`) allows `uucp` to run only those specific actions — `execute_date`, `execute_uptime`, `execute_reboot`.
3. `configd` runs `smstools_configd_wrapper.sh execute <command>`. The wrapper's `case` statement re-checks the whitelist.
4. `configd` actions are declared without `%s`: the command argument is hardcoded in `command:` in `actions_smstools.conf`. Extra arguments passed to `configctl smstools execute_date " ; rm -rf /"` are dropped by `configd` before the wrapper is invoked — not a wrapper check, an architectural property.

Three independent layers (Perl `eq` whitelist → `configd` action without `%s` → wrapper `case`). A failure in any one of them does not open a shell injection vector.

### Platform-specific execution paths

- **OPNsense:** whitelisted commands go through `sudo -n configctl smstools
  execute_<cmd>` → configd → `smstools_configd_wrapper.sh` `case` whitelist →
  binary. Three independent layers.
- **Linux (no configd):** whitelisted commands are executed via
  `/bin/sh -c "$cmd"`, where `$cmd` already passed the `@ALLOWED_COMMANDS`
  `eq`-whitelist in Perl. One layer, no shell injection possible from SMS
  content. If `sms_event.pl` itself is compromised, no additional barrier
  exists — this is expected without configd.

### No `"ALL"` Mode

Arbitrary command execution from SMS is incompatible with privilege separation. `@ALLOWED_COMMANDS` is the only source of truth for which commands can be triggered. There is no override.

### Rate Limiting

`/var/log/smstools/rate` (owner `uucp:dialer`, `0700`) holds per-phone-number timestamp files. Defaults: 20 commands per 3600 s, minimum 2 s between commands. On exceed, the SMS is dropped and logged (`RATE LIMIT: ...`).

### File-Ownership Invariants

`install.sh` (and `smsd-init.sh` at boot) set:

| Path | Owner:Group | Mode |
|---|---|---|
| `/var/spool/sms` | `uucp:dialer` | — |
| `/var/log/smstools/sms.log` | `uucp:dialer` | `0600` |
| `/var/log/smstools/smsctrl.log` | `uucp:dialer` | `0600` |
| `/var/log/smstools/sms_commands.log` | `uucp:dialer` | `0600` |
| `/var/log/smstools/stats` | `uucp:dialer` | `0750` |
| `/var/log/smstools/stats/*` | `uucp:dialer` | `0644` |
| `/var/log/smstools/rate` | `uucp:dialer` | `0700` |
| `/usr/local/etc/smsd.secret` | `uucp:dialer` | `0600` |
| `/usr/local/bin/smsd-init.sh` | `root:wheel` | `0755` |
| `/usr/local/bin/sms_event.pl` | `root:wheel` | `0755` |
| `/usr/local/bin/smstools_configd_wrapper.sh` | `root:wheel` | `0755` |
| `/usr/local/etc/sudoers.d/smstools` | `root:wheel` | `0440` |
| `/etc/rc.conf.d/smsd` | `root:wheel` | `0644` |

**Key invariant:** Files executed by `uucp` (`sms_event.pl`, `smstools_configd_wrapper.sh`) are owned by `root` — `uucp` can read and execute them, but cannot modify them. A compromised `uucp` cannot persist by replacing the handler.

---

## Logging

### Log Files

All logs are written by `sms_event.pl` (running as `uucp:dialer`) and are **not readable by `wwwonly`**.

| Path | Owner:Group | Mode | Purpose |
|---|---|---|---|
| `/var/log/smstools/smsctrl.log` | `uucp:dialer` | `0600` | Control flow: startup, auth decisions, secret redaction events, rotation events, errors |
| `/var/log/smstools/sms_commands.log` | `uucp:dialer` | `0600` | Executed SMS commands: timestamp, sender, command, output (truncated to `MAX_LOG_LENGTH`) |
| `/var/log/smstools/sms.log` | `uucp:dialer` | `0600` | Inbound SMS history for the dashboard widget (parsed by `ServiceController.php` via `configd` → `raw_sms_log`) |
| `/var/log/smstools/stats/status` | `uucp:dialer` | `0644` | Modem status written by `smsd`; parsed by `ServiceController.php` via `configd` → `raw_status` |

> **Note:** `/var/log/smstools/stats` is created and owned by `uucp:dialer` (`0750`) by `smsd-init.sh` at boot and by `install.sh` on first install.

### Log Formats

**`smsctrl.log`** — one line per event:

```text
<Mon DD YYYY HH:MM:SS> <hostname> <message>
```

Example:

```text
Dec 17 2026 04:04:29 opn Authorized SMS from 79123456789
Dec 17 2026 04:04:29 opn Reply sent to 79123456789 (32 chars)
Dec 17 2026 04:04:29 opn Completed status=RECEIVED
Dec 17 2026 04:04:34 opn Completed status=SENT
```

**`sms_commands.log`** — multi-line blocks, one per executed command:

```text
=== <timestamp> ===
Sender: <phone>
Command: <command>
Output (<N> chars, logged <M>):
<output, truncated to MAX_LOG_LENGTH>
```

**`sms.log`** — inbound SMS history, parsed by the widget:

```text
====== SMS received: <timestamp> ======
From: <sender>
Received: <timestamp>
Sent: <timestamp>
Subject: <subject>

Message body:
<body, secret redacted, UCS2 decoded>
```

**`smsd_stats/status`** — raw `smsd` status file, format defined by `smstools3`. The widget's `ServiceController::parseSignal()` extracts modem name, state, dBm, and quality from the `ssi:` token.

### Log Rotation

Rotation is handled by `sms_event.pl` (not `newsyslog`). On each invocation, each of the three logs is checked; if it exceeds `MAX_LOG_SIZE_KB` (default `512` KB), it is rotated:

```perl
my $MAX_LOG_SIZE_KB = 512;
my $LOG_BACKUP_COUNT = 7;   # keep last 7 archives
my $USE_GZIP = "NO";        # set to "YES" to gzip archives
```

Rotated files are named `<logfile>.<YYYYMMDD_HHMMSS>[.gz]` in the same directory. Archives older than the last `LOG_BACKUP_COUNT` are removed.

The `sms.log` rotation does not disrupt the widget — the widget reads the current file via `configd` and parses blocks starting with `====== SMS received:`. A partial first block (after truncation) is skipped by the parser, so a rotation never corrupts the widget display.

### Viewing Logs

```bash
# Control log
tail -f /var/log/smstools/smsctrl.log

# Executed commands
tail -f /var/log/smstools/sms_commands.log

# Inbound SMS (raw)
tail -f /var/log/smstools/sms.log

# Modem status
cat /var/log/smstools/stats/status
```

### Redaction

The command secret (`/usr/local/etc/smsd.secret`) is replaced with `[REDACTED]` before the SMS body is written to `/var/log/smstools/sms.log`, and before the command output is written to `/var/log/smstools/sms_commands.log` or sent back via SMS. This ensures viewing the log files never reveals the secret, even to `root`.

---

## Troubleshooting

### `sms_event.pl` exits with `"usage: ..."` / no processing

`sms_event.pl` is invoked by `smsd` with two arguments: `<status> <file>`. If called manually, pass both:

```bash
/usr/local/bin/sms_event.pl RECEIVED /var/spool/sms/incoming/example
```

Check `smsctrl.log` for the actual error.

### SMS arrives but no reply is sent

Check `smsctrl.log` for the last lines:

```bash
tail -20 /var/log/smstools/smsctrl.log
```

**Common causes:**

| Log entry | Cause | Fix |
|---|---|---|
| `BLOCKED: unauthorized sender <num>` | Sender not in `@ALLOW_PHONES` | Add number to `@ALLOW_PHONES` in `sms_event.pl` |
| `SECURITY: bad/missing command secret from <num>` | Secret mismatch | Verify `/usr/local/etc/smsd.secret` matches what you sent |
| `WARN: no command in SMS from <num>` | SMS body has no `#...` | Send `#<secret> <command>` |
| `RATE LIMIT: <num>` | Too many commands | Wait `RATE_MIN_INTERVAL` seconds |
| `SECURITY: blocked command '<cmd>' from <num>` | Command not in `@ALLOWED_COMMANDS` | See *Adding a new SMS command* |
| `ERROR: UCS2 decode failed for SMS from <num>` | Malformed UCS2 body | Sender-side encoding issue; SMS is still logged as hex dump in `sms.log` |
| `Reply sent to <num>` absent | `sendsms` failed | Check `/usr/local/bin/sendsms` is executable and `smsd` can use it |

### `configctl smstools execute_date` returns `"Execute error"`

`type:script_output` actions do not pass parameters (`%s`) to the command. Make sure `actions_smstools.conf` has `parameters:` (empty) and no `%s` in `command:`:

```ini
[execute_date]
command:/usr/local/bin/smstools_configd_wrapper.sh execute date
parameters:
type:script_output
description:Execute date via SMS
message:Executing date
```

If `parameters:%s` is present, `configd` will reject the call because the parameter is not substituted.

### `configctl smstools execute_date` returns `"Action not allowed or missing"`

`configd` has not picked up `actions_smstools.conf`. Reload:

```bash
service configd restart
configctl smstools widget_status | head -c 200
```

If it still fails, check that the file exists and has the right ownership:

```bash
ls -l /usr/local/opnsense/service/conf/actions.d/actions_smstools.conf
grep -c '^\[' /usr/local/opnsense/service/conf/actions.d/actions_smstools.conf
```

Expected: `root:wheel 0644`, `11` sections (metadata + `start`, `stop`, `status`, `widget_status`, `widget_messages`, `raw_status`, `raw_sms_log`, `execute_date`, `execute_uptime`, `execute_reboot`).

### SMS command returns `{"ok":false,"error":"command not allowed"}`

The command is not in the wrapper's `case` whitelist. A new command must be added in all four places:

1. `case "$CMD"` in `/usr/local/bin/smstools_configd_wrapper.sh`
2. `[execute_<cmd>]` in `/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf`
3. `execute_<cmd>` line in `/usr/local/etc/sudoers.d/smstools`
4. `@ALLOWED_COMMANDS` in `/usr/local/bin/sms_event.pl`

### `sudo -n configctl smstools execute_date` says `"password is required"`

The `sudoers` entry is missing or not picked up:

```bash
cat /usr/local/etc/sudoers.d/smstools
sudo -l -U uucp
```

Expected line in `sudoers`:

```text
uucp ALL=(root) NOPASSWD: /usr/local/sbin/configctl smstools execute_date, /usr/local/sbin/configctl smstools execute_uptime, /usr/local/sbin/configctl smstools execute_reboot
```

If `sudo -l -U uucp` does not show it, check `visudo -c` and verify that the file mode is `0440`:

```bash
chmod 0440 /usr/local/etc/sudoers.d/smstools
visudo -c
```

### Widget shows `"Log file not found"`

`raw_status` / `raw_sms_log` actions are not registered. Run:

```bash
configctl smstools raw_status
```

If it returns `"Action not allowed or missing"`, see the corresponding section above.

### Widget shows `"Log file is not readable"`

Old `ServiceController.php` still reads files directly. Verify:

```bash
grep configdRun /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php
```

Expected: calls to `configdRun('smstools raw_status')` and `configdRun('smstools raw_sms_log')`. If the file still calls `file_get_contents('/var/log/smstools/sms.log')` or `file_get_contents('/var/log/smstools/stats/status')`, redeploy from `opnsense-widget/usr/local/opnsense/mvc/.../ServiceController.php`.

### Permissions Check (One-Liner)

```bash
stat -f '%Sp %Su:%Sg %N'   /var/log/smstools/sms.log   /var/log/smstools/smsctrl.log   /var/log/smstools/sms_commands.log   /var/log/smstools/stats   /var/log/smstools/stats/status   /var/log/smstools/rate   /usr/local/etc/smsd.secret   /usr/local/bin/sms_event.pl   /usr/local/bin/smstools_configd_wrapper.sh   /usr/local/etc/sudoers.d/smstools   /etc/rc.conf.d/smsd
```

**Expected:**

- `uucp:dialer` — `/var/log/smstools/sms.log` (`0600`), `/var/log/smstools/smsctrl.log` (`0600`), `/var/log/smstools/sms_commands.log` (`0600`), `/var/log/smstools/stats` (`0750`), `/var/log/smstools/stats/status` (`0644`), `/var/log/smstools/rate` (`0700`), `/usr/local/etc/smsd.secret` (`0600`)
- `root:wheel` — `/usr/local/bin/sms_event.pl` (`0755`), `/usr/local/bin/smstools_configd_wrapper.sh` (`0755`), `/usr/local/etc/sudoers.d/smstools` (`0440`), `/etc/rc.conf.d/smsd` (`0644`)

`wwwonly` should not appear anywhere.

### `smsd` is running as `root`, not `uucp`

Check `/etc/rc.conf.d/smsd`:

```bash
cat /etc/rc.conf.d/smsd
```

Expected:

```sh
smsd_enable="YES"
smsd_user="uucp"
smsd_group="dialer"
```

Then verify `rc.subr` sees it:

```bash
sh -c '. /etc/rc.subr; load_rc_config smsd; echo "user=$smsd_user group=$smsd_group"'
```

Expected: `user=uucp group=dialer`. Restart `smsd`:

```bash
service smsd stop && sleep 2 && service smsd start
ps -o pid,user,group,command -p $(pgrep -f 'smsd.*smsd' | head -1)
```

### `smsd` exits at boot / cannot access `/dev/cuaU0.0`

After migration to `uucp:dialer`, the device must be accessible to `uucp`. On FreeBSD, `/dev/cuaU0.0` is typically `uucp:dialer 0660` (created by `devfs`). Check:

```bash
ls -l /dev/cuaU0*
```

If the device is `root:wheel 0600`, configure `devfs.rules` to assign `uucp:dialer` ownership for the modem device, or check `/etc/devfs.rules`.

### `sms_event.pl` logs `WARN: sms_event.pl running as root`

This means `smsd` was started before `/etc/rc.conf.d/smsd` was applied. It is a warning, not a fatal error — the handler still works, but log files will be owned by `root`. Restart `smsd`:

```bash
service smsd stop && sleep 2 && service smsd start
```

Then re-run `smsd-init.sh` to fix ownership:

```bash
/usr/local/bin/smsd-init.sh
```

### Log rotation fails on Linux / FreeBSD with `stat: illegal option`

`sms_event.pl` uses `-s $logfile` (Perl builtin `-s`), not the `stat` command. If rotation is failing, check `smsctrl.log` for the actual error:

```bash
grep -i 'rotat' /var/log/smstools/smsctrl.log
```

### How to Verify the Whitelist Blocks Injections (Safe Test)

Use a harmless marker instead of a destructive command:

```bash
# Via configd: extra argument is dropped at the configd layer
configctl smstools execute_date " ; echo INJECTION_TEST" ; echo "exit=$?"
# Expected: date output, no INJECTION_TEST, exit=0

# Wrapper directly: whitelist rejects the compound command
/usr/local/bin/smstools_configd_wrapper.sh execute "date; echo INJECTION_TEST" ; echo "exit=$?"
# Expected: {"ok":false,"error":"command not allowed"}, exit=1

# Unknown command: whitelist rejects it
/usr/local/bin/smstools_configd_wrapper.sh execute whoami ; echo "exit=$?"
# Expected: {"ok":false,"error":"command not allowed"}, exit=1
```

---

## License

MIT License — see the `LICENSE` file for details.

---

## Important Disclaimer

**Use this script at your own risk!**  
The scripts are provided "as is," without any warranty of any kind. The author is not responsible for any damages, data loss, or unauthorized access that may occur as a result of using these scripts.

Always test in an isolated environment before using on production servers!
