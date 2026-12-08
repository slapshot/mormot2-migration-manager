#!/usr/bin/env python3
"""Static source/link checks and native-result completeness checks."""
from pathlib import Path
import re
import subprocess
import sys
import urllib.parse

ROOT = Path(__file__).resolve().parents[1]


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def native_log(path):
    log = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", path.read_text(errors="replace"))
    manager = re.search(r"Total failed:\s*0\s*/\s*(\d+)\s*-\s*Migration manager tests PASSED", log, re.I)
    contracts = re.search(r"Total failed:\s*0\s*/\s*(\d+)\s*-\s*Migration contract tests PASSED", log, re.I)
    require(manager and int(manager.group(1)) == 56, "Original 56 assertions not proved")
    require(contracts and int(contracts.group(1)) > 0, "Additional contract suite not proved")
    total = re.search(r"Total assertions failed for all test suits:\s*0\s*/\s*([\d,]+)", log)
    require(total and int(total.group(1).replace(",", "")) ==
            int(manager.group(1))+int(contracts.group(1)), "Native assertion total mismatch")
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
