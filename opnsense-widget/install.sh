#!/bin/sh
set -e

SCRIPT_DIR=$(dirname "$0")

STATS_DIR="/var/log/smsd_stats"
SMS_LOG="/var/tmp/sms.log"
CTRL_LOG="/var/log/smsctrl.log"
CMD_LOG="/var/log/sms_commands.log"
RATE_DIR="/var/tmp/sms_rate"
SECRET_FILE="/usr/local/etc/smsd.secret"

HOOK_EARLY="/usr/local/etc/rc.syshook.d/early/50-smsd-init"
HOOK_BIN="/usr/local/bin/smsd-init.sh"

PHP_FILE="/usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php"

echo "Installing OPNsense SMS Tools Widget..."

# 0. Sanity checks
if [ "$(id -u)" != "0" ]; then
    echo "Error: must be run as root" >&2
    exit 1
fi

if ! id wwwonly >/dev/null 2>&1; then
    echo "Error: user 'wwwonly' not found." >&2
    echo "Enable System -> Settings -> Administration -> Privilege Separation first." >&2
    exit 1
fi

# 1. Copy widget files preserving directory structure
cp -R "${SCRIPT_DIR}/usr/" /usr/

# 2. Hook scripts: executable, root-owned
for h in "$HOOK_EARLY" "$HOOK_BIN"; do
    if [ -f "$h" ]; then
        chown root:wheel "$h"
        chmod 0755 "$h"
    else
        echo "Warning: $h not found in source tree, skipping." >&2
    fi
done

# 3. Widget files: readable, root-owned
for f in \
    "$PHP_FILE" \
    /usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/ACL/ACL.xml \
    /usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml \
    /usr/local/opnsense/www/js/widgets/SmsTools.js ; do
    [ -f "$f" ] || continue
    chown root:wheel "$f"
    chmod 0644 "$f"
done

# 4. Validate PHP syntax before reloading WebGUI
if [ -f "$PHP_FILE" ]; then
    php -l "$PHP_FILE"
fi

# 5. Modem stats directory: root writes (smsd), wwwonly reads (widget)
#    Do NOT inherit spool ownership here: smsd runs as root, widget as wwwonly.
mkdir -p "$STATS_DIR"
chown root:wwwonly "$STATS_DIR"
chmod 0750 "$STATS_DIR"
find "$STATS_DIR" -type f -exec chown root:wwwonly {} \; 2>/dev/null || true
find "$STATS_DIR" -type f -exec chmod 0640 {} \; 2>/dev/null || true

# 6. SMS log: root writes (sms_event.pl), wwwonly reads (widget)
#    Mode 0640, NOT 0644: world-read would leak SMS content to any local user.
touch "$SMS_LOG"
chown root:wwwonly "$SMS_LOG"
chmod 0640 "$SMS_LOG"

# 7. Internal logs: root only. Not readable by wwwonly or dialer group.
touch "$CTRL_LOG" "$CMD_LOG"
chown root:wheel "$CTRL_LOG" "$CMD_LOG"
chmod 0600 "$CTRL_LOG" "$CMD_LOG"

# 8. Rate-limit directory: root only
mkdir -p "$RATE_DIR"
chown root:wheel "$RATE_DIR"
chmod 0700 "$RATE_DIR"

# 9. Warn if command secret is missing (root execution without secret is spoofable)
if [ ! -f "$SECRET_FILE" ]; then
    echo
    echo "WARNING: $SECRET_FILE not found."
    echo "sms_event.pl will fall back to legacy no-secret mode: any authorized"
    echo "phone number can execute commands (sender ID spoofing is trivial in GSM)."
    echo
    echo "Create the secret now:"
    echo "  head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24 > $SECRET_FILE"
    echo "  echo >> $SECRET_FILE"
    echo "  chown root:wheel $SECRET_FILE"
    echo "  chmod 0600 $SECRET_FILE"
    echo
fi

# 10. Clear ACL cache and restart OPNsense services
rm -f /tmp/opnsense_acl_cache.json
/usr/local/etc/rc.configure_plugins
service configd restart
configctl webgui restart

echo
echo "Installation complete. Verify permissions with:"
echo "  stat -f '%Sp %Su:%Sg %N' $SMS_LOG $CTRL_LOG $CMD_LOG $STATS_DIR $RATE_DIR"
echo
echo "Expected:"
echo "  -rw-r----- root:wwwonly $SMS_LOG"
echo "  -rw------- root:wheel   $CTRL_LOG"
echo "  -rw------- root:wheel   $CMD_LOG"
echo "  drwxr-x--- root:wwwonly $STATS_DIR"
echo "  drwx------ root:wheel   $RATE_DIR"
echo
echo "Log out and log back in to OPNsense WebGUI, then add 'SMS Tools' widget."
