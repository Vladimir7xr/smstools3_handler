#!/bin/sh
# Symlink and hardlink safety: /var/spool/sms and /var/log/smstools are
# uucp-owned. A compromised uucp can plant a symlink or hardlink inside
# them pointing to a root-owned file (e.g. /etc/passwd).
# chown/touch/chmod follow symlinks by default, and chown follows
# hardlinks (they share the inode). Without protection, one boot-time
# chown would make /etc/passwd writable by uucp -> root escalation.
# Protection:
#   - all runtime logs, stats, and rate-limit state live under
#     /var/log/smstools (0750, uucp:dialer), avoiding world-writable /var/tmp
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

# Unified runtime & log directory (/var/log/smstools)
BASE_DIR="/var/log/smstools"
if [ -L "$BASE_DIR" ] || { [ -e "$BASE_DIR" ] && [ ! -d "$BASE_DIR" ]; }; then
    /bin/chflags -h -R nouchg "$BASE_DIR" 2>/dev/null || true
    /bin/rm -rf "$BASE_DIR"
fi
/bin/mkdir -p "$BASE_DIR"
/bin/chflags -h -R nouchg "$BASE_DIR" 2>/dev/null || true
/usr/bin/find "$BASE_DIR" ! -type d ! -type f -exec /bin/rm -f {} +
/usr/bin/find "$BASE_DIR" -type f -links +1 -exec /bin/rm -f {} +
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" "$BASE_DIR"
/bin/chmod 0750 "$BASE_DIR"

# Modem stats directory inside /var/log/smstools
STATS_DIR="$BASE_DIR/stats"
if [ -L "$STATS_DIR" ] || { [ -e "$STATS_DIR" ] && [ ! -d "$STATS_DIR" ]; }; then
    /bin/rm -rf "$STATS_DIR"
fi
/bin/mkdir -p "$STATS_DIR"
/usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" "$STATS_DIR"
/bin/chmod 0750 "$STATS_DIR"
/usr/bin/find "$STATS_DIR" -type f -exec /usr/sbin/chown "${WRITER_USER}:${WRITER_GROUP}" {} +
/usr/bin/find "$STATS_DIR" -type f -exec /bin/chmod 0640 {} +

# Rate-limit directory inside /var/log/smstools
RATE_DIR="$BASE_DIR/rate"
if [ -L "$RATE_DIR" ] || { [ -e "$RATE_DIR" ] && [ ! -d "$RATE_DIR" ]; }; then
    /bin/rm -rf "$RATE_DIR"
fi
/bin/mkdir -p "$RATE_DIR"
/usr/sbin/chown -R "${WRITER_USER}:${WRITER_GROUP}" "$RATE_DIR"
/bin/chmod 0700 "$RATE_DIR"

# Log files inside /var/log/smstools
for logf in "$BASE_DIR/sms.log" "$BASE_DIR/smsctrl.log" "$BASE_DIR/sms_commands.log"; do
    if [ -L "$logf" ] || { [ -e "$logf" ] && [ ! -f "$logf" ]; }; then
        /bin/rm -rf "$logf"
    fi
    /usr/bin/touch "$logf"
    /usr/sbin/chown -h "${WRITER_USER}:${WRITER_GROUP}" "$logf"
    /bin/chmod -h 0600 "$logf"
done

echo "OK"
