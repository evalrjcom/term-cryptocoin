# term-cryptocoin

Terminal USD candlestick charts for **BTC, ETH, USDT, BNB, USDC, and XRP**. The Bash tracker uses `curl` and `jq` with Kraken's free public spot API. It requires no API key or account.

```sh
git clone https://github.com/evalrjcom/term-cryptocoin.git
cd term-cryptocoin
bash term-cryptocoin.sh
bash term-cryptocoin.sh BTC ETH XRP --interval 60 --candles 24 --watch
```

Run from Bash with `curl` and `jq` on your PATH. On Windows, use Git Bash or WSL with those tools installed.

- Omit symbols to chart all six. The defaults are 30-minute candles and up to 48 candles per chart.
- Use `--interval` for candle duration in minutes and `--candles` for the maximum number of candles to show. Run `bash term-cryptocoin.sh --help` for all choices. The dashboard reads terminal width on refresh. One-shot output uses `COLUMNS` if set and assumes 80 columns otherwise.
- Use `--watch` for a single-chart dashboard. Press a displayed number to switch coins, **r** to refresh, or **q** to exit. The selected market refreshes automatically every 60 seconds (configure with `--refresh 15` through `--refresh 3600`). Switching back to a recently fetched market reuses its validated candle data. Resize and redraw operations use that data instead of a previously rendered chart. If a refresh fails, the dashboard labels the data stale and displays its age when available.
- Color-capable UTF-8 terminals use distinct filled glyphs for rising and falling bodies and thin wicks. Plain output uses `+` for rising, `-` for falling, `=` for flat, and `|` for wicks. On color terminals, rising bodies and wicks are green, falling ones red, and flat ones neutral. Use `--no-color` or set `NO_COLOR=1` for plain text. The chart includes Kraken's current, in-progress candle and shows its UTC opening time and OHLC values.

Data source: [Kraken public OHLC API](https://docs.kraken.com/api-reference/market-data/get-ohlc-data).

## Bash scripting lab

[Build the tracker step by step](LAB.md) using an offline fixture, then try the live API.

The [annotated study copy](term-cryptocoin-annotated.sh) explains the current tracker data structures, algorithms, and Bash statements.

## Offline dashboard

Run `bash term-cryptocoin.sh --watch --demo` to explore the interface using deterministic synthetic OHLC data. The header explicitly marks demo mode. Number keys select all six markets, R refreshes the selected market, and Q exits. Candles have visible gaps between bodies, a time axis and a price scale, and height adapts to the terminal. Very narrow terminals use a compact quote view. The latest candle change is calculated from its open and close.

## Python tracker

The original CoinGecko tracker is available with `python3 term_cryptocoin.py --help`. It uses Python 3.9+ and accepts an optional CoinGecko Demo API key in `COINGECKO_DEMO_API_KEY`.

## Regression tests

Run `python3 -m unittest discover -s tests -v` (Python is needed only for tests and the optional Python tracker). The offline suite covers input validation, duplicates, flat markets, all demo tickers, terminal selection, cached redraws, refresh failure and stale data.
