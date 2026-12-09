#!/bin/sh
set -e

echo "Removing OPNsense SMS Tools Widget..."

# 1. Remove widget files
rm -rf /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools
rm -rf /usr/local/opnsense/mvc/app/models/OPNsense/SmsTools
rm -f /usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml
rm -f /usr/local/opnsense/www/js/widgets/SmsTools.js

# 2. Remove hook scripts
rm -f /usr/local/etc/rc.syshook.d/early/50-smsd-init
rm -f /usr/local/bin/smsd-init.sh

# 3. Clear ACL cache and restart OPNsense services
rm -f /tmp/opnsense_acl_cache.json
/usr/local/etc/rc.configure_plugins
service configd restart
configctl webgui restart

echo "Widget removed. Please refresh your OPNsense Dashboard."
