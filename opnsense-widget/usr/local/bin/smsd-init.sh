#!/bin/sh
# Boot-time init for smstools3.
# Runs as root from rc.syshook.d/early (before smsd starts) or manually.
# Sets ownership to uucp:dialer so smsd and sms_event.pl (running as uucp)
# can read and write their files. wwwonly must NOT have direct access to
# any SMS-related file - the widget reads via configd (root).
#
# Symlink safety:
#   /var/tmp is world-writable with the sticky bit (1777). uucp owns its files
#   there, so it can unlink them and replace them with symlinks pointing to
#   root-owned files (e.g. /usr/local/etc/sudoers.d/smstools). If this script
#   then calls chown/chmod on the path, they would follow the symlink and
#   change the target's ownership - giving uucp write access to a root file.
#   Fix: unconditionally rm -f the path before touch (or rm -rf before mkdir).
#   rm removes the symlink itself, not its target. The subsequent chown/chmod
#   then operate on a freshly-created real file.
#   /var/log is root-owned 0755, uucp cannot create or remove entries there,
#   so the symlink-planting attack does not apply. The [ -L ] guards below are
#   defensive anyway.

set -eu

WRITER_USER=uucp
WRITER_GROUP=dialer

# Spool: recursive chown is safe because FreeBSD chown -R is physical (-P)
# by default: it does not follow symlinks. The top-level /var/spool is
# root-owned so uucp cannot replace /var/spool/sms with a symlink.
/bin/mkdir -p /var/spool/sms/outgoing /var/spool/sms/checked /var/spool/sms/incoming /var/spool/sms/failed /var/spool/sms/sent
/usr/sbin/chown -R ${WRITER_USER}:${WRITER_GROUP} /var/spool/sms

# Modem stats directory: /var/log is root-owned, no symlink risk.
if [ -L /var/log/smsd_stats ]; then
    /bin/rm -f /var/log/smsd_stats
fi
/bin/mkdir -p /var/log/smsd_stats
/usr/sbin/chown ${WRITER_USER}:${WRITER_GROUP} /var/log/smsd_stats
/bin/chmod 0750 /var/log/smsd_stats
/usr/bin/find /var/log/smsd_stats -type f -exec /bin/chmod 0640 {} +

# Internal logs: /var/log is root-owned, no symlink risk.
for f in /var/log/smsctrl.log /var/log/sms_commands.log; do
    if [ -L "$f" ]; then
        /bin/rm -f "$f"
    fi
    /usr/bin/touch "$f"
    /usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" "$f"
    /bin/chmod 0600 "$f"
done

# /var/tmp: world-writable, symlink risk - remove before create.
/bin/rm -f /var/tmp/sms.log
/usr/bin/touch /var/tmp/sms.log
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/tmp/sms.log
/bin/chmod 0600 /var/tmp/sms.log

/bin/rm -rf /var/tmp/sms_rate
/bin/mkdir -p /var/tmp/sms_rate
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/tmp/sms_rate
/bin/chmod 0700 /var/tmp/sms_rate

echo "OK"
