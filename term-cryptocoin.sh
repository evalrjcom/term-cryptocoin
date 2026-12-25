#!/usr/bin/env bash
# Terminal USD candlesticks from Kraken's public spot API.
set -u
set -o pipefail

usage() {
    printf '%s\n' 'Usage: bash term-cryptocoin.sh [BTC ETH USDT BNB USDC XRP] [options]' \
        '  --interval MINUTES   1, 5, 15, 30, 60, 240, 1440, 10080, 21600 (default 30)' \
        '  --candles COUNT      1–720 (default 48, limited by terminal width)' \
        '  --watch              Open an interactive dashboard (1–6 select, r refresh, q quit)' \
        '  --demo               Use deterministic synthetic candles (offline)' \
        '  --no-color           Disable red and green candle colors' \
        '  -h, --help           Show this help'
}

fail() {
    printf '%s\n' "$*" >&2
    exit 2
}

interval=30
count=48
watch=0
demo=0
color=false
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then
    color=true
fi
coins=()
while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --interval)
            (( $# >= 2 )) || fail '--interval requires a value'
            case "$2" in
                1|5|15|30|60|240|1440|10080|21600) interval=$2 ;;
                *) fail 'Unsupported interval. See --help.' ;;
            esac
            shift ;;
        --candles)
            (( $# >= 2 )) || fail '--candles requires a value'
            [[ $2 =~ ^[1-9][0-9]{0,2}$ ]] && (( $2 <= 720 )) ||
                fail '--candles must be between 1 and 720'
            count=$2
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
    shift
done

if (( ! demo )); then
    command -v curl >/dev/null || fail 'curl is required'
fi
command -v jq >/dev/null || fail 'jq is required'
if (( watch )) && ! [[ -t 0 && -t 1 ]]; then
    fail '--watch requires an interactive terminal'
fi
if [[ -z ${coins[0]-} ]]; then
    coins=(BTC ETH USDT BNB USDC XRP)
fi
trap 'exit 130' INT
# The no-op subshell lets Bash refresh COLUMNS from the attached terminal.
shopt -s checkwinsize
glyphs=false
if [[ -t 1 && ${TERM:-dumb} != dumb ]]; then
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
        *UTF-8*|*utf8*) glyphs=true ;;
    esac
fi

# Demo mode exercises the same validation and rendering pipeline as live data.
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

fetch_chart() {
    local coin=$1 limit=$2 pair response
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
    jq -ers --arg coin "$coin" --argjson limit "$limit" --argjson interval "$interval" \
            --argjson color "$color" --argjson glyphs "$glyphs" \
            --argjson height "$height" --argjson demo "$demo" '
            def row($price; $high; $span):
                if $span == 0 then ($height / 2 | floor) else (($high - $price) / $span * ($height - 1) | round) end;
            # Apply direction color to each visible cell so it never spills into the axis.
            def paint($open; $close):
                if ($color | not) or . == "  " or $open == $close then .
                elif $close > $open then "\u001b[32m" + . + "\u001b[0m"
                else "\u001b[31m" + . + "\u001b[0m" end;
            def price:
                (if $coin == "USDT" or $coin == "USDC" or $coin == "XRP"
                 then 1e6 else 100 end) as $precision
                | if . >= (1 / $precision) and . < 1000000000000
                  then (. * $precision | round / $precision | tostring)
                  else tostring end;
            def axis:
                # Keep the grid aligned and avoid overflowing when scaling large prices.
                price | if length > 14
                  then if contains("e") then split("e") | .[0][0:7] + "e" + .[1]
                       else .[0:14] | rtrimstr(".") end
                  else . end
                | ("              " + .)[-14:];

            # Slurp lets us reject empty input or multiple JSON documents.
            if length != 1 or (.[0] | type) != "object"
            then error("expected one Kraken response object") else .[0] end
            | if (.error | type) != "array" then error("invalid Kraken response")
            elif (.error | length) > 0 then error(.error | join(", "))
            else .result | del(.last) | to_entries
                | if length != 1 then error("expected one Kraken market")
                  else .[0].value end
            end
            | if type != "array" or length == 0 then error("no candles returned") else . end
            | map(.[0:5] | map(tonumber)
                | . as [$t, $o, $h, $l, $c]
                | if length != 5 or any(.[]; isnan or isinfinite)
                    or $t < 0 or $t > 253402300799 or ($t | floor) != $t or $l < 0 or $l > ([$o, $c] | min)
                    or $h < ([$o, $c] | max) then error("invalid candle") else . end)
            # Sort numeric timestamps, resolve duplicates, and then crop.
            | unique_by(.[0]) | .[-$limit:]
            | . as $candles
            | (map(.[2]) | max) as $high
            | (map(.[3]) | min) as $low
            | ($high - $low) as $span
            | last as [$t, $o, $h, $l, $c]
            | " \($coin)/USD   |   \($interval)m candles   |   \($candles | length) shown",
              " Last $\($c | price)   " +
              (if $o == 0 then "Change n/a" else
                (($c / $o - 1) * 10000 | round / 100) as $pct |
                "Candle change " + (if $pct >= 0 then "+" else "" end) + ($pct | tostring) + "%"
              end),
              " Open \($o | price)    High \($h | price)    Low \($l | price)",
              " Candle opened \($t | strftime("%Y-%m-%d %H:%M UTC"))" +
                (if $demo == 1 then "  [sample]" else "  [in progress]" end),
              "",
              (range(0; $height) as $y |
                ($high - $span * ($y / ($height - 1)) | axis) + " | " +
                ($candles | map(. as [$_, $open, $top, $bottom, $close]
                  | row($open; $high; $span) as $a
                  | row($close; $high; $span) as $b
                  | if $y >= ([$a, $b] | min) and $y <= ([$a, $b] | max) then
                        if $open == $close then "=="
                        elif $glyphs and $color then
                            if $open < $close then "██" else "▓▓" end
                        elif $open < $close then "++" else "--" end
                    elif $y >= row($top; $high; $span) and $y <= row($bottom; $high; $span) then (if $glyphs and $color then "│ " else "| " end)
                    else "  " end | paint($open; $close)) | join(""))),
              ("               +" + ("-" * (($candles | length) * 2 + 1))),
              ("                 " + ($candles[0][0] | strftime("%m-%d %H:%M")) +
               "  to  " + ($t | strftime("%m-%d %H:%M UTC")))
        ' <<< "$response"
}

chart_limit() {
    local width=${COLUMNS:-80} rows=${LINES:-24}
    [[ $rows =~ ^[1-9][0-9]{0,3}$ ]] || rows=24
    height=$((watch ? rows - 15 : 10))
    (( height < 4 )) && height=4
    (( height > 26 )) && height=26
    [[ $width =~ ^[1-9][0-9]{0,5}$ ]] || width=80
    limit=$((width > 18 ? (width - 18) / 2 : 1))
    (( limit < 1 )) && limit=1
    (( limit > count )) && limit=$count
}

refresh_chart() {
    local index=$1 chart
    local coin=${coins[$index]}
    if chart=$(fetch_chart "$coin" "$limit" 2>&1); then
        charts[$index]=$chart
        section=$chart
        return 0
    fi

    # Provider diagnostics are untrusted text. Remove terminal control bytes.
    local LC_ALL=C
    chart=${chart//[^[:print:]]/ }
    section="$coin/USD  |  Data unavailable: ${chart:0:180}"
    if [[ -n ${charts[$index]-} ]]; then
        section+=$'\nShowing last successful fetch\n'"${charts[$index]}"
    fi
    return 1
}

charts=()
if (( ! watch )); then
    chart_limit
    status=0
    if [[ $glyphs == true && $color == true ]]; then
        printf '█ Rising   ▓ Falling   = Flat\n\n'
    else
        printf 'Up: +   Down: -   Flat: =   Wick: |\n\n'
    fi
    for i in "${!coins[@]}"; do
        refresh_chart "$i" || status=1
        printf '%s\n\n' "$section"
    done
    exit "$status"
fi

# Watch one market at a time to fit a typical terminal and reduce API traffic.
selected=0
while :; do
    (:)
    chart_limit
    refresh_chart "$selected"
    if [[ ${TERM:-dumb} != dumb ]]; then
        printf '\033[2J\033[H'
    fi
    if [[ $color == true ]]; then printf '\033[1;36m'; fi
    printf ' TERM-CRYPTOCOIN  /  MARKET DASHBOARD'
    if [[ $color == true ]]; then printf '\033[0m'; fi
    if (( demo )); then printf '   [OFFLINE DEMO]\n'; else printf '   [KRAKEN SPOT]\n'; fi
    printf '\n ' 
    for i in "${!coins[@]}"; do
        if (( i == selected )); then
            if [[ $color == true ]]; then printf '\033[1;30;46m'; fi
            printf ' %d %s '  "$((i + 1))" "${coins[$i]}"
            if [[ $color == true ]]; then printf '\033[0m'; fi
            printf ' '
        else
            printf ' %d %s  ' "$((i + 1))" "${coins[$i]}"
        fi
    done
    printf '\n\n%s\n\n' "$section"
    if [[ $glyphs == true && $color == true ]]; then
        printf '█ Rising   ▓ Falling   = Flat\n'
    else
        printf '+ rising   - falling   = flat   | wick\n'
    fi
    printf ' 1–%d Select   R Refresh   Q Quit   Auto-refresh 60s\n' "${#coins[@]}"
    SECONDS=0
    while (( SECONDS < 60 )); do
        key=
        IFS= read -rsn1 -t "$((60 - SECONDS))" key
        read_status=$?
        # A timeout starts the next refresh. EOF ends the session.
        (( read_status > 128 )) && break
        (( read_status != 0 )) && exit 0
        case "$key" in
            q|Q) exit 0 ;;
            r|R) break ;;
            [1-6])
                if (( key <= ${#coins[@]} )); then
                    selected=$((key - 1))
                    break
                fi ;;
        esac
    done
done
