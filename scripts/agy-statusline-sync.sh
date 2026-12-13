#!/bin/sh
# Passive quota sync & inline quota display for Antigravity CLI (agy) statusLine.
# 1) Writes normalized quota data to Quota Battery's local cache file (zero extra requests).
# 2) Prints a compact one-line quota summary to stdout so agy displays remaining quota
#    directly below the built-in status line (when stack_with_default is true).

set -u

CACHE_DIR="${HOME}/Library/Application Support/local.codex-quota-battery"
CACHE_FILE="${CACHE_DIR}/antigravity-statusline.json"
HISTORY_FILE="${CACHE_DIR}/antigravity-history.jsonl"
LOCK_DIR="${CACHE_DIR}/.sync.lock"
HEARTBEAT_SECONDS=60
MAX_HISTORY_BYTES=131072
TRIM_HISTORY_LINES=250

JQ_BIN=""
for candidate in /opt/homebrew/bin/jq /usr/local/bin/jq /usr/bin/jq; do
    if [ -x "$candidate" ]; then
        JQ_BIN="$candidate"
        break
    fi
done
if [ -z "$JQ_BIN" ] && command -v jq >/dev/null 2>&1; then
    JQ_BIN=$(command -v jq)
fi

parse_input() {
    if [ -n "$JQ_BIN" ]; then
        "$JQ_BIN" -erS '
            def clamp_pct:
                if (.remaining_fraction | type) == "number" and (.disabled != true) then
                    ((.remaining_fraction * 100) + 0.5 | floor)
                    | if . < 0 then 0 elif . > 100 then 100 else . end
                else -1 end;
            def reset_secs:
                if (.reset_in_seconds | type) == "number" and .reset_in_seconds > 0 then
                    (.reset_in_seconds | floor)
                elif (.reset_time | type) == "string" and .reset_time != "" and (.reset_time | startswith("1970-01-01") | not) then
                    ((.reset_time | sub("(\\.[0-9]+)?(\\+00:00|Z)$"; "Z") | (try fromdateiso8601 catch null)) as $t
                     | if $t != null and $t > now then (($t - now) | floor) else 0 end)
                else 0 end;
            (.quota // empty) as $q
            | select(($q | type) == "object" and ($q | length) > 0)
            | (
                {
                  quota: (
                    $q
                    | to_entries | sort_by(.key)
                    | map(.value |= (
                        if type == "object" then
                            del(.reset_in_seconds) | to_entries | sort_by(.key) | from_entries
                        else . end
                      ))
                    | from_entries
                  )
                }
                | tojson
              ),
              (
                [
                  (now | floor),
                  ($q["gemini-5h"] // {} | clamp_pct),
                  ($q["gemini-5h"] // {} | reset_secs),
                  ($q["gemini-weekly"] // {} | clamp_pct),
                  ($q["gemini-weekly"] // {} | reset_secs),
                  ($q["3p-5h"] // {} | clamp_pct),
                  ($q["3p-5h"] // {} | reset_secs),
                  ($q["3p-weekly"] // {} | clamp_pct),
                  ($q["3p-weekly"] // {} | reset_secs),
                  ((.model.display_name // .model.id // "") | tostring)
                ] | @tsv
              )
        ' 2>/dev/null
        return $?
    fi

    if [ -x /usr/bin/python3 ]; then
        /usr/bin/python3 -c '
import datetime, json, math, sys
try:
    payload = json.load(sys.stdin)
except Exception:
    sys.exit(1)
q = payload.get("quota")
if not isinstance(q, dict) or not q:
    sys.exit(1)
cleaned = {}
for k, v in q.items():
    if isinstance(v, dict):
        cleaned[k] = {bk: bv for bk, bv in v.items() if bk != "reset_in_seconds"}
    else:
        cleaned[k] = v
print(json.dumps({"quota": cleaned}, separators=(",", ":"), sort_keys=True))

now = datetime.datetime.now(datetime.timezone.utc).timestamp()
def bucket_vals(bid):
    b = q.get(bid)
    if not isinstance(b, dict) or b.get("disabled") is True:
        return -1, 0
    frac = b.get("remaining_fraction")
    if not isinstance(frac, (int, float)) or not math.isfinite(frac):
        return -1, 0
    pct = max(0, min(100, int(math.floor(frac * 100 + 0.5))))
    secs = b.get("reset_in_seconds")
    if isinstance(secs, (int, float)) and secs > 0:
        return pct, int(secs)
    rt = b.get("reset_time")
    if isinstance(rt, str) and rt and not rt.startswith("1970-01-01"):
        try:
            dt = datetime.datetime.fromisoformat(rt.replace("Z", "+00:00"))
            return pct, max(0, int(dt.timestamp() - now))
        except Exception:
            pass
    return pct, 0

g5p, g5s = bucket_vals("gemini-5h")
gwp, gws = bucket_vals("gemini-weekly")
p5p, p5s = bucket_vals("3p-5h")
pwp, pws = bucket_vals("3p-weekly")
model = payload.get("model") or {}
mname = str(model.get("display_name") or model.get("id") or "").replace("\t", " ").replace("\n", " ")
print(f"{int(now)}\t{g5p}\t{g5s}\t{gwp}\t{gws}\t{p5p}\t{p5s}\t{pwp}\t{pws}\t{mname}")
' 2>/dev/null
        return $?
    fi

    return 1
}

PARSED=$(parse_input) || exit 0
NL='
'
case "$PARSED" in
    *"$NL"*)
        NEW_JSON=${PARSED%%"$NL"*}
        META_LINE=${PARSED#*"$NL"}
        ;;
    *)
        NEW_JSON="$PARSED"
        META_LINE=""
        ;;
esac
[ -n "$NEW_JSON" ] || exit 0

NOW=0; G5P=-1; G5S=0; GWP=-1; GWS=0; P5P=-1; P5S=0; PWP=-1; PWS=0; MODEL=""
IFS='	' read -r NOW G5P G5S GWP GWS P5P P5S PWP PWS MODEL <<EOF
$META_LINE
EOF
case "$NOW" in
    ''|*[!0-9]*) NOW=$(date +%s 2>/dev/null || echo 0) ;;
esac

# 1) Sync cache file for menu bar app (atomic write, deduped) + append passive weekly change log
# Fast lock-free check for the common unchanged-within-heartbeat hot path
NEED_SYNC=1
OLD_JSON=""
if [ -r "$CACHE_FILE" ]; then
    IFS= read -r OLD_JSON < "$CACHE_FILE" 2>/dev/null || OLD_JSON=""
    if [ "$NEW_JSON" = "$OLD_JSON" ]; then
        MTIME=$(stat -f %m "$CACHE_FILE" 2>/dev/null || echo 0)
        if [ $((NOW - MTIME)) -lt "$HEARTBEAT_SECONDS" ]; then
            NEED_SYNC=0
        fi
    fi
fi

LOCK_HELD=0
cleanup_lock() {
    if [ "$LOCK_HELD" -eq 1 ]; then
        rmdir "$LOCK_DIR" 2>/dev/null || true
        LOCK_HELD=0
    fi
}
trap cleanup_lock EXIT INT TERM

acquire_lock() {
    [ -d "$CACHE_DIR" ] || mkdir -p "$CACHE_DIR" 2>/dev/null || return 1
    _tries=0
    while [ "$_tries" -lt 20 ]; do
        if mkdir "$LOCK_DIR" 2>/dev/null; then
            LOCK_HELD=1
            return 0
        fi
        _lmtime=$(stat -f %m "$LOCK_DIR" 2>/dev/null || echo 0)
        if [ "$_lmtime" -gt 0 ] && [ $((NOW - _lmtime)) -gt 15 ]; then
            rmdir "$LOCK_DIR" 2>/dev/null || true
        else
            sleep 0.05
        fi
        _tries=$((_tries + 1))
    done
    return 1
}

if [ "$NEED_SYNC" -eq 1 ] && acquire_lock; then
    SHOULD_WRITE=1
    CONTENT_CHANGED=1
    WEEKLY_CHANGED=1
    OLD_JSON=""
    if [ -r "$CACHE_FILE" ]; then
        IFS= read -r OLD_JSON < "$CACHE_FILE" 2>/dev/null || OLD_JSON=""
        if [ "$NEW_JSON" = "$OLD_JSON" ]; then
            CONTENT_CHANGED=0
            WEEKLY_CHANGED=0
            MTIME=$(stat -f %m "$CACHE_FILE" 2>/dev/null || echo 0)
            if [ $((NOW - MTIME)) -lt "$HEARTBEAT_SECONDS" ]; then
                SHOULD_WRITE=0
            fi
        fi
    fi

    # Ignore stale readings from older/idle agy terminals and transient phantom 100% placeholders,
    # and only log weekly history when gemini-weekly crosses a 0.05% step or reset cycle boundary.
    if [ "$CONTENT_CHANGED" -eq 1 ] && [ -n "$OLD_JSON" ] && [ -n "$JQ_BIN" ]; then
        CHECK_RES=$("$JQ_BIN" -nr --argjson old "$OLD_JSON" --argjson new "$NEW_JSON" --argjson now "$NOW" '
            def iso_ts:
                if type == "string" and . != "" and (startswith("1970-01-01") | not) then
                    (sub("(\\.[0-9]+)?(\\+00:00|Z)$"; "Z") | (try fromdateiso8601 catch null))
                else null end;
            ($old.quota["gemini-weekly"] // {}) as $ow |
            ($new.quota["gemini-weekly"] // {}) as $nw |
            ($old.quota["gemini-5h"] // {}) as $o5 |
            ($new.quota["gemini-5h"] // {}) as $n5 |
            ($ow.reset_time | iso_ts) as $ow_ts |
            ($nw.reset_time | iso_ts) as $nw_ts |
            ($o5.reset_time | iso_ts) as $o5_ts |
            ($n5.reset_time | iso_ts) as $n5_ts |
            (($n5.remaining_fraction | type) == "number" and ($n5.disabled != true)) as $has_new_5h |
            (($o5.remaining_fraction | type) == "number" and ($o5.disabled != true)) as $has_old_5h |
            (
                if ($ow_ts != null and $ow_ts > ($now + 60)
                    and ($ow.remaining_fraction | type) == "number" and $ow.remaining_fraction < 0.995
                    and ($nw.remaining_fraction | type) == "number" and $nw.remaining_fraction >= 0.999
                    and ($has_new_5h | not)) then
                    # Transient uninitialized 100% placeholder missing gemini-5h mid-cycle
                    1
                elif ($ow_ts != null and $nw_ts != null and $ow_ts > $now and $nw_ts <= $now) then
                    # Incoming weekly cycle is already expired while cached cycle is active
                    1
                elif ($ow_ts != null and $nw_ts != null and (($nw_ts - $ow_ts) | fabs) <= 60
                      and ($ow.remaining_fraction | type) == "number"
                      and ($nw.remaining_fraction | type) == "number"
                      and $nw.remaining_fraction > $ow.remaining_fraction) then
                    # Same weekly cycle cannot move upward (stale idle terminal)
                    1
                elif ($ow_ts != null and $nw_ts != null and (($nw_ts - $ow_ts) | fabs) <= 60
                      and $o5_ts != null and $n5_ts != null and $o5_ts > $now and $n5_ts <= $now) then
                    # Incoming 5h bucket is already expired while cached 5h bucket is active
                    1
                elif ($ow_ts != null and $nw_ts != null and (($nw_ts - $ow_ts) | fabs) <= 60
                      and $o5_ts != null and $n5_ts != null
                      and $o5_ts > $now and $o5_ts <= ($now + 21600)
                      and $n5_ts < ($o5_ts - 60)
                      and ($ow.remaining_fraction == $nw.remaining_fraction)) then
                    # Older active 5h cycle from a stale idle terminal when weekly is unchanged
                    1
                elif ($ow_ts != null and $nw_ts != null and (($nw_ts - $ow_ts) | fabs) <= 60
                      and $o5_ts != null and $n5_ts != null and (($n5_ts - $o5_ts) | fabs) <= 60
                      and ($ow.remaining_fraction == $nw.remaining_fraction)
                      and ($o5.remaining_fraction | type) == "number"
                      and ($n5.remaining_fraction | type) == "number"
                      and $n5.remaining_fraction > $o5.remaining_fraction) then
                    # Same 5h bucket cannot move upward (stale idle terminal)
                    1
                elif ($has_old_5h and ($has_new_5h | not)
                      and ($o5_ts == null or $o5_ts > $now)
                      and $ow_ts != null and $nw_ts != null and (($nw_ts - $ow_ts) | fabs) <= 60
                      and $ow.remaining_fraction == $nw.remaining_fraction) then
                    # Avoid dropping still-valid 5h data when weekly is unchanged (allow expired 5h removal)
                    1
                else
                    0
                end
            ) as $stale |
            (
                if $stale == 1 then 0
                elif (($nw.remaining_fraction | type) != "number" or $nw.disabled == true) then 0
                elif (($ow.remaining_fraction | type) != "number" or $ow.disabled == true) then 1
                elif (($nw.remaining_fraction * 2000 | floor) != ($ow.remaining_fraction * 2000 | floor)) then 1
                elif (($ow_ts == null) != ($nw_ts == null)) then 1
                elif ($ow_ts != null and $nw_ts != null and (($nw_ts - $ow_ts) | fabs) > 60) then 1
                else 0
                end
            ) as $wchg |
            "\($stale) \($wchg)"
        ' 2>/dev/null || echo "0 1")
        IS_STALE=${CHECK_RES%% *}
        WEEKLY_CHANGED=${CHECK_RES##* }
        if [ "$IS_STALE" = "1" ]; then
            SHOULD_WRITE=0
            CONTENT_CHANGED=0
            WEEKLY_CHANGED=0
        fi
    fi

    if [ "$SHOULD_WRITE" -eq 1 ]; then
        TMP_FILE="${CACHE_FILE}.tmp.$$"
        if printf '%s\n' "$NEW_JSON" > "$TMP_FILE" 2>/dev/null; then
            mv -f "$TMP_FILE" "$CACHE_FILE" 2>/dev/null || rm -f "$TMP_FILE" 2>/dev/null
        else
            rm -f "$TMP_FILE" 2>/dev/null
        fi
    fi

    if [ "$WEEKLY_CHANGED" = "1" ] && [ "$NOW" -gt 0 ]; then
        printf '{"ts":%s,%s\n' "$NOW" "${NEW_JSON#\{}" >> "$HISTORY_FILE" 2>/dev/null || true
        HIST_SIZE=$(stat -f %z "$HISTORY_FILE" 2>/dev/null || echo 0)
        if [ "$HIST_SIZE" -gt "$MAX_HISTORY_BYTES" ]; then
            HIST_TMP="${HISTORY_FILE}.tmp.$$"
            if tail -n "$TRIM_HISTORY_LINES" "$HISTORY_FILE" > "$HIST_TMP" 2>/dev/null; then
                mv -f "$HIST_TMP" "$HISTORY_FILE" 2>/dev/null || rm -f "$HIST_TMP" 2>/dev/null
            else
                rm -f "$HIST_TMP" 2>/dev/null
            fi
        fi
    fi

    cleanup_lock
fi

# 2) Render compact quota line inside agy TUI (zero extra subshell forks)
ESC=$(printf '\033')
R="${ESC}[0m"
DIM="${ESC}[90m"
GREEN="${ESC}[92m"
YELLOW="${ESC}[93m"
RED="${ESC}[91m"

set_pct_color() {
    if [ "$1" -ge 50 ]; then
        _COL="$GREEN"
    elif [ "$1" -ge 20 ]; then
        _COL="$YELLOW"
    else
        _COL="$RED"
    fi
}

set_fmt_dur() {
    _sec="$1"
    if [ "$_sec" -ge 86400 ]; then
        _d=$((_sec / 86400))
        _h=$(((_sec % 86400) / 3600))
        if [ "$_h" -gt 0 ]; then _DUR="${_d}d${_h}h"; else _DUR="${_d}d"; fi
    elif [ "$_sec" -ge 3600 ]; then
        _h=$((_sec / 3600))
        _m=$(((_sec % 3600) / 60))
        if [ "$_m" -gt 0 ]; then _DUR="${_h}h${_m}m"; else _DUR="${_h}h"; fi
    elif [ "$_sec" -ge 60 ]; then
        _DUR="$((_sec / 60))m"
    elif [ "$_sec" -gt 0 ]; then
        _DUR="<1m"
    else
        _DUR=""
    fi
}

set_fmt_item() {
    _ITEM=""
    [ "$2" -ge 0 ] || return 1
    set_pct_color "$2"
    set_fmt_dur "$3"
    if [ -n "$_DUR" ]; then
        _ITEM="${DIM}$1 ${_COL}$2%${R} ${DIM}(${_DUR})${R}"
    else
        _ITEM="${DIM}$1 ${_COL}$2%${R}"
    fi
}

set_format_group() {
    _GRP=""
    _p5=""
    _pw=""
    if [ "$2" -ge 0 ]; then
        set_fmt_item "5h" "$2" "$3"
        _p5="$_ITEM"
    fi
    if [ "$4" -ge 0 ]; then
        set_fmt_item "7d" "$4" "$5"
        _pw="$_ITEM"
    fi
    if [ -n "$_p5" ] && [ -n "$_pw" ]; then
        _GRP="${DIM}$1${R} ${_p5} ${DIM}·${R} ${_pw}"
    elif [ -n "$_p5" ]; then
        _GRP="${DIM}$1${R} ${_p5}"
    elif [ -n "$_pw" ]; then
        _GRP="${DIM}$1${R} ${_pw}"
    fi
}

OUT=""
set_format_group "Gemini" "${G5P:--1}" "${G5S:-0}" "${GWP:--1}" "${GWS:-0}"
if [ -n "$_GRP" ]; then
    OUT="$_GRP"
fi

SHOW_3P=0
case "$MODEL" in
    *Claude*|*claude*|*GPT*|*gpt*|*Opus*|*Sonnet*) SHOW_3P=1 ;;
esac
if [ "${P5P:--1}" -ge 0 ] && [ "${P5P:--1}" -lt 100 ]; then SHOW_3P=1; fi
if [ "${PWP:--1}" -ge 0 ] && [ "${PWP:--1}" -lt 100 ]; then SHOW_3P=1; fi

if [ "$SHOW_3P" -eq 1 ]; then
    set_format_group "3P" "${P5P:--1}" "${P5S:-0}" "${PWP:--1}" "${PWS:-0}"
    if [ -n "$_GRP" ]; then
        if [ -n "$OUT" ]; then
            OUT="${OUT} ${DIM}|${R} ${_GRP}"
        else
            OUT="$_GRP"
        fi
    fi
fi

if [ -n "$OUT" ]; then
    printf '%s\n' "$OUT"
fi

exit 0
