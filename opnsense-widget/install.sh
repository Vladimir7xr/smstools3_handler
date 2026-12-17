#!/bin/sh
# Install OPNsense SMS Tools Widget + handler glue.
# Idempotent: safe to run multiple times.
#
# Symlink safety: /var/tmp is world-writable (1777) and uucp owns files there,
# so it can unlink them and replace them with symlinks to root-owned files
# (e.g. /usr/local/etc/sudoers.d/smstools). Plain chown/chmod follow symlinks
# and would change the target's ownership/mode. This script removes a path
# under /var/tmp ONLY IF it is a symlink, then recreates it if missing.
# Regular files and their contents (SMS history, rate-limit state) are
# preserved. /var/log is root-owned 0755, so the symlink attack does not
# apply there; the [ -L ] guards are defense in depth.
set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

# --- Paths -------------------------------------------------------------------
SMS_LOG="/var/tmp/sms.log"
CTRL_LOG="/var/log/smsctrl.log"
CMD_LOG="/var/log/sms_commands.log"
RATE_DIR="/var/tmp/sms_rate"
STATS_DIR="/var/log/smsd_stats"
SPOOL_DIR="/var/spool/sms"
SECRET_FILE="/usr/local/etc/smsd.secret"

RC_CONF_SRC="${SCRIPT_DIR}/etc/rc.conf.d/smsd"
RC_CONF_DST="/etc/rc.conf.d/smsd"

BOOT_HOOK="/usr/local/etc/rc.syshook.d/early/50-smsd-init"
INIT_BIN="/usr/local/bin/smsd-init.sh"
EVENT_PL="/usr/local/bin/sms_event.pl"
WRAPPER="/usr/local/bin/smstools_configd_wrapper.sh"
SUDOERS="/usr/local/etc/sudoers.d/smstools"
ACTIONS="/usr/local/opnsense/service/conf/actions.d/actions_smstools.conf"
PHP_CONTROLLER="/usr/local/opnsense/mvc/app/controllers/OPNsense/SmsTools/Api/ServiceController.php"
WIDGET_JS="/usr/local/opnsense/www/js/widgets/SmsTools.js"
WIDGET_META="/usr/local/opnsense/www/js/widgets/Metadata/SmsTools.xml"

# --- 0. Sanity checks --------------------------------------------------------
if [ "$(id -u)" != "0" ]; then
    echo "Error: must be run as root" >&2
    exit 1
fi

if [ ! -d /usr/local/opnsense ]; then
    echo "Error: /usr/local/opnsense not found - this installer is for OPNsense." >&2
    exit 1
fi

if ! id wwwonly >/dev/null 2>&1; then
    echo "Error: user 'wwwonly' not found." >&2
    echo "Enable System -> Settings -> Administration -> Strict security first." >&2
    exit 1
fi

if ! id uucp >/dev/null 2>&1; then
    echo "Error: user 'uucp' not found - FreeBSD base system required." >&2
    exit 1
fi

if ! grep -q '^dialer:' /etc/group 2>/dev/null; then
    echo "Error: group 'dialer' not found - FreeBSD base system required." >&2
    exit 1
fi

echo "Installing OPNsense SMS Tools Widget..."

# --- 1. Copy usr/ tree (widget + handler + configd actions) ------------------
cp -R "${SCRIPT_DIR}/usr/" /usr/

# --- 2. rc.conf.d/smsd: do not overwrite an existing, working config ---------
if [ -f "$RC_CONF_SRC" ]; then
    if [ ! -f "$RC_CONF_DST" ]; then
        install -m 0644 -o root -g wheel "$RC_CONF_SRC" "$RC_CONF_DST"
        echo "Installed $RC_CONF_DST"
    else
        echo "$RC_CONF_DST already exists - not overwriting."
        if ! grep -q 'smsd_user="uucp"' "$RC_CONF_DST" \
           || ! grep -q 'smsd_group="dialer"' "$RC_CONF_DST"; then
            echo "WARNING: existing $RC_CONF_DST does not set uucp:dialer."
            echo "Expected content:"
            echo '  smsd_enable="YES"'
            echo '  smsd_user="uucp"'
            echo '  smsd_group="dialer"'
        fi
    fi
else
    echo "Warning: $RC_CONF_SRC not found in source tree, skipping." >&2
fi

# --- 3. Executables ----------------------------------------------------------
# Called by boot hook or configd (run as root):
for f in "$BOOT_HOOK" "$INIT_BIN" "$WRAPPER"; do
    [ -f "$f" ] || continue
    chown root:wheel "$f"
    chmod 0755 "$f"
done

# Called by smsd as uucp:dialer. Keep root-owned 0755 so the uucp process
# cannot modify the handler code (defense in depth).
if [ -f "$EVENT_PL" ]; then
    chown root:wheel "$EVENT_PL"
    chmod 0755 "$EVENT_PL"
fi

# --- 4. Widget PHP / JS / XML / ACL / configd actions ------------------------
for f in \
    "$PHP_CONTROLLER" \
    "$WIDGET_JS" \
    "$WIDGET_META" \
    "$ACTIONS" \
    /usr/local/opnsense/service/conf/actions.d/actions_smstools_init.conf \
    /usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/ACL/ACL.xml \
    /usr/local/opnsense/mvc/app/models/OPNsense/SmsTools/SmsTools.php ; do
    [ -f "$f" ] || continue
    chown root:wheel "$f"
    chmod 0644 "$f"
done

# --- 5. PHP syntax check -----------------------------------------------------
if [ -f "$PHP_CONTROLLER" ]; then
    php -l "$PHP_CONTROLLER"
fi

# --- 6. sudoers: uucp -> configctl smstools execute_<cmd> -------------------
if [ -f "$SUDOERS" ]; then
    chown root:wheel "$SUDOERS"
    chmod 0440 "$SUDOERS"
    visudo -c
else
    echo "Warning: $SUDOERS not found in source tree, skipping." >&2
fi

# --- 7. Stats directory: smsd (uucp) writes, configd (root) reads -----------
# /var/log is root-owned, uucp cannot create entries there; [ -L ] guard is
# defense in depth.
if [ -L "$STATS_DIR" ]; then
    rm -f "$STATS_DIR"
fi
mkdir -p "$STATS_DIR"
chown uucp:dialer "$STATS_DIR"
chmod 0750 "$STATS_DIR"
find "$STATS_DIR" -type f -exec chown uucp:dialer {} \; 2>/dev/null || true
find "$STATS_DIR" -type f -exec chmod 0640 {} \; 2>/dev/null || true

# --- 8. SMS log: uucp writes (sms_event.pl), configd (root) reads -----------
# wwwonly has NO direct access. All reads go through configd.
# /var/tmp is world-writable: if the path is a symlink, remove it first.
# A regular file is preserved - do not wipe the SMS history.
if [ -L "$SMS_LOG" ]; then
    rm -f "$SMS_LOG"
fi
touch "$SMS_LOG"
chown uucp:dialer "$SMS_LOG"
chmod 0600 "$SMS_LOG"

# --- 9. Internal logs: uucp only ---------------------------------------------
# /var/log is root-owned, [ -L ] guard is defense in depth.
for f in "$CTRL_LOG" "$CMD_LOG"; do
    if [ -L "$f" ]; then
        rm -f "$f"
    fi
    touch "$f"
    chown uucp:dialer "$f"
    chmod 0600 "$f"
done

# --- 10. Rate-limit directory: uucp only -------------------------------------
# /var/tmp is world-writable: if the path is a symlink, remove it first.
# A regular directory (and its rate-limit state) is preserved.
if [ -L "$RATE_DIR" ]; then
    rm -f "$RATE_DIR"
fi
if [ ! -d "$RATE_DIR" ]; then
    mkdir -p "$RATE_DIR"
fi
chown uucp:dialer "$RATE_DIR"
chmod 0700 "$RATE_DIR"

# --- 11. Spool: uucp:dialer --------------------------------------------------
# chown -R on FreeBSD is physical (-P) by default: does not follow symlinks.
# Top-level /var/spool is root-owned, so /var/spool/sms cannot be replaced
# with a symlink by uucp.
mkdir -p "$SPOOL_DIR/outgoing" "$SPOOL_DIR/checked" "$SPOOL_DIR/incoming" \
         "$SPOOL_DIR/failed" "$SPOOL_DIR/sent"
chown -R uucp:dialer "$SPOOL_DIR"

# --- 12. Warn about missing command secret -----------------------------------
if [ ! -f "$SECRET_FILE" ]; then
    echo ""
    echo "WARNING: $SECRET_FILE not found."
    echo "sms_event.pl will fall back to legacy no-secret mode: any authorized"
    echo "phone number can execute commands (sender ID spoofing risk)."
    echo "Create it:"
    echo "  echo 'YOUR_SECRET' > $SECRET_FILE"
    echo "  chown uucp:dialer $SECRET_FILE"
    echo "  chmod 0600 $SECRET_FILE"
    echo ""
fi

# --- 13. Reload configd to pick up new actions -------------------------------
service configd restart

# --- 14. Restart smsd to pick up uucp:dialer from rc.conf.d ------------------
service smsd stop >/dev/null 2>&1 || true
sleep 2
service smsd start >/dev/null 2>&1 || true

# --- 15. Reload WebGUI so the widget JS / ACL / menu are picked up -----------
# Brief interruption of the WebGUI (usually < 2 s).
configctl webgui restart >/dev/null 2>&1 || true

echo ""
echo "Installation complete."
echo "Next steps:"
echo "  1. Log out of the OPNsense WebGUI and log back in (ACL reload)."
echo "  2. Lobby -> Dashboard -> Add widget (+) -> 'SMS Tools (Last 10)'."
echo "  3. Verify:"
echo "     stat -f '%Sp %Su:%Sg %N' /var/tmp/sms.log /var/log/smsd_stats/status"
echo "     configctl smstools widget_status"
