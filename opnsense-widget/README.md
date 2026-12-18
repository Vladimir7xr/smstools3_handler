# OPNsense Dashboard Widget for smstools3_handler

![OPNsense Dashboard Widget preview](../docs/widget-preview.png)

A lightweight Dashboard widget for **OPNsense** that displays the last 10 incoming SMS messages along with real-time GSM modem status and signal strength (tested with Huawei E1550).

## Table of Contents

- [Features](#features)
- [Prerequisites](#prerequisites)
  - [Configuring /usr/local/etc/smsd.conf](#configuring-usrlocaletcsmsdconf)
- [Installation](#installation)
  - [What install.sh does](#what-installsh-does)
- [Uninstallation](#uninstallation)
- [File Structure](#file-structure)
  - [Widget files (installed by install.sh)](#widget-files-installed-by-installsh)
  - [Configd and handler files (installed by install.sh)](#configd-and-handler-files-installed-by-installsh)
  - [Boot hook and init script (installed by install.sh)](#boot-hook-and-init-script-installed-by-installsh)
  - [Related files outside this directory](#related-files-outside-this-directory)
- [Security Model](#security-model)
- [Troubleshooting](#troubleshooting)
  - [Widget shows "Log file not found"](#widget-shows-log-file-not-found)
  - [Widget shows "Log file is not readable"](#widget-shows-log-file-is-not-readable)
  - [Widget shows "No SMS messages found"](#widget-shows-no-sms-messages-found)
  - ["Modem Signal: N/A"](#modem-signal-na)
  - [Widget does not appear in the "Add widget" list](#widget-does-not-appear-in-the-add-widget-list)
  - [Widget was working, then stopped after reboot](#widget-was-working-then-stopped-after-reboot)
  - [configctl smstools raw_status returns "Action not allowed or missing"](#configctl-smstools-raw_status-returns-action-not-allowed-or-missing)
  - [Permission Verification (one-liner)](#permission-verification-one-liner)

## Features

- Displays the **10 most recent incoming SMS messages** (newest on top) parsed from `/var/log/smstools/sms.log` **via OPNsense `configd`**.
- Shows **modem model, state** (`Idle`, `Receiving`, `Sending`), and **GSM signal indicator** (visual signal bars, percentage, dBm, and quality rating) from `/var/log/smstools/stats/status` **via OPNsense `configd`**.
- Supports multiple widget instances on the same dashboard without DOM ID collisions.
- Auto-refreshes every **10 seconds**.
- Built-in XSS protection and full visual compatibility with the OPNsense dark theme (`cicada`).
- SMS bodies are decoded from UCS2-BE (if applicable) and have the command secret redacted (`[REDACTED]`) by `sms_event.pl` before being written to `/var/log/smstools/sms.log`. The widget never sees the raw secret.
- All file reads go through OPNsense `configd` (`smstools raw_status`, `smstools raw_sms_log`). `wwwonly` never reads SMS files directly.

## Prerequisites

1. **smstools3** installed and configured with `smstools3_handler` (`sms_event.pl`).
2. **Privilege separation enabled** on OPNsense (*System → Settings → Administration → Strict security*). The `wwwonly` user must exist for the WebGUI to function, but it does **not** read SMS files directly after migration. All SMS data flows through `configd`.
3. **Correct file permissions** on the paths `smsd`/`sms_event.pl` write to:

   | Path | Owner:Group | Mode |
   |------|-------------|------|
   | `/var/log/smstools/sms.log` | `uucp:dialer` | `0600` |
   | `/var/log/smstools/stats` (and files inside) | `uucp:dialer` | `0750` / `0640` |
   | `/var/log/smstools/smsctrl.log` | `uucp:dialer` | `0600` |
   | `/var/log/smstools/sms_commands.log` | `uucp:dialer` | `0600` |
   | `/var/log/smstools/rate` | `uucp:dialer` | `0700` |
   | `/usr/local/etc/smsd.secret` | `uucp:dialer` | `0600` |

   These are set automatically by `install.sh` and by `smsd-init.sh` at boot. `wwwonly` has no direct access to any of these files.

4. **`configd` actions** installed: `/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf` (contains `widget_status`, `widget_messages`, `raw_status`, `raw_sms_log`, `execute_date`, `execute_uptime`, `execute_reboot`).
5. **`sudoers`** entry for `uucp`: `/usr/local/etc/sudoers.d/smstools` allows `uucp` to run `configctl smstools execute_<cmd>`.
6. **`smsd` running as `uucp:dialer`** — `/etc/rc.conf.d/smsd`:

   ```sh
   smsd_enable="YES"
   smsd_user="uucp"
   smsd_group="dialer"
   ```

7. **Modem statistics enabled** in `/usr/local/etc/smsd.conf` (see below).

### Configuring /usr/local/etc/smsd.conf

Ensure `stats` and `stats_interval` are placed in the global section (before `[ModemName]`), and `report_device_details = yes` is inside the modem section:

```ini
devices = Huawei_E1550
loglevel = 5

PIDFILE = /var/spool/sms/smsd.pid
INFOFILE = /var/spool/sms/smsd.working
outgoing = /var/spool/sms/outgoing
checked = /var/spool/sms/checked
incoming = /var/spool/sms/incoming
failed = /var/spool/sms/failed
sent = /var/spool/sms/sent
autosplit = 3
eventhandler = /usr/local/bin/sms_event.pl
stats = /var/log/smstools/stats
stats_interval = 31536000

[Huawei_E1550]
device = /dev/cuaU0.0
baudrate = 115200
incoming = high
memory_start = 0
pin = 0000
pinsleeptime = 10
report_device_details = yes
init = AT+CPMS="ME","ME","ME"
init2 = AT+CNMI=2,1,0,0,0
```

Notes on the paths in this example:

- `stats = /var/log/smstools/stats` — directory where `smsd` writes status and per-modem files. `smsd` runs as `uucp:dialer` (not `root`), so the directory must be `uucp:dialer 0750` and files inside `uucp:dialer 0640`. `install.sh` and `smsd-init.sh` set this automatically. The widget reads these files via `configd`, which runs as `root` and can read `uucp:dialer`-owned files.
- `eventhandler = /usr/local/bin/sms_event.pl` — the only handler. The widget reads the resulting logs via `configd`.
- `report_device_details = yes` must be inside the `[Huawei_E1550]` (modem) section, not in the global section. `stats` and `stats_interval` must be outside, in the global section. Getting this wrong is the most common reason the modem block shows `"N/A"`.

Restart `smsd` after editing the configuration:

```sh
service smsd stop && sleep 2 && service smsd start
```

## Installation

1. Connect to your OPNsense router via **SSH** as `root`.
2. Clone the repository and run the installation script:

   ```sh
   git clone https://github.com/Vladimir7xr/smstools3_handler.git
   cd smstools3_handler/opnsense-widget
   sh install.sh
   ```

3. Log out of the OPNsense WebGUI and log back in (required to reload ACL permissions).
4. Go to **Lobby → Dashboard**, click **Add widget (+)**, and select **SMS Tools (Last 10)**.
5. Verify file permissions:

   ```sh
   stat -f '%Sp %Su:%Sg %N'      /var/log/smstools/sms.log      /var/log/smstools/smsctrl.log      /var/log/smstools/sms_commands.log      /var/log/smstools/stats      /var/log/smstools/stats/status      /var/log/smstools/rate      /usr/local/etc/smsd.secret      /usr/local/bin/sms_event.pl      /usr/local/bin/smstools_configd_wrapper.sh      /usr/local/etc/sudoers.d/smstools      /etc/rc.conf.d/smsd
   ```

   Expected output:

   ```text
   -rw------- uucp:dialer /var/log/smstools/sms.log
   -rw------- uucp:dialer /var/log/smstools/smsctrl.log
   -rw------- uucp:dialer /var/log/smstools/sms_commands.log
   drwxr-x--- uucp:dialer /var/log/smstools/stats
   -rw-r--r-- uucp:dialer /var/log/smstools/stats/status
   drwx------ uucp:dialer /var/log/smstools/rate
   -rw------- uucp:dialer /usr/local/etc/smsd.secret
   -rwxr-xr-x root:wheel  /usr/local/bin/sms_event.pl
   -rwxr-xr-x root:wheel  /usr/local/bin/smstools_configd_wrapper.sh
   -r--r----- root:wheel  /usr/local/etc/sudoers.d/smstools
   -rw-r--r-- root:wheel  /etc/rc.conf.d/smsd
   ```

   `wwwonly` must not appear in the output. If any file has the wrong owner or mode, re-run `install.sh` and check for errors.

6. Verify the `configd` actions are reachable:

   ```sh
   configctl smstools raw_status | head -c 200
   configctl smstools widget_status | head -c 200
   ```

   Both should return data (status text / JSON).

7. Verify `smsd` is running as `uucp:dialer`:

   ```sh
   PID=$(pgrep -f 'smsd.*smsd' | head -1)
   ps -o pid,user,group,command -p "$PID"
   ```

   Expected: `USER=uucp`, `GROUP=dialer`, `-uuucp -gdialer` in the command line.

8. Send a test SMS from a whitelisted phone (see `sms_event.pl` docs for the command format). Verify the widget updates within 10 seconds.

### What install.sh does

- Copies the `usr/` tree into `/usr/`:
  - `/usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php`
  - `/usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/ACL/ACL.xml`
  - `/usr/local/opnsense/www/js/widgets/SmsTools.js`
  - `/usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml`
  - `/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf`
  - `/usr/local/bin/sms_event.pl`
  - `/usr/local/bin/smstools_configd_wrapper.sh`
  - `/usr/local/bin/smsd-init.sh`
  - `/usr/local/etc/rc.syshook.d/early/50-smsd-init`
  - `/usr/local/etc/sudoers.d/smstools`
- Creates `/etc/rc.conf.d/smsd` with `smsd_user="uucp"` and `smsd_group="dialer"` if it does not exist — an existing file is left untouched, but `install.sh` warns if it does not set `uucp:dialer`.
- Sets ownership:
  - `root:wheel 0755` — `smsd-init.sh`, `smstools_configd_wrapper.sh`, `sms_event.pl`, `50-smsd-init`
  - `root:wheel 0440` — `sudoers.d/smstools`
  - `root:wheel 0644` — `actions_smstools.conf`, widget PHP/JS/XML, `/etc/rc.conf.d/smsd`
  - `uucp:dialer 0600` — `/var/log/smstools/sms.log`, `/var/log/smstools/smsctrl.log`, `/var/log/smstools/sms_commands.log`
  - `uucp:dialer 0750` — `/var/log/smstools/stats` (files inside `0640`)
  - `uucp:dialer 0700` — `/var/log/smstools/rate`
  - `uucp:dialer` — `/var/spool/sms` (all subdirs)
- Validates PHP syntax (`php -l`) and sudoers syntax (`visudo -c`).
- Does **not** create `/usr/local/etc/smsd.secret` — the command secret belongs to you, not to the widget. The installer prints a warning with the exact commands to create it if the file is missing.
- Does **not** overwrite an existing `/etc/rc.conf.d/smsd`.
- Reloads `configd`, restarts `smsd`, reloads WebGUI.

## Uninstallation

To remove the widget and all handler glue installed by `install.sh`:

```sh
cd smstools3_handler/opnsense-widget
sh uninstall.sh
```

The uninstall script removes:

- Widget files under `/usr/local/opnsense/mvc/app/...` and `/usr/local/opnsense/www/js/widgets/`.
- `configd` actions: `/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf` (and `actions_smstools_init.conf`, if present).
- Handler glue:
  - `/usr/local/bin/smstools_configd_wrapper.sh`
  - `/usr/local/bin/sms_event.pl`
  - `/usr/local/bin/smsd-init.sh`
  - `/usr/local/etc/rc.syshook.d/early/50-smsd-init`
- `sudoers` entry: `/usr/local/etc/sudoers.d/smstools`.

It also stops `smsd` first (so it does not write into files being removed) and reloads `configd` and WebGUI at the end.

It does **not** remove:

- `/etc/rc.conf.d/smsd` — this configures `smsd` as `uucp:dialer`, which is the FreeBSD default for `smstools3` and safe to keep.
- `/usr/local/etc/smsd.secret` — your command secret. Keep this, otherwise after reinstall the handler falls back to legacy no-secret mode.
- `/usr/local/etc/smsd.conf` — `smstools3` configuration.
- `/var/spool/sms/` — incoming/outgoing SMS files.
- `/var/log/smstools/sms.log`, `/var/log/smstools/smsctrl.log`, `/var/log/smstools/sms_commands.log` — your SMS history and command logs.
- `/var/log/smstools/rate` — rate-limit state.
- `/var/log/smstools/stats` — modem stats written by `smsd`.
- `/usr/local/bin/smsd`, `/usr/local/share/smstools/sendsms` — `smstools3` itself. Uninstall it separately with `pkg delete smstools3`.

It also does not revert permissions on log files. The uninstall script prints the exact `rm` commands for full decommission at the end.

## File Structure

### Widget files (installed by `install.sh`)

- `usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php` — Backend API controller. Reads `/var/log/smstools/sms.log` and `/var/log/smstools/stats/status` **through OPNsense `configd`** (`Backend()->configdRun('smstools raw_status')` and `Backend()->configdRun('smstools raw_sms_log')`) and returns them as JSON to the widget. `wwwonly` never calls `file_get_contents` on SMS files.
- `usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/ACL/ACL.xml` — Access Control List definition for `api/smstools/*`.
- `usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml` — Widget registration metadata.
- `usr/local/opnsense/www/js/widgets/SmsTools.js` — Frontend widget UI logic (instance-scoped rendering, HTML escaping, auto-refresh).

### Configd and handler files (installed by `install.sh`)

- `/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf` — `configd` actions: `start`, `stop`, `status`, `widget_status`, `widget_messages`, `raw_status`, `raw_sms_log`, `execute_date`, `execute_uptime`, `execute_reboot`.
- `/usr/local/bin/smstools_configd_wrapper.sh` — `configd` action dispatcher. Runs as `root` (via `configd`). For `raw_status`/`raw_sms_log` — returns raw file content. For `execute` — enforces the `case` whitelist and runs the command.
- `/usr/local/bin/sms_event.pl` — incoming SMS handler. Runs as `uucp:dialer` (inherited from `smsd`). On OPNsense, executes whitelisted commands via `sudo -n configctl smstools execute_<cmd>`.
- `/usr/local/etc/sudoers.d/smstools` — allows `uucp` to run only `configctl smstools execute_date`, `execute_uptime`, `execute_reboot`.
- `/etc/rc.conf.d/smsd` — sets `smsd_user="uucp"`, `smsd_group="dialer"`. Created by `install.sh` only if it does not exist; an existing file is left untouched.

### Boot hook and init script (installed by `install.sh`)

- `usr/local/etc/rc.syshook.d/early/50-smsd-init` — One-line wrapper (`#!/bin/sh` + `/usr/local/bin/smsd-init.sh`). Runs before `smsd` starts at boot.
- `usr/local/bin/smsd-init.sh` — Creates log directories and sets ownership to `uucp:dialer` on `/var/log/smstools/sms.log` (`0600`), `/var/log/smstools/smsctrl.log` (`0600`), `/var/log/smstools/sms_commands.log` (`0600`), `/var/log/smstools/rate` (`0700`), and `/var/log/smstools/stats` (`0750` directory, `0640` files). Also ensures `/var/spool/sms` and its subdirs are `uucp:dialer`. Safe to run at any time — it only touches file metadata, not processes.

### Related files outside this directory

- `/usr/local/etc/smsd.secret` — command secret. Created manually, not by `install.sh`. Must be `uucp:dialer 0600`.
- `/usr/local/etc/smsd.conf` — `smstools3` configuration. Must have `stats`, `stats_interval`, `report_device_details`, and `eventhandler` set as described above.

## Security Model

The widget never reads SMS files directly as `wwwonly`. Instead:

```text
Browser (wwwonly via PHP)
└─> ServiceController::getAction()
    ├─> Backend()->configdRun('smstools raw_status')
    │   └─> configd (root)
    │       └─> /usr/local/bin/smstools_configd_wrapper.sh raw_status
    │           └─> cat /var/log/smstools/stats/status (uucp:dialer 0644)
    └─> Backend()->configdRun('smstools raw_sms_log')
        └─> configd (root)
            └─> /usr/local/bin/smstools_configd_wrapper.sh raw_sms_log
                └─> tail -c 32768 /var/log/smstools/sms.log (uucp:dialer 0600)
```

Consequences:

- A file-read vulnerability in the WebGUI does not expose SMS content — the files are not readable by `wwwonly` on disk.
- All data access is auditable through `configd`.
- `smsd` and `sms_event.pl` run as `uucp:dialer`; `sms_event.pl` no longer calls `chown`/`chmod` on logs.
- Privileged SMS commands go through `sudo -n configctl smstools execute_<cmd>` with a strict whitelist in the wrapper.

## Troubleshooting

### Widget shows "Log file not found"

`raw_status` / `raw_sms_log` `configd` actions are not registered, or `configd` has not picked up `actions_smstools.conf`. Run:

```sh
configctl smstools raw_status | head -c 200
```

If it returns `"Action not allowed or missing"`, see the corresponding section below. If it returns data but the widget still shows `"not found"`, the widget is calling an old `ServiceController.php` — see `"Log file is not readable"`.

### Widget shows "Log file is not readable"

Old `ServiceController.php` still reads files directly as `wwwonly`. Verify:

```sh
grep -n configdRun /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php
```

Expected: calls to `configdRun('smstools raw_status')` and `configdRun('smstools raw_sms_log')`. If the file still calls `file_get_contents('/var/log/smstools/sms.log')` or `file_get_contents('/var/log/smstools/stats/status')` — redeploy from `opnsense-widget/usr/local/opnsense/mvc/.../ServiceController.php` and reload WebGUI:

```sh
configctl webgui restart
```

> **Warning:** Do not `chmod 644 /var/log/smstools/sms.log` — that makes it world-readable to every local process, defeats the permission model, and re-opens the exact leak this project is designed to prevent.

### Widget shows "No SMS messages found"

Possible causes:

1. The SMS log is genuinely empty (no SMS received since install). Send a test SMS from a whitelisted phone.
2. `/var/log/smstools/sms.log` was not written because `sms_event.pl` failed to parse the SMS format. Check `smsctrl.log`:

   ```sh
   tail -20 /var/log/smstools/smsctrl.log
   ```

3. UCS2 decoding failed in `sms_event.pl`, causing a hex dump to be written instead of UTF-8 text. Search for `UCS2 decode failed` in `smsctrl.log`.
4. `raw_sms_log` returned an error. Test directly:

   ```sh
   configctl smstools raw_sms_log | tail -5
   ```

   Expected: last lines of `/var/log/smstools/sms.log`.

### "Modem Signal: N/A"

The modem block shows `N/A` when `/var/log/smstools/stats/status` is missing, empty, or not readable. Since the widget reads via `configd` (`root`), it is unlikely a permissions issue — check the file itself:

```sh
configctl smstools raw_status | head -c 200
ls -l /var/log/smstools/stats/status
```

If `raw_status` returns empty, either the file does not exist or `smsd` has not refreshed it yet. Check:

1. `stats` and `stats_interval` are in the global section of `/usr/local/etc/smsd.conf`, not inside `[Huawei_E1550]`:

   ```ini
   stats = /var/log/smstools/stats
   stats_interval = 31536000

   [Huawei_E1550]
   ...
   report_device_details = yes
   ```

   `report_device_details = yes` must be inside the modem section. This is the most common reason for `N/A`.

2. `smsd` has refreshed the stats at least once since the last config change:

   ```sh
   service smsd stop && sleep 2 && service smsd start
   sleep 35
   ls -la /var/log/smstools/stats/
   ```

3. The directory and file are owned by `uucp:dialer`:

   ```sh
   stat -f '%Sp %Su:%Sg %N' /var/log/smstools/stats /var/log/smstools/stats/status
   ```

   Expected: `drwxr-x--- uucp:dialer` and `-rw-r----- uucp:dialer`. If the owner is `root:wwwonly` or `root:wheel`, run `sh /usr/local/bin/smsd-init.sh` or re-run `install.sh`.

### Widget does not appear in the "Add widget" list

1. Verify the widget files are present:

   ```sh
   ls -la /usr/local/opnsense/www/js/widgets/SmsTools.js
   ls -la /usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml
   ls -la /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php
   ls -la /usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/ACL/ACL.xml
   ```

2. Validate PHP syntax:

   ```sh
   php -l /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php
   ```

3. Clear the ACL cache and restart the WebGUI:

   ```sh
   rm -f /tmp/opnsense_acl_cache.json
   service configd restart
   configctl webgui restart
   ```

4. Log out and log back in to the WebGUI. The widget registers into the ACL menu on login, not on file copy.

### Widget was working, then stopped after reboot

`/var/tmp` is a `tmpfs` on OPNsense and is cleared on reboot. The boot hook (`/usr/local/etc/rc.syshook.d/early/50-smsd-init`) should recreate `/var/log/smstools/sms.log` with correct permissions before `smsd` starts. If the widget shows `"not found"` after reboot, the hook did not run or failed:

```sh
ls -la /usr/local/etc/rc.syshook.d/early/50-smsd-init
cat /usr/local/etc/rc.syshook.d/early/50-smsd-init
sh /usr/local/bin/smsd-init.sh
stat -f '%Sp %Su:%Sg %N' /var/log/smstools/sms.log
```

Expected: hook points to `/usr/local/bin/smsd-init.sh`, `smsd-init.sh` prints `OK`, `/var/log/smstools/sms.log` is `uucp:dialer 0600`. If the hook is missing or wrong, re-run `install.sh`.

Also verify `smsd` is running as `uucp:dialer` after reboot:

```sh
PID=$(pgrep -f 'smsd.*smsd' | head -1)
ps -o pid,user,group,command -p "$PID"
```

Expected: `USER=uucp`. If `smsd` runs as `root`, `/etc/rc.conf.d/smsd` was not applied — check it and restart `smsd`.

### configctl smstools raw_status returns "Action not allowed or missing"

`configd` has not picked up `actions_smstools.conf`. Reload:

```sh
service configd restart
configctl smstools raw_status | head -c 200
```

If it still fails:

```sh
ls -l /usr/local/opnsense/service/conf/actions.d/actions_smstools.conf
grep -c '^\[' /usr/local/opnsense/service/conf/actions.d/actions_smstools.conf
```

Expected: `root:wheel 0644`, `11` sections (`metadata` + `start`, `stop`, `status`, `widget_status`, `widget_messages`, `raw_status`, `raw_sms_log`, `execute_date`, `execute_uptime`, `execute_reboot`).

### Permission Verification (one-liner)

```sh
sh -c 'for f in /var/log/smstools:750:uucp:dialer /var/log/smstools/sms.log:600:uucp:dialer /var/log/smstools/smsctrl.log:600:uucp:dialer /var/log/smstools/sms_commands.log:600:uucp:dialer /var/log/smstools/stats:750:uucp:dialer /var/log/smstools/stats/status:644:uucp:dialer /var/log/smstools/rate:700:uucp:dialer /usr/local/etc/smsd.secret:600:uucp:dialer /usr/local/bin/smsd-init.sh:755:root:wheel /usr/local/bin/sms_event.pl:755:root:wheel /usr/local/bin/smstools_configd_wrapper.sh:755:root:wheel /usr/local/etc/sudoers.d/smstools:440:root:wheel /etc/rc.conf.d/smsd:644:root:wheel; do IFS=:; set -- $f; act=$(stat -f "%Lp:%Su:%Sg" "$1" 2>/dev/null); [ "$act" = "$2:$3:$4" ] && echo "OK   $1 ($act)" || echo "FAIL $1 (want $2:$3:$4, got $act)"; done'
```

If everything prints `OK`, the permission model is intact. Any `FAIL` line points at the specific path that needs fixing — re-run `install.sh` or the specific `chown`/`chmod` from [Installation](#installation).
