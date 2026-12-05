#!/bin/sh
set -e

echo "Removing OPNsense SMS Tools Widget..."

rm -rf /usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools
rm -rf /usr/local/opnsense/mvc/app/models/OPNsense/SmsTools
rm -f /usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml
rm -f /usr/local/opnsense/www/js/widgets/SmsTools.js

rm -f /tmp/opnsense_acl_cache.json
/usr/local/etc/rc.configure_plugins
service configd restart
configctl webgui restart

echo "Widget removed. Please refresh your OPNsense Dashboard."