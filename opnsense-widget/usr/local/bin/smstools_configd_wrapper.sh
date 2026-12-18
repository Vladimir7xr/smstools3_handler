#!/bin/sh
# Wrapper invoked by OPNsense configd for the smstools widget and SMS commands.
# Runs as root (via configd) so it can read uucp:dialer-owned files.
# wwwonly never touches these files directly; all reads go through configd.

set -eu

ACTION="${1:-}"
shift || true

SMS_LOG="/var/log/smstools/sms.log"
STATUS_FILE="/var/log/smstools/stats/status"

json_escape() {
    printf '%s' "$1" | awk '
    BEGIN { ORS = "" }
    {
        if (NR > 1) printf "%s", "\\n"
        n = length($0)
        for (i = 1; i <= n; i++) {
            c = substr($0, i, 1)
            if (c == "\\") printf "%s", "\\\\"
            else if (c == "\"") printf "%s", "\\\""
            else if (c == "\t") printf "%s", "\\t"
            else if (c == "\r") printf "%s", "\\r"
            else printf "%s", c
        }
    }'
}

mask_sensitive() {
    # Mask phone numbers first (11-15 digits), then short codes (4-8 digits).
    # The optional leading "+" must sit before the word boundary, otherwise
    # "[[:<:]]" matches after the plus and leaves "+[phone]" in the output.
    printf '%s' "$1" | sed -E '
        s/\+?[[:<:]][0-9]{11,15}[[:>:]]/[phone]/g
        s/[[:<:]][0-9]{4,8}[[:>:]]/****/g
    '
}

case "$ACTION" in
    status)
        if /usr/local/etc/rc.d/smsd status >/dev/null 2>&1; then
            DAEMON_STATE="running"
        else
            DAEMON_STATE="stopped"
        fi

        MODEM_STATUS=""
        [ -r "$STATUS_FILE" ] && MODEM_STATUS=$(cat "$STATUS_FILE" 2>/dev/null || true)

        LAST_SMS=""
        [ -r "$SMS_LOG" ] && LAST_SMS=$(tail -n 5 "$SMS_LOG" 2>/dev/null || true)

        printf '{"daemon":"%s","modem":"%s","last_sms":["%s"]}\n' \
            "$(json_escape "$DAEMON_STATE")" \
            "$(json_escape "$(mask_sensitive "$MODEM_STATUS")")" \
            "$(json_escape "$(mask_sensitive "$LAST_SMS")")"
        ;;

    messages)
        LIMIT="${SMS_LIMIT:-20}"
        if [ ! -r "$SMS_LOG" ]; then
            printf '{"messages":[]}\n'
            exit 0
        fi

        tail -n "$LIMIT" "$SMS_LOG" | while IFS= read -r line; do
            printf '"%s",' "$(json_escape "$(mask_sensitive "$line")")"
        done | sed -e 's/^/{"messages":[/' -e 's/,$//' -e 's/$/]}\n/'
        ;;

    raw_status)
        if [ -r "$STATUS_FILE" ]; then
            cat "$STATUS_FILE"
        fi
        ;;

    raw_sms_log)
        # Slice by lines, not by bytes: `tail -c 32768` can cut through the
        # middle of a two-byte UTF-8 character and leave an invalid byte at
        # the start of the output. json_encode() in the PHP widget returns
        # false on the first invalid byte, blanking the widget until new
        # SMS shift the cut boundary.
        if [ -r "$SMS_LOG" ]; then
            tail -n 200 "$SMS_LOG"
        fi
        ;;

    execute)
        # Whitelist lives here and only here. To add a command:
        #   1. add a case branch below
        #   2. add [execute_<cmd>] to actions_smstools.conf
        #   3. add the sudoers line for execute_<cmd>
        #   4. add <cmd> to @ALLOWED_COMMANDS in sms_event.pl
        CMD="${1:-}"
        case "$CMD" in
            date)
                /bin/date
                ;;
            uptime)
                /usr/bin/uptime
                ;;
            reboot)
                # Return the confirmation text immediately, then reboot in
                # the background after a short delay so configd can hand the
                # output to sms_event.pl, which queues the SMS reply via
                # sendsms, and smsd has time to actually transmit it before
                # the system starts tearing processes down.
                printf 'rebooting in 10s...\n'
                (sleep 10 && /sbin/reboot) >/dev/null 2>&1 &
                ;;
            *)
                printf '{"ok":false,"error":"command not allowed"}\n'
                exit 1
                ;;
        esac 2>&1
        ;;

    *)
        printf '{"ok":false,"error":"unknown action"}\n'
        exit 1
        ;;
esac
