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
  - [Boot hook and init script (installed by install.sh)](#boot-hook-and-init-script-installed-by-installsh)
  - [Related files outside this directory](#related-files-outside-this-directory)
- [Troubleshooting](#troubleshooting)
  - ["Log file is not readable by wwwonly"](#log-file-is-not-readable-by-wwwonly-check-chown-rootwwwonly-and-chmod-640)
  - [Widget shows "No SMS messages found"](#widget-shows-no-sms-messages-found-but-vartmpsmslog-has-content)
  - ["Modem Signal: N/A"](#modem-signal-na)
  - [Widget does not appear in the "Add widget" list](#widget-does-not-appear-in-the-add-widget-list)
  - [Widget was working, then stopped after reboot](#widget-was-working-then-stopped-after-reboot)
  - [Permission Verification (one-liner)](#permission-verification-one-liner)


## Features

- Displays the **10 most recent incoming SMS messages** (newest on top) parsed from `/var/tmp/sms.log`.
- Shows **modem model, state** (`Idle`, `Receiving`, `Sending`), and **GSM signal indicator** (visual signal bars, percentage, dBm, and quality rating) from `/var/log/smsd_stats/status`.
- Supports multiple widget instances on the same dashboard without DOM ID collisions.
- Auto-refreshes every **10 seconds**.
- Built-in XSS protection and full visual compatibility with the OPNsense dark theme (`cicada`).
- SMS bodies are decoded from UCS2-BE (if applicable) and have the command secret redacted (`[SECRET-REDACTED]`) by `sms_event.pl` / `sms_event.sh` before being written to `/var/tmp/sms.log`. The widget never sees the raw secret.

## Prerequisites

1. **smstools3** installed and configured with `smstools3_handler` (`sms_event.sh` or `sms_event.pl`).
2. **Privilege separation enabled** on OPNsense (System → Settings → Administration → Privilege Separation). The widget reads files as the `wwwonly` user; without it the permission model described below does not apply, and the widget will fail to read `/var/tmp/sms.log` unless the file is world-readable (which is exactly what this project avoids).
3. **Correct file permissions** on the paths the widget reads:

   | Path | Owner:Group | Mode |
   |------|-------------|------|
   | `/var/tmp/sms.log` | `root:wwwonly` | `0640` |
   | `/var/log/smsd_stats` (and files inside) | `root:wwwonly` | `0750` / `0640` |

   These are set automatically by `install.sh` and by `smsd-init.sh` at boot. If you install manually, set them by hand — see [Troubleshooting](#troubleshooting) for commands.

4. Modem statistics enabled in `/usr/local/etc/smsd.conf` (see below).

### Configuring `/usr/local/etc/smsd.conf`

Ensure `stats` and `stats_interval` are placed in the **global section** (before `[ModemName]`), and `report_device_details = yes` is inside the modem section:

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
stats = /var/log/smsd_stats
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

- `stats = /var/log/smsd_stats` — directory where `smsd` writes `status` and per-modem files. The widget reads them as `wwwonly`, so the directory must be `root:wwwonly 0750` and files inside `root:wwwonly 0640`. `install.sh` and `smsd-init.sh` set this automatically. **The files are not owned by a separate `smsd` user** — on OPNsense `smsd` runs as `root` (`-uroot -gwheel`), and ownership `root:wwwonly` is deliberate so that `wwwonly` can read without write access.
- `eventhandler = /usr/local/bin/sms_event.pl` — point this at whichever handler you installed (`sms_event.pl` or `sms_event.sh`). The widget does not care which one; it only reads the resulting logs.
- `report_device_details = yes` must be **inside** the `[Huawei_E1550]` (modem) section, not in the global section. `stats` and `stats_interval` must be **outside**, in the global section. Getting this wrong is the most common reason the modem block shows "N/A".

Restart `smsd` after editing the configuration:

```sh
service smsd restart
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

   If `/var/tmp/sms.log` shows `root:wheel` or `0644`, the installer did not apply the permission model — re-run `install.sh` and check for errors.

6. Send a test SMS from a whitelisted phone (see `sms_event.pl` / `sms_event.sh` docs for the command format). Verify the widget updates within 10 seconds.

### What `install.sh` does

- Copies widget files into `/usr/local/opnsense/...` and `/usr/local/opnsense/www/js/widgets/`.
- Installs the OPNsense boot hook: `/usr/local/etc/rc.syshook.d/early/50-smsd-init` (wrapper) and `/usr/local/bin/smsd-init.sh` (the actual script). The hook re-applies permissions at boot, before `smsd` starts, so the first SMS after reboot does not create a log with default permissions.
- Sets permissions on `/var/tmp/sms.log` (`root:wwwonly 0640`), `/var/log/smsctrl.log` and `/var/log/sms_commands.log` (`root:wheel 0600`), `/var/log/smsd_stats` (`root:wwwonly 0750` with `0640` files), and `/var/tmp/sms_rate` (`root:wheel 0700`).
- Does not create `/usr/local/etc/smsd.secret` — the command secret belongs to you, not to the widget. The installer prints a warning with the exact commands to create it if the file is missing.
- Clears the ACL cache and restarts `configd` and `webgui`.

## Uninstallation

To remove the widget from OPNsense:

```sh
cd smstools3_handler/opnsense-widget
sh uninstall.sh
```

The uninstall script removes:

- Widget files under `/usr/local/opnsense/mvc/app/...` and `/usr/local/opnsense/www/js/widgets/`.
- The boot hook (`/usr/local/etc/rc.syshook.d/early/50-smsd-init`) and `/usr/local/bin/smsd-init.sh`.

It does **not** remove:

- `/var/tmp/sms.log`, `/var/log/smsctrl.log`, `/var/log/sms_commands.log` — your SMS history and command logs.
- `/var/tmp/sms_rate` — rate-limit state.
- `/var/log/smsd_stats` — modem stats written by `smsd`.
- `/usr/local/etc/smsd.secret` — your command secret. Keep this, otherwise after reinstall the handler falls back to legacy no-secret mode.
- `/usr/local/bin/sms_event.pl` / `sms_event.sh` — the handler itself is a separate component, not part of the widget.

It also does not revert permissions on the log files. If you want to remove the data entirely, the uninstall script prints the exact `rm` commands.

> **Note:** After removing the hook, `sms_event.pl` / `sms_event.sh` still re-apply correct permissions on every run — the hook only closes the window between cold boot and the first SMS. The handler does not depend on the hook to function.

## File Structure

### Widget files (installed by `install.sh`)

- `usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php` — Backend API controller. Reads `/var/tmp/sms.log` and `/var/log/smsd_stats/status` as the `wwwonly` user and returns them as JSON to the widget.
- `usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/ACL/ACL.xml` — Access Control List definition for `api/smstools/*`.
- `usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml` — Widget registration metadata.
- `usr/local/opnsense/www/js/widgets/SmsTools.js` — Frontend widget UI logic (instance-scoped rendering, HTML escaping, auto-refresh).

### Boot hook and init script (installed by `install.sh`)

- `usr/local/etc/rc.syshook.d/early/50-smsd-init` — One-line wrapper (`#!/bin/sh` + `/usr/local/bin/smsd-init.sh`). Runs before `smsd` starts at boot.
- `usr/local/bin/smsd-init.sh` — Creates log directories, sets ownership and mode on `/var/tmp/sms.log` (`0640`), `/var/log/smsctrl.log` (`0600`), `/var/log/sms_commands.log` (`0600`), `/var/tmp/sms_rate` (`0700`), and `/var/log/smsd_stats` (`0750` directory, `0640` files). Safe to run at any time — it only touches file metadata, not processes.

### Related files outside this directory

- `/usr/local/bin/sms_event.pl` or `/usr/local/bin/sms_event.sh` — the event handler itself. See the top-level `README.md` for its own installation and configuration.
- `/usr/local/etc/smsd.secret` — command secret. Created manually, not by `install.sh`.
- `/usr/local/etc/smsd.conf` — `smstools3` configuration. Must have `stats`, `stats_interval`, `report_device_details`, and `eventhandler` set as described above.

## Troubleshooting

### "Log file is not readable by wwwonly (check chown root:wwwonly and chmod 640)"

This message indicates that `wwwonly` does not have read access to `/var/tmp/sms.log`. Do **not** run `chmod 644` — that makes `/var/tmp/sms.log` world-readable to every local process, defeats the permission model, and re-opens the exact leak this project is designed to prevent.

The correct fix:

```sh
chown root:wwwonly /var/tmp/sms.log
chmod 0640 /var/tmp/sms.log
```

Then wait up to 10 seconds for the widget to refresh (`this.tickTimeout = 10` in `SmsTools.js`).

If the message persists after that, check that:

- `wwwonly` exists: `id wwwonly` (requires privilege separation to be enabled).
- `wwwonly` can actually read the file:

  ```sh
  su -m wwwonly -c 'head -1 /var/tmp/sms.log'
  ```

  Do not append `>/dev/null` and do not use `su -s /bin/sh`. On OPNsense `wwwonly`'s shell is `csh`, and `su` is a wrapper around `opnsense-shell` that does not accept `-s`. Both will produce misleading errors (`Ambiguous output redirect`, `Illegal option -s`) that have nothing to do with the actual problem.

- The backend API returns data: open the browser dev console (`F12` → **Network**), reload the dashboard, and inspect the response from `/api/smstools/service/get`. If it returns `{"status":"error","error":"..."}`, the message there is more specific than the widget's.

### Widget shows "No SMS messages found" but `/var/tmp/sms.log` has content

Possible causes:

- The log was written by an older handler version. Messages before the redaction fix will contain the raw secret in the body; the widget displays them as-is. New messages will show `[SECRET-REDACTED]`. Nothing to fix — it self-corrects on the next SMS.
- The parser in the widget does not recognise the SMS format. The widget splits on `====== SMS received:` headers and reads `From:`, `Received:`, and `\nMessage body:\n`. If your handler writes a custom format, the widget may show fewer messages than are actually in the file.
- UCS2 decoding failed in the handler (for example, `iconv` missing in the Bash version), causing a hex dump to be written instead of UTF-8 text.

### "Modem Signal: N/A"

The modem block shows `N/A` when `/var/log/smsd_stats/status` is missing, empty, or not readable by `wwwonly`. Check:

1. `stats` and `stats_interval` are in the global section of `/usr/local/etc/smsd.conf`, not inside `[Huawei_E1550]`:

   ```ini
   stats = /var/log/smsd_stats
   stats_interval = 31536000

   [Huawei_E1550]
   ...
   report_device_details = yes
   ```

   `report_device_details = yes` must be inside the modem section. This is the most common reason for `N/A`.

2. `smsd` has refreshed the stats at least once since the last config change:

   ```sh
   service smsd restart
   sleep 35    # longer than stats_interval
   ls -la /var/log/smsd_stats/
   ```

3. `wwwonly` can read the stats directory and file:

   ```sh
   stat -f '%Sp %Su:%Sg %N' /var/log/smsd_stats /var/log/smsd_stats/status
   su -m wwwonly -c 'head -5 /var/log/smsd_stats/status'
   ```

   Expected: `drwxr-x--- root:wwwonly` on the directory and `-rw-r----- root:wwwonly` on `status`. If the owner is wrong or `status` lacks `0640` group read permission, run `sh /usr/local/bin/smsd-init.sh` or re-run `install.sh`.

4. `report_device_details = yes` is set. Without it, the file exists but contains less detail, and the widget may show the modem model but not signal strength.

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

`/var/tmp` is a `tmpfs` on OPNsense and is cleared on reboot. The boot hook (`/usr/local/etc/rc.syshook.d/early/50-smsd-init`) should recreate `/var/tmp/sms.log` with correct permissions before `smsd` starts. If the widget shows "not readable" after reboot, the hook did not run or failed:

```sh
ls -la /usr/local/etc/rc.syshook.d/early/50-smsd-init
cat /usr/local/etc/rc.syshook.d/early/50-smsd-init   # should point to /usr/local/bin/smsd-init.sh
sh /usr/local/bin/smsd-init.sh                       # should print: OK
stat -f '%Sp %Su:%Sg %N' /var/tmp/sms.log            # should be root:wwwonly 0640
```

If `50-smsd-init` is missing or points to the wrong path, re-run `install.sh`. If `smsd-init.sh` runs but `/var/tmp/sms.log` ends up as `root:wheel`, the wrapper is calling a stale version of the script — reinstall.

Even without the hook, `sms_event.pl` / `sms_event.sh` re-apply permissions on every run — the first SMS after reboot will fix the log. The hook only closes the window between boot and the first SMS.

### Permission Verification (one-liner)

```sh
sh -c 'for f in /var/tmp/sms.log:640:root:wwwonly /var/log/smsctrl.log:600:root:wheel /var/log/sms_commands.log:600:root:wheel /var/log/smsd_stats:750:root:wwwonly /var/tmp/sms_rate:700:root:wheel; do IFS=:; set -- $f; act=$(stat -f "%Lp:%Su:%Sg" "$1" 2>/dev/null); [ "$act" = "$2:$3:$4" ] && echo "OK   $1 ($act)" || echo "FAIL $1 (want $2:$3:$4, got $act)"; done'
```

If everything prints `OK`, the permission model is intact. Any `FAIL` line points at the specific path that needs fixing — re-run `install.sh` or the specific `chown`/`chmod` from Installation.
