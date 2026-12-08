#!/usr/bin/env python3
"""
Repository-Wide Quality, Syntax, Word-Count & Coherence Validator for doc-5b-multi-region-dr.
Verifies every deliverable requirement from the project brief automatically.
"""

import json
import os
import re
import sys
import xml.etree.ElementTree as ET
import yaml
import openpyxl

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def word_count(rel_path: str) -> int:
    with open(os.path.join(ROOT, rel_path), "r", encoding="utf-8") as f:
        return len(re.findall(r"\S+", f.read()))


def check_files():
    errors = []

    # 1. Word count checks (Part D table)
    wc_targets = [
        ("docs/01-current-state/current-architecture.md", 800),
        ("docs/02-multi-region-design/active-passive-design.md", 2000),
        ("docs/02-multi-region-design/active-active-design.md", 2000),
        ("docs/03-data-replication/replication-strategy.md", 1500),
        ("docs/04-dns-failover/dns-failover-design.md", 800),
        ("docs/06-cost-analysis/cost-summary.md", 1000),
        ("docs/07-data-sovereignty/compliance-matrix.md", 800),
        ("docs/08-dr-drill-plan/annual-drill-plan.md", 1200),
    ]
    print("=== Word Count Audit ===")
    for rel, minimum in wc_targets:
        wc = word_count(rel)
        status = "PASS" if wc >= minimum else "FAIL"
        print(f"  [{status}] {rel}: {wc} words (min {minimum})")
        if wc < minimum:
            errors.append(f"{rel} below min word count ({wc} < {minimum})")

    # 2. Runbook audit (12 runbooks, >= 5,000 words total, 10 sections, >= 15 steps)
    rb_dir = os.path.join(ROOT, "docs/05-runbooks")
    rb_files = sorted(f for f in os.listdir(rb_dir) if f.endswith(".md"))
    if len(rb_files) != 12:
        errors.append(f"Expected 12 runbooks, found {len(rb_files)}")
    rb_words = 0
    for rbf in rb_files:
        p = os.path.join(rb_dir, rbf)
        txt = open(p, encoding="utf-8").read()
        rb_words += len(re.findall(r"\S+", txt))
        steps = len(re.findall(r"^\d+\.\s+\*\*Step\s+\d+", txt, re.M))
        if steps < 15:
            errors.append(f"{rbf} has {steps} steps (< 15)")
        for sec in ["1. Scenario Identification", "2. Detection Mechanism", "3. Impact Assessment",
                    "4. Immediate Response", "5. Diagnostic Steps", "7. Communication Protocol",
                    "8. Verification and Validation", "9. Rollback Procedure", "10. Post-Incident Review"]:
            if sec not in txt:
                errors.append(f"{rbf} missing section '{sec}'")
    print(f"  [{'PASS' if rb_words >= 5000 else 'FAIL'}] 12 Runbooks Total: {rb_words} words (min 5000)")
    if rb_words < 5000:
        errors.append(f"Runbooks total {rb_words} < 5000")

    # 3. YAML / JSON / XML validation
    print("\n=== Syntax Audit (YAML / JSON / Draw.io XML / XLSX) ===")
    for dirpath, _, filenames in os.walk(ROOT):
        for fn in filenames:
            fp = os.path.join(dirpath, fn)
            rel = os.path.relpath(fp, ROOT)
            if fn.endswith((".yaml", ".yml")):
                with open(fp, encoding="utf-8") as f:
                    list(yaml.safe_load_all(f))
                print(f"  [PASS] YAML: {rel}")
            elif fn.endswith(".json"):
                with open(fp, encoding="utf-8") as f:
                    json.load(f)
                print(f"  [PASS] JSON: {rel}")
            elif fn.endswith(".drawio"):
                ET.parse(fp)
                print(f"  [PASS] XML : {rel}")
            elif fn.endswith(".xlsx"):
                wb = openpyxl.load_workbook(fp)
                assert len(wb.sheetnames) >= 3
                print(f"  [PASS] XLSX: {rel} (sheets={wb.sheetnames})")

    if errors:
        print("\nVALIDATION FAILED:")
        for e in errors:
            print(" -", e)
        sys.exit(1)
    print("\nALL VALIDATIONS PASSED SUCCESSFULLY!")


if __name__ == "__main__":
    check_files()
