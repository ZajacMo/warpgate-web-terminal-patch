#!/usr/bin/env python3
"""Decode the /wg-trace chunks captured in the router's nginx log.

Usage:  python decode_trace.py            # read from the router and print
        python decode_trace.py file.txt   # decode a saved log dump
"""
import re
import sys
import urllib.parse

LOG = "/tmp/wg-trace.log"


def fetch():
    import subprocess
    out = subprocess.run(
        ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15",
         "router", "logread 2>/dev/null | grep wg-trace"],
        capture_output=True, text=True, timeout=60)
    return out.stdout


def decode(text):
    chunks = {}
    for m in re.finditer(r"wg-trace\?i=(\d+)&d=([^\s]+)", text):
        idx = int(m.group(1))
        chunks[idx] = urllib.parse.unquote(m.group(2))
    if not chunks:
        return []
    payload = "".join(chunks[i] for i in sorted(chunks))
    import json
    try:
        return json.loads(payload)
    except Exception as e:
        return [{"parse_error": str(e), "raw": payload[:2000]}]


def main():
    text = open(sys.argv[1], encoding="utf-8", errors="replace").read() if len(sys.argv) > 1 else fetch()
    events = decode(text)
    if not events:
        print("no trace events found")
        return
    base = events[0].get("t", 0)
    for e in events:
        if "parse_error" in e:
            print(e)
            return
        print(f"+{e.get('t', 0) - base:>6}ms  {e.get('k', ''):<17} {e.get('d', ''):<40} "
              f"ta.value={e.get('v', '')!r} len={e.get('vl', -1)}")


if __name__ == "__main__":
    main()
