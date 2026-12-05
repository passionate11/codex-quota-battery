#!/bin/sh
# Passive quota sync & inline quota display for Antigravity CLI (agy) statusLine.
# 1) Writes normalized quota data to Quota Battery's local cache file (zero extra requests).
# 2) Prints a compact one-line quota summary to stdout so agy displays remaining quota
#    directly below the built-in status line (when stack_with_default is true).

set -u

CACHE_DIR="${HOME}/Library/Application Support/local.codex-quota-battery"
CACHE_FILE="${CACHE_DIR}/antigravity-statusline.json"
HISTORY_FILE="${CACHE_DIR}/antigravity-history.jsonl"
HEARTBEAT_SECONDS=60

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
                    (((.reset_time | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) - now) | floor)
                    | if . > 0 then . else 0 end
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
print(f"{g5p}\t{g5s}\t{gwp}\t{gws}\t{p5p}\t{p5s}\t{pwp}\t{pws}\t{mname}")
' 2>/dev/null
        return $?
    fi

    return 1
}

PARSED=$(parse_input) || exit 0
NEW_JSON=$(printf '%s\n' "$PARSED" | sed -n '1p')
META_LINE=$(printf '%s\n' "$PARSED" | sed -n '2p')
[ -n "$NEW_JSON" ] || exit 0

# 1) Sync cache file for menu bar app (atomic write, deduped) + append passive change log
SHOULD_WRITE=1
CONTENT_CHANGED=1
OLD_JSON=""
NOW=$(date +%s 2>/dev/null || echo 0)
if [ -f "$CACHE_FILE" ]; then
    OLD_JSON=$(cat "$CACHE_FILE" 2>/dev/null || true)
    if [ "$NEW_JSON" = "$OLD_JSON" ]; then
        CONTENT_CHANGED=0
        MTIME=$(stat -f %m "$CACHE_FILE" 2>/dev/null || echo 0)
        if [ $((NOW - MTIME)) -lt "$HEARTBEAT_SECONDS" ]; then
            SHOULD_WRITE=0
        fi
    fi
fi

# Ignore stale readings emitted by other older/idle agy terminals
if [ "$CONTENT_CHANGED" -eq 1 ] && [ -n "$OLD_JSON" ] && [ -n "$JQ_BIN" ]; then
    IS_STALE=$("$JQ_BIN" -nr --argjson old "$OLD_JSON" --argjson new "$NEW_JSON" '
        ($old.quota["gemini-weekly"] // {}) as $ow |
        ($new.quota["gemini-weekly"] // {}) as $nw |
        ($old.quota["gemini-5h"] // {}) as $o5 |
        ($new.quota["gemini-5h"] // {}) as $n5 |
        if ($ow.reset_time != null and $nw.reset_time != null
            and ($ow.reset_time | startswith("1970-01-01") | not)
            and ($nw.reset_time | startswith("1970-01-01") | not)
            and $nw.reset_time < $ow.reset_time) then
            1
        elif ($ow.reset_time != null and $ow.reset_time == $nw.reset_time
              and ($ow.remaining_fraction | type) == "number"
              and ($nw.remaining_fraction | type) == "number"
              and $nw.remaining_fraction > ($ow.remaining_fraction + 0.0005)) then
            1
        elif ($o5.reset_time != null and $n5.reset_time != null
              and ($o5.reset_time | startswith("1970-01-01") | not)
              and ($n5.reset_time | startswith("1970-01-01") | not)
              and $n5.reset_time < $o5.reset_time) then
            1
        else
            0
        end
    ' 2>/dev/null || echo 0)
    if [ "$IS_STALE" = "1" ]; then
        SHOULD_WRITE=0
        CONTENT_CHANGED=0
    fi
fi

if [ "$SHOULD_WRITE" -eq 1 ]; then
    mkdir -p "$CACHE_DIR" 2>/dev/null || true
    TMP_FILE="${CACHE_FILE}.tmp.$$"
    if printf '%s\n' "$NEW_JSON" > "$TMP_FILE" 2>/dev/null; then
        mv -f "$TMP_FILE" "$CACHE_FILE" 2>/dev/null || rm -f "$TMP_FILE" 2>/dev/null
    else
        rm -f "$TMP_FILE" 2>/dev/null
    fi
fi

if [ "$CONTENT_CHANGED" -eq 1 ] && [ "$NOW" -gt 0 ]; then
    mkdir -p "$CACHE_DIR" 2>/dev/null || true
    printf '{"ts":%s,%s\n' "$NOW" "${NEW_JSON#\{}" >> "$HISTORY_FILE" 2>/dev/null || true
fi

# 2) Render compact quota line inside agy TUI
IFS='	' read -r G5P G5S GWP GWS P5P P5S PWP PWS MODEL <<EOF
$META_LINE
EOF

R=$(printf '\033[0m')
DIM=$(printf '\033[90m')
GREEN=$(printf '\033[92m')
YELLOW=$(printf '\033[93m')
RED=$(printf '\033[91m')

pct_color() {
    if [ "$1" -ge 50 ]; then
        printf '%s' "$GREEN"
    elif [ "$1" -ge 20 ]; then
        printf '%s' "$YELLOW"
    else
        printf '%s' "$RED"
    fi
}

fmt_dur() {
    sec="$1"
    if [ "$sec" -ge 86400 ]; then
        d=$((sec / 86400))
        h=$(((sec % 86400) / 3600))
        if [ "$h" -gt 0 ]; then printf '%dd%dh' "$d" "$h"; else printf '%dd' "$d"; fi
    elif [ "$sec" -ge 3600 ]; then
        h=$((sec / 3600))
        m=$(((sec % 3600) / 60))
        if [ "$m" -gt 0 ]; then printf '%dh%dm' "$h" "$m"; else printf '%dh' "$h"; fi
    elif [ "$sec" -ge 60 ]; then
        m=$((sec / 60))
        printf '%dm' "$m"
    elif [ "$sec" -gt 0 ]; then
        printf '<1m'
    fi
}

fmt_item() {
    label="$1"
    pct="$2"
    sec="$3"
    [ "$pct" -ge 0 ] || return 1
    col=$(pct_color "$pct")
    dur=$(fmt_dur "$sec")
    if [ -n "$dur" ]; then
        printf '%s%s %s%d%%%s %s(%s)%s' "$DIM" "$label" "$col" "$pct" "$R" "$DIM" "$dur" "$R"
    else
        printf '%s%s %s%d%%%s' "$DIM" "$label" "$col" "$pct" "$R"
    fi
}

format_group() {
    prefix="$1"
    p5="$2"
    s5="$3"
    pw="$4"
    sw="$5"
    part5=""
    partw=""
    if [ "$p5" -ge 0 ]; then part5=$(fmt_item "5h" "$p5" "$s5"); fi
    if [ "$pw" -ge 0 ]; then partw=$(fmt_item "7d" "$pw" "$sw"); fi
    if [ -n "$part5" ] && [ -n "$partw" ]; then
        printf '%s%s%s %s %s·%s %s' "$DIM" "$prefix" "$R" "$part5" "$DIM" "$R" "$partw"
    elif [ -n "$part5" ]; then
        printf '%s%s%s %s' "$DIM" "$prefix" "$R" "$part5"
    elif [ -n "$partw" ]; then
        printf '%s%s%s %s' "$DIM" "$prefix" "$R" "$partw"
    fi
}

OUT=""
GEM=$(format_group "Gemini" "${G5P:--1}" "${G5S:-0}" "${GWP:--1}" "${GWS:-0}")
if [ -n "$GEM" ]; then
    OUT="$GEM"
fi

SHOW_3P=0
case "$MODEL" in
    *Claude*|*claude*|*GPT*|*gpt*|*Opus*|*Sonnet*) SHOW_3P=1 ;;
esac
if [ "${P5P:--1}" -ge 0 ] && [ "${P5P:--1}" -lt 100 ]; then SHOW_3P=1; fi
if [ "${PWP:--1}" -ge 0 ] && [ "${PWP:--1}" -lt 100 ]; then SHOW_3P=1; fi

if [ "$SHOW_3P" -eq 1 ]; then
    TP=$(format_group "3P" "${P5P:--1}" "${P5S:-0}" "${PWP:--1}" "${PWS:-0}")
    if [ -n "$TP" ]; then
        if [ -n "$OUT" ]; then
            OUT="${OUT} ${DIM}|${R} ${TP}"
        else
            OUT="$TP"
        fi
    fi
fi

if [ -n "$OUT" ]; then
    printf '%s\n' "$OUT"
fi

exit 0
