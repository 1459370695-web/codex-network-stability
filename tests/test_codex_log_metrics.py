"""Tests for the read-only Codex log metric script."""
import datetime
import json
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "skills" / "codex-network-stability" / "scripts" / "codex_log_metrics.py"


class CodexLogMetricsTests(unittest.TestCase):
    def test_counts_window_and_does_not_print_body(self):
        with tempfile.TemporaryDirectory() as td:
            db = Path(td) / "logs.sqlite"
            con = sqlite3.connect(db)
            con.execute(
                "create table logs(id integer primary key, ts integer, target text, "
                "level text, feedback_log_body text)"
            )
            t = datetime.datetime(2026, 12, 20, 12, 0, 0).timestamp()
            event = t + 5
            rows = [
                (event, "codex_core::session::turn", "DEBUG", "post sampling token usage DO_NOT_PRINT_ME"),
                (event, "codex_core::session::turn", "DEBUG", "post sampling token usage"),
                (event, "codex_core::responses_retry", "INFO", "retrying response stream DO_NOT_PRINT_ME"),
                (event, "codex_core::client", "INFO", "falling back to HTTP reason=request_timeout"),
                (event, "codex_api::endpoint::responses_websocket", "INFO", "successfully connected to Responses WebSocket status=101"),
                (event, "codex_api::endpoint::responses_websocket", "INFO", "failed to connect to Responses WebSocket stage=Unknown"),
                (event, "codex_http_client::client", "DEBUG", "Request completed method=POST url=https://chatgpt.com/backend-api/codex/responses status=200 OK"),
                (event, "codex_http_client::client", "DEBUG", "Request failed method=POST url=https://chatgpt.com/backend-api/codex/responses error=x"),
                (event, "codex_http_client::client", "DEBUG", "unrelated row"),
                (t - 1000, "codex_core::session::turn", "DEBUG", "post sampling token usage outside window"),
            ]
            con.executemany("insert into logs(ts,target,level,feedback_log_body) values(?,?,?,?)", rows)
            con.commit()
            con.close()

            since = datetime.datetime.fromtimestamp(t - 1).isoformat(timespec="seconds")
            until = datetime.datetime.fromtimestamp(event).isoformat(timespec="seconds")
            p = subprocess.run(
                [sys.executable, str(SCRIPT), "--db", str(db), "--since", since, "--until", until],
                check=True, capture_output=True, text=True,
            )
            out = json.loads(p.stdout)
            self.assertEqual(out["post_sampling_completed"], 2)
            self.assertEqual(out["responses_retry_all"], 1)
            self.assertEqual(out["responses_retry_phrase"], 1)
            self.assertEqual(out["http_fallbacks"], 1)
            self.assertEqual(out["ws_success"], 1)
            self.assertEqual(out["ws_failures"], 1)
            self.assertEqual(out["http_responses_ok"], 1)
            self.assertEqual(out["http_responses_failed"], 1)
            self.assertNotIn("DO_NOT_PRINT_ME", p.stdout)


if __name__ == "__main__":
    unittest.main()
