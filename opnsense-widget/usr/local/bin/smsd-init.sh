#!/bin/sh

WRITER_USER=root
WRITER_GROUP=wheel
WWWONLY_GROUP=wwwonly

/bin/mkdir -p /var/spool/sms/outgoing /var/spool/sms/checked /var/spool/sms/incoming /var/spool/sms/failed /var/spool/sms/sent
/usr/sbin/chown -R uucp:dialer /var/spool/sms

/bin/mkdir -p /var/log/smsd_stats
/usr/sbin/chown -R root:wwwonly /var/log/smsd_stats
/bin/chmod 0750 /var/log/smsd_stats
/usr/bin/find /var/log/smsd_stats -type f -exec /bin/chmod 0640 {} +

/usr/bin/touch /var/log/smsctrl.log /var/log/sms_commands.log
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/log/smsctrl.log /var/log/sms_commands.log
/bin/chmod 0600 /var/log/smsctrl.log /var/log/sms_commands.log

/usr/bin/touch /var/tmp/sms.log
/usr/sbin/chown "${WRITER_USER}:${WWWONLY_GROUP}" /var/tmp/sms.log
/bin/chmod 0640 /var/tmp/sms.log

/bin/mkdir -p /var/tmp/sms_rate
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/tmp/sms_rate
/bin/chmod 0700 /var/tmp/sms_rate

echo "OK"
