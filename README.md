# smstools3_handler

**SMS handler for work with SMS Server Tools 3 (`smstools3`)**

A set of scripts for executing commands on a server via SMS messages. Solution for basic monitoring and management when SSH or internet access is unavailable (e.g., during network failures).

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

- Execute commands on a server via SMS
- Automatic response with command execution results
- Full UCS2-BE decoding support for Cyrillic and other alphabets (both for command parsing and secret redaction)
- OPNsense Dashboard Widget for visual monitoring of SMS and modem status

### Security and Reliability

- **Privilege separation:** `smsd` and `sms_event.pl` run as `uucp:dialer`
  (the FreeBSD default for `smstools3`), not as `root`. `smsd-init.sh` sets
  ownership on spool and log files at boot.
- **Whitelist-only command execution:** SMS commands are validated against
  `@ALLOWED_COMMANDS` in `sms_event.pl` and against a `case` whitelist in
  `smstools_configd_wrapper.sh`. There is no "ALL" mode — arbitrary command
  execution from SMS is incompatible with privilege separation.
- **configd + sudo bridge on OPNsense:** `sms_event.pl` executes whitelisted
  commands via `sudo -n configctl smstools execute_<cmd>`. The sudoers file
  allows `uucp` to run only those specific configd actions.
- **No `wwwonly` access to SMS data:** the WebGUI user has no direct read
  access to `/var/tmp/sms.log`, `/var/log/smsd_stats/status`, or the internal
  logs. The dashboard widget reads them through OPNsense `configd`
  (`Backend()->configdRun('smstools raw_status')`), which runs as `root` and
  is auditable.
- **Phone number whitelist:** Only trusted numbers can trigger commands.
- **Command secret:** Prevents command execution even if the sender ID is
  spoofed.
- **Secret redaction in logs:** The command secret is replaced with
  `[SECRET-REDACTED]` in the widget-readable log (after UCS2 decoding) and in
  command output.
- **Rate limiting:** Per-phone-number throttling to prevent flooding.
- **Execution timeouts:** 60 sec for regular commands, 30 sec for network
  commands, with process tree cleanup.
- **Detailed logging:** All operations recorded in three separate logs
  (`/var/log/smsctrl.log`, `/var/log/sms_commands.log`, `/var/tmp/sms.log`).
- **Automatic log rotation:** Configurable size threshold and optional gzip
  compression (cross-platform `stat` support for both Linux and
  FreeBSD/OPNsense).

> **Note on configd limitations:** `type:script_output` actions do **not** pass
> parameters (`%s`) to the command. Therefore SMS commands are exposed as
> separate configd actions (`execute_date`, `execute_uptime`, `execute_reboot`)
> with fixed arguments in `command:`. Adding a new SMS command requires four
> edits: `actions_smstools.conf`, `sudoers.d/smstools`, `@ALLOWED_COMMANDS` in
> `sms_event.pl`, and the `case` branch in `smstools_configd_wrapper.sh`.

---

## Requirements

- **smstools3** installed and configured
- **sendsms** binary available (usually `/usr/local/bin/sendsms`)
- **Perl 5** with core modules
- **OPNsense 24.x+** (optional) — required only for the OPNsense Dashboard Widget
  (see [`opnsense-widget/README.md`](opnsense-widget/README.md))
- **For OPNsense privilege separation:** `configd` (built-in), `sudo`,
  `uucp:dialer` system user/group (FreeBSD base), and the `wwwonly` user
  (OPNsense WebGUI)

> **Platform tested:** OPNsense 27.x on FreeBSD/amd64.

---

## Installation

### 1. Install `smstools3`

**Debian / Ubuntu:**
```bash
sudo apt update
sudo apt install smstools
```

**CentOS / RHEL:**
```bash
sudo yum install smstools
```

**FreeBSD / OPNsense:**
```bash
sudo pkg install smstools
sudo rehash
```

### 2. Configure `smstools3`

Add or modify the `eventhandler` line in `/etc/smsd.conf`:

**Perl version (recommended):**
```ini
eventhandler = /usr/local/bin/sms_event.pl
```

**Bash version:**
```ini
eventhandler = /usr/local/bin/sms_event.sh
```

> **Note:** `smstools3` manages spool file lifecycle (`incoming` → `checked`/removal) automatically after the `eventhandler` exits. The handler scripts do not delete incoming spool files manually.
>
> If you plan to use the OPNsense Dashboard Widget, you will additionally need to enable modem statistics (`stats`, `stats_interval`, `report_device_details`) in `/etc/smsd.conf`. The exact configuration is described in [`opnsense-widget/README.md`](https://github.com/Vladimir7xr/smstools3_handler/blob/main/opnsense-widget/README.md).

### 3. Place the Scripts

**Perl version (recommended):**
```bash
sudo cp sms_event.pl /usr/local/bin/
sudo chown root:wheel /usr/local/bin/sms_event.pl
sudo chmod 0700 /usr/local/bin/sms_event.pl
```

**Bash version:**
```bash
sudo cp sms_event.sh /usr/local/bin/
sudo chown root:wheel /usr/local/bin/sms_event.sh
sudo chmod 0700 /usr/local/bin/sms_event.sh
```

> **Ownership Note:** `0700 root:wheel` is correct when the eventhandler runs as `root` (OPNsense with `smsd -uroot -gwheel`, or any Linux with root eventhandler). On generic Linux where `smstools` runs as the `smstools` user, use `chown smstools:smstools` and keep `chmod 0700`. Also verify the shebang (`#!/usr/bin/perl` vs `#!/usr/local/bin/perl` or `#!/usr/local/bin/bash`) matches your OS path.

### 4. Set Permissions

Both scripts write to three log files. Their ownership and mode depend on the deployment:

| Path | OPNsense (`Owner:Group`) | Generic Linux (`Owner:Group`) | Mode | Who Reads |
| :--- | :--- | :--- | :--- | :--- |
| `/var/tmp/sms.log` | `root:wwwonly` | `smstools:smstools` | `0640` | `root` + `wwwonly` (widget) |
| `/var/log/smsctrl.log` | `root:wheel` | `smstools:smstools` | `0600` | `root` only |
| `/var/log/sms_commands.log` | `root:wheel` | `smstools:smstools` | `0600` | `root` only |
| `/var/tmp/sms_rate` | `root:wheel` | `smstools:smstools` | `0700` | `root` only |
| `/var/log/smsd_stats` | `root:wwwonly` | — | `0750` | `root` + `wwwonly` (widget) |

Both scripts apply these permissions on every run. You can set them by hand once as well:

**OPNsense:**
```bash
sudo mkdir -p /var/tmp/sms_rate
sudo touch /var/tmp/sms.log /var/log/smsctrl.log /var/log/sms_commands.log
sudo chown root:wwwonly /var/tmp/sms.log
sudo chmod 0640 /var/tmp/sms.log
sudo chown root:wheel /var/log/smsctrl.log /var/log/sms_commands.log
sudo chmod 0600 /var/log/smsctrl.log /var/log/sms_commands.log
sudo chown root:wheel /var/tmp/sms_rate
sudo chmod 0700 /var/tmp/sms_rate
```

**Linux:**
```bash
sudo mkdir -p /var/tmp/sms_rate
sudo touch /var/tmp/sms.log /var/log/smsctrl.log /var/log/sms_commands.log
sudo chown smstools:smstools /var/tmp/sms.log /var/log/smsctrl.log /var/log/sms_commands.log /var/tmp/sms_rate
sudo chmod 0640 /var/tmp/sms.log
sudo chmod 0600 /var/log/smsctrl.log /var/log/sms_commands.log
sudo chmod 0700 /var/tmp/sms_rate
```

> **Warning:** Do **not** use `chmod 644` on `/var/tmp/sms.log`. That makes SMS content world-readable to every local process and defeats the entire permission model. `0640` with group ownership by the web user is the correct combination.

### 5. Create Command Secret

Both versions support an optional shared secret. Without it, any SMS that passes the phone whitelist can execute a command—and sender ID spoofing is trivial in GSM networks. Add the secret:

```bash
sudo mkdir -p /usr/local/etc
head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24 > /usr/local/etc/smsd.secret
echo >> /usr/local/etc/smsd.secret
sudo chown root:wheel /usr/local/etc/smsd.secret
sudo chmod 0600 /usr/local/etc/smsd.secret
```

- **Backup tip:** Store the secret in a password manager. Back it up there, **not** in the OPNsense config backup (`/conf` is included in cloud backups, and the secret would leak).
- **Fallback behavior:** If the file is missing, both scripts fall back to legacy mode (no secret required).
- **Redaction:** The secret is decoded from UCS2 (if applicable) and redacted from the widget-readable log (`[SECRET-REDACTED]`), so a compromised web user cannot read it from `/var/tmp/sms.log`. It is also redacted from command output before it is written to `sms_commands.log` or sent back via SMS.

### 6. OPNsense Boot Hook (Recommended)

On OPNsense, `/var/tmp` is a `tmpfs` and is cleared on reboot. Without a boot hook, the first SMS after reboot creates `/var/tmp/sms.log` with the process umask, not the intended `root:wwwonly 0640`. The scripts self-heal on every run, but a hook closes the window between boot and the first SMS.

Install `/usr/local/bin/smsd-init.sh` and the wrapper `/usr/local/etc/rc.syshook.d/early/50-smsd-init` (both ship in `opnsense-widget/`). The wrapper must be a one-line shell script:

```sh
#!/bin/sh
/usr/local/bin/smsd-init.sh
```

Verify after installation:
```bash
ls -la /usr/local/etc/rc.syshook.d/early/50-smsd-init
ls -la /usr/local/bin/smsd-init.sh
sh /usr/local/bin/smsd-init.sh    # should print: OK
```

To test without rebooting:
```bash
stat -f '%Sp %Su:%Sg %N' /var/tmp/sms.log /var/log/smsctrl.log /var/log/sms_commands.log /var/tmp/sms_rate /var/log/smsd_stats
```

Expected on OPNsense:
```text
-rw-r----- root:wwwonly /var/tmp/sms.log
-rw------- root:wheel   /var/log/smsctrl.log
-rw------- root:wheel   /var/log/sms_commands.log
drwx------ root:wheel   /var/tmp/sms_rate
drwxr-x--- root:wwwonly /var/log/smsd_stats
```

---

## Configuration

### Main Parameters (Edit at the Top of the Script)

Both versions expose the same parameters. Syntax differs: Bash uses `readonly VAR=...`, Perl uses `my $VAR = ...`. Examples below are given in Bash form; the Perl file is structurally identical.

#### Allowed Phone Numbers
Only these numbers can send commands:
```bash
readonly ALLOW_PHONES=("79991234567" "79991234568")
```

#### Command Secret
Shared secret required in front of every command. Loaded from `/usr/local/etc/smsd.secret`. Leave empty to disable (legacy mode — not recommended):
```bash
readonly SECRET_FILE="/usr/local/etc/smsd.secret"
COMMAND_SECRET=""
if [[ -r "$SECRET_FILE" ]]; then
    COMMAND_SECRET=$(head -1 "$SECRET_FILE" 2>/dev/null | tr -d '\r' || true)
    COMMAND_SECRET="${COMMAND_SECRET#"${COMMAND_SECRET%%[![:space:]]*}"}"
    COMMAND_SECRET="${COMMAND_SECRET%"${COMMAND_SECRET##*[![:space:]]}"}"
fi
```

#### Command Mode
- **Mode `"ALL"`:** Any commands (for trusted administrators only)
- **Mode `"LIST"`:** Only allowed commands (recommended)

```bash
readonly COMMAND_MODE="LIST"
ALLOWED_COMMANDS=("date" "uptime" "reboot")
```

> **Important:** In `LIST` mode a command must match an entry **exactly** — no arguments, no pipes, no shell metacharacters. If you need arguments (`df -h`, `ping -c 3 8.8.8.8`), add the whole string to the array. Do **not** add shells or interpreters (`sh`, `bash`, `perl`, `python`) — that defeats the whole point of `LIST` mode.

#### Other Important Settings
```bash
readonly COMMAND_CHAR="#"          # Character preceding the command in SMS
readonly SEND_BACK_REPORT="YES"    # Whether to send back a result report
readonly MAX_SMS_LENGTH=900        # Max length of reply SMS (characters)
readonly MAX_LOG_LENGTH=2000       # Max characters logged from command output
readonly SENDSMS="/usr/local/bin/sendsms"
readonly MAX_LOG_SIZE_KB=512       # Rotation threshold (KB)
readonly LOG_BACKUP_COUNT=7        # Number of archive copies
readonly USE_GZIP="NO"             # Gzip archive compression (set NO on ZFS)
readonly MAX_OUTPUT_BYTES=65536    # Hard cap on captured command output
readonly MAX_CMD_TIMEOUT=60        # Seconds before a regular command is killed
readonly NET_CMD_TIMEOUT=30        # Seconds before a network command is killed
readonly RATE_DIR="/var/tmp/sms_rate"
readonly RATE_MAX=20               # Max commands within RATE_WINDOW
readonly RATE_WINDOW=3600          # Time window in seconds
readonly RATE_MIN_INTERVAL=2       # Min seconds between consecutive commands
```

### Umask

Both scripts set `umask 0027` at the top. This ensures that if a log file is deleted and recreated at runtime, it is created as `0640` instead of `0644`. The initialization block overrides this with the correct owner/group where needed.

### Log Paths

| Variable | Path |
| :--- | :--- |
| `SMS_LOG` | `/var/tmp/sms.log` |
| `CTRL_LOG` | `/var/log/smsctrl.log` |
| `COMMAND_LOG` | `/var/log/sms_commands.log` |
| `RATE_DIR` | `/var/tmp/sms_rate` |
| `SECRET_FILE` | `/usr/local/etc/smsd.secret` |

The scripts create these paths if missing and apply the correct permissions on every run. See [Set Permissions](#4-set-permissions) for the expected ownership/mode.

---

## Usage

### SMS Command Format

**With command secret (recommended, both versions):**
```text
#<secret> <command_to_execute>
```

**Legacy format (secret not configured):**
```text
#<command_to_execute>
```

The script looks for `#` in the decoded message body, then reads the first whitespace-separated token on that line. If `COMMAND_SECRET` is non-empty, that token must equal the secret, and everything after it on that line is the command. If `COMMAND_SECRET` is empty, the whole remainder of the line is the command.

> **Note:** There must be a space between the secret and the command: `#MySecret date` works, `#MySecretdate` does not.

### Example Commands

**With secret (assuming secret is `MySecret123`):**

| Action | SMS Command | Prerequisite |
| :--- | :--- | :--- |
| Check server time | `#MySecret123 date` | Included by default |
| System load | `#MySecret123 uptime` | Included by default |
| Reboot | `#MySecret123 reboot` | Included by default |
| Disk space | `#MySecret123 df -h` | Add `"df -h"` to `ALLOWED_COMMANDS` first |
| Restart service | `#MySecret123 systemctl restart nginx` | Add `"systemctl restart nginx"` to `ALLOWED_COMMANDS` first |
| Network check | `#MySecret123 ping -c 3 google.com` | Add `"ping -c 3 google.com"` to `ALLOWED_COMMANDS` first |

**Legacy (no secret — any authorized number can execute):**
- `#date`
- `#uptime`

### Example Dialogue

> **You (SMS):** `#MySecret123 uptime`  
> **Server (SMS reply):** `15:32:45 up 45 days, 3:21, 1 user, load average: 0.08, 0.03, 0.01`

### What Gets Logged

For every accepted command the script writes:

- **`/var/tmp/sms.log`** — Sender, headers, decoded body with the secret redacted (`#[SECRET-REDACTED] date`). Readable by the web user if `wwwonly` model is used.
- **`/var/log/sms_commands.log`** — Full command and its output (up to `MAX_LOG_LENGTH` chars, with the secret redacted if a command happened to print it). Root-only.
- **`/var/log/smsctrl.log`** — Control flow: authorization, rate limit, blocked commands, errors. Root-only.

For rejected messages (unknown sender, bad secret, blocked command, rate limit), only `smsctrl.log` gets a line; the SMS is not answered and `sms.log` shows the decoded body (with secret redacted).

### UCS2 Messages

If the message body contains non-ASCII characters, the modem encodes it as UCS2-BE (`Alphabet: UCS2` in the header). Both versions decode the body to UTF-8 immediately upon parsing—before secret redaction and command matching. Cyrillic or other Unicode characters in the message text will not break command execution or leak the secret, provided `#` and the command itself are ASCII. If decoding fails, the command is rejected and the raw body is hex-dumped into `sms.log`.

---

## OPNsense Dashboard Widget

The repository also includes an optional Dashboard Widget for OPNsense that provides a graphical way to monitor incoming SMS messages and the GSM modem status directly from the OPNsense WebGUI—useful when you want a quick visual check without opening a shell.

![OPNsense Dashboard Widget preview](docs/widget-preview.png)

### Features

- Displays the 10 most recent incoming SMS messages (parsed from `/var/tmp/sms.log`).
- Shows real-time modem model, state (`Idle` / `Receiving` / `Sending`), and GSM signal strength (visual bars, percentage, dBm, quality rating) from `/var/log/smsd_stats/status`.
- Supports multiple widget instances on the same dashboard without DOM ID collisions.
- Auto-refreshes every 10 seconds.
- Built-in XSS protection and full compatibility with the OPNsense dark theme.

### Prerequisites

- `smstools3` installed and configured with `smstools3_handler` (either `sms_event.sh` or `sms_event.pl`).
- Modem statistics enabled in `/etc/smsd.conf` (`stats`, `stats_interval`, `report_device_details`) — see [`opnsense-widget/README.md`](https://github.com/Vladimir7xr/smstools3_handler/blob/main/opnsense-widget/README.md) for the exact configuration.
- **Privilege separation enabled** (*System → Settings → Administration → Strict security*). The widget reads files as `wwwonly`; without this user the permission model does not apply.
- Correct file permissions on `/var/tmp/sms.log` (`root:wwwonly 0640`) and `/var/log/smsd_stats` (`root:wwwonly 0750` with `0640` files). The installation script and boot hook set these.

### Install (Short Version)

1. Connect to your OPNsense router via SSH as `root`.
2. Clone the repository and run the installation script:
   ```bash
   git clone https://github.com/Vladimir7xr/smstools3_handler.git
   cd smstools3_handler/opnsense-widget
   sh install.sh
   ```
3. Log out of the OPNsense WebGUI and log back in (required to reload ACL permissions).
4. Go to **Lobby → Dashboard**, click **Add widget (+)**, and select **SMS Tools (Last 10)**.
5. Verify permissions:
   ```bash
   stat -f '%Sp %Su:%Sg %N' /var/tmp/sms.log /var/log/smsctrl.log /var/log/sms_commands.log /var/log/smsd_stats /var/tmp/sms_rate
   ```
   Expected:
   ```text
   -rw-r----- root:wwwonly /var/tmp/sms.log
   -rw------- root:wheel   /var/log/smsctrl.log
   -rw------- root:wheel   /var/log/sms_commands.log
   drwxr-x--- root:wwwonly /var/log/smsd_stats
   drwx------ root:wheel   /var/tmp/sms_rate
   ```

### Uninstall

```bash
cd smstools3_handler/opnsense-widget
sh uninstall.sh
```

The uninstall script removes widget files and hook scripts, but does **not** delete logs, rate-limit state, or `/usr/local/etc/smsd.secret` — those are yours. It also does not revert permissions on the log files. The uninstall script prints the exact `rm` commands for manual cleanup.

### Security Note

The widget displays the message body as-is (after UCS2 decoding and secret redaction by the handler). The body is read from `/var/tmp/sms.log` by `wwwonly`. If the OPNsense web interface is compromised, an attacker with `wwwonly` access can read all SMS content, including authorization codes. This is a deliberate trade-off of this project—see [Security](#security) for the full threat model. The widget's `escapeHtml()` protects against XSS in the render path, but has no effect on a direct file read via shell.

> If you want to eliminate this risk entirely, do not write the message body to `/var/tmp/sms.log`. Instead, surface it to the widget through a `configd` action that runs as `root` and returns a redacted or on-demand version. That change is outside the scope of the current widget.

---

## Security

### Threat Model

- **Primary threat:** **Compromise of the OPNsense web interface** (XSS, RCE in a plugin, PHP vulnerability) or any local process running under the same user as the dashboard. If an attacker obtains that user (`wwwonly` on OPNsense), they can read `/var/tmp/sms.log` directly through a shell—the widget's `escapeHtml()` does not help, because it only protects the render path in the browser. This is the residual risk that file permissions cannot eliminate.
- **Secondary threat:** **Sender ID spoofing**. In GSM networks, the sender ID can be set to an arbitrary number by the sender, so a phone-number whitelist alone does not prove authenticity. The command secret is the only real defense against spoofed commands.

### Mitigations in Place

- **Phone number whitelist:** Only specified numbers can control the server. Does **not** protect against sender ID spoofing on its own.
- **Command secret (both versions):** The only real protection against spoofing. Without it, anyone who knows a whitelisted number can execute commands on the list (or any command in `ALL` mode) as `root`.
- **Secret redaction:**
  - `/var/tmp/sms.log` contains `[SECRET-REDACTED]` instead of the actual secret (applied after UCS2 decoding), so a compromised web user cannot extract it from the widget-readable log.
  - `sms_commands.log` and the SMS reply are also redacted, so a command like `env` or `cat /usr/local/etc/smsd.secret` (if added to `ALLOWED_COMMANDS`) will not leak the secret.
- **Least-privilege file model:**
  - `/var/tmp/sms.log` — `root:wwwonly 0640` (world-read removed)
  - Internal logs — `root:wheel 0600` (nobody but `root`)
  - `/var/tmp/sms_rate` — `root:wheel 0700`
- **Rate limiting:** Limits command frequency per phone number to prevent flooding and SMS balance drain.
- **Two access modes:**
  - **`LIST`** (recommended): Only predefined commands, matched **exactly**. Do not add shells or interpreters (`sh`, `bash`, `perl`, `python`)—that turns `LIST` into `ALL`.
  - **`ALL`** (administrative): Executes any command directly. In root mode this is equivalent to root RCE via SMS.
- **Execution timeouts:** With process tree cleanup.
- **Resilient permissions:** Both scripts re-apply ownership and mode on every run and after each log rotation, so deleting and recreating a log does not silently revert to `0644`.

### Known Limitations

- **Body of SMS is written to `/var/tmp/sms.log`**, which `wwwonly` can read. If an attacker compromises the web interface, they will read all incoming SMS, including authorization codes. The only way to eliminate this entirely is to stop logging message bodies to the `wwwonly`-readable log (and surface them to the widget via a `configd` action instead). This is a deliberate trade-off and is **not** implemented here.
- **Root execution of the eventhandler** (OPNsense with `smsd -uroot -gwheel`, or generic Linux with root eventhandler) means the command secret is the only barrier between an attacker who knows it and root RCE via SMS. Treat `/usr/local/etc/smsd.secret` as a root credential.
- **The eventhandler runs unprivileged on generic Linux** (`smstools` user) if you configure `smsd` that way. That reduces blast radius, but also means `reboot`-style commands will not work without `sudo`/`doas` configuration.

### Recommendations

- Enable privilege separation on OPNsense.
- Keep `COMMAND_MODE="LIST"`. Do not add `reboot` unless you accept the DoS risk of a single spoofed SMS with a leaked secret.
- Set `USE_GZIP="NO"` on ZFS.
- Rotate `/usr/local/etc/smsd.secret` periodically and after any suspected leak.
- Back up `/usr/local/etc/smsd.secret` to a password manager, **not** to the OPNsense config backup (`/conf` is included in cloud backups, and the secret would leak).
- Run `chmod 0700` on the eventhandler script itself (`/usr/local/bin/sms_event.pl` or `sms_event.sh`).

---

## Logging

Both scripts maintain three logs. Permissions differ by deployment:

| Log File | Purpose | OPNsense (`Owner:Group`) | Linux (`Owner:Group`) | Mode | Rotation |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `/var/tmp/sms.log` | Widget-readable SMS feed | `root:wwwonly` | `smstools:smstools` | `0640` | 512 KB + 7 archives |
| `/var/log/smsctrl.log` | Main script events | `root:wheel` | `smstools:smstools` | `0600` | 512 KB + 7 archives |
| `/var/log/sms_commands.log` | Command output | `root:wheel` | `smstools:smstools` | `0600` | 512 KB + 7 archives |

`/var/tmp/sms.log` is the **only** log readable by the web user (on OPNsense with privilege separation). Internal logs (`smsctrl`, `sms_commands`) are root-only and are **not** exposed to the widget.

### Viewing Logs

```bash
# Command output (root-only)
tail -f /var/log/sms_commands.log

# Script events (root-only)
tail -f /var/log/smsctrl.log

# Widget feed (root-readable; also readable by wwwonly)
tail -f /var/tmp/sms.log
```

### Rotation

Each log rotates independently when it exceeds `MAX_LOG_SIZE_KB`. Backups are kept per `LOG_BACKUP_COUNT`, named `<log>.<YYYYMMDD_HHMMSS>[.gz]`. After truncation, the script re-applies ownership and mode—so a rotated log is not silently created with default permissions.

---

## Two Script Versions

The repository contains two scripts with equivalent functionality:

| Version | File | Command Secret | Resilient Permissions | Advantages |
| :--- | :--- | :---: | :---: | :--- |
| **Bash** | `sms_event.sh` | ✓ | ✓ | Cross-platform `stat` (Linux & FreeBSD), uses `timeout(1)` for kill semantics |
| **Perl** | `sms_event.pl` | ✓ | ✓ | Stricter error handling, built-in `Encode` UCS2-BE support, built-in timeouts without external `timeout(1)` |

Both support the command secret, UCS2-BE decoding, the redacted widget log, the permission model, and the OPNsense boot hook. Choose based on which runtime you are more comfortable maintaining—there is no security difference between them. The Perl version does not depend on external `timeout(1)` or `iconv(1)` being installed, which makes it ideal for OPNsense.

---

## Troubleshooting

### Common Issues

- **Script doesn't start:** Check `chmod 0700` and `chown root:wheel` (OPNsense) or `chown smstools:smstools` (Linux). Also check `/var/log/smsctrl.log` — the script logs its own failures there.
- **SMS not being processed:** Check `eventhandler` in `/etc/smsd.conf`, then `tail -f /var/log/smsctrl.log`. If the line says `INFO: service SMS from '<number>'`, the number does not match the `^\+?\d{10,15}$` filter—likely an alphanumeric sender ID from an operator notification.
- **No reply:** Ensure `SEND_BACK_REPORT="YES"` and that `SENDSMS` is executable. Look for `Reply sent to ...` or `ERROR: reply to ... failed` in `smsctrl.log`.
- **Incorrect encoding (Cyrillic, etc.):** For the Bash script, install `iconv`. If `smsctrl.log` says `[UCS2 decode failed]`, the body could not be decoded—see the UCS2 note in [Usage](#usage).
- **Script runs but nothing happens after `Authorized SMS`:** Check the next line in `smsctrl.log`:
  - `SECURITY: bad/missing command secret` — the secret in the SMS does not match `COMMAND_SECRET`.
  - `SECURITY: blocked command '...'` — the command is not in `ALLOWED_COMMANDS` (in `LIST` mode).
  - `RATE LIMIT: ...` — the rate limit was hit.

### Command Secret Issues

- **Every command returns `SECURITY: bad/missing command secret`:**
  1. Verify the file exists and is readable: `ls -la /usr/local/etc/smsd.secret` — should be `-rw------- root:wheel`. If missing, the script is in legacy mode; create the file (see [Create Command Secret](#5-create-command-secret)).
  2. Inspect the file bytes: `od -c /usr/local/etc/smsd.secret`. Trailing `\r` (DOS line ending) is trimmed by the script, but a **duplicate secret** (two lines) is not—only the first line is read. Regenerate if in doubt.
  3. Verify SMS format: `#<secret> <command>` — there must be a **space** between secret and command. `#MySecretdate` will not work; `#MySecret date` will.
  4. Check the logged body: `tail -1 /var/tmp/sms.log` should show `#[SECRET-REDACTED] <command>`. If you see the raw secret instead, reinstall from the current repository.

- **The secret is visible in the widget:** Both scripts decode UCS2-BE before redacting the secret and writing to `sms.log`. If you see the raw secret in `/var/tmp/sms.log`, ensure you are running the latest `sms_event.pl` or `sms_event.sh`.

### UCS2 / Cyrillic SMS Not Executing Commands

When a message contains non-ASCII characters, the modem encodes it as UCS2-BE (`Alphabet: UCS2` in the header). Both scripts decode the body before searching for `#`, so Cyrillic in the *text* of a message does not break command execution. However:

- The `#` and the command itself must be ASCII. If the whole body is Cyrillic, there is no `#` to find and the command is rejected.
- In the Bash version, if `iconv` is missing or cannot decode the body, `smsctrl.log` gets `ERROR: UCS2 decode failed` and the body is hex-dumped into `sms.log`. Install `iconv` or use the Perl version (which uses built-in `Encode`).

### OPNsense Widget Issues

- **Widget is not in the "Add widget" list:** Make sure `install.sh` ran without errors, then log out of the OPNsense WebGUI and log back in—the widget registers itself into the ACL menu on login.
- **Widget shows `"Log file is not readable by wwwonly (check chown root:wwwonly and chmod 640)"`:** Do **not** run `chmod 644` — that makes the log world-readable and defeats the whole permission model. The correct fix is:
  ```bash
  chown root:wwwonly /var/tmp/sms.log
  chmod 0640 /var/tmp/sms.log
  ```
  Then wait up to 10 seconds for the widget to refresh (`this.tickTimeout = 10`).
- **Widget is present but SMS list is empty:** Check that `/var/tmp/sms.log` exists and contains messages. Test read access as `wwwonly`:
  ```bash
  su -m wwwonly -c 'head -1 /var/tmp/sms.log'
  ```
  > Do **not** append `>/dev/null` or use `su -s /bin/sh` — on OPNsense, `wwwonly`'s shell is `csh`, and `su` is a wrapper around `opnsense-shell` that does not accept `-s`. Both will produce misleading errors (`Ambiguous output redirect` / `Illegal option -s`).
- **Modem block shows `"N/A"` / no signal:** Modem statistics are not enabled, `smsd` has not refreshed them yet, or `/var/log/smsd_stats/status` is not readable by `wwwonly`. Verify `stats`, `stats_interval`, and `report_device_details` in `/etc/smsd.conf`, restart `smsd` (`service smsd restart`), and run `sh /usr/local/bin/smsd-init.sh` to enforce `0640` permissions on stats files.

### Permission Verification

Run this on OPNsense after `install.sh` or after any reboot:
```bash
stat -f '%Sp %Su:%Sg %N' /var/tmp/sms.log /var/log/smsctrl.log /var/log/sms_commands.log /var/log/smsd_stats /var/tmp/sms_rate
```

Expected output:
```text
-rw-r----- root:wwwonly /var/tmp/sms.log
-rw------- root:wheel   /var/log/smsctrl.log
-rw------- root:wheel   /var/log/sms_commands.log
drwxr-x--- root:wwwonly /var/log/smsd_stats
drwx------ root:wheel   /var/tmp/sms_rate
```

To test whether `wwwonly` can write to `sms.log` (it should **not**):
```bash
su -m wwwonly -c 'perl -e "open(my \$f, q(>>), q(/var/tmp/sms.log)) ? print qq(WRITE_LEAK\n) : print qq(WRITE_DENIED\n)"'
```
Expected: `WRITE_DENIED`. If you get `WRITE_LEAK`, check the mode (`0640` means group read only; `0660` or `0664` would allow group write).

### Restart After Changes

After editing `sms_event.pl` / `sms_event.sh`, you do **not** need to restart `smsd` — the eventhandler is invoked fresh for each incoming SMS. Validate the script and send a test SMS:
```bash
perl -c /usr/local/bin/sms_event.pl    # or: bash -n /usr/local/bin/sms_event.sh
```

After editing `install.sh` or `smsd-init.sh`, re-run them and verify with the `stat` command above. `smsd-init.sh` is safe to run while `smsd` is running—it only touches file metadata, not processes.

---

## License

MIT License — see the `LICENSE` file for details.

---

## Important Disclaimer

**Use this script at your own risk!**  
The scripts are provided "as is," without any warranty of any kind. The author is not responsible for any damages, data loss, or unauthorized access that may occur as a result of using these scripts.

Always test in an isolated environment before using on production servers!
