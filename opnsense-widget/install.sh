#!/bin/sh
set -e

SCRIPT_DIR=$(dirname "$0")
STATS_DIR="/var/log/smsd_stats"
SMS_LOG="/var/tmp/sms.log"

echo "Installing OPNsense SMS Tools Widget..."

# 1. Copy widget files preserving directory structure
cp -R "${SCRIPT_DIR}/usr/" /usr/

# 2. Ensure hook scripts are present and executable
HOOK_EARLY="/usr/local/etc/rc.syshook.d/early/50-smsd-init"
HOOK_BIN="/usr/local/bin/smsd-init.sh"

if [ -f "$HOOK_EARLY" ]; then
    chmod +x "$HOOK_EARLY"
else
    echo "Warning: $HOOK_EARLY not found in the source tree, skipping." >&2
fi

if [ -f "$HOOK_BIN" ]; then
    chmod +x "$HOOK_BIN"
else
    echo "Warning: $HOOK_BIN not found in the source tree, skipping." >&2
fi

# 3. Set strict permissions for widget files
chmod 644 /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php
chmod 644 /usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/ACL/ACL.xml
chmod 644 /usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml
chmod 644 /usr/local/opnsense/www/js/widgets/SmsTools.js

# 4. Validate PHP syntax before reloading WebGUI
php -l /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php

# 5. Create modem stats directory and match spool ownership
mkdir -p "$STATS_DIR"
if [ -d "/var/spool/sms" ]; then
    OWNER=$(stat -f '%Su:%Sg' /var/spool/sms)
    chown -R "$OWNER" "$STATS_DIR"
fi
chmod 755 "$STATS_DIR"

# 6. Ensure SMS log is readable by wwwonly user
if [ -f "$SMS_LOG" ]; then
    chmod 644 "$SMS_LOG"
fi

# 7. Clear ACL cache and restart OPNsense services
rm -f /tmp/opnsense_acl_cache.json
/usr/local/etc/rc.configure_plugins
service configd restart
configctl webgui restart

echo "Done! Log out and log back in to OPNsense WebGUI, then add 'SMS Tools (Last 10)' widget."
