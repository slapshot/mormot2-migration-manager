#!/usr/bin/env python3
"""Independent external-consumer smoke; no real user databases."""
import contextlib
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile

binary, evidence, work = (Path(s).resolve(strict=True) for s in sys.argv[1:])
EXPECTED = os.environ.get("MM_CONSUMER_SQLITE_VERSION", "3.54.1")


def require(ok, msg):
    if not ok:
        raise RuntimeError(msg)


def run(root, label, *args, fail=False):
    log = evidence / (label + ".log")
    heap = evidence / (label + ".heap.log")
    with log.open("w", encoding="utf-8") as output:
        p = subprocess.run([str(binary), *args], cwd=root,
                           env={**os.environ, "HEAPTRC": "log=" + str(heap)},
                           stdout=output, stderr=subprocess.STDOUT, timeout=30)
    text = log.read_text(encoding="utf-8")
    require(p.returncode == (1 if fail else 0), f"{label}: exit {p.returncode}")
    require(("CONSUMER_FAIL=" if fail else "CONSUMER_PASS=" + args[0]) in text,
            f"{label}: missing result")
    require(heap.is_file() and re.search(r"^\s*0 unfreed memory blocks\b",
            heap.read_text(errors="replace"), re.M), f"{label}: leak check missing")
    return text


def status(text, current, target):
    line = next(x for x in text.splitlines() if x.startswith("STATUS="))
    report = json.loads(line[7:])
    require(report["currentVersion"] == current and report["targetVersion"] == target
            and report["pending"] == target-current and report["hasHistory"],
            "Unexpected plan")


def snapshot(root):
    with contextlib.closing(sqlite3.connect(root / "inventory.sqlite3")) as db:
        return {
            "version": db.execute("PRAGMA user_version").fetchone()[0],
            "application_id": db.execute("PRAGMA application_id").fetchone()[0],
            "journal": db.execute("PRAGMA journal_mode").fetchone()[0],
            "integrity": db.execute("PRAGMA integrity_check").fetchall(),
            "foreign_keys": db.execute("PRAGMA foreign_key_check").fetchall(),
            "schema": db.execute("SELECT type,name,sql FROM sqlite_schema ORDER BY name").fetchall(),
            "rows": db.execute("SELECT * FROM Item ORDER BY ID").fetchall(),
            "ledger": db.execute("SELECT * FROM SchemaMigration ORDER BY ToVersion").fetchall(),
        }


def verify(state, version, journal):
    require(state["version"] == version and state["application_id"] == 1234568
            and state["journal"] == journal, "Version, identity or journal")
    require(state["integrity"] == [("ok",)] and not state["foreign_keys"], "Integrity")
    require(len(state["ledger"]) == version, "Ledger count")
    ids = ["baseline-consumer-inventory-1", "stock-quantity", "unique-name"][:version]
    require([r[2] for r in state["ledger"]] == ids, "Ledger IDs")
    require([r[:2] for r in state["ledger"]] == [(1, 1)] +
            [(v, v-1) for v in range(2, version+1)], "Ledger version chain")
    require(all(re.fullmatch(r"[a-fA-F0-9]{64}", r[3]) for r in state["ledger"]), "Hash format")
    require(state["rows"] == ([(1, "Widget"), (2, "Gadget")] if version == 1
                              else [(1, "Widget", 10), (2, "Gadget", 0)]), "Data")
    require(any(r[1] == "IX_Item_Name" for r in state["schema"]) == (version == 3), "Index")


with tempfile.TemporaryDirectory(prefix="mm-consumer-", dir=work) as tmp:
    root = Path(tmp)
    runtime = run(root, "runtime", "runtime")
    require(f"SQLITE_VERSION={EXPECTED}\n" in runtime, "Wrong native SQLite version")
    native_source = next(x.split("=", 1)[1] for x in runtime.splitlines()
                         if x.startswith("SQLITE_SOURCE_ID="))
    with contextlib.closing(sqlite3.connect(":memory:")) as db:
        python_source = db.execute("SELECT sqlite_source_id()").fetchone()[0]
    if os.environ.get("MM_CONSUMER_REQUIRE_SAME_SQLITE", "1") == "1":
        require(native_source == python_source, "Native/oracle SQLite source mismatch")
    (evidence / "runtime.json").write_text(json.dumps({
        "native_source_id": native_source, "python_source_id": python_source,
        "python_sqlite": sqlite3.sqlite_version}, indent=2))
    for journal in ("delete", "wal"):
        fixture = root / journal
        fixture.mkdir(mode=0o700)
        def command(label, *args, fail=False):
            return run(fixture, journal + "-" + label, *args, fail=fail)
        status(command("init", "init", journal), 1, 3)
        v1 = snapshot(fixture)
        verify(v1, 1, journal)
        command("duplicate-init", "init", journal, fail=True)
        require(snapshot(fixture) == v1, "Duplicate init modified database")
        status(command("upgrade-v2", "upgrade", "2"), 2, 2)
        v2 = snapshot(fixture)
        verify(v2, 2, journal)
        status(command("status-v2", "status"), 2, 3)
        # A real constraint failure, not a component test hook.
        with contextlib.closing(sqlite3.connect(fixture / "inventory.sqlite3")) as db:
            db.execute("UPDATE Item SET Name='Widget' WHERE ID=2")
            db.commit()
        failed_before = snapshot(fixture)
        command("upgrade-v3-fail", "upgrade", "3", fail=True)
        require(snapshot(fixture) == failed_before, "Failed migration changed state")
        with contextlib.closing(sqlite3.connect(fixture / "inventory.sqlite3")) as db:
            db.execute("UPDATE Item SET Name='Gadget' WHERE ID=2")
            db.commit()
        require(snapshot(fixture) == v2, "Repair changed ledger")
        status(command("upgrade-v3", "upgrade", "3"), 3, 3)
        v3 = snapshot(fixture)
        verify(v3, 3, journal)
        history = command("history", "history")
        require(len(json.loads(next(x[8:] for x in history.splitlines()
                                    if x.startswith("HISTORY=")))["history"]) == 3,
                "History report")
        status(command("replay", "upgrade", "3"), 3, 3)
        require(snapshot(fixture) == v3, "Replay changed database")
        command("downgrade", "upgrade", "2", fail=True)
        require(snapshot(fixture) == v3, "Downgrade changed database")
        (evidence / (journal + "-states.json")).write_text(json.dumps(
            {"v1": v1, "v2": v2, "v3": v3, "verified": True}, indent=2))
        print(f"CONSUMER_PROFILE_PASS={journal}", flush=True)

print("===== MM-03 CONSUMER PASS =====", flush=True)
