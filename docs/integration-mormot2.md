# Integration with mORMot2

Use `TSqlDataBase` from `mormot.db.raw.sqlite3`, initialize the SQLite library through the application (static unit or suitable dynamic initialization), and add the two migration units to the project. The migration engine borrows rather than creates a connection. With ORM applications, arrange offline/exclusive schema maintenance before starting live ORM users; do not assume automatic ORM schema updates and explicit migrations are interchangeable. Ensure application schema/version and registry agree. The engine is not an ORM schema diff generator.

## Linux VFS lesson

At the verified pin, [TSqlDataBase.DBOpen](https://github.com/synopse/mORMot2/blob/ead6470c0c4abba78c11ca8bc157e5cfee804972/src/db/mormot.db.raw.sqlite3.pas#L7632-L7697) selects unix-excl for unencrypted POSIX databases. It falls back to default VFS only if open_v2 fails; its subsequent sqlite_master query may fail on contention and get reported as SQLITE_NOTADB. This error is not proof of corruption. `PRAGMA locking_mode=NORMAL` after open does not change the VFS.

The historical race failed before Apply, then passed all 12 groups after using:

```pascal
Db := TSqlDataBase.Create(
  'file:fixture.sqlite3?mode=rw&vfs=unix', '',
  SQLITE_OPEN_READWRITE or SQLITE_OPEN_URI);
```

This is a fixed synthetic filename in a private directory. URI parameter vfs overrides open_v2's VFS argument. Encode/validate real paths safely (including ?, # and %); do not concatenate untrusted input. Use read/write without CREATE to open existing files. Set BusyTimeout, FK ON, FULL, and cache/locking policy as required. BusyTimeout set after open cannot fix a failure inside constructor. Never mix incompatible VFSs on the same live file; never disable locking. See official [VFS](https://sqlite.org/vfs.html), [URI](https://sqlite.org/uri.html), [open_v2](https://sqlite.org/c3ref/open.html) and [WAL](https://sqlite.org/wal.html).

## Multi-database

One database per customer/organization is a useful independent persistence boundary. Use one connection/owner per worker and coordinate maintenance. SQLite serializes writers per database; different files can migrate concurrently. Do not infer simultaneous write transactions to one file or atomic cross-file operations. The two-database example reuses one sealed registry sequentially; actual concurrent registry sharing is unqualified. The stress harness uses separate processes, a separate registry/connection each. In production bound concurrency by RAM/I/O, preserve per-file maintenance lease, and verify exact workload on actual hardware.
