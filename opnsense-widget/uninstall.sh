#!/bin/sh
# Uninstall OPNsense SMS Tools Widget + handler glue.
# User data (logs, spool, secret, rc.conf.d/smsd) is left in place by design.
set -e

if [ "$(id -u)" != "0" ]; then
    echo "Error: must be run as root" >&2
    exit 1
fi

rm_path() {
    if [ -e "$1" ]; then
        rm -rf "$1"
        echo "  removed: $1"
    fi
}

echo "Uninstalling OPNsense SMS Tools Widget..."

# --- 1. Stop smsd (avoid writes into files we are about to remove) -----------
echo "Stopping smsd..."
service smsd stop >/dev/null 2>&1 || true
sleep 2

# --- 2. Widget files ---------------------------------------------------------
echo "Removing widget files..."
rm_path /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools
rm_path /usr/local/opnsense/mvc/app/models/OPNsense/SmsTools
rm_path /usr/local/opnsense/www/js/widgets/SmsTools.js
rm_path /usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml

# --- 3. configd actions ------------------------------------------------------
echo "Removing configd actions..."
rm_path /usr/local/opnsense/service/conf/actions.d/actions_smstools.conf
rm_path /usr/local/opnsense/service/conf/actions.d/actions_smstools_init.conf

# --- 4. Handler files --------------------------------------------------------
echo "Removing handler files..."
rm_path /usr/local/bin/smstools_configd_wrapper.sh
rm_path /usr/local/bin/sms_event.pl
rm_path /usr/local/bin/smsd-init.sh
rm_path /usr/local/etc/rc.syshook.d/early/50-smsd-init

# --- 5. sudoers --------------------------------------------------------------
echo "Removing sudoers entry..."
rm_path /usr/local/etc/sudoers.d/smstools

# --- 6. Reload configd (drops old actions) -----------------------------------
echo "Reloading configd..."
service configd restart

# --- 7. Reload WebGUI (drops widget from dashboard) --------------------------
echo "Reloading WebGUI..."
configctl webgui restart >/dev/null 2>&1 || true

# --- 8. Note what is intentionally NOT removed -------------------------------
cat <<'NOTE'

Uninstall complete.

The following paths are intentionally left in place (user data or
system-wide configuration). Remove them manually only if you are
decommissioning smstools3 entirely.

  /etc/rc.conf.d/smsd              smsd still runs as uucp:dialer
  /usr/local/etc/smsd.secret       command secret (high-value, keep private)
  /var/spool/sms/                  incoming / outgoing SMS files
  /var/log/smsd_stats/             modem status (written by smsd)
  /var/tmp/sms.log                 SMS history
  /var/log/smsctrl.log             control log
  /var/log/sms_commands.log        command execution log
  /var/tmp/sms_rate/               rate-limit state

Full decommission (removes smstools3 integration completely):

  rm -f /etc/rc.conf.d/smsd
  rm -f /usr/local/etc/smsd.secret
  rm -rf /var/spool/sms /var/log/smsd_stats
  rm -f /var/tmp/sms.log /var/log/smsctrl.log /var/log/sms_commands.log
  rm -rf /var/tmp/sms_rate

The smsd daemon itself (/usr/local/bin/smsd) and its config
(/usr/local/etc/smsd.conf) are NOT removed by this script - only the
widget and the SMS handler glue. Uninstall smstools3 with:

  pkg delete smstools3
