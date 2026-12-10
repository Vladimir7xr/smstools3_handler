#!/bin/sh
set -e

STATS_DIR="/var/log/smsd_stats"
SMS_LOG="/var/tmp/sms.log"
CTRL_LOG="/var/log/smsctrl.log"
CMD_LOG="/var/log/sms_commands.log"
RATE_DIR="/var/tmp/sms_rate"
SECRET_FILE="/usr/local/etc/smsd.secret"

echo "Removing OPNsense SMS Tools Widget..."

# 0. Sanity check
if [ "$(id -u)" != "0" ]; then
    echo "Error: must be run as root" >&2
    exit 1
fi

# 1. Remove widget files
rm -rf /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools
rm -rf /usr/local/opnsense/mvc/app/models/OPNsense/SmsTools
rm -f /usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml
rm -f /usr/local/opnsense/www/js/widgets/SmsTools.js

# 2. Remove hook scripts
#    Note: sms_event.pl re-applies permissions on every run, so its own
#    log handling still works after the hook is gone. The hook only covers
#    the cold-boot window before the first SMS arrives.
rm -f /usr/local/etc/rc.syshook.d/early/50-smsd-init
rm -f /usr/local/bin/smsd-init.sh

# 3. Clear ACL cache and restart OPNsense services
rm -f /tmp/opnsense_acl_cache.json
/usr/local/etc/rc.configure_plugins
service configd restart
configctl webgui restart

echo
echo "Widget removed. Files NOT removed automatically:"
echo "  $SMS_LOG     (SMS history)"
echo "  $CTRL_LOG     (control log)"
echo "  $CMD_LOG    (command log)"
echo "  $STATS_DIR       (modem stats)"
echo "  $RATE_DIR        (rate-limit state)"
echo "  $SECRET_FILE     (your command secret - belongs to you, not the widget)"
echo
echo "Remove manually if you no longer need them:"
echo "  rm -rf $SMS_LOG $CTRL_LOG $CMD_LOG $STATS_DIR $RATE_DIR"
echo
echo "Please refresh your OPNsense Dashboard."
