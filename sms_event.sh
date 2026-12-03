#!/usr/local/bin/bash
set -euo pipefail

# ============ CONFIGURATION ============
readonly ALLOW_PHONES=("79991234567" "79991234568")
readonly COMMAND_CHAR="#"
readonly SEND_BACK_REPORT="YES"
readonly MAX_SMS_LENGTH=900
readonly MAX_LOG_LENGTH=2000
readonly SENDSMS="/usr/local/bin/sendsms"
readonly COMMAND_MODE="ALL"   # "ALL" or "LIST"

readonly MAX_LOG_SIZE_KB=512
readonly LOG_BACKUP_COUNT=7
readonly USE_GZIP="NO"

readonly MAX_OUTPUT_BYTES=65536
readonly MAX_CMD_TIMEOUT=60
readonly NET_CMD_TIMEOUT=30

readonly RATE_DIR="/var/tmp/sms_rate"
readonly RATE_MAX=10
readonly RATE_WINDOW=3600
readonly RATE_MIN_INTERVAL=2

readonly SMS_LOG="/var/tmp/sms.log"
readonly CTRL_LOG="/var/log/smsctrl.log"
readonly COMMAND_LOG="/var/log/sms_commands.log"

ALLOWED_COMMANDS=()
# For LIST mode:
# ALLOWED_COMMANDS=("date" "uptime" "df -h" "systemctl status sshd")

HOST_SHORT="$(hostname -s 2>/dev/null || hostname)"
readonly HOST_SHORT

SMS_SENDER=""
SMS_HEADERS=""
SMS_BODY=""
SMS_IS_UCS2=0

# ============ HELPERS ============
sanitize_log() {
    local s="${1:-}"
    s=$(printf '%s' "$s" | tr '\n\r\t' '   ' | tr -d '\000-\010\013\014\016-\037\177') || true
    printf '%s' "$s"
}

sanitize_output() {
    local s="${1:-}"
    s=$(printf '%s' "$s" | tr -d '\000-\010\013\014\016-\037\177') || true
    printf '%s' "$s"
}

log() {
    local msg
    msg=$(sanitize_log "$*")
    printf '%s %s %s\n' "$(date '+%b %d %Y %H:%M:%S')" "$HOST_SHORT" "$msg" \
        >> "$CTRL_LOG" 2>/dev/null || true
}

log_command() {
    local phone cmd out
    phone=$(sanitize_log "$1")
    cmd=$(sanitize_log "$2")
    out=$(sanitize_output "$3")
    local ts
    ts=$(date '+%b %d %Y %H:%M:%S')

    local log_out="$out"
    if (( ${#log_out} > MAX_LOG_LENGTH )); then
        log_out="${log_out:0:$MAX_LOG_LENGTH}... [truncated]"
    fi

    {
        printf '=== %s ===\n' "$ts"
        printf 'Sender: %s\n' "$phone"
        printf 'Command: %s\n' "$cmd"
        printf 'Output (%s chars, logged %s):\n' "${#out}" "${#log_out}"
        printf '%s\n\n' "$log_out"
    } >> "$COMMAND_LOG" 2>/dev/null || true
}

# ============ CONFIG VALIDATION ============
validate_configuration() {
    if [[ "$COMMAND_MODE" == "LIST" && ${#ALLOWED_COMMANDS[@]} -eq 0 ]]; then
        echo "ERROR: COMMAND_MODE=LIST but ALLOWED_COMMANDS is empty" >&2
        exit 1
    fi
    if [[ "$USE_GZIP" != "YES" && "$USE_GZIP" != "NO" ]]; then
        echo "ERROR: USE_GZIP must be YES or NO" >&2
        exit 1
    fi
    if [[ "$COMMAND_MODE" != "ALL" && "$COMMAND_MODE" != "LIST" ]]; then
        echo "ERROR: COMMAND_MODE must be ALL or LIST" >&2
        exit 1
    fi
}

check_dependencies() {
    local deps=(grep sed awk tr stat mkdir touch rm cut head find flock date hostname iconv)
    local missing=()
    for dep in "${deps[@]}"; do
        command -v "$dep" >/dev/null 2>&1 || missing+=("$dep")
    done
    if (( ${#missing[@]} > 0 )); then
        log "CRITICAL: missing dependencies: ${missing[*]}"
        echo "ERROR: missing dependencies: ${missing[*]}" >&2
        exit 1
    fi
    if [[ ! -x "$SENDSMS" ]]; then
        log "CRITICAL: $SENDSMS missing or not executable"
        echo "ERROR: $SENDSMS missing or not executable" >&2
        exit 1
    fi
    command -v timeout >/dev/null 2>&1 || log "WARNING: timeout not found, commands run without timeout"
    command -v gzip    >/dev/null 2>&1 || log "WARNING: gzip not found, backups will be uncompressed"
}

# ============ LOG ROTATION ============
rotate_logs() {
    local logfile="$1"
    [[ -f "$logfile" && ! -L "$logfile" ]] || return 0

    local lockfile="$logfile.rotate.lock"
    exec 9>"$lockfile" 2>/dev/null || return 0
    flock -x 9 2>/dev/null || { exec 9>&-; return 0; }

    local size
    size=$(stat -c%s "$logfile" 2>/dev/null || echo 0)
    local limit=$(( MAX_LOG_SIZE_KB * 1024 ))
    if (( size <= limit )); then
        exec 9>&-; return 0
    fi

    log "Rotating $logfile ($(( size / 1024 ))KB > ${MAX_LOG_SIZE_KB}KB)"

    local ts archive ok=0
    ts=$(date '+%Y%m%d_%H%M%S')
    archive="${logfile}.${ts}"

    if [[ "$USE_GZIP" == "YES" ]] && command -v gzip >/dev/null 2>&1; then
        if gzip -c "$logfile" > "${archive}.gz" 2>/dev/null; then
            archive="${archive}.gz"
            ok=1
        fi
    fi
    if (( !ok )); then
        cp -- "$logfile" "$archive" 2>/dev/null || { log "ERROR: backup failed"; exec 9>&-; return 0; }
    fi

    : > "$logfile" 2>/dev/null || { log "ERROR: truncate failed"; exec 9>&-; return 0; }
    cleanup_old_backups "$logfile"
    exec 9>&-
}

cleanup_old_backups() {
    local logfile="$1"
    local dir base
    dir=$(dirname "$logfile")
    base=$(basename "$logfile")
    [[ -d "$dir" ]] || return 0

    local -a backups=()
    local f suffix
    while IFS= read -r -d '' f; do
        suffix="${f#"$dir/$base".}"
        if [[ "$suffix" =~ ^[0-9]{8}_[0-9]{6}(\.gz)?$ ]]; then
            backups+=("$f")
        fi
    done < <(find "$dir" -maxdepth 1 -type f -name "${base}.*" -print0 2>/dev/null)

    (( ${#backups[@]} <= LOG_BACKUP_COUNT )) && return 0

    local -a sorted
    mapfile -t sorted < <(
        for b in "${backups[@]}"; do
            printf '%s\t%s\n' "$(stat -c %Y "$b" 2>/dev/null || echo 0)" "$b"
        done | sort -rn | cut -f2-
    )

    local i
    for (( i = LOG_BACKUP_COUNT; i < ${#sorted[@]}; i++ )); do
        if [[ -f "${sorted[$i]}" && ! -L "${sorted[$i]}" ]]; then
            rm -f -- "${sorted[$i]}" 2>/dev/null || true
            log "Removed old backup: ${sorted[$i]}"
        fi
    done
}

# ============ SMS PARSING ============
parse_sms_file() {
    local file="$1"
    SMS_SENDER=""
    SMS_HEADERS=""
    SMS_BODY=""
    SMS_IS_UCS2=0

    [[ -f "$file" ]] || return 1

    local first_blank
    first_blank=$(grep -an -m1 '^[[:space:]]*\r\?$' "$file" 2>/dev/null | cut -d: -f1 || true)

    local header_block body_block
    if [[ -n "$first_blank" ]]; then
        header_block=$(head -n "$(( first_blank - 1 ))" "$file" 2>/dev/null || true)
        body_block=$(tail -n "+$(( first_blank + 1 ))" "$file" 2>/dev/null || true)
    else
        header_block=$(cat -- "$file" 2>/dev/null || true)
        body_block=""
    fi

    SMS_HEADERS="$header_block"
    SMS_BODY="$body_block"

    if printf '%s' "$header_block" | grep -q 'Alphabet: UCS2'; then
        SMS_IS_UCS2=1
    fi

    local line
    while IFS= read -r line; do
        line="${line%$'\r'}"
        if [[ "$line" == From:* ]]; then
            SMS_SENDER="${line#From:}"
            SMS_SENDER="${SMS_SENDER#"${SMS_SENDER%%[![:space:]]*}"}"
            SMS_SENDER="${SMS_SENDER%"${SMS_SENDER##*[![:space:]]}"}"
            break
        fi
    done <<< "$header_block"

    if [[ -z "$SMS_SENDER" ]] && (( SMS_IS_UCS2 )) && command -v iconv >/dev/null 2>&1; then
        local decoded
        decoded=$(iconv -f UCS-2 -t UTF-8 -- "$file" 2>/dev/null || true)
        while IFS= read -r line; do
            line="${line%$'\r'}"
            if [[ "$line" == From:* ]]; then
                SMS_SENDER="${line#From:}"
                SMS_SENDER="${SMS_SENDER#"${SMS_SENDER%%[![:space:]]*}"}"
                SMS_SENDER="${SMS_SENDER%"${SMS_SENDER##*[![:space:]]}"}"
                break
            fi
        done <<< "$decoded"
    fi

    return 0
}

decode_sms_body() {
    if (( SMS_IS_UCS2 )); then
        if command -v iconv >/dev/null 2>&1; then
            printf '%s' "$SMS_BODY" | iconv -f UCS-2 -t UTF-8 2>/dev/null || printf '[UCS2 decode failed]'
        else
            printf '[UCS2 body, iconv not installed]'
        fi
    else
        printf '%s' "$SMS_BODY"
    fi
}

# ============ SMS LOGGING ============
log_sms() {
    local ts body
    ts=$(date '+%b %d %Y %H:%M:%S')
    mkdir -p "$(dirname "$SMS_LOG")" 2>/dev/null || true

    {
        printf '====== SMS received: %s ======\n' "$ts"
        [[ -n "$SMS_SENDER" ]] && printf 'From: %s\n' "$(sanitize_log "$SMS_SENDER")"

        local line
        while IFS= read -r line; do
            line="${line%$'\r'}"
            case "$line" in
                Received:*|Sent:*|Subject:*) printf '%s\n' "$(sanitize_log "$line")" ;;
            esac
        done <<< "$SMS_HEADERS"

        printf '\nMessage body:\n'
        body=$(decode_sms_body)
        printf '%s\n\n' "$(sanitize_output "$body")"
    } >> "$SMS_LOG" 2>/dev/null || true
}

# ============ SAFE EXECUTION ============
safe_execute() {
    local command="$1"
    local timeout_seconds=$MAX_CMD_TIMEOUT
    case "$command" in
        *ping*|*curl*|*wget*|*nc*) timeout_seconds=$NET_CMD_TIMEOUT ;;
    esac

    local tmp_out
    tmp_out=$(mktemp -t sms_exec.XXXXXX) || { printf 'ERROR: mktemp failed'; return 1; }
    chmod 600 "$tmp_out" 2>/dev/null || true

    local exit_code=0
    if command -v timeout >/dev/null 2>&1; then
        timeout --signal=TERM --kill-after=5s "${timeout_seconds}s" \
            bash -c "$command" 2>&1 \
            | head -c "$(( MAX_OUTPUT_BYTES + 1 ))" > "$tmp_out" || true
        exit_code=${PIPESTATUS[0]}
    else
        log "WARNING: timeout unavailable, running '$command' without timeout"
        bash -c "$command" 2>&1 \
            | head -c "$(( MAX_OUTPUT_BYTES + 1 ))" > "$tmp_out" || true
        exit_code=${PIPESTATUS[0]}
    fi

    local size out
    size=$(stat -c%s "$tmp_out" 2>/dev/null || echo 0)
    if (( size > MAX_OUTPUT_BYTES )); then
        out=$(head -c "$MAX_OUTPUT_BYTES" "$tmp_out" 2>/dev/null || true)
        out+=$'\n'"... [truncated at ${MAX_OUTPUT_BYTES} bytes]"
    else
        out=$(cat -- "$tmp_out" 2>/dev/null || true)
    fi
    rm -f -- "$tmp_out" 2>/dev/null || true

    if (( exit_code == 124 || exit_code == 137 )); then
        printf 'ERROR: Execution timeout (%s seconds)' "$timeout_seconds"
        return 124
    fi
    if (( exit_code != 0 )); then
        printf 'Exit: %s\n%s' "$exit_code" "$out"
        return "$exit_code"
    fi
    printf '%s' "$out"
    return 0
}

# ============ RATE LIMIT ============
check_rate_limit() {
    local phone="$1"
    local safe_phone="${phone//[^0-9A-Za-z+]/}"
    [[ -z "$safe_phone" ]] && return 0

    if [[ ! -d "$RATE_DIR" ]] || [[ -L "$RATE_DIR" ]]; then
        mkdir -p "$RATE_DIR" 2>/dev/null || return 0
        chmod 700 "$RATE_DIR" 2>/dev/null || true
    fi
    [[ -d "$RATE_DIR" && ! -L "$RATE_DIR" ]] || return 0

    local rate_file="$RATE_DIR/$safe_phone"
    local now
    now=$(date +%s)
    local -a stamps=()

    if [[ -f "$rate_file" && ! -L "$rate_file" ]]; then
        local s
        while IFS= read -r s; do
            [[ "$s" =~ ^[0-9]+$ ]] && stamps+=("$s")
        done < "$rate_file" 2>/dev/null || true
    fi

    local -a fresh=()
    local s
    for s in "${stamps[@]}"; do
        (( s >= now - RATE_WINDOW )) && fresh+=("$s")
    done

    local deny=0
    if (( ${#fresh[@]} > 0 )); then
        (( now - fresh[${#fresh[@]}-1] < RATE_MIN_INTERVAL )) && deny=1
        (( ${#fresh[@]} >= RATE_MAX )) && deny=1
    fi

    if (( deny )); then
        return 1
    fi

    fresh+=("$now")
    {
        flock -x 9 2>/dev/null || true
        printf '%s\n' "${fresh[@]}" > "$rate_file" 2>/dev/null || true
    } 9>"$rate_file.lock" 2>/dev/null || true

    return 0
}

# ============ COMMAND DISPATCH ============
execute_command() {
    local command="$1"
    local phone="$2"
    local out exit_code=0

    case "$COMMAND_MODE" in
        ALL)
            out=$(safe_execute "$command" 2>&1) || exit_code=$?
            ;;
        LIST)
            local allowed=0 c
            for c in "${ALLOWED_COMMANDS[@]}"; do
                if [[ "$c" == "$command" ]]; then allowed=1; break; fi
            done
            if (( allowed )); then
                out=$(safe_execute "$command" 2>&1) || exit_code=$?
            else
                out="ERROR: Command not allowed"
                log "SECURITY: blocked '$command' from $(sanitize_log "$phone")"
                exit_code=1
            fi
            ;;
        *)
            out="ERROR: invalid COMMAND_MODE"
            exit_code=1
            ;;
    esac

    log_command "$phone" "$command" "$out"
    printf '%s' "$out"
    return "$exit_code"
}

# ============ SENDING SMS ============
send_sms() {
    local phone="$1" msg="$2"
    [[ -x "$SENDSMS" ]] || { log "ERROR: $SENDSMS not executable"; return 1; }
    if "$SENDSMS" "$phone" "$msg" >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

# ============ FILE CLEANUP ============
cleanup_sms_file() {
    local f="$1"
    if [[ -f "$f" && ! -L "$f" ]]; then
        rm -f -- "$f" 2>/dev/null && log "Deleted $f" || log "WARN: could not delete $f"
    fi
}

# ============ MAIN PROCESSING ============
process_received() {
    local file="$1"

    if ! parse_sms_file "$file"; then
        log "ERROR: cannot parse $file"
        cleanup_sms_file "$file"
        return 1
    fi

    log_sms

    local phone="$SMS_SENDER"
    if [[ -z "$phone" ]]; then
        log "ERROR: no sender in $file"
        cleanup_sms_file "$file"
        return 1
    fi

    if [[ ! "$phone" =~ ^\+?[0-9]{10,15}$ ]]; then
        log "INFO: service SMS from '$(sanitize_log "$phone")'"
        cleanup_sms_file "$file"
        return 0
    fi

    local norm="${phone#+}"
    local allowed=0 p pn
    for p in "${ALLOW_PHONES[@]}"; do
        pn="${p#+}"
        if [[ "$pn" == "$norm" ]]; then allowed=1; break; fi
    done
    if (( !allowed )); then
        log "BLOCKED: unauthorized sender $(sanitize_log "$phone")"
        cleanup_sms_file "$file"
        return 0
    fi

    log "Authorized SMS from $(sanitize_log "$phone")"

    if ! check_rate_limit "$norm"; then
        log "RATE LIMIT: $(sanitize_log "$phone")"
        cleanup_sms_file "$file"
        return 0
    fi

    local body command="" line
    body=$(decode_sms_body)
    while IFS= read -r line; do
        if [[ "$line" == *"$COMMAND_CHAR"* ]]; then
            command="${line#*"$COMMAND_CHAR"}"
            break
        fi
    done <<< "$body"
    command="${command#"${command%%[![:space:]]*}"}"
    command="${command%"${command##*[![:space:]]}"}"

    if [[ -z "$command" ]]; then
        log "WARN: no command after '$COMMAND_CHAR' from $(sanitize_log "$phone")"
        cleanup_sms_file "$file"
        return 0
    fi

    local output
    output=$(execute_command "$command" "$phone" 2>&1) || true

    if [[ "$SEND_BACK_REPORT" == "YES" ]]; then
        local sms_out="$output"
        if (( ${#sms_out} > MAX_SMS_LENGTH )); then
            sms_out="${sms_out:0:$MAX_SMS_LENGTH}... [truncated]"
        fi
        if send_sms "$phone" "$sms_out"; then
            log "Reply sent to $(sanitize_log "$phone") (${#sms_out} chars)"
        else
            log "ERROR: reply to $(sanitize_log "$phone") failed"
        fi
    fi

    cleanup_sms_file "$file"
    return 0
}

# ============ INIT ============
init_logs() {
    mkdir -p "$(dirname "$SMS_LOG")" "$(dirname "$CTRL_LOG")" "$(dirname "$COMMAND_LOG")" 2>/dev/null || true
    touch "$SMS_LOG" "$CTRL_LOG" "$COMMAND_LOG" 2>/dev/null || true
    rotate_logs "$CTRL_LOG"
    rotate_logs "$COMMAND_LOG"
    rotate_logs "$SMS_LOG"
}

# ============ MAIN ============
validate_configuration
check_dependencies
init_logs

if (( $# < 2 )); then
    log "ERROR: usage: $0 <status> <file>"
    echo "ERROR: usage: $0 <status> <file>" >&2
    exit 1
fi

status="$1"
file="$2"

if [[ ! -f "$file" ]]; then
    log "ERROR: file not found: $file"
    echo "ERROR: file not found: $file" >&2
    exit 1
fi

case "$status" in
    RECEIVED)
        if ! process_received "$file"; then
            log "ERROR: processing failed for $file"
            exit 1
        fi
        ;;
    *)
        log "Skipped status: $(sanitize_log "$status")"
        exit 0
        ;;
esac

log "Completed status=$status"
exit 0
