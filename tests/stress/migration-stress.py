#!/usr/bin/env python3
"""01C: synthetic workload; native migration, independent SQLite oracle."""
import concurrent.futures
import contextlib
import hashlib
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import time

APP_ID = 1234567
FAMILY = "migration-stress"
MANIFEST = "migration-stress-base-v1"
HISTORY_DDL = (
    "CREATE TABLE SchemaMigration("
    "ToVersion INTEGER PRIMARY KEY,FromVersion INTEGER NOT NULL,"
    "MigrationId TEXT NOT NULL UNIQUE,DefinitionHash TEXT NOT NULL,"
    "AppliedAtUtc TEXT NOT NULL,DurationMs INTEGER NOT NULL CHECK(DurationMs>=0),"
    "BuildId TEXT NOT NULL,CHECK(FromVersion<=ToVersion)) STRICT"
)
# Enum ordinals are intentionally tied to the instrumented Pascal revision.
BEFORE_SQL, AFTER_SQL, AFTER_VALIDATION, AFTER_LEDGER, AFTER_VERSION, BEFORE_COMMIT, AFTER_COMMIT, BEFORE_BEGIN, AFTER_BEGIN, AFTER_INSPECT, AFTER_CHECKS, IDLE_COMMIT = range(12)


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def digest(*parts):
    h = hashlib.sha256()
    for part in parts:
        value = str(part).encode("utf-8")
        h.update(str(len(value)).encode("ascii") + b":" + value)
    return h.hexdigest()


BASE_HASH = digest(digest("baseline-v1", FAMILY, APP_ID, 1, MANIFEST, HISTORY_DDL), 1)


def definitions(workload, rows, steps):
    if workload == "bulk":
        sql = ["ALTER TABLE Item ADD COLUMN Score INTEGER NOT NULL DEFAULT 0",
               "UPDATE Item SET Score=ID*7,Payload=printf('%0128d',ID+1)",
               "CREATE UNIQUE INDEX IX_Item_Score ON Item(Score)"]
        check = f"SELECT Allowed=1 AND (SELECT count(*) FROM Item WHERE Score=ID*7)={rows} FROM TestGate WHERE ID=1"
        return [("bulk-v2", digest("sql-v1", FAMILY, "bulk-v2", 1, 2, 3, *sql, 1, check))]
    result = []
    for i in range(1, steps + 1):
        check = f"SELECT (SELECT Value FROM ChainState WHERE ID=1)={i}"
        if i == 2:
            check += " AND (SELECT Allowed FROM TestGate WHERE ID=1)=1"
        mid = f"chain-{i}"
        result.append((mid, digest("sql-v1", FAMILY, mid, i, i+1, 1,
                                   "UPDATE ChainState SET Value=Value+1 WHERE ID=1", 1, check)))
    return result


def save(path, data):
    path.write_text(json.dumps(data, sort_keys=True, indent=2) + "\n", encoding="utf-8")


def sizes(db):
    result = {}
    for suffix in ("", "-wal", "-shm", "-journal"):
        file = Path(str(db) + suffix)
        result[suffix or "main"] = file.stat().st_size if file.exists() else None
    return result


def connect(db):
    marker = db.parent / "lab.owner"
    require(db.name == "fixture.sqlite3" and not db.is_symlink() and
            db.parent.name.startswith("lab-migration-01-") and not db.parent.is_symlink()
            and marker.is_file() and not marker.is_symlink()
            and marker.read_text(encoding="ascii") == "LAB-MIGRATION-01\n",
            "Not a private synthetic fixture")
    return sqlite3.connect(db.resolve(strict=True).as_uri() + "?mode=rw", uri=True)


def seed(root, journal, rows, allowed):
    (root / "lab.owner").write_text("LAB-MIGRATION-01\n", encoding="ascii")
    db = root / "fixture.sqlite3"
    require(not db.exists(), "Fixture already exists")
    start = time.monotonic_ns()
    with contextlib.closing(sqlite3.connect(db)) as conn:
        conn.execute("PRAGMA page_size=4096")
        require(conn.execute("PRAGMA journal_mode=" + journal).fetchone()[0] == journal,
                "Seed journal mismatch")
        conn.execute("PRAGMA synchronous=FULL")
        conn.execute("PRAGMA foreign_keys=ON")
        with conn:
            conn.execute(f"PRAGMA application_id={APP_ID}")
            conn.execute("PRAGMA user_version=1")
            conn.execute("CREATE TABLE Item(ID INTEGER PRIMARY KEY,Payload TEXT NOT NULL)")
            conn.execute("CREATE TABLE Child(ID INTEGER PRIMARY KEY,ItemID INTEGER NOT NULL REFERENCES Item(ID))")
            conn.execute("CREATE TABLE TestGate(ID INTEGER PRIMARY KEY,Allowed INTEGER NOT NULL CHECK(Allowed IN (0,1)))")
            conn.execute("CREATE TABLE ChainState(ID INTEGER PRIMARY KEY,Value INTEGER NOT NULL)")
            conn.execute("INSERT INTO ChainState VALUES(1,0)")
            conn.execute("INSERT INTO TestGate VALUES(1,?)", (allowed,))
            conn.execute("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<?) "
                         "INSERT INTO Item SELECT i,printf('%0128d',i) FROM n", (rows,))
            conn.execute("INSERT INTO Child VALUES(1,1)")
    return db, (time.monotonic_ns()-start)//1000


def snapshot(db, journal, workload, rows, steps, version, allowed):
    # Separate connection and independent SQLite library, full row predicate scan.
    with contextlib.closing(connect(db)) as conn:
        conn.execute("PRAGMA foreign_keys=ON")
        conn.execute("BEGIN")
        scalar = lambda sql: conn.execute(sql).fetchone()[0]
        require(scalar("PRAGMA application_id") == APP_ID, "Application ID")
        require(scalar("PRAGMA user_version") == version, "Version mismatch")
        require(scalar("PRAGMA journal_mode") == journal, "Journal mismatch")
        require(conn.execute("PRAGMA integrity_check").fetchall() == [("ok",)], "Integrity")
        require(conn.execute("PRAGMA foreign_key_check").fetchall() == [], "Foreign keys")
        require(conn.execute("SELECT * FROM Child").fetchall() == [(1, 1)], "Child data")
        require(conn.execute("PRAGMA foreign_key_list(Child)").fetchall() ==
                [(0, 0, "Item", "ItemID", "ID", "NO ACTION", "NO ACTION", "NONE")], "FK schema")
        require(conn.execute("SELECT * FROM TestGate").fetchall() == [(1, allowed)], "Gate")
        bulk_done = workload == "bulk" and version == 2
        value = version-1 if workload == "chain" else 0
        require(conn.execute("SELECT * FROM ChainState").fetchall() == [(1, value)], "Chain counter")
        predicate = "ID BETWEEN 1 AND ? AND Payload=printf('%0128d',ID" + ("+1)" if bulk_done else ")")
        if bulk_done:
            predicate += " AND Score=ID*7"
        total, good = conn.execute("SELECT count(*),coalesce(sum(" + predicate + "),0) FROM Item",
                                   (rows,)).fetchone()
        require(total == good == rows, "Item data mismatch")
        columns = conn.execute("PRAGMA table_info(Item)").fetchall()
        expected = [(0,"ID","INTEGER",0,None,1),(1,"Payload","TEXT",1,None,0)]
        if bulk_done:
            expected.append((2,"Score","INTEGER",1,"0",0))
        require(columns == expected, "Item columns")
        indices = conn.execute("PRAGMA index_list(Item)").fetchall()
        require(indices == ([(0,"IX_Item_Score",1,"c",0)] if bulk_done else []), "Index schema")
        if bulk_done:
            require(conn.execute("PRAGMA index_info(IX_Item_Score)").fetchall() ==
                    [(0,2,"Score")], "Index columns")
        schema = conn.execute("SELECT type,name,tbl_name,rootpage,sql FROM sqlite_schema "
                              "ORDER BY type,name").fetchall()
        expected_names = {"Item", "Child", "TestGate", "ChainState", "SchemaMigration",
                          "sqlite_autoindex_SchemaMigration_1"}
        if bulk_done:
            expected_names.add("IX_Item_Score")
        require({r[1] for r in schema} == expected_names, "Unexpected schema objects")
        ledger = conn.execute("SELECT * FROM SchemaMigration ORDER BY ToVersion").fetchall()
        require(len(ledger) == version, "Ledger count")
        expected_steps = definitions(workload, rows, steps)
        for i, row in enumerate(ledger):
            mid, checksum = (f"baseline-{FAMILY}-1", BASE_HASH) if i == 0 else expected_steps[i-1]
            require(row[:3] == (i+1, max(1,i), mid) and row[3] == checksum,
                    "Ledger definition mismatch")
            require(re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z", row[4])
                    and type(row[5]) is int and row[5] >= 0 and row[6] == FAMILY, "Ledger metadata")
        state = {"version": version, "rows": total, "verified_rows": good, "allowed": allowed,
                 "schema": schema, "ledger": ledger, "chain_value": value,
                 "integrity": "ok", "foreign_keys": [], "application_id": APP_ID,
                 "journal": journal, "page_count": scalar("PRAGMA page_count"),
                 "freelist_count": scalar("PRAGMA freelist_count")}
        conn.rollback()
        # Normalize tuple/list representation across runs.
        return json.loads(json.dumps(state))


def verify(db, evidence, label, journal, workload, rows, steps, version, allowed):
    start = time.monotonic_ns()
    args = [sys.executable, str(Path(__file__).resolve()), "--snapshot", str(db),
            journal, workload, str(rows), str(steps), str(version), str(allowed)]
    p = subprocess.run(args, capture_output=True, text=True, timeout=600)
    (evidence / (label + ".oracle.log")).write_text(p.stderr, encoding="utf-8")
    require(p.returncode == 0, f"{label} oracle failed: exit {p.returncode}")
    state = json.loads(p.stdout)
    save(evidence / (label + ".json"), state)
    return state, (time.monotonic_ns()-start)//1000


def command(binary, action, journal, workload, rows, steps, cache):
    return [str(binary), action, journal, workload, str(rows), str(steps), str(cache)]


def environment(root):
    return dict(os.environ, MM_MIGRATION_LAB_ROOT=str(root))


def parse(log, action, workload, expected_cache):
    lines = log.splitlines()
    def one(name):
        values = [line[len(name)+1:] for line in lines if line.startswith(name+"=")]
        require(len(values) == 1, "Missing/duplicate " + name)
        return values[0]
    require(one("BENCH_PASS") == action and one("SQLITE_VERSION") == os.environ["MM_EXPECT_SQLITE_VERSION"],
            "Native action/version mismatch")
    require(int(one("CACHE_PAGES")) == expected_cache and int(one("PAGE_SIZE")) == 4096,
            "Native page/cache mismatch")
    result = {"source_id": one("SQLITE_SOURCE_ID")}
    if action == "race":
        require(one("REQUESTED_VFS") == "unix", "Race VFS request missing")
        result["requested_vfs"] = "unix"
    if action == "baseline":
        return result
    for name in ("APPLY_US","COMMITTED_STEPS","SPILLS","PASCAL_HEAP_ALLOCATED",
                 "FINAL_VERSION","EXPECTED_FAILURE"):
        result[name.lower()] = int(one(name))
    require(result["expected_failure"] == int(action == "fail"), "Wrong failure marker")
    require(result["apply_us"] >= 0 and result["spills"] >= 0, "Invalid counter")
    events = [tuple(map(int, line[6:].split(","))) for line in lines if line.startswith("POINT=")]
    require(events and all(0 <= event[2] <= result["apply_us"] for event in events)
            and all(a[2] <= b[2] for a,b in zip(events,events[1:])), "Invalid timing")
    result["events"] = events
    # Compute only completed steps, retaining the incomplete/idle sequence in raw events.
    groups, group = [], []
    for event in events:
        if event[0] == BEFORE_BEGIN:
            require(not group, "Unterminated previous group")
        group.append(event)
        if event[0] in (AFTER_COMMIT, IDLE_COMMIT):
            groups.append(group)
            group = []
    expected = [BEFORE_BEGIN, AFTER_BEGIN, AFTER_INSPECT, BEFORE_SQL] + (
        [AFTER_SQL]*3 if workload=="bulk" else [AFTER_SQL]) + [
        AFTER_CHECKS, AFTER_VALIDATION, AFTER_LEDGER, AFTER_VERSION, BEFORE_COMMIT, AFTER_COMMIT]
    phase_totals = {}
    committed = 0
    idle = 0
    for g in groups:
        kinds = [e[0] for e in g]
        require(g[0][3]==0 and g[-1][3]==0 and all(e[3]==1 for e in g[1:-1]),
                "Wrong transaction state")
        if kinds[-1] == IDLE_COMMIT:
            require(kinds == [BEFORE_BEGIN, AFTER_BEGIN, AFTER_INSPECT, IDLE_COMMIT],
                    "Unexpected idle path")
            idle += 1
            continue
        require(kinds == expected, "Invalid completed step event order")
        nsql = 3 if workload=="bulk" else 1
        require([e[1] for e in g[4:4+nsql]] == list(range(1,nsql+1)), "SQL ordinals")
        names = ["begin", "inspect_before", "dispatch"] + (
            ["ddl", "dml", "index"] if workload=="bulk" else ["dml"]) + [
            "postconditions", "integrity", "ledger", "version", "inspect_after", "commit"]
        for name, a, b in zip(names, g, g[1:]):
            phase_totals[name] = phase_totals.get(name,0) + b[2]-a[2]
        committed += 1
    require(committed == result["committed_steps"] and idle == int(action != "fail"),
            "Step accounting mismatch")
    require(bool(group) == (action=="fail"), "Unexpected incomplete transaction")
    if group:
        require([e[0] for e in group] == expected[:4+(3 if workload=="bulk" else 1)],
                "Failure not at expected postcondition")
    result["phase_us"] = phase_totals
    return result


def run_native(binary, root, evidence, action, journal, workload, rows, steps, cache):
    args = command(binary, action, journal, workload, rows, steps, cache)
    timefile = evidence / (action + ".resource.log")
    start = time.monotonic_ns()
    with (evidence / (action+".log")).open("w", encoding="utf-8") as output:
        # GNU time launches another process: terminate the entire owned group
        # on timeout before any oracle opens or removes this fixture.
        with subprocess.Popen(["/usr/bin/time","-o",str(timefile),"-f","%U %S %M",*args],
                              cwd=root, env=environment(root), stdout=output,
                              stderr=subprocess.STDOUT, start_new_session=True) as p:
            try:
                p.wait(timeout=600)
            except BaseException:
                if p.poll() is None:
                    try:
                        os.killpg(p.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                p.wait(timeout=30)
                raise
            returncode = p.returncode
    wall = (time.monotonic_ns()-start)//1000
    require(returncode==0, f"Native {action} exit {returncode}")
    result = parse((evidence / (action+".log")).read_text(), action, workload, cache)
    user, system, rss = timefile.read_text().split()
    result.update(wall_us=wall, cpu_user_s=float(user), cpu_system_s=float(system),
                  peak_rss_kib=int(rss))
    return result


def allow(db):
    with contextlib.closing(connect(db)) as conn:
        conn.execute("PRAGMA synchronous=FULL")
        with conn:
            conn.execute("UPDATE TestGate SET Allowed=1 WHERE ID=1")


def unchanged_schema(before, after, workload):
    if workload == "chain":
        require(before["schema"] == after["schema"], "Chain schema changed")
    else:
        require([r for r in before["schema"] if r[1]!="Item"] ==
                [r for r in after["schema"] if r[1] not in ("Item","IX_Item_Score")],
                "Unrelated schema changed")
    require(before["ledger"] == after["ledger"][:len(before["ledger"])],
            "Committed ledger prefix changed")


def case(binary, staging, journal, workload, rows, steps, round_no, failure=False):
    name = f"{journal}-{workload}-{rows}-{steps}-{round_no}" + ("-failure" if failure else "")
    evidence = staging / name
    evidence.mkdir()
    with tempfile.TemporaryDirectory(prefix="lab-migration-01-",dir=staging) as tmp:
        root = Path(tmp)
        cache = 10000
        db, seed_us = seed(root,journal,rows,int(not failure))
        baseline = run_native(binary,root,evidence,"baseline",journal,workload,rows,steps,cache)
        before, _ = verify(db,evidence,"before",journal,workload,rows,steps,1,int(not failure))
        size_before = sizes(db)
        if failure:
            failed = run_native(binary,root,evidence,"fail",journal,workload,rows,steps,cache)
            partial = 1 if workload=="bulk" else 2
            recovered, recovery_us = verify(db,evidence,"failed",journal,workload,rows,steps,partial,0)
            require(failed["committed_steps"] == partial-1, "Wrong partial commit count")
            if workload=="bulk":
                require(recovered==before, "Rollback changed physical schema or logical state")
            else:
                unchanged_schema(before,recovered,workload)
            allow(db)
            prior, _ = verify(db,evidence,"allowed",journal,workload,rows,steps,partial,1)
            require(prior=={**recovered,"allowed":1}, "Unexpected gate mutation")
        else:
            partial, prior, failed, recovery_us = 1, before, None, None
        measured = run_native(binary,root,evidence,"apply",journal,workload,rows,steps,cache)
        require(measured["committed_steps"]==steps+1-partial, "Missing commits")
        after, oracle_us = verify(db,evidence,"after",journal,workload,rows,steps,steps+1,1)
        unchanged_schema(prior,after,workload)
        size_after = sizes(db)
        replay = run_native(binary,root,evidence,"replay",journal,workload,rows,steps,cache)
        require(replay["committed_steps"]==0, "Replay committed a migration")
        require(verify(db,evidence,"replay",journal,workload,rows,steps,steps+1,1)[0]==after,
                "Replay changed database")
        require(len({x["source_id"] for x in (baseline,measured,replay)})==1, "Source mismatch")
        result = {"name":name,"journal":journal,"workload":workload,"rows":rows,"steps":steps,
                  "round":round_no,"failure_case":failure,"seed_us":seed_us,
                  "oracle_us":oracle_us,"recovery_oracle_us":recovery_us,
                  "size_before":size_before,"size_after":size_after,"failed":failed,
                  "apply":measured,"replay":replay,"verified":True}
        save(evidence / "result.json",result)
    print(f"===== 01C {name} PASS apply={measured['apply_us']}us =====",flush=True)
    return result


def wait_marker(process, log, prefix, timeout=180):
    fd = process.stdout.fileno()
    data = bytearray()
    deadline = time.monotonic()+timeout
    while True:
        remain = deadline-time.monotonic()
        require(remain>0 and bool(select.select([fd],[],[],remain)[0]), "Marker timeout")
        chunk = os.read(fd,4096)
        require(bool(chunk), "Child exited before marker: " +
                data[-2048:].decode("utf-8", errors="replace"))
        data.extend(chunk)
        log.write(chunk)
        log.flush()
        require(len(data)<1024*1024,"Marker transcript too large")
        for line in data.split(b"\n")[:-1]:
            if line.rstrip(b"\r").startswith(prefix):
                return bytes(data),line.rstrip(b"\r")


def reap(process, log):
    if process.poll() is None:
        process.kill()
    tail,_ = process.communicate(timeout=30)
    log.write(tail or b"")


def spill_case(binary, staging, journal, rows):
    evidence = staging / f"spill-{journal}-{rows}"
    evidence.mkdir()
    with tempfile.TemporaryDirectory(prefix="lab-migration-01-",dir=staging) as tmp:
        root=Path(tmp)
        db,_=seed(root,journal,rows,1)
        cache=64
        run_native(binary,root,evidence,"baseline",journal,"bulk",rows,1,cache)
        before,_=verify(db,evidence,"before",journal,"bulk",rows,1,1,1)
        with (evidence/"crash.log").open("wb") as log:
            with subprocess.Popen(command(binary,"crash",journal,"bulk",rows,1,cache),
                                  cwd=root,env=environment(root),stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE,stderr=subprocess.STDOUT,bufsize=0) as p:
                try:
                    transcript,marker=wait_marker(p,log,b"SPILL_READY=")
                    spilled=int(marker.split(b"=",1)[1])
                    require(spilled>0,"No actual dirty page spill observed")
                    require(("SQLITE_VERSION="+os.environ["MM_EXPECT_SQLITE_VERSION"]+"\n").encode() in transcript and
                            b"CACHE_PAGES=64\n" in transcript,"Crash runtime profile")
                    at_marker=sizes(db)
                    if journal=="wal":
                        require((at_marker["-wal"] or 0)>32,"No spilled WAL frames")
                    else:
                        require((at_marker["-journal"] or 0)>512,"No rollback journal")
                    require(p.poll() is None,"Child not alive")
                    p.kill()
                    p.wait(timeout=30)
                    require(p.returncode==-signal.SIGKILL,"Not SIGKILL")
                finally:
                    reap(p,log)
        after_kill=sizes(db)
        recovered,recovery_us=verify(db,evidence,"recovered",journal,"bulk",rows,1,1,1)
        require(recovered==before,"Spill crash failed rollback")
        retry=run_native(binary,root,evidence,"apply",journal,"bulk",rows,1,cache)
        require(retry["committed_steps"]==1,"Spill retry failed")
        after,_=verify(db,evidence,"after",journal,"bulk",rows,1,2,1)
        unchanged_schema(before,after,"bulk")
        replay=run_native(binary,root,evidence,"replay",journal,"bulk",rows,1,cache)
        require(replay["committed_steps"]==0 and
                verify(db,evidence,"replay",journal,"bulk",rows,1,2,1)[0]==after,"Spill replay")
        result={"name":evidence.name,"journal":journal,"rows":rows,"cache_pages":cache,
                "spill_pages":spilled,"returncode":-signal.SIGKILL,"sizes_at_marker":at_marker,
                "sizes_after_kill":after_kill,"recovery_oracle_us":recovery_us,
                "retry":retry,"verified":True}
        save(evidence/"result.json",result)
    print(f"===== 01C {evidence.name} PASS spill_pages={spilled} =====",flush=True)
    return result


def race_case(binary, staging, journal, rows, workers, shared):
    name=f"race-{journal}-{'shared' if shared else 'independent'}-{workers}"
    evidence=staging/name
    evidence.mkdir()
    with contextlib.ExitStack() as stack:
        roots, dbs, states, logs, processes, prefixes = [], [], [], [], [], []
        for i in range(1 if shared else workers):
            root=Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="lab-migration-01-",dir=staging)))
            ev=evidence/f"db-{i}"
            ev.mkdir()
            db,_=seed(root,journal,rows,1)
            run_native(binary,root,ev,"baseline",journal,"bulk",rows,1,10000)
            before,_=verify(db,ev,"before",journal,"bulk",rows,1,1,1)
            roots.append(root); dbs.append(db); states.append(before)
        try:
            for i in range(workers):
                root=roots[0 if shared else i]
                log=stack.enter_context((evidence/f"worker-{i}.log").open("wb"))
                p=stack.enter_context(subprocess.Popen(
                    command(binary,"race",journal,"bulk",rows,1,10000),
                    cwd=root,env=environment(root),stdin=subprocess.PIPE,stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,bufsize=0))
                logs.append(log); processes.append(p)
                prefix,marker=wait_marker(p,log,b"RACE_READY")
                require(marker==b"RACE_READY","Wrong barrier marker")
                prefixes.append(prefix)
            start=time.monotonic_ns()
            for p in processes:
                p.stdin.write(b"go\n")
                p.stdin.flush()
            # Drain all child outputs concurrently. No per-worker external timer.
            with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
                futures=[pool.submit(p.communicate,timeout=600) for p in processes]
                tails=[f.result()[0] for f in futures]
            wall_us=(time.monotonic_ns()-start)//1000
            metrics=[]
            for p,log,prefix,tail in zip(processes,logs,prefixes,tails):
                log.write(tail)
                require(p.returncode==0,"Concurrent native exit")
                metrics.append(parse((prefix+tail).decode(),"race","bulk",10000))
        finally:
            # Close process contexts only after all started children are killed/reaped.
            for p in processes:
                if p.poll() is None:
                    p.kill()
            for p in processes:
                p.wait(timeout=30)
        require(sum(m["committed_steps"] for m in metrics)==(1 if shared else workers),
                "Duplicate or missing migration commits")
        for i,(db,before) in enumerate(zip(dbs,states)):
            after,_=verify(db,evidence/f"db-{i}","after",journal,"bulk",rows,1,2,1)
            unchanged_schema(before,after,"bulk")
        result={"name":name,"journal":journal,"rows_per_database":rows,"workers":workers,
                "shared_database":shared,"wall_us":wall_us,"worker_metrics":metrics,
                "verified":True}
        save(evidence/"result.json",result)
    print(f"===== 01C {name} PASS =====",flush=True)
    return result


def summarize(results):
    groups={}
    for result in results:
        if result["failure_case"]:
            continue
        key=(result["journal"],result["workload"],result["rows"],result["steps"])
        groups.setdefault(key,[]).append(result)
    summary=[]
    for (journal,workload,rows,steps),group in sorted(groups.items()):
        values=[x["apply"]["apply_us"] for x in group]
        phases={}
        for name in group[0]["apply"]["phase_us"]:
            phases[name]=statistics.median(x["apply"]["phase_us"][name] for x in group)
        med=statistics.median(values)
        summary.append({"journal":journal,"workload":workload,"rows":rows,"steps":steps,
                        "n":len(values),"apply_us_min":min(values),"apply_us_p50":med,
                        "apply_us_max":max(values),"phase_us_median":phases,
                        "peak_rss_kib_median":statistics.median(x["apply"]["peak_rss_kib"] for x in group),
                        "cpu_s_median":statistics.median(x["apply"]["cpu_user_s"]+
                                                        x["apply"]["cpu_system_s"] for x in group),
                        "throughput_per_second": (rows if workload=="bulk" else steps)*1e6/med if med else None,
                        "p95":None,"p99":None})
    return summary


def run_races(binary, staging, profile):
    results = []
    for journal in ("delete", "wal"):
        for workers in ((2,4,8) if profile=="full" else (2,)):
            for shared in (True,False):
                results.append(race_case(binary, staging, journal,
                                         100000 if profile=="full" else 1000,
                                         workers, shared))
                # Retain completed groups if a later group fails.
                save(staging/"race-summary.json", results)
    require(len(results)==(12 if profile=="full" else 4), "Incomplete race matrix")
    return results


def verify_runtime(staging, reference):
    native_logs = [p for p in staging.rglob("*.log")
                   if not p.name.endswith((".oracle.log",".resource.log"))]
    for path in native_logs:
        ids = [line for line in path.read_text().splitlines()
               if line.startswith("SQLITE_SOURCE_ID=")]
        require(ids==reference, "Native SQLite source mismatch: "+path.name)
    save(staging/"runtime-verification.json",
         {"source_id":reference[0].split("=",1)[1],"native_logs_checked":len(native_logs)})


def main():
    if len(sys.argv)==9 and sys.argv[1]=="--snapshot":
        _,_,db,journal,workload,rows,steps,version,allowed=sys.argv
        print(json.dumps(snapshot(Path(db),journal,workload,int(rows),int(steps),int(version),int(allowed))))
        return
    require(len(sys.argv)==3,"usage: migration-stress.py BIN STAGE")
    binary,stage=[Path(x).resolve(strict=True) for x in sys.argv[1:]]
    profile=os.environ.get("MM_MIGRATION_C_PROFILE","full")
    require(profile in ("smoke","full"),"Invalid 01C profile")
    require(Path("/usr/bin/time").is_file(), "GNU /usr/bin/time required")
    require(shutil.disk_usage(stage).free >= (5*1024**3 if profile=="full" else 512*1024**2),
            "Insufficient free space for synthetic fixture")
    staging=stage/"stress"
    staging.mkdir()
    with contextlib.closing(sqlite3.connect(":memory:")) as conn:
        source_id=conn.execute("SELECT sqlite_source_id()").fetchone()[0]
    save(staging/"provenance.json",{"profile":profile,"python":sys.version,
        "sqlite":sqlite3.sqlite_version,"oracle_source_id":source_id,
        "binary_sha256":hashlib.sha256(binary.read_bytes()).hexdigest(),
        "cpu_count":os.cpu_count(),"filesystem_free_bytes":shutil.disk_usage(stage).free,
        "cache_pages":10000,"seed_payload_bytes":128,
        "full_repetitions":3,"synchronous":"FULL","page_size":4096})
    bulk_sizes=(1000,10000,100000,1000000,5000000) if profile=="full" else (1000,10000)
    chain_sizes=(1,10,50,100,500) if profile=="full" else (1,10)
    repetitions=3 if profile=="full" else 1
    results=[]
    for journal in ("delete","wal"):
        for rows in bulk_sizes:
            for i in range(repetitions):
                results.append(case(binary,staging,journal,"bulk",rows,1,i))
        for steps in chain_sizes:
            for i in range(repetitions):
                results.append(case(binary,staging,journal,"chain",3,steps,i))
        results.append(case(binary,staging,journal,"bulk",100000 if profile=="full" else 10000,1,0,True))
        results.append(case(binary,staging,journal,"chain",3,10,0,True))
    save(staging/"benchmark-results.json",results)
    save(staging/"benchmark-summary.json",summarize(results))
    spill_rows=1000000 if profile=="full" else 10000
    spills=[spill_case(binary,staging,journal,spill_rows) for journal in ("delete","wal")]
    save(staging/"spill-summary.json",spills)
    races=run_races(binary,staging,profile)
    require(len(results)==(64 if profile=="full" else 12) and len(spills)==2
            and len(races)==(12 if profile=="full" else 4),"Incomplete campaign")
    reference = [line for line in (stage/"delete"/"init.log").read_text().splitlines()
                 if line.startswith("SQLITE_SOURCE_ID=")]
    require(len(reference)==1,"Missing 01A reference source ID")
    verify_runtime(staging,reference)
    print(f"===== LAB-MIGRATION-01C {profile.upper()} PASS ({len(results)} workloads, "
          f"{len(spills)} spill crashes, {len(races)} races) =====",flush=True)


if __name__=="__main__":
    main()
