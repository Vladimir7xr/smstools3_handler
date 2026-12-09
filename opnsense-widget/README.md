# OPNsense Dashboard Widget for smstools3_handler

A lightweight Dashboard widget for **OPNsense** that displays the last 10 incoming SMS messages along with real-time GSM modem status and signal strength (tested with Huawei E1550).

![OPNsense Dashboard Widget preview](../docs/widget-preview.png)

## Features

- Displays the **10 most recent incoming SMS messages** (newest on top) parsed from `/var/tmp/sms.log`.
- Shows **modem model, state** (`Idle`, `Receiving`, `Sending`), and **GSM signal indicator** (visual signal bars, percentage, dBm, and quality rating) from `/var/log/smsd_stats/status`.
- Built-in XSS protection and full visual compatibility with the OPNsense dark theme (`cicada`).

## Prerequisites

1. **smstools3** installed and configured with `smstools3_handler` (`sms_event.sh` or `sms_event.pl`).
2. Modem statistics enabled in `/usr/local/etc/smsd.conf`.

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

3. **Log out** of the OPNsense WebGUI and **log back in** (required to reload ACL permissions).
4. Go to **Lobby -> Dashboard**, click **Add widget (+)**, and select **SMS Tools (Last 10)**.

## Uninstallation

To completely remove the widget from OPNsense:

```sh
cd smstools3_handler/opnsense-widget
sh uninstall.sh
```

## File Structure

- `usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php` — Backend API controller reading SMS logs and modem stats.
- `usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/ACL/ACL.xml` — Access Control List definition for `api/smstools/*`.
- `usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml` — Widget registration metadata.
- `usr/local/opnsense/www/js/widgets/SmsTools.js` — Frontend widget UI logic.

## Troubleshooting

- **"Log file is not readable by wwwonly"**: Ensure `/var/tmp/sms.log` has `644` permissions (`chmod 644 /var/tmp/sms.log`).
- **"Modem Signal: N/A"**: Verify that `/var/log/smsd_stats/status` exists, is owned by the `smsd` user, and `report_device_details = yes` is enabled in `smsd.conf`.
- **Widget does not appear in the list**: Clear the ACL cache (`rm -f /tmp/opnsense_acl_cache.json`), restart WebGUI (`configctl webgui restart`), and re-login.
