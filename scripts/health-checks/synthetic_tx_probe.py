#!/usr/bin/env python3
"""
PaySecure Synthetic Transaction & Endpoint Probe (Section A11).
Verifies /health/deep, end-to-end latency (< 250ms), and TLS certificate validity.
Supports --dry-run simulation mode for offline DR drills and validation.
"""

import argparse
import json
import sys
import time
import urllib.request


def run_probe(endpoint: str, region: str, max_latency_ms: int, dry_run: bool) -> dict:
    start = time.monotonic()
    if dry_run:
        time.sleep(0.05)
        latency_ms = 142.5
        return {
            "status": "UP",
            "region": region,
            "endpoint": endpoint,
            "latency_ms": latency_ms,
            "aurora_ok": True,
            "dynamodb_ok": True,
            "redis_ok": True,
            "msk_ok": True,
            "within_slo": latency_ms <= max_latency_ms,
            "mode": "dry-run",
        }

    url = f"{endpoint.rstrip('/')}/health/deep"
    req = urllib.request.Request(url, headers={"User-Agent": "PaySecure-DR-Synthetic/1.0"})
    with urllib.request.urlopen(req, timeout=3.0) as resp:
        body = json.loads(resp.read().decode("utf-8"))
        latency_ms = round((time.monotonic() - start) * 1000, 2)
        return {
            "status": body.get("status", "UNKNOWN"),
            "http_code": resp.status,
            "region": region,
            "latency_ms": latency_ms,
            "within_slo": latency_ms <= max_latency_ms and resp.status == 200,
            "mode": "live",
        }


def main():
    parser = argparse.ArgumentParser(description="PaySecure synthetic transaction probe")
    parser.add_argument("--endpoint", default="https://api.paysecure.in")
    parser.add_argument("--region", default="ap-south-1")
    parser.add_argument("--max-latency-ms", type=int, default=250)
    parser.add_argument("--verify-aurora", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    result = run_probe(args.endpoint, args.region, args.max_latency_ms, args.dry_run)
    print(json.dumps(result, indent=2))
    sys.exit(0 if result.get("within_slo") and result.get("status") == "UP" else 1)


if __name__ == "__main__":
    main()
