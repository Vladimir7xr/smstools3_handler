#!/bin/sh

/bin/mkdir -p /var/spool/sms/outgoing /var/spool/sms/checked /var/spool/sms/incoming /var/spool/sms/failed /var/spool/sms/sent
/usr/sbin/chown -R uucp:dialer /var/spool/sms

/bin/mkdir -p /var/log/smsd_stats
/usr/sbin/chown root:wwwonly /var/log/smsd_stats
/bin/chmod 750 /var/log/smsd_stats

/usr/bin/touch /var/log/smsctrl.log /var/log/sms_commands.log
/usr/sbin/chown nobody:dialer /var/log/smsctrl.log /var/log/sms_commands.log
/bin/chmod 660 /var/log/smsctrl.log /var/log/sms_commands.log

echo "OK"