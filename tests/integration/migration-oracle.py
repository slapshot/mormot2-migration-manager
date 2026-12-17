#!/usr/bin/env python3
"""Independent process/SQL oracle for the real Pascal Migration Manager."""
import contextlib
import hashlib
import json
import os
from pathlib import Path
import re
import select
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time

APP_ID = 1234567
DDL = "ALTER TABLE Item ADD COLUMN Score INTEGER NOT NULL DEFAULT 0"
DML = "UPDATE Item SET Name='changed',Score=ID*7"
CHECK = "SELECT Allowed FROM TestGate WHERE ID=1"
HISTORY_DDL = (
    "CREATE TABLE SchemaMigration("
    "ToVersion INTEGER PRIMARY KEY,FromVersion INTEGER NOT NULL,"
    "MigrationId TEXT NOT NULL UNIQUE,DefinitionHash TEXT NOT NULL,"
    "AppliedAtUtc TEXT NOT NULL,DurationMs INTEGER NOT NULL CHECK(DurationMs>=0),"
    "BuildId TEXT NOT NULL,CHECK(FromVersion<=ToVersion)) STRICT"
)


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def digest(*parts):
    payload = b""
    for part in parts:
        data = str(part).encode("utf-8")
        payload += str(len(data)).encode("ascii") + b":" + data
    return hashlib.sha256(payload).hexdigest()


STEP_HASH = digest("sql-v1", "migration-lab", "add-score", 1, 2, 2,
                   DDL, DML, 1, CHECK)
BASE_HASH = digest(digest("baseline-v1", "migration-lab", APP_ID, 1,
                          "migration-lab-base-v1", HISTORY_DDL), 1)


def connect(path):
    # Only open an owned synthetic fixture, never an arbitrary user DB.
    require(path.name == "fixture.sqlite3" and not path.is_symlink(),
            "Invalid fixture filename")
    require(path.parent.name.startswith("lab-migration-01-") and
            not path.parent.is_symlink(), "Invalid fixture directory")
    marker = path.parent / "lab.owner"
    require(marker.is_file() and not marker.is_symlink() and
            marker.read_text(encoding="ascii") == "LAB-MIGRATION-01\n",
            "Missing private fixture marker")
    # No creation, no immutable=1: recovery must see real journal/WAL.
    return sqlite3.connect(path.resolve(strict=True).as_uri() + "?mode=rw", uri=True)


def snapshot(path):
    with contextlib.closing(connect(path)) as db:
        def rows(sql):
            return [list(row) for row in db.execute(sql)]

        db.execute("PRAGMA foreign_keys=ON")
        db.execute("BEGIN")
        state = {
            "application_id": rows("PRAGMA application_id")[0][0],
            "user_version": rows("PRAGMA user_version")[0][0],
            "journal": rows("PRAGMA journal_mode")[0][0],
            "schema": rows("SELECT type,name,tbl_name,rootpage,sql FROM sqlite_schema "
                           "ORDER BY type,name"),
            "columns": {name: rows("PRAGMA table_info(" + name + ")")
                        for name in ("Item", "Child", "TestGate", "SchemaMigration")},
            "item": rows("SELECT * FROM Item ORDER BY ID"),
            "child": rows("SELECT * FROM Child ORDER BY ID"),
            "gate": rows("SELECT * FROM TestGate ORDER BY ID"),
            "ledger": rows("SELECT * FROM SchemaMigration ORDER BY ToVersion"),
            "integrity": rows("PRAGMA integrity_check"),
            "foreign_keys": rows("PRAGMA foreign_key_check"),
            "child_fk_definition": rows("PRAGMA foreign_key_list(Child)"),
        }
        db.rollback()
        return state


def save_json(path, obj):
    path.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def read_state(db, evidence, label):
    # Each snapshot is a separate interpreter and fresh SQLite connection.
    p = subprocess.run([sys.executable, str(Path(__file__).resolve()),
                        "--snapshot", str(db)], text=True, capture_output=True, timeout=30)
    (evidence / (label + ".oracle.log")).write_text(p.stderr, encoding="utf-8")
    require(p.returncode == 0, f"{label}: oracle exit {p.returncode}")
    state = json.loads(p.stdout)
    save_json(evidence / (label + ".json"), state)
    return state


def child(binary, fixture, evidence, journal, action):
    log = evidence / (action + ".log")
    heap = evidence / (action + ".heap.log")
    env = dict(os.environ, MM_MIGRATION_LAB_ROOT=str(fixture),
               HEAPTRC="log=" + str(heap))
    # Optional reference binary may use a different fixture-root variable.
    if str(binary) == os.environ.get("MM_REFERENCE_BIN"):
        env[os.environ.get("MM_REFERENCE_ROOT_VAR", "MM_MIGRATION_LAB_ROOT")] = str(fixture)
    with log.open("w", encoding="utf-8") as output:
        p = subprocess.run([str(binary), "--migration-manager-lab", action, journal],
                           cwd=fixture, env=env, stdout=output,
                           stderr=subprocess.STDOUT, timeout=60)
    content = log.read_text(encoding="utf-8", errors="replace")
    require(p.returncode == 0, f"{journal}/{action}: native exit {p.returncode}")
    lines = content.splitlines()
    require(lines.count("LAB_ACTION_PASS=" + action) == 1, "Missing native PASS")
    require(lines.count(("SQLITE_VERSION=" + os.environ.get("MM_EXPECT_SQLITE_VERSION", "3.51.3"))) == 1, "Unexpected native SQLite")
    require(lines.count("JOURNAL=" + journal) == 1, "Unexpected native journal")
    require([line for line in lines if line.startswith("SQLITE_SOURCE_ID=")] == ["SQLITE_SOURCE_ID=" + os.environ["MM_EXPECT_SQLITE_SOURCE_ID"]],
            "Missing native source ID")
    require(heap.is_file() and re.search(r"^\s*0 unfreed memory blocks\b",
            heap.read_text(errors="replace"), re.MULTILINE), "HeapTrc zero not proved")
    require(("EXPECTED_FAILURE=Migration postcondition failed" in lines) ==
            (action == "fail"), "Unexpected exception marker")
    plans = [json.loads(line[5:]) for line in lines if line.startswith("PLAN=")]
    require(len(plans) == (0 if action == "init" else 1), "Unexpected plan count")
    return plans[0] if plans else None


def valid_common(state, journal, version):
    require(state["application_id"] == APP_ID, "application_id changed")
    require(state["user_version"] == version, "version mismatch")
    require(state["journal"] == journal, "journal changed")
    require(state["integrity"] == [["ok"]], "integrity_check failed")
    require(state["foreign_keys"] == [], "foreign_key_check failed")
    require(state["child"] == [[1, 2]], "child changed")
    require(state["child_fk_definition"] == [[0, 0, "Item", "ItemID", "ID",
            "NO ACTION", "NO ACTION", "NONE"]], "FK definition changed")


def ledger_row(row, to_version, from_version, migration_id, checksum):
    require(row[:3] == [to_version, from_version, migration_id], "ledger ID/version")
    require(isinstance(row[3], str) and row[3].lower() == checksum, "ledger checksum")
    require(isinstance(row[4], str) and
            re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z", row[4]),
            "ledger timestamp")
    require(type(row[5]) is int and row[5] >= 0 and row[6] == "migration-lab",
            "ledger metadata")


def plan_hash(plan):
    require(plan["currentVersion"] == 1 and plan["targetVersion"] == 2 and
            plan["pending"] == 1 and plan["hasHistory"] is True, "Invalid plan")
    require(len(plan["migrations"]) == 1, "Unexpected plan steps")
    step = plan["migrations"][0]
    require((step["id"], step["from"], step["to"]) == ("add-score", 1, 2),
            "Wrong step")
    require(step["sha256"].lower() == STEP_HASH, "Definition hash mismatch")


def valid_committed(before, after, journal):
    valid_common(after, journal, 2)
    require(after["item"] == [[1, "changed", 7], [2, "changed", 14],
                              [3, "changed", 21]], "Migrated data mismatch")
    require(after["gate"] == [[1, 1]], "gate changed")
    expected_columns = {**before["columns"],
                        "Item": before["columns"]["Item"] +
                        [[2, "Score", "INTEGER", 1, "0", 0]]}
    require(after["columns"] == expected_columns, "Unexpected schema columns")
    require([r for r in after["schema"] if r[1] != "Item"] ==
            [r for r in before["schema"] if r[1] != "Item"], "Other schema changed")
    item_schema = [r for r in after["schema"] if r[1] == "Item"]
    require(len(item_schema) == 1 and item_schema[0][0] == "table" and
            "Score INTEGER NOT NULL DEFAULT 0" in item_schema[0][4],
            "Missing committed DDL")
    require(len(after["ledger"]) == 2 and after["ledger"][0] == before["ledger"][0],
            "Baseline ledger changed")
    ledger_row(after["ledger"][1], 2, 1, "add-score", STEP_HASH)



def run_case(binary, staging, journal):
    evidence = staging / journal
    evidence.mkdir()
    with tempfile.TemporaryDirectory(prefix="lab-migration-01-", dir=staging) as tmp:
        fixture = Path(tmp)
        (fixture / "lab.owner").write_text("LAB-MIGRATION-01\n", encoding="ascii")
        db = fixture / "fixture.sqlite3"

        child(binary, fixture, evidence, journal, "init")
        before = read_state(db, evidence, "01-before")
        valid_common(before, journal, 1)
        require(before["item"] == [[1, "one"], [2, "two"], [3, "three"]], "seed")
        require(before["gate"] == [[1, 0]], "gate initially open")
        require(len(before["ledger"]) == 1, "baseline count")
        ledger_row(before["ledger"][0], 1, 1, "baseline-migration-lab-1", BASE_HASH)
        require([column[1] for column in before["columns"]["Item"]] == ["ID", "Name"],
                "Unexpected baseline columns")

        failed_plan = child(binary, fixture, evidence, journal, "fail")
        plan_hash(failed_plan)
        failed = read_state(db, evidence, "02-after-failure")
        require(failed == before, "Rollback snapshot differs")

        with contextlib.closing(connect(db)) as conn:
            conn.execute("PRAGMA synchronous=FULL")
            conn.execute("UPDATE TestGate SET Allowed=1 WHERE ID=1")
            conn.commit()
        allowed = read_state(db, evidence, "03-allowed")
        require(allowed == {**before, "gate": [[1, 1]]}, "Unexpected gate mutation")

        applied_plan = child(binary, fixture, evidence, journal, "apply")
        plan_hash(applied_plan)
        require(applied_plan == failed_plan, "Definition/plan changed on retry")
        after = read_state(db, evidence, "04-after-commit")
        valid_committed(before, after, journal)

        replay = child(binary, fixture, evidence, journal, "replay")
        require(replay["currentVersion"] == 2 and replay["pending"] == 0 and
                replay["migrations"] == [] and replay["hasHistory"] is True,
                "Non-idempotent replay plan")
        require(read_state(db, evidence, "05-after-replay") == after, "Replay mutated DB")
    print(f"===== LAB-MIGRATION-01A {journal.upper()} PASS =====", flush=True)


CRASH_PHASES = (
    "before-ddl", "after-ddl", "after-dml", "after-validation",
    "after-ledger", "after-version", "before-commit", "after-commit",
)


def allow_migration(db):
    with contextlib.closing(connect(db)) as conn:
        conn.execute("PRAGMA synchronous=FULL")
        conn.execute("UPDATE TestGate SET Allowed=1 WHERE ID=1")
        conn.commit()


def physical_sizes(db):
    result = {}
    for suffix in ("", "-wal", "-shm", "-journal"):
        file = Path(str(db) + suffix)
        result[suffix or "main"] = file.stat().st_size if file.exists() else None
    return result


def crash_child(binary, fixture, evidence, journal, phase):
    """Wait for the exact flushed marker, then kill the blocked native child."""
    expected = f"CRASH_READY={phase}:{int(phase != 'after-commit')}".encode()
    env = dict(os.environ, MM_MIGRATION_LAB_ROOT=str(fixture),
               MM_MIGRATION_LAB_PHASE=phase,
               HEAPTRC="log=" + str(evidence / "crash.heap.log"))
    started = time.monotonic()
    transcript = bytearray()
    marked = False
    marker_seconds = None
    kill_seconds = None
    sizes_at_marker = None
    with (evidence / "crash.log").open("wb") as log:
        with subprocess.Popen(
            [str(binary), "--migration-manager-lab", "crash", journal],
            cwd=fixture, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, bufsize=0,
        ) as process:
            try:
                # stdin stays open without bytes. The child blocks in ReadLn.
                fd = process.stdout.fileno()
                deadline = started + 30
                while not marked:
                    remaining = deadline - time.monotonic()
                    require(remaining > 0, "Crash marker timeout")
                    readable, _, _ = select.select([fd], [], [], remaining)
                    require(bool(readable), "Crash marker timeout")
                    chunk = os.read(fd, 4096)
                    require(bool(chunk), "Child exited before crash marker")
                    log.write(chunk)
                    log.flush()
                    transcript.extend(chunk)
                    require(len(transcript) <= 1024 * 1024, "Crash transcript too large")
                    lines = transcript.split(b"\n")[:-1]
                    markers = [line.rstrip(b"\r") for line in lines
                               if line.startswith(b"CRASH_READY=")]
                    if markers:
                        require(markers == [expected], "Unexpected crash marker")
                        marked = True
                marker_seconds = time.monotonic() - started
                sizes_at_marker = physical_sizes(fixture / "fixture.sqlite3")
                require(process.poll() is None, "Child not alive at marker")
                kill_started = time.monotonic()
                process.kill()
                process.wait(timeout=10)
                kill_seconds = time.monotonic() - kill_started
                require(process.returncode == -signal.SIGKILL, "Not a SIGKILL exit")
            finally:
                # Always reap before any oracle opens the DB, even on failure.
                if process.poll() is None:
                    process.kill()
                tail, _ = process.communicate(timeout=10)
                if tail:
                    log.write(tail)
                    transcript.extend(tail)
            returncode = process.returncode
    lines = transcript.decode("utf-8").splitlines()
    require(lines.count(expected.decode()) == 1, "Missing/duplicate crash marker")
    require(lines.count(("SQLITE_VERSION=" + os.environ.get("MM_EXPECT_SQLITE_VERSION", "3.51.3"))) == 1, "Unexpected native SQLite")
    require(lines.count("JOURNAL=" + journal) == 1, "Unexpected native journal")
    require([line for line in lines if line.startswith("SQLITE_SOURCE_ID=")] == ["SQLITE_SOURCE_ID=" + os.environ["MM_EXPECT_SQLITE_SOURCE_ID"]],
            "Missing native source ID")
    require(not any(line.startswith("LAB_ACTION_") for line in lines),
            "Crash child completed unexpectedly")
    plans = [json.loads(line[5:]) for line in lines if line.startswith("PLAN=")]
    require(len(plans) == 1, "Unexpected crash plan count")
    plan_hash(plans[0])
    return {"phase": phase, "journal": journal, "returncode": returncode,
            "marker": expected.decode(), "marker_seconds": marker_seconds,
            "kill_seconds": kill_seconds, "sizes_at_marker": sizes_at_marker,
            "sizes_after_kill": physical_sizes(fixture / "fixture.sqlite3"),
            "plan": plans[0]}


def run_crash_case(binary, staging, journal, phase):
    evidence = staging / "crash" / journal / phase
    evidence.mkdir(parents=True)
    with tempfile.TemporaryDirectory(prefix="lab-migration-01-", dir=staging) as tmp:
        fixture = Path(tmp)
        (fixture / "lab.owner").write_text("LAB-MIGRATION-01\n", encoding="ascii")
        db = fixture / "fixture.sqlite3"
        child(binary, fixture, evidence, journal, "init")
        seeded = read_state(db, evidence, "01-seeded")
        valid_common(seeded, journal, 1)
        require(seeded["item"] == [[1, "one"], [2, "two"], [3, "three"]], "seed")
        require(seeded["gate"] == [[1, 0]], "gate initially open")
        require(len(seeded["ledger"]) == 1, "baseline count")
        ledger_row(seeded["ledger"][0], 1, 1, "baseline-migration-lab-1", BASE_HASH)
        require([column[1] for column in seeded["columns"]["Item"]] == ["ID", "Name"],
                "Unexpected baseline columns")
        allow_migration(db)
        before = read_state(db, evidence, "02-before-crash")
        require(before == {**seeded, "gate": [[1, 1]]}, "Unexpected gate mutation")
        result = crash_child(binary, fixture, evidence, journal, phase)
        save_json(evidence / "crash-result.json", result)

        # First DB open after kill: independent oracle; never retry beforehand.
        recovery_started = time.monotonic()
        recovered = read_state(db, evidence, "03-recovered")
        result["oracle_seconds"] = time.monotonic() - recovery_started
        result["sizes_after_oracle"] = physical_sizes(db)
        if phase == "after-commit":
            valid_committed(before, recovered, journal)
            expected_after = recovered
        else:
            require(recovered == before, "Pre-commit crash did not restore baseline")
            plan = child(binary, fixture, evidence, journal, "apply")
            require(plan == result["plan"], "Retry plan/checksum changed")
            expected_after = read_state(db, evidence, "04-after-retry")
            valid_committed(before, expected_after, journal)

        replay = child(binary, fixture, evidence, journal, "replay")
        require(replay["currentVersion"] == 2 and replay["pending"] == 0 and
                replay["migrations"] == [] and replay["hasHistory"] is True,
                "Non-idempotent replay plan")
        require(read_state(db, evidence, "05-after-replay") == expected_after,
                "Replay mutated DB")
        result["recovered_version"] = recovered["user_version"]
        result["verified"] = True
        save_json(evidence / "crash-result.json", result)
    print(f"===== LAB-MIGRATION-01B {journal.upper()} {phase} PASS =====", flush=True)
    return result


def compatibility(candidate, reference, staging):
    """Both directions on physical DBs; no product schema or source needed."""
    require(candidate != reference, "Reference and candidate must differ")
    os.environ["MM_REFERENCE_BIN"] = str(reference)
    results = []
    for journal in ("delete", "wal"):
        for direction, first, second in (
                ("reference-to-candidate", reference, candidate),
                ("candidate-to-reference", candidate, reference)):
            evidence = staging / f"compat-{journal}-{direction}"
            evidence.mkdir()
            with tempfile.TemporaryDirectory(prefix="lab-migration-01-", dir=staging) as tmp:
                root = Path(tmp)
                (root / "lab.owner").write_text("LAB-MIGRATION-01\n", encoding="ascii")
                db = root / "fixture.sqlite3"
                child(first, root, evidence, journal, "init")
                before = read_state(db, evidence, "01-baseline")
                valid_common(before, journal, 1)
                require(len(before["ledger"]) == 1, "Baseline count")
                ledger_row(before["ledger"][0], 1, 1, "baseline-migration-lab-1", BASE_HASH)
                failed = child(second, root, evidence, journal, "fail")
                plan_hash(failed)
                require(read_state(db, evidence, "02-failure") == before, "Cross-engine rollback")
                allow_migration(db)
                allowed = read_state(db, evidence, "03-allowed")
                require(allowed == {**before, "gate": [[1, 1]]}, "Gate mutation")
                plan = child(second, root, evidence, journal, "apply")
                require(plan == failed, "Definition changed across engines")
                committed = read_state(db, evidence, "04-committed")
                valid_committed(before, committed, journal)
                replay = child(first, root, evidence, journal, "replay")
                require(replay["currentVersion"] == 2 and replay["pending"] == 0
                        and replay["migrations"] == [] and replay["hasHistory"] is True,
                        "Reference replay plan")
                require(read_state(db, evidence, "05-replay") == committed, "Cross-engine replay mutated DB")
            results.append({"journal": journal, "direction": direction, "verified": True})
            print(f"===== COMPATIBILITY {journal} {direction} PASS =====", flush=True)
    save_json(staging / "compatibility.json", {
        "candidate_sha256": hashlib.sha256(candidate.read_bytes()).hexdigest(),
        "reference_sha256": hashlib.sha256(reference.read_bytes()).hexdigest(),
        "sqlite_source_id": os.environ["MM_EXPECT_SQLITE_SOURCE_ID"],
        "cases": results,
    })


def main():
    if len(sys.argv) == 5 and sys.argv[1] == "--compatibility":
        candidate, reference, staging = [Path(x).resolve(strict=True) for x in sys.argv[2:]]
        compatibility(candidate, reference, staging)
        return
    if len(sys.argv) == 3 and sys.argv[1] == "--snapshot":
        print(json.dumps(snapshot(Path(sys.argv[2]))))
        return
    normal_only = len(sys.argv) == 4 and sys.argv[1] == "--normal-only"
    if normal_only:
        del sys.argv[1]
    require(len(sys.argv) == 3, "usage: migration-oracle.py BIN EVIDENCE_DIR")
    binary, staging = map(lambda x: Path(x).resolve(strict=True), sys.argv[1:])
    with contextlib.closing(sqlite3.connect(":memory:")) as conn:
        source_id = conn.execute("SELECT sqlite_source_id()").fetchone()[0]
    save_json(staging / "oracle-provenance.json", {
        "python": sys.version, "sqlite": sqlite3.sqlite_version,
        "sqlite_source_id": source_id,
        "binary_sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
        "expected_step_sha256": STEP_HASH, "expected_baseline_sha256": BASE_HASH,
    })
    for journal in ("delete", "wal"):
        run_case(binary, staging, journal)
    print("===== LAB-MIGRATION-01A ORACLE PASS (2 profiles) =====", flush=True)
    if normal_only:
        return
    results = [run_crash_case(binary, staging, journal, phase)
               for journal in ("delete", "wal") for phase in CRASH_PHASES]
    require(len(results) == 16 and all(r["verified"] for r in results), "Crash matrix incomplete")
    save_json(staging / "crash-summary.json", results)
    print("===== LAB-MIGRATION-01B ORACLE PASS (16 SIGKILL) =====", flush=True)


if __name__ == "__main__":
    main()
