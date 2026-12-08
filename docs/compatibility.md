# Compatibility and build profiles

The implementation uses Object Pascal in Delphi mode under FPC and mORMot2's raw SQLite API. It does not require the ORM or REST layer. Candidate scripts target Linux x86_64, FPC 3.2.5 and mORMot2 2.4.18232 (ead6470c0c4abba78c11ca8bc157e5cfee804972). MM-02 is qualified on Omarchy Linux x86_64, FPC 3.2.5, upstream 18b2c462 and dynamic SQLite 3.54.1; [evidence](evidence-MM-02.md).

| Profile | Status |
|---|---|
| FPC 3.2.5 / Linux x86_64 / static SQLite 3.51.3 qualified snapshot | Original engine measured, standalone pending |
| Same compiler / dynamic SQLite 3.54.1 / upstream 18b2c462 | MM-02 full and A/B PASS |
| Debian 13 | Pending |
| FPC other versions, Delphi, Windows, other architectures | Unverified; not claimed |

The pinned [static initialization unit](https://github.com/synopse/mORMot2/blob/ead6470c0c4abba78c11ca8bc157e5cfee804972/src/db/mormot.db.raw.sqlite3.static.pas) expects 3.51.2; its NOSQLITE3STATIC conditional loads a dynamic SQLite library. Build mode dynamic uses that conditional; ensure the loader can resolve a suitable system library, including the symbols expected by the pinned mORMot2. It may fail on incompatible installations; no fallback to another binary or version. See [SQLite WAL-reset issue](https://sqlite.org/wal.html#the_wal_reset_bug); gate conservatively requires >=3.51.3 for this campaign. No claim that every earlier release lacks a fix.

Static mode is the exact experimental profile, with explicit MM_SQLITE_SOURCE_DIR and checked SHA256SUMS, source revision bc6e36666effe869b50ddeb9b396d11078e790d4 and sqlite3.o SHA256 9e4fc53daec07e057b957c604becc65dfdc7a205a7411cfd4c887d9403bdc043. No private path embedded in scripts and no binary redistributed. If the snapshot is unavailable, the independent dynamic route is the candidate; the exact qualified dynamic profile is documented in MM-02; other versions require qualification. A newer mORMot2 pin or compiler version may be explicitly selected with MM_MORMOT_SHA or MM_FPC_VERSION for a new campaign, not as evidence of support. MM_REQUIRED_SQLITE_VERSION optionally requires an exact runtime version.

Ledger format and hash framing are intentionally unchanged by extraction. See [reference test](testing.md#reference-compatibility). No schema migration is necessary merely to rename Pascal units. Still test any existing application's exact registry and fixtures before switching the dependency. Keep stable unit namespace, no conflicting types or second authoritative engine. Delphi/Lazarus project integration requires compiler-specific project settings; the included console .lpr files are FPC targets.
