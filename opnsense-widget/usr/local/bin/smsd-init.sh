#!/bin/sh
# Boot-time init for smstools3.
# Runs as root from rc.syshook.d/early (before smsd starts) or manually.
# Sets ownership to uucp:dialer so smsd and sms_event.pl (running as uucp)
# can read and write their files. wwwonly must NOT have direct access to
# any SMS-related file - the widget reads via configd (root).
#
# Symlink safety: /var/tmp is world-writable (1777). A compromised uucp can
# unlink its own files there and replace them with symlinks to root-owned
# files. chown/chmod follow symlinks, so we must NOT call them on a symlink.
# Fix: if the path is a symlink, rm -f it first (rm removes the link, not
# the target). If it is a regular file or directory, leave it alone - touch
# and chown/chmod on it are safe. Never unconditionally rm -f: that would
# wipe the SMS log on every boot.

set -eu

WRITER_USER=uucp
WRITER_GROUP=dialer

# Spool: recursive chown is physical (-P) by default on FreeBSD, does not
# follow symlinks. Top-level /var/spool is root-owned.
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

# Temp directory for sendsms stderr capture in sms_event.pl.
# /var/log is root-owned, so uucp cannot unlink this entry (unlink needs
# write on the parent). The -L check is defense-in-depth, same style as
# smsd_stats. tempfile() uses O_CREAT|O_EXCL on random names, so a
# pre-planted symlink inside the directory cannot be followed, and
# UNLINK => 1 in sms_event.pl removes the file right after stderr is read.
if [ -L /var/log/smstools ]; then
    /bin/rm -f /var/log/smstools
fi
if [ ! -d /var/log/smstools ]; then
    /bin/mkdir -p /var/log/smstools
fi
/usr/sbin/chown ${WRITER_USER}:${WRITER_GROUP} /var/log/smstools
/bin/chmod 0750 /var/log/smstools

# Internal logs: /var/log is root-owned, no symlink risk.
for f in /var/log/smsctrl.log /var/log/sms_commands.log; do
    if [ -L "$f" ]; then
        /bin/rm -f "$f"
    fi
    /usr/bin/touch "$f"
    /usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" "$f"
    /bin/chmod 0600 "$f"
done

# /var/tmp/sms.log: rm only if it is a symlink. A regular file is preserved.
if [ -L /var/tmp/sms.log ]; then
    /bin/rm -f /var/tmp/sms.log
fi
/usr/bin/touch /var/tmp/sms.log
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/tmp/sms.log
/bin/chmod 0600 /var/tmp/sms.log

# /var/tmp/sms_rate: rm only if it is a symlink. A regular directory (and
# its rate-limit state) is preserved.
if [ -L /var/tmp/sms_rate ]; then
    /bin/rm -f /var/tmp/sms_rate
fi
if [ ! -d /var/tmp/sms_rate ]; then
    /bin/mkdir /var/tmp/sms_rate
fi
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/tmp/sms_rate
/bin/chmod 0700 /var/tmp/sms_rate

echo "OK"
