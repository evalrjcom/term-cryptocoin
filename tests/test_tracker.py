"""Offline regression tests for both trackers, including real PTY navigation."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import term_cryptocoin as python_tracker


def run_tracker(*args, fixture=None, columns="100"):
    command = ["bash", str(ROOT / "term-cryptocoin.sh"), *args]
    env = dict(os.environ, COLUMNS=columns, TERM="xterm", NO_COLOR="1")
    if fixture is not None:
        env["FIXTURE"] = fixture
        command = [
            "bash", "-c", 'curl() { printf "%s" "$FIXTURE"; }; '
            'export -f curl; exec bash "$@"', "fixture",
            str(ROOT / "term-cryptocoin.sh"), *args,
        ]
    return subprocess.run(command, env=env, text=True, capture_output=True, timeout=10)


def fixture(rows):
    return json.dumps({"error": [], "result": {"XXBTZUSD": rows, "last": 20}})


class TrackerTests(unittest.TestCase):
    def test_demo_all_markets(self):
        result = run_tracker("--demo", "--no-color")
        self.assertEqual(result.returncode, 0, result.stderr)
        for coin in python_tracker.COINS:
            self.assertIn(f"{coin}/USD", result.stdout)
        self.assertEqual(result.stdout.count("OFFLINE DEMO"), 6)
        self.assertNotIn("\x1b", result.stdout)

    def test_invalid_arguments(self):
        for args in [("--candles", "0"), ("--refresh", "14"), ("DOGE",)]:
            self.assertEqual(run_tracker("--demo", *args).returncode, 2)

    def test_bad_responses(self):
        for data in ("", "{} {}", '{"error":["bad\\u001b[31m"]}',
                     fixture([[1, 2, 1, 0, 2]]), fixture([{"0": 1}])):
            result = run_tracker("BTC", fixture=data)
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertNotIn("\x1b", result.stdout)

    def test_corrected_duplicate_timestamp(self):
        result = run_tracker("BTC", fixture=fixture([
            ["20", 10, 15, 9, 11], ["2", 9, 11, 8, 10],
            ["20", 10, 15, 9, 14],
        ]))
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("Last $14", result.stdout)
        self.assertIn("2 shown", result.stdout)

    def test_flat_candle_and_compact_layout(self):
        data = fixture([[20, 1, 1, 1, 1]])
        self.assertIn("==", run_tracker("BTC", fixture=data).stdout)
        result = run_tracker("BTC", fixture=data, columns="35")
        self.assertEqual(result.returncode, 0)
        self.assertIn("Last $1", result.stdout)
        self.assertNotIn("==", result.stdout)

    def test_python_validation(self):
        for timestamp in (-1, 10**400, 253402300800000):
            with self.assertRaises(ValueError):
                python_tracker.parse_candles([[timestamp, 1, 2, 1, 2]])
        candles = python_tracker.parse_candles([[1000, 1, 1, 1, 1]])
        self.assertIn("=", python_tracker.draw_chart("USDC", 1, candles, 80, False))

    @unittest.skipUnless(os.name == "posix", "PTY is POSIX-specific")
    def test_watch_cache_and_selection(self):
        import fcntl
        import pty
        import select
        import signal
        import struct
        import termios
        import time

        with tempfile.TemporaryDirectory() as directory:
            log = str(Path(directory) / "calls")
            pid, fd = pty.fork()
            if pid == 0:
                fcntl.ioctl(1, termios.TIOCSWINSZ, struct.pack("HHHH", 34, 100, 0, 0))
                env = dict(os.environ, TERM="xterm", LC_ALL="C.UTF-8",
                           FIXTURE=fixture([[10, 10, 14, 9, 13], [20, 13, 14, 9, 10]]),
                           LOG=log, FAIL=str(Path(directory) / "fail"))
                env.pop("NO_COLOR", None)
                os.execvpe("bash", [
                    "bash", "-c", 'curl() { printf "fetch\\n" >> "$LOG"; if [[ -f $FAIL ]]; then printf "transport failed" >&2; return 22; fi; printf "%s" "$FIXTURE"; }; '
                    'export -f curl; exec bash "$@"', "fixture",
                    str(ROOT / "term-cryptocoin.sh"), "BTC", "ETH", "--watch",
                ], env)
            waited = False
            try:
                def read_frame():
                    output = b""
                    deadline = time.monotonic() + 5
                    while b"60s auto" not in output and time.monotonic() < deadline:
                        if select.select([fd], [], [], 0.1)[0]:
                            output += os.read(fd, 65536)
                    self.assertIn(b"60s auto", output)
                    return output

                first = read_frame()
                self.assertIn(b"BTC/USD", first)
                self.assertIn(b"\x1b[32m", first)
                self.assertIn(b"\x1b[31m", first)
                os.write(fd, b"2")
                self.assertIn(b"ETH/USD", read_frame())
                os.write(fd, b"1")
                self.assertIn(b"BTC/USD", read_frame())
                self.assertEqual(Path(log).read_text().splitlines(), ["fetch", "fetch"])
                # A resize re-renders cached candles without a request.
                fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 20, 40, 0, 0))
                os.kill(pid, signal.SIGWINCH)
                self.assertIn(b"BTC/USD", read_frame())
                self.assertEqual(Path(log).read_text().splitlines(), ["fetch", "fetch"])
                Path(directory, "fail").touch()
                os.write(fd, b"r")
                stale = read_frame()
                self.assertIn(b"BTC/USD", stale)
                self.assertIn(b"STALE", stale)
                self.assertIn(b"Last $10", stale)
                self.assertEqual(Path(log).read_text().splitlines(), ["fetch"] * 3)
                os.write(fd, b"q")
                self.assertEqual(os.waitpid(pid, 0)[1], 0)
                waited = True
            finally:
                if not waited:
                    os.kill(pid, 9)
                    os.waitpid(pid, 0)
                os.close(fd)


if __name__ == "__main__":
    unittest.main()
