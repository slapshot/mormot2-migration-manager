#!/usr/bin/env python3
"""Static source/link checks and native-result completeness checks."""
from pathlib import Path
import re
import subprocess
import sys
import urllib.parse

ROOT = Path(__file__).resolve().parents[1]

# Per-method counts from the qualified, unfiltered mORMot2 run (MM-02).
# Update these expectations alongside intentional native coverage changes.
NATIVE_CASES = (
    ("Migration manager tests", (
        ("Upgrade and retry", 11),
        ("Typed inspection", 23),
        ("Atomic failure", 6),
        ("Reject definition drift", 4),
        ("Reject unsupported version", 6),
        ("Reject wrong family", 4),
        ("Reject registry errors", 4),
        ("Baseline at current", 9),
    )),
    ("Migration contract tests", (
        ("Sql failure", 9),
        ("Unique failure", 9),
        ("Deferred foreign key failure", 9),
        ("Reject connection policy", 9),
        ("Reject sealed registry", 3),
        ("Reject ledger gap and objects", 3),
        ("Backend boundary", 9),
        ("Instance fault isolation", 6),
    )),
)


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def native_log(path):
    log = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", path.read_text(errors="replace"))
    success = "! All tests passed successfully."
    records = []
    for line in log.splitlines():
        line = line.strip()
        if line.startswith(("- ", "Total failed:")):
            records.append(line.partition("  ")[0])  # omit mORMot2's timing suffix
        elif line.startswith("Total assertions failed for all test suits:"):
            records.append(" ".join(line.split()))
        elif line.startswith("!"):
            require(line == success, f"Native failure: {line}")
            records.append(line)

    expected = []
    total = 0
    for case, methods in NATIVE_CASES:
        for method, count in methods:
            assertion_word = "assertion" if count == 1 else "assertions"
            expected.append(f"- {method}: {count:,} {assertion_word} passed")
        subtotal = sum(count for _, count in methods)
        expected.append(f"Total failed: 0 / {subtotal:,} - {case} PASSED")
        total += subtotal
    expected.extend((f"Total assertions failed for all test suits: 0 / {total:,}", success))
    for index, expectation in enumerate(expected):
        actual = records[index] if index < len(records) else "(missing)"
        require(actual == expectation, f"Expected native result {expectation!r}, got {actual!r}")
    require(len(records) == len(expected), "Extra native result records")
    print("===== NATIVE COMPLETENESS PASS =====")


def source_checks():
    for name in ('mmigration.sqlite.pas', 'mmigration.types.pas'):
        require(not (ROOT / 'src' / name).exists(), f'Obsolete compatibility unit: {name}')
    for name in ('mormot.ext.migration.pas', 'mormot.ext.migration.backend.pas', 'mormot.ext.migration.types.pas'):
        source = (ROOT / 'src' / name).read_text(encoding='utf-8')
        require(not re.search(r'\bmormot\.db\.raw\.sqlite3\b|\bTSqlDataBase\b|\bTSqlRequest\b', source, re.I),
                f'Concrete SQLite dependency in {name}')
    for path in (ROOT/"tests").rglob("*.py"):
        compile(path.read_text(encoding="utf-8"), str(path), "exec")
    for path in (ROOT/"scripts").glob("*.sh"):
        subprocess.run(["bash", "-n", str(path)], check=True)
    for path in [*ROOT.glob("*.md"), *(ROOT/"docs").rglob("*.md"), *(ROOT/"examples").rglob("*.md")]:
        for match in re.finditer(r"\]\(([^)]+)\)", path.read_text(encoding="utf-8")):
            target = match.group(1).split("#", 1)[0]
            if not target or urllib.parse.urlsplit(target).scheme:
                continue
            resolved = (path.parent/urllib.parse.unquote(target)).resolve()
            require(resolved.is_relative_to(ROOT) and resolved.exists(),
                    f"Broken relative link in {path.relative_to(ROOT)}: {target}")
    print("===== SOURCE PREFLIGHT PASS =====")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--native-log":
        native_log(Path(sys.argv[2]))
    else:
        require(len(sys.argv) == 1, "Usage: preflight.py [--native-log FILE]")
        source_checks()
