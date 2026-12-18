#!/bin/sh

# Install OPNsense SMS Tools Widget + handler glue.
# Idempotent: safe to run multiple times.
#
# Runtime directory, spool, and log permissions (all under /var/log/smstools
# and /var/spool/sms, avoiding world-writable /var/tmp) are provisioned by
# /usr/local/bin/smsd-init.sh, which is also run at every boot.

set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

# --- Paths -------------------------------------------------------------------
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

# --- 7. Provision runtime directories, logs, and spool via smsd-init.sh ------
/bin/sh "$INIT_BIN"

# --- 8. Warn about missing command secret -----------------------------------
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

# --- 9. Reload configd to pick up new actions -------------------------------
service configd restart

# --- 10. Restart smsd to pick up uucp:dialer from rc.conf.d ------------------
service smsd stop >/dev/null 2>&1 || true
sleep 2
service smsd start >/dev/null 2>&1 || true

# --- 11. Reload WebGUI so the widget JS / ACL / menu are picked up -----------
# Brief interruption of the WebGUI (usually < 2 s).
configctl webgui restart >/dev/null 2>&1 || true

echo ""
echo "Installation complete."
echo "Next steps:"
echo "  1. Log out of the OPNsense WebGUI and log back in (ACL reload)."
echo "  2. Lobby -> Dashboard -> Add widget (+) -> 'SMS Tools (Last 10)'."
echo "  3. Verify:"
echo "     stat -f '%Sp %Su:%Sg %N' /var/log/smstools/sms.log /var/log/smstools/stats/status"
echo "     configctl smstools widget_status"
