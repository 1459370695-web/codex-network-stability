#!/usr/bin/env python3
"""Read-only Codex log metrics for a time window; prints only counters, never bodies."""
import argparse
import datetime
import json
import os
import sqlite3


def parse_time(value):
    if not value:
        return None
    dt = datetime.datetime.fromisoformat(value)
    return dt.timestamp()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--db", default="~/.codex/logs_2.sqlite")
    ap.add_argument("--since", help="ISO local time, e.g. '2026-12-20 21:26:52'")
    ap.add_argument("--until", help="ISO local time; default now")
    ap.add_argument("--last-minutes", type=float, default=30)
    args = ap.parse_args()

    now = datetime.datetime.now().timestamp()
    until = parse_time(args.until) or now
    since = parse_time(args.since)
    if since is None:
        since = until - args.last_minutes * 60

    path = os.path.expanduser(args.db)
    con = sqlite3.connect("file:" + path + "?mode=ro", uri=True)
    rows = con.execute(
        "select ts,target,level,feedback_log_body from logs where ts>=? and ts<=?",
        (since, until),
    ).fetchall()
    con.close()

    def n(target, needle):
        return sum(1 for _, t, _, b in rows if t == target and b and needle in b)

    out = {
        "db": path,
        "since": datetime.datetime.fromtimestamp(since).isoformat(timespec="seconds"),
        "until": datetime.datetime.fromtimestamp(until).isoformat(timespec="seconds"),
        "rows": len(rows),
        "post_sampling_completed": n("codex_core::session::turn", "post sampling token usage"),
        "responses_retry_all": sum(1 for _, t, _, _ in rows if t == "codex_core::responses_retry"),
        "responses_retry_phrase": n("codex_core::responses_retry", "retrying response stream"),
        "http_fallbacks": n("codex_core::client", "falling back to HTTP"),
        "ws_success": n("codex_api::endpoint::responses_websocket", "successfully connected to Responses WebSocket"),
        "ws_failures": n("codex_api::endpoint::responses_websocket", "failed to connect to Responses WebSocket"),
        "http_responses_ok": sum(
            1 for _, t, _, b in rows
            if t == "codex_http_client::client" and b
            and "Request completed" in b and "/backend-api/codex/responses" in b
        ),
        "http_responses_failed": sum(
            1 for _, t, _, b in rows
            if t == "codex_http_client::client" and b
            and "Request failed" in b and "/backend-api/codex/responses" in b
        ),
    }
    print(json.dumps(out, ensure_ascii=False, indent=2))
    print(
        "NOTE: Codex logs rotate. Take repeated snapshots and do not subtract "
        "decreases as if they were performance gains.",
        file=__import__("sys").stderr,
    )


if __name__ == "__main__":
    main()
