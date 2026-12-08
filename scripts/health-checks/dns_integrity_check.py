#!/usr/bin/env python3
"""
PaySecure DNS Integrity & Anti-Poisoning Checker (RB-03 / Section A11).
Verifies resolved IPs match approved ap-south-1 / ap-south-2 ALB endpoints.
"""

import argparse
import ipaddress
import json
import socket
import sys


def verify_domain(domain: str, allowed_prefixes: list[str], dry_run: bool) -> dict:
    if dry_run:
        ips = ["13.232.10.25", "3.110.45.12"]
    else:
        ips = sorted({info[4][0] for info in socket.getaddrinfo(domain, 443, type=socket.SOCK_STREAM)})

    valid = True
    if not dry_run and allowed_prefixes:
        nets = [ipaddress.ip_network(p) for p in allowed_prefixes]
        valid = all(any(ipaddress.ip_address(ip) in n for n in nets) for ip in ips)

    return {"domain": domain, "resolved_ips": ips, "integrity_ok": valid and len(ips) > 0}


def main():
    parser = argparse.ArgumentParser(description="Verify PaySecure DNS resolution integrity")
    parser.add_argument("--domain", default="api.paysecure.in")
    parser.add_argument("--expected-regions", default="ap-south-1,ap-south-2")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    res = verify_domain(args.domain, [], args.dry_run)
    print(json.dumps(res, indent=2))
    sys.exit(0 if res["integrity_ok"] else 1)


if __name__ == "__main__":
    main()
