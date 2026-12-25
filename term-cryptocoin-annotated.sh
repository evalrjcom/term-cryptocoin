#!/usr/bin/env bash
# Annotated study copy of the current tracker. This file is runnable.
# Data structures: indexed Bash arrays hold one normalized OHLC array per market.
# Each JSON row holds [timestamp, open, high, low, close].
# Sorting N records takes O(N log N); drawing K candles over H rows takes O(H*K).
# Terminal USD candlesticks from Kraken's public spot API.
# L3: Enable nounset to detect missing variables early.
set -u
# L4: Propagate unsuccessful pipeline stages.
set -o pipefail

# L6: Define a reusable help function. printf repeats its format for each argument.
usage() {
    printf '%s\n' 'Usage: bash term-cryptocoin.sh [BTC ETH USDT BNB USDC XRP] [options]' \
        '  --interval MINUTES   1, 5, 15, 30, 60, 240, 1440, 10080, 21600 (default 30)' \
        '  --candles COUNT      1–720 (default 48, limited by terminal width)' \
        '  --watch              Open an interactive dashboard (1–6 select, r refresh, q quit)' \
        '  --refresh SECONDS    Refresh interval, 15–3600 (default 60)' \
        '  --demo               Use deterministic synthetic candles (offline)' \
        '  --no-color           Disable red and green candle colors' \
        '  -h, --help           Show this help'
}

# L17: Centralize invalid argument errors and send diagnostics to stderr.
fail() {
    printf '%s\n' "$*" >&2
    exit 2
}

# L22: Initialize scalar settings and flags.
interval=30
count=48
watch=0
demo=0
refresh=60
color=false
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then
    color=true
fi
# L31: An indexed Bash array stores selected tickers in input order.
coins=()
# L32: Loop over remaining positional arguments. Arithmetic zero is false.
while (( $# )); do
    # L33: Dispatch on positional arguments using shell pattern matching.
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --interval)
            (( $# >= 2 )) || fail '--interval requires a value'
            case "$2" in
                1|5|15|30|60|240|1440|10080|21600) interval=$2 ;;
                *) fail 'Unsupported interval. See --help.' ;;
            esac
            # L41: Discard the processed positional argument.
            shift ;;
        --candles)
            (( $# >= 2 )) || fail '--candles requires a value'
            [[ $2 =~ ^[1-9][0-9]{0,2}$ ]] && (( $2 <= 720 )) ||
                fail '--candles must be between 1 and 720'
            count=$2
            # L47: Discard the processed positional argument.
            shift ;;
        --refresh)
            (( $# >= 2 )) || fail '--refresh requires a value'
            [[ $2 =~ ^[1-9][0-9]{1,3}$ ]] && (( $2 >= 15 && $2 <= 3600 )) ||
                fail '--refresh must be between 15 and 3600 seconds'
            refresh=$2
            # L53: Discard the processed positional argument.
            shift ;;
        --watch) watch=1 ;;
        --demo) demo=1 ;;
        --no-color) color=false ;;
        BTC|ETH|USDT|BNB|USDC|XRP)
            # Keep one chart and one dashboard shortcut per requested symbol.
            if [[ " ${coins[*]-} " != *" $1 "* ]]; then
                coins+=("$1")
            fi ;;
        *) fail "Unknown argument: $1. See --help." ;;
    esac
    # L64: Discard the processed positional argument.
    shift
done

# L67: Live mode needs curl. Demo mode uses jq alone.
if (( ! demo )); then
    command -v curl >/dev/null || fail 'curl is required'
fi
# L70: Check the external dependency before starting.
command -v jq >/dev/null || fail 'jq is required'
if (( watch )) && ! [[ -t 0 && -t 1 ]]; then
    fail '--watch requires an interactive terminal'
fi
if [[ -z ${coins[0]-} ]]; then
    coins=(BTC ETH USDT BNB USDC XRP)
fi
# L77: Register a signal handler for orderly exit or redraw.
trap 'exit 130' INT
# A resize interrupts the timed read so cached candles can be redrawn immediately.
resized=0
# L80: Register a signal handler for orderly exit or redraw.
trap 'resized=1' WINCH
# The no-op subshell lets Bash refresh COLUMNS from the attached terminal.
# L82: Update terminal dimensions after command execution.
shopt -s checkwinsize
glyphs=false
if [[ -t 1 && ${TERM:-dumb} != dumb ]]; then
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
        *UTF-8*|*utf8*) glyphs=true ;;
    esac
fi

# Demo mode exercises the same validation and rendering pipeline as live data.
# L91: Generate deterministic synthetic OHLC data in the provider schema.
demo_response() {
    jq -nc --arg coin "$1" --argjson interval "$interval" '
      ({"BTC":95000,"ETH":3400,"USDT":1,"BNB":680,"USDC":1,"XRP":2.1}[$coin]) as $base
      | (if $coin == "USDT" or $coin == "USDC" then 0.0004 else 0.026 end) as $scale
      | def price($i): $base * (1 + $scale * ($i / 110 + (($i * 0.26 + ($base % 5)) | sin) * 0.45 + (($i * 1.73) | sin) * 0.18));
      {error:[],result:{DEMO:[range(0;120) as $i |
          price($i) as $o | price($i+1) as $c |
          [1760000400 + $i * $interval * 60,
           $o, ([$o,$c]|max) + $base*$scale*0.08,
           ([$o,$c]|min) - $base*$scale*0.07,$c]]}}
    '
}

# L104: Fetch one market and validate the response before caching it.
fetch_candles() {
    # L105: Capture positional inputs as function-local variables.
    local coin=$1 pair response
    # L106: Map the user ticker to an exchange symbol.
    case "$coin" in
        BTC) pair=XBTUSD ;;
        *) pair=${coin}USD ;;
    esac

    # Keep transport failures separate from JSON parsing failures.
    if (( demo )); then
        response=$(demo_response "$coin") || return
    else
        response=$(curl -q --fail --silent --show-error --connect-timeout 5 --max-time 15 \
        --max-filesize 1048576 \
        "https://api.kraken.com/0/public/OHLC?pair=${pair}&interval=${interval}") || return
    fi
    # Bound even responses from older curl builds that do not enforce streaming size limits.
    if (( ${#response} > 1048576 )); then
        printf 'Response exceeds 1 MiB\n' >&2
        return 1
    fi
    # Cache normalized JSON rather than terminal escape sequences or sized charts.
    # L125: Parse exactly one JSON document, emit compact output, and propagate errors.
    jq -ecs '
            # Slurp lets us reject empty input or multiple JSON documents.
            if length != 1 or (.[0] | type) != "object"
            then error("expected one Kraken response object") else .[0] end
            | if (.error | type) != "array" then error("invalid Kraken response")
            elif (.error | length) > 0 then error(.error | join(", "))
            else .result | if type != "object" then error("invalid market result") else . end | del(.last) | to_entries
                | if length != 1 then error("expected one Kraken market")
                  else .[0].value end
            end
            | if type != "array" or length == 0 then error("no candles returned") else . end
            | map(if type != "array" or length < 5 then error("invalid candle row") else . end | .[0:5] | map(tonumber)
                | . as [$t, $o, $h, $l, $c]
                | if length != 5 or any(.[]; isnan or isinfinite)
                    or $t < 0 or $t > 253402300799 or ($t | floor) != $t or $l <= 0 or $l > ([$o, $c] | min)
                    or $h < ([$o, $c] | max) then error("invalid candle") else . end)
            # Sort numeric timestamps, resolve duplicates, and then crop.
            # A duplicate timestamp can contain a revised close. Keep the last received row.
            # L143: Sort numeric timestamps and retain the latest occurrence per timestamp.
            | group_by(.[0]) | map(last)
        ' <<< "$response"
}

# L147: Render the visible slice of normalized candle data.
render_chart() {
    local coin=$1 response=$2
    jq -er --arg coin "$coin" --argjson limit "$limit" --argjson interval "$interval" \
        --argjson color "$color" --argjson glyphs "$glyphs" \
        --argjson height "$height" --argjson demo "$demo" '
            # L152: Linear normalization maps prices to terminal rows, with a flat-range fallback.
            def row($price; $high; $span):
                if $span == 0 then ($height / 2 | floor) else (($high - $price) / $span * ($height - 1) | round) end;
            # Apply direction color to each visible cell so it never spills into the axis.
            # L155: Apply ANSI SGR colors to rising and falling marks.
            def paint($open; $close):
                if ($color | not) or . == "  " or $open == $close then .
                elif $close > $open then "\u001b[32m" + . + "\u001b[0m"
                else "\u001b[31m" + . + "\u001b[0m" end;
            # L159: Choose display precision according to price magnitude.
            def price:
                (if . < 10 then 1e8 elif . < 1000 then 1e4 else 100 end) as $precision
                | if . >= (1 / $precision) and . < 1000000000000
                  then (. * $precision | round / $precision | tostring)
                  else tostring end;
            # L164: Right-align price labels within a fixed-width column.
            def axis:
                # Keep the grid aligned and avoid overflowing when scaling large prices.
                price | if length > 14
                  then if contains("e") then split("e") | .[0][0:7] + "e" + .[1]
                       else .[0:14] | rtrimstr(".") end
                  else . end
                | ("              " + .)[-14:];

            # L172: Take the latest visible candles and compute extrema for the shared scale.
            .[-$limit:] | . as $candles
            | (map(.[2]) | max) as $high
            | (map(.[3]) | min) as $low
            | ($high - $low) as $span
            | last as [$t, $o, $h, $l, $c]
            | " \($coin)/USD   |   \($interval)m candles   |   \($candles | length) shown",
              " Last $\($c | price)   " +
              (if $o == 0 then "Change n/a" else
                (($c / $o - 1) * 10000) as $change |
                if ($change | isnan or isinfinite) then "Change n/a"
                else ($change | round / 100) as $pct |
                    "Candle change " + (if $pct >= 0 then "+" else "" end) + ($pct | tostring) + "%"
                end
              end),
              " Open \($o | price)    High \($h | price)    Low \($l | price)",
              " Candle opened \($t | strftime("%Y-%m-%d %H:%M UTC"))" +
                (if $demo == 1 then "  [sample]" else "  [in progress]" end),
              "",
              # L190: The outer generator emits rows; map emits one cell per candle.
              (range(0; $height) as $y |
                # Leave a column of space between candle bodies.
                ($low + $span * (1 - $y / ($height - 1)) | axis) + " | " +
                ($candles | map(. as [$_, $open, $top, $bottom, $close]
                  | row($open; $high; $span) as $a
                  | row($close; $high; $span) as $b
                  | if $y >= ([$a, $b] | min) and $y <= ([$a, $b] | max) then
                        if $open == $close then "=="
                        elif $glyphs and $color then
                            if $open < $close then "██" else "▓▓" end
                        elif $open < $close then "++" else "--" end
                    elif $y >= row($top; $high; $span) and $y <= row($bottom; $high; $span) then (if $glyphs and $color then "│ " else "| " end)
                    else "  " end | paint($open; $close)) | join(" "))),
              (if $height == 0 then empty else "               +" + ("-" * (($candles | length) * 3)) end),
              (" From " + ($candles[0][0] | strftime("%m-%d %H:%M")) +
               " to " + ($t | strftime("%m-%d %H:%M UTC")))
        ' <<< "$response"
}

# L209: Calculate visible dimensions from the terminal width and height.
chart_limit() {
    local width=${COLUMNS:-80} rows=${LINES:-24}
    [[ $rows =~ ^[1-9][0-9]{0,3}$ ]] || rows=24
    # L212: Arithmetic expansion chooses a height for the selected display mode.
    height=$((watch ? rows - 16 : 10))
    (( height < 4 )) && height=0
    (( height > 26 )) && height=26
    [[ $width =~ ^[1-9][0-9]{0,5}$ ]] || width=80
    # L216: Reserve axis columns and allocate space for each candle.
    limit=$((width > 18 ? (width - 18) / 3 : 1))
    (( limit < 1 )) && limit=1
    (( limit > count )) && limit=$count
    # A very small terminal uses a compact quote view until resized.
    if (( width < 45 )); then height=0; fi
    return 0
}

# Each market has an independent validated data cache and last fetch time.
# L225: Manage independent cache entries and refresh deadlines by market.
refresh_chart() {
    local index=$1 force=${2:-0} response
    local coin=${coins[$index]}
    local attempted=${attempted_at[$index]:--3600}
    # L229: Fetch only when explicitly requested or the configured refresh expires.
    if (( force || SECONDS - attempted >= refresh )); then
        # L230: Command substitution captures output; branch on the exit status.
        if response=$(fetch_candles "$coin" 2>&1); then
            # L231: Save normalized JSON so it can be rendered at another terminal size.
            candles[$index]=$response
            # L232: Use the Bash elapsed-seconds counter to track data age.
            fetched_at[$index]=$SECONDS
            errors[$index]=''
        else
            # Strip control bytes from provider diagnostics before displaying them.
            local LC_ALL=C
            response=${response//[^[:print:]]/ }
            errors[$index]=${response:0:120}
            [[ -n ${errors[$index]} ]] || errors[$index]="Empty transport failure"
        fi
        # Schedule from completion, including slow or failed requests.
        # L242: Schedule retries from completion, including failed requests.
        attempted_at[$index]=$SECONDS
    fi
    section=''
    data_status='Quote unavailable'
    # L246: Use a default expansion for a potentially unset array element.
    if [[ -n ${candles[$index]-} ]]; then
        # L247: Render cached data using the current dimensions.
        if ! section=$(render_chart "$coin" "${candles[$index]}" 2>&1); then
            section="$coin/USD | Unable to render chart"
            data_status="Rendering failed"
            return 1
        fi
        data_status="Updated $((SECONDS - fetched_at[$index]))s ago"
    fi
    # L254: Report failed refresh while retaining and labeling cached data.
    if [[ -n ${errors[$index]-} ]]; then
        # L255: Use a default expansion for a potentially unset array element.
        if [[ -n ${candles[$index]-} ]]; then
            data_status="STALE / last successful fetch $((SECONDS - fetched_at[$index]))s ago"
        else
            data_status="UNAVAILABLE / fetch failed"
        fi
        section="$coin/USD | ${errors[$index]}"$'\n'"${section}"
        return 1
    fi
    return 0
}

# L266: Parallel arrays hold normalized data, timestamps and errors.
candles=()
fetched_at=()
attempted_at=()
errors=()
# L270: One-shot mode processes requested markets and reports aggregate status.
if (( ! watch )); then
    chart_limit
    status=0
    if [[ $glyphs == true && $color == true ]]; then
        printf '█ Rising   ▓ Falling   = Flat\n\n'
    else
        printf 'Up: +   Down: -   Flat: =   Wick: |\n\n'
    fi
    # L278: Expand array indices to preserve cache alignment.
    for i in "${!coins[@]}"; do
        refresh_chart "$i" 1 || status=1
        if (( demo )); then printf " [OFFLINE DEMO]\n"; fi
        printf '%s\n\n' "$section"
    done
    exit "$status"
fi

# Watch one market at a time to fit a typical terminal and reduce API traffic.
selected=0
force=0
# L289: Run the dashboard event loop until quit or EOF.
while :; do
    # L290: A no-op subshell allows Bash to update terminal dimensions.
    (:)
    resized=0
    chart_limit
    # L293: Fetch or reuse the selected market and draw its chart.
    refresh_chart "$selected" "$force"
    force=0
    if [[ ${TERM:-dumb} != dumb ]]; then
        printf '\033[2J\033[H'
    fi
    if [[ $color == true ]]; then printf '\033[1;36m'; fi
    printf ' TERM-CRYPTOCOIN  /  MARKET DASHBOARD'
    if [[ $color == true ]]; then printf '\033[0m'; fi
    if (( demo )); then printf '   [OFFLINE DEMO]\n'; else printf '   [KRAKEN SPOT]\n'; fi
    printf '\n ' 
    # L303: Expand array indices to preserve cache alignment.
    for i in "${!coins[@]}"; do
        if (( i == selected )); then
            if [[ $color == true ]]; then printf '\033[1;30;46m'; fi
            printf '[%d %s]' "$((i + 1))" "${coins[$i]}"
            if [[ $color == true ]]; then printf '\033[0m'; fi
            printf ' '
        else
            printf ' %d %s  ' "$((i + 1))" "${coins[$i]}"
        fi
    done
    printf '\n %s\n\n%s\n\n' "$data_status" "$section"
    if [[ $glyphs == true && $color == true ]]; then
        printf '█ Rising   ▓ Falling   = Flat\n'
    else
        printf '+ rising   - falling   = flat   | wick\n'
    fi
    printf ' 1-%d select | R refresh | Q quit | %ss auto\n' "${#coins[@]}" "$refresh"
    # L320: Calculate a deadline without resetting the elapsed clock.
    deadline=$((attempted_at[$selected] + refresh))
    # L321: Wait for keyboard commands or the next refresh.
    while (( SECONDS < deadline )); do
        key=
        # Bash may defer WINCH until read finishes. Poll once per second,
        # without requesting the API, so resizing works on those terminals too.
        # L325: Read a single silent raw character, with a timeout.
        IFS= read -rsn1 -t 1 key
        read_status=$?
        # L327: Redraw for a resize without forcing a network request.
        if (( resized )); then break; fi
        (( read_status > 128 )) && continue
        (( read_status != 0 )) && exit 0
        # L330: Map keyboard input to navigation, refresh and quit.
        case "$key" in
            q|Q) exit 0 ;;
            r|R) force=1; break ;;
            [1-6])
                if (( key <= ${#coins[@]} )); then
                    selected=$((key - 1))
                    break
                fi ;;
        esac
    done
done
