#!/bin/sh
# Boot-time init for smstools3.
# Runs as root from rc.syshook.d/early (before smsd starts) or manually.
# Sets ownership to uucp:dialer so smsd and sms_event.pl (running as uucp)
# can read and write their files. wwwonly must NOT have direct access to
# any SMS-related file - the widget reads via configd (root).
#
# Symlink and hardlink safety: /var/tmp is world-writable (1777), and
# /var/spool/sms is uucp-owned. A compromised uucp can plant a symlink
# or hardlink pointing to a root-owned file (e.g. /etc/passwd).
# chown/touch/chmod follow symlinks by default, and chown follows
# hardlinks (they share the inode). Without protection, one boot-time
# chown would make /etc/passwd writable by uucp -> root escalation.
# Protection:
#   - symlinks / special files: remove before touching the path
#   - hardlinks: check nlink; remove multi-link files before chown -R
#   - clear user immutable flags (uchg) so rm/touch/chown cannot be
#     blocked (DoS); applied to BOTH weird and normal cases, because
#     after first boot these paths are uucp-owned and uchg is settable
#     by the owner
#   - chown -h / chmod -h as defense-in-depth (do not follow symlinks)
# Never unconditionally rm -f: that would wipe the SMS log every boot.

set -eu

WRITER_USER=uucp
WRITER_GROUP=dialer

# Spool: sanitize existing tree BEFORE mkdir -p for subdirectories,
# otherwise a planted symlink on a subdir (e.g. outgoing -> /etc) would
# pass mkdir -p and then be deleted by find, leaving the subdir missing.
if [ -L /var/spool/sms ] || { [ -e /var/spool/sms ] && [ ! -d /var/spool/sms ]; }; then
    /bin/chflags -h nouchg /var/spool/sms 2>/dev/null || true
    /bin/rm -f /var/spool/sms
fi
/bin/mkdir -p /var/spool/sms

# Clear user immutable flags inside spool so a compromised uucp cannot
# cause a boot-time DoS via set -e on rm -f.
/bin/chflags -R nouchg /var/spool/sms 2>/dev/null || true

# Remove anything that is not a regular file or directory (symlinks,
# FIFOs, sockets, device nodes) and any hardlinked regular files.
/usr/bin/find /var/spool/sms ! -type d ! -type f -exec /bin/rm -f {} +
/usr/bin/find /var/spool/sms -type f -links +1 -exec /bin/rm -f {} +

# Create required subdirectories only after cleaning links, then chown.
/bin/mkdir -p \
    /var/spool/sms/outgoing \
    /var/spool/sms/checked \
    /var/spool/sms/incoming \
    /var/spool/sms/failed \
    /var/spool/sms/sent
/usr/sbin/chown -R "${WRITER_USER}:${WRITER_GROUP}" /var/spool/sms

# Modem stats directory: /var/log is root-owned, so no symlink or
# hardlink can be planted there by a non-root user. The checks below
# are defense-in-depth against a previously root-created oddity.
if [ -L /var/log/smsd_stats ] || { [ -e /var/log/smsd_stats ] && [ ! -d /var/log/smsd_stats ]; }; then
    /bin/rm -f /var/log/smsd_stats
fi
/bin/mkdir -p /var/log/smsd_stats
/bin/chflags -R nouchg /var/log/smsd_stats 2>/dev/null || true
/usr/bin/find /var/log/smsd_stats ! -type d ! -type f -exec /bin/rm -f {} +
/usr/bin/find /var/log/smsd_stats -type f -links +1 -exec /bin/rm -f {} +
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/log/smsd_stats
/bin/chmod 0750 /var/log/smsd_stats
/usr/bin/find /var/log/smsd_stats -type f -exec /usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" {} +
/usr/bin/find /var/log/smsd_stats -type f -exec /bin/chmod 0640 {} +

# Temp directory for sendsms stderr capture in sms_event.pl.
# After first boot this dir is uucp-owned; clear uchg on it before chown.
if [ -L /var/log/smstools ] || { [ -e /var/log/smstools ] && [ ! -d /var/log/smstools ]; }; then
    /bin/chflags -h nouchg /var/log/smstools 2>/dev/null || true
    /bin/rm -f /var/log/smstools
fi
/bin/mkdir -p /var/log/smstools
/bin/chflags -h nouchg /var/log/smstools 2>/dev/null || true
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/log/smstools
/bin/chmod 0750 /var/log/smstools

# Internal logs: /var/log is root-owned, defense-in-depth against
# non-regular files, directories, or hardlinks. uchg is cleared for the
# same reason as in the spool - the owner can set it after first boot,
# and a blocked rm/touch would abort the script under set -e.
for f in /var/log/smsctrl.log /var/log/sms_commands.log; do
    /bin/chflags -h nouchg "$f" 2>/dev/null || true
    if [ -L "$f" ] || { [ -e "$f" ] && [ ! -f "$f" ]; }; then
        /bin/chflags -h nouchg "$f" 2>/dev/null || true
        /bin/rm -rf "$f"
    elif [ -f "$f" ]; then
        nlink=$(/usr/bin/stat -f '%l' "$f" 2>/dev/null || echo 1)
        if [ "$nlink" -gt 1 ]; then
            /bin/rm -f "$f"
        fi
    fi
    /usr/bin/touch "$f"
    /usr/sbin/chown -h "${WRITER_USER}:${WRITER_GROUP}" "$f"
    /bin/chmod -h 0600 "$f"
done

# /var/tmp/sms.log: /var/tmp is world-writable, so a compromised uucp
# can replace the file with a symlink, directory, or hardlink.
# uchg must be cleared before rm/touch; both the weird branch (symlink
# or non-file) and the normal branch (regular file) can carry the flag.
# -h on chflags -R prevents following the symlink if the path is one.
if [ -L /var/tmp/sms.log ] || { [ -e /var/tmp/sms.log ] && [ ! -f /var/tmp/sms.log ]; }; then
    /bin/chflags -h -R nouchg /var/tmp/sms.log 2>/dev/null || true
    /bin/rm -rf /var/tmp/sms.log
elif [ -f /var/tmp/sms.log ]; then
    /bin/chflags -h nouchg /var/tmp/sms.log 2>/dev/null || true
    nlink=$(/usr/bin/stat -f '%l' /var/tmp/sms.log 2>/dev/null || echo 1)
    if [ "$nlink" -gt 1 ]; then
        /bin/rm -f /var/tmp/sms.log
    fi
fi
/usr/bin/touch /var/tmp/sms.log
/usr/sbin/chown -h "${WRITER_USER}:${WRITER_GROUP}" /var/tmp/sms.log
/bin/chmod -h 0600 /var/tmp/sms.log

# /var/tmp/sms_rate: symlink, regular file, or missing -> recreate.
# A regular directory and its rate-limit state are preserved.
# uchg on the normal-case directory would block the following chown/chmod.
if [ -L /var/tmp/sms_rate ] || { [ -e /var/tmp/sms_rate ] && [ ! -d /var/tmp/sms_rate ]; }; then
    /bin/chflags -h nouchg /var/tmp/sms_rate 2>/dev/null || true
    /bin/rm -f /var/tmp/sms_rate
fi
/bin/mkdir -p /var/tmp/sms_rate
/bin/chflags -h nouchg /var/tmp/sms_rate 2>/dev/null || true
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" /var/tmp/sms_rate
/bin/chmod 0700 /var/tmp/sms_rate

echo "OK"
