#!/bin/sh

# smsd runs as root (-uroot -gwheel), so eventhandler (sms_event.pl) is root too.
WRITER_USER=root
WRITER_GROUP=wheel
WWWONLY_GROUP=wwwonly

/bin/mkdir -p /var/spool/sms/outgoing /var/spool/sms/checked /var/spool/sms/incoming /var/spool/sms/failed /var/spool/sms/sent
/usr/sbin/chown -R uucp:dialer /var/spool/sms

# Stats directory: read by wwwonly widget
/bin/mkdir -p /var/log/smsd_stats
/usr/sbin/chown root:wwwonly /var/log/smsd_stats
/bin/chmod 750 /var/log/smsd_stats
/usr/sbin/chown -R root:wwwonly /var/log/smsd_stats

# Internal logs: root-only. No other process should read them.
/usr/bin/touch /var/log/smsctrl.log /var/log/sms_commands.log
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/log/smsctrl.log /var/log/sms_commands.log
/bin/chmod 0600 /var/log/smsctrl.log /var/log/sms_commands.log

# Widget log: root writes, wwwonly reads via group. World-read must be off.
/usr/bin/touch /var/tmp/sms.log
/usr/sbin/chown "${WRITER_USER}:${WWWONLY_GROUP}" /var/tmp/sms.log
/bin/chmod 0640 /var/tmp/sms.log

# Rate-limit directory: sms_event.pl creates it with 0700, but does not fix
# existing dirs. Hook enforces correct ownership/mode on every boot.
/bin/mkdir -p /var/tmp/sms_rate
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/tmp/sms_rate
/bin/chmod 0700 /var/tmp/sms_rate

echo "OK"
