# Recovery and durability

A failure before commit is handled by rollback if the transaction remains active. A successful commit cannot be undone by this component. After crash/ambiguous I/O or commit error: stop competing writers, keep DB and all journal/WAL/SHM files together, reopen with the intended compatible VFS, inspect identity/version/ledger, validate live application state, and reconcile. If consistent at an earlier version, retry the same definition; if already committed, replay must not execute it again. If history/version/schema is invalid, fail closed, investigate or restore from a verified backup. No automatic baseline, deletion of sidecars, arbitrary downgrade or forced repair.

```mermaid
flowchart TD
 A[Failure or process death] --> B[Stop writers and preserve files]
 B --> C[Reopen with correct VFS]
 C --> D{Inspect and validate}
 D -->|Earlier valid version| E[Retry unchanged definition]
 D -->|Committed valid version| F[Continue or replay]
 D -->|Invalid or uncertain| G[Investigate or verified restore]
```

Tested historically: deterministic SIGKILL between transaction steps, including after completed commit; two dirty-spill crashes. Not tested: actual power loss, storage write-cache failure, crash inside commit, concurrent worker crash, native-first recovery versus oracle-first, encrypted databases, network filesystems, backup/restore integration under large stress. FULL is a SQLite setting, not a hardware guarantee. Caller must qualify storage and backup. A valid checksum is not an authenticity signature.
