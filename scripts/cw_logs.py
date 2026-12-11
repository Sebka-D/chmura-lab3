"""Wpisy CloudWatch Logs obu funkcji dla podanych requestId, posortowane po czasie.
Użycie:  python scripts/cw_logs.py [--with-get] <requestId> [<requestId> ...]   (domyślnie bez wpisów odczytu GET)
Zmienne: ENDPOINT (domyślnie LocalStack; pusty = AWS), REGION.
"""
import datetime
import json
import os
import subprocess
import sys

ENDPOINT = os.environ.get("ENDPOINT", "http://localhost:4566")
REGION = os.environ.get("REGION", "eu-central-1")
GROUPS = ["/aws/lambda/chmura-sd-api", "/aws/lambda/chmura-sd-worker"]


def events(group):
    cmd = ["aws", "--region", REGION, "logs", "filter-log-events", "--log-group-name", group, "--output", "json"]
    if ENDPOINT:
        cmd[1:1] = ["--endpoint-url", ENDPOINT]
    env = dict(os.environ)
    if ENDPOINT:  # LocalStack przyjmuje dowolne klucze testowe
        env.setdefault("AWS_ACCESS_KEY_ID", "test")
        env.setdefault("AWS_SECRET_ACCESS_KEY", "test")
    out = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", env=env)
    if out.returncode != 0:
        print(f"[błąd odczytu {group}: {out.stderr.strip()}]", file=sys.stderr)
        return []
    return json.loads(out.stdout).get("events", [])


def main(ids, with_get=False):
    rows = []
    for group in GROUPS:
        for e in events(group):  # w obrębie grupy wpisy są już w kolejności zapisu
            msg = e["message"].strip()
            if any(i in msg for i in ids) and (with_get or '"stage": "GET"' not in msg):
                rows.append((e["timestamp"], group.split("/")[-1], msg))
    rows.sort(key=lambda r: r[0])  # sortowanie stabilne: przy równym czasie zostaje kolejność zapisu
    for ts, fn, msg in rows:
        t = datetime.datetime.fromtimestamp(ts / 1000).strftime("%H:%M:%S")
        print(f"{t} {fn:16} {msg}")


if __name__ == "__main__":
    args = sys.argv[1:]
    main([a for a in args if a != "--with-get"], with_get="--with-get" in args)
