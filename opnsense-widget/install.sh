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
WRAPPER="/usr/local/bin/smstools_configd_wrapper.sh"
ACTIONS="/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf"
SUDOERS="/usr/local/etc/sudoers.d/smstools"
RC_CONF="/etc/rc.conf.d/smsd"
PHP_FILE="/usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php"

echo "Installing OPNsense SMS Tools Widget..."

# 0. Sanity checks
if [ "$(id -u)" != "0" ]; then
    echo "Error: must be run as root" >&2
    exit 1
fi
if ! id wwwonly >/dev/null 2>&1; then
    echo "Error: user 'wwwonly' not found." >&2
    echo "Enable System -> Settings -> Administration -> Strict security first." >&2
    exit 1
fi

# 1. Copy widget files preserving directory structure
cp -R "${SCRIPT_DIR}/usr/" /usr/

# 2. Hook scripts and executables: root-owned, 0755
for h in "$HOOK_EARLY" "$HOOK_BIN" "$WRAPPER"; do
    if [ -f "$h" ]; then
        chown root:wheel "$h"
        chmod 0755 "$h"
    else
        echo "Warning: $h not found in source tree, skipping." >&2
    fi
done

# 3. Widget PHP / JS / XML: root-owned, readable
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

# 5. sudoers: allow uucp to call configctl smstools execute_*
if [ -f "$SUDOERS" ]; then
    chown root:wheel "$SUDOERS"
    chmod 0440 "$SUDOERS"
    visudo -c
else
    echo "Warning: $SUDOERS not found in source tree, skipping." >&2
fi

# 6. rc.conf.d/smsd: run smsd as uucp:dialer
if [ -f "$RC_CONF" ]; then
    chown root:wheel "$RC_CONF"
    chmod 0644 "$RC_CONF"
else
    echo "Warning: $RC_CONF not found in source tree, skipping." >&2
fi

# 7. Modem stats directory: uucp writes (smsd), configd reads (root)
mkdir -p "$STATS_DIR"
chown uucp:dialer "$STATS_DIR"
chmod 0750 "$STATS_DIR"
find "$STATS_DIR" -type f -exec chown uucp:dialer {} \; 2>/dev/null || true
find "$STATS_DIR" -type f -exec chmod 0640 {} \; 2>/dev/null || true

# 8. SMS log: uucp writes (sms_event.pl), configd reads (root)
# wwwonly has NO direct access. All reads go through configd.
touch "$SMS_LOG"
chown uucp:dialer "$SMS_LOG"
chmod 0600 "$SMS_LOG"

# 9. Internal logs: uucp only
touch "$CTRL_LOG" "$CMD_LOG"
chown uucp:dialer "$CTRL_LOG" "$CMD_LOG"
chmod 0600 "$CTRL_LOG" "$CMD_LOG"

# 10. Rate-limit directory: uucp only
mkdir -p "$RATE_DIR"
chown uucp:dialer "$RATE_DIR"
chmod 0700 "$RATE_DIR"

# 11. Spool: uucp:dialer
mkdir -p /var/spool/sms/outgoing /var/spool/sms/checked /var/spool/sms/incoming \
         /var/spool/sms/failed /var/spool/sms/sent
chown -R uucp:dialer /var/spool/sms

# 12. Warn if command secret is missing
if [ ! -f "$SECRET_FILE" ]; then
    echo ""
    echo "WARNING: $SECRET_FILE not found."
    echo "sms_event.pl will fall back to legacy no-secret mode: any authorized"
    echo "phone number can execute commands (sender ID spoofing risk)."
    echo "Create it with:  echo 'YOUR_SECRET' > $SECRET_FILE && chown uucp:dialer $SECRET_FILE && chmod 0600 $SECRET_FILE"
    echo ""
fi

# 13. Reload configd so new actions are picked up
service configd restart

# 14. Restart smsd so it picks up uucp:dialer from rc.conf.d
service smsd stop >/dev/null 2>&1 || true
sleep 2
service smsd start >/dev/null 2>&1 || true

echo ""
echo "Installation complete."
echo "Next steps:"
echo "  1. Log out of the OPNsense WebGUI and log back in (ACL reload)."
echo "  2. Lobby -> Dashboard -> Add widget (+) -> 'SMS Tools (Last 10)'."
echo "  3. Verify:"
echo "     stat -f '%Sp %Su:%Sg %N' /var/tmp/sms.log /var/log/smsd_stats/status"
echo "     configctl smstools widget_status"
