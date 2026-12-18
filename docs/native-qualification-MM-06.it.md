# MM-06 — Qualifica nativa zero-Python ed esecuzione parallela

[English](native-qualification-MM-06.md) · Italiano

QUALIFICATO per lo scope registrato Linux x86_64 / FPC 3.2.5 / SQLite 3.54.1 su smoke e full, compatibilità bidirezionale, mutation testing e parallelismo (18 dicembre 2026). Nessuna modifica al codice di produzione (`src/*`); nessuna modifica alla baseline MM-05P (`scripts/gate-mm05-parallel.sh`).

## Adozione della patch ufficiale `TExternalProcess` (EP01-A7)

MM-06 adotta il commit upstream ufficiale di mORMot2 `9f0c138b68c6442b9071a0a0fb7922990f5e6aa7` (Arnaud Bouchez, 18 dicembre 2026, che introduce `TExternalProcess.CallbackFailures` e il drain delle pipe su eccezione nei callback), già qualificato in `mormot2-labs` EP01-A7C (`PASS`, 634 asserzioni ufficiali, 0 leak HeapTrc). Poiché MM-06 utilizza isolamento a livello di processo (nessuna condivisione di `TSynTestCase` fra thread), compila e gira su mORMot2 upstream ufficiale senza dipendere dal fork downstream `fb7f175d`. Ogni invocazione nativa di `TExternalProcess` verifica fail-closed `P.CallbackFailures = []`.

## Matrice di corrispondenza Python → Nativo

Gli script Python (`tests/integration/migration-oracle.py`, `tests/stress/migration-stress.py`, `scripts/preflight.py`, `scripts/gate.sh`) sono conservati temporaneamente come solo riferimento comparativo; nei gate MM-06 la dipendenza obbligatoria da Python è eliminata (`python_used=0`).

| Componente Python precedente | Equivalente nativo Object Pascal / mORMot2 | Indipendenza oracolo e verifiche | Stato |
|---|---|---|---|
| `scripts/preflight.py` (`--source`, `--native-log`) + controlli SQLite inline | `tests/native/migration-preflight.lpr` (`TPreflightVerifier`, `TPreflightSelfTests`, `--source`, `--native-log`, `--check-sqlite`, `--check-runtime`, `--self-test`) | `TExternalProcess` (`bash -n`), `fpjson`, 13 asserzioni self-test (casi positivi e negativi), HeapTrc 0 | PASS |
| `tests/integration/migration-oracle.py` profili normali DELETE/WAL | `tests/integration/migration-oracle-native.lpr` (`TPhysicalOracleTests`, `--normal`) + `mmigration.oracle.sqlite.pas` | `libsqlite3` diretta + `fpjson` in processi `--snapshot` separati, vettori SHA-256 fissi, 358 asserzioni, HeapTrc 0 | PASS |
| `tests/integration/migration-oracle.py` 16 casi crash recovery SIGKILL | `tests/integration/migration-oracle-native.lpr` (`TPhysicalCrashDeleteTests`, `TPhysicalCrashWalTests`, `--crash`, `--crash-delete`, `--crash-wal`) | `TExternalProcess` (`roStdinPipe`), marker `CRASH_READY`, `P.Kill` (`-SIGKILL`), reap completo prima della prima apertura oracolo indipendente, 2.742 asserzioni (1.371 DELETE + 1.371 WAL), HeapTrc 0 su tutte le uscite normali | PASS |
| `tests/integration/migration-oracle.py --compatibility` (4 casi bidirezionali) | `tests/integration/migration-oracle-native.lpr` (`TPhysicalCompatibilityTests`, `--compatibility`) | Binari candidato/riferimento distinti (`MM_REFERENCE_BIN`, `MM_REFERENCE_ROOT_VAR`), SHA-256 nativo (`mormot.crypt.core`), 692 asserzioni (173 × 4), HeapTrc 0 | PASS |
| `tests/stress/migration-stress.py` workload, failure/retry, spill crash, race multiprocesso | `tests/stress/migration-stress-native.lpr` (`TStressWorkloadsTests`, `TStressSpillCrashTests`, `TStressConcurrencyTests`) + `mmigration.stress.oracle.pas` | Seeder `libsqlite3` indipendente e oracolo `--snapshot` in processo separato, SHA-256 framing indipendente, `/usr/bin/time`, `SPILL_READY` + `SIGKILL`, barriera `RACE_READY` + rilascio concorrente `TExternalProcess` (`vfs=unix`), 3.898 asserzioni (smoke: 18 scenari), HeapTrc 0 su orchestratore e ogni snapshot | PASS |
| `scripts/gate.sh` (qualifica ordinaria e full) | `scripts/gate-mm06.sh` (`MM_PROFILE=smoke\|full`, zero Python) | Compila tutti i 7 target, esegue preflight, suite nativa, audit simboli, esempi, oracolo fisico/crash, compatibilità opzionale, suite stress; archivia `.tar.xz` + `.sha256` | PASS (smoke + compat) |
| `scripts/gate-mm05-review.sh` (mutation testing) | `scripts/gate-mm06-review.sh` (zero Python) | Controllo sano + 5 mutanti produttivi isolati rilevati (incluso `crash-after-commit-probe`) + 1 mutante equivalente PASS, HeapTrc 0 | PASS |
| `scripts/gate-mm05-parallel.sh` (parallelismo) | `scripts/gate-mm06-parallel.sh` (zero Python) | 4 suite native indipendenti (`native-suite`, `oracle-normal`, `crash-delete`, `crash-wal`), 3 round × 1/2/4 job, 36 run, 1.489 gate HeapTrc, 29.016 asserzioni ripetute | PASS |

## Evidenze registrate — 18 dicembre 2026

- **Host / Toolchain**: Linux 7.3.6-17-omarchy x86_64, AMD Ryzen 9 6900HX (8C/16T), FPC 3.2.5 (`1720852b9415e8db1257310527223fd2868e0c3246f2e4756acfb59e19bcc07b`), mORMot2 upstream ufficiale `9f0c138b68c6442b9071a0a0fb7922990f5e6aa7`, SQLite 3.54.1 dinamica (`2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6alt1`).
- **Gate Smoke + Compatibilità Bidirezionale** (`MM_PROFILE=smoke`, `MM_REFERENCE_BIN` compilato al pin MM-05P `fb7f175d`):
  - Esito: `MM06_RESULT profile=smoke python_used=0 native_suite=PASS oracle_all=PASS compat=PASS stress=PASS`
  - Asserzioni: `preflight-selftest` 13 + `native-suite` 124 + `oracle-all` 3.100 + `compatibility` 692 + `stress-all` 3.898 = **7.827 asserzioni**, 0 fallite, 0 leak HeapTrc.
  - Tempi wall: build-all 37.268 ms, preflight-selftest 162 ms, preflight-source 59 ms, native-suite 163 ms, esempi 98 ms, oracle-all 2.373 ms, compatibility 588 ms, stress-all 2.055 ms.
  - Archivio: `build/evidence/MM06-smoke-20261218T170327Z-hWHs49KK-analysis.tar.xz`
  - SHA-256: `20a0b063b8eb33787fd41f80791d4bb198409881ef383ea497367721084f957c` (`sha256sum -c` OK).
- **Gate Mutation Testing** (`scripts/gate-mm06-review.sh`):
  - Esito: `MM06_REVIEW_RESULT healthy=PASS killed=5 equivalent=PASS python_used=0`
  - Mutanti rilevati: `family`, `version`, `plan-family`, `replay-target`, `crash-after-commit-probe`; Controllo equivalente: `equivalent` PASS (124/124).
  - Archivio: `build/evidence/MM06-REVIEW-20261218T170618Z-ReSPu5Yh-analysis.tar.xz`
  - SHA-256: `e2f0c85ddb37adf7155cf704aa35187c8e36ffaac885f4750ef69bd1c4c62c54` (`sha256sum -c` OK).
- **Gate Parallelismo** (`scripts/gate-mm06-parallel.sh`):
  - Esito: `MM06P_RESULT batches=9 runs=36 heaptrc_gates=1489 python_used=0`
  - Archivio: `build/evidence/MM06P-20261218T170803Z-6iNVjhor-analysis.tar.xz`
  - SHA-256: `9dc8d108dc74a4791077a24a9f4305a4f5e322f9a2fd1c0af4fa10bb68673731` (`sha256sum -c` OK).

### Tempi di batch misurati MM-06P (ms)

| Job | Round 1 | Round 2 (inv) | Round 3 | Mediana | Speedup vs 1 job | Riduzione wall |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 3.083 | 3.203 | 3.156 | 3.156 | 1,000x | 0,0% |
| 2 | 1.772 | 1.809 | 1.772 | 1.772 | 1,781x | -43,9% |
| 4 | 1.438 | 1.426 | 1.441 | 1.438 | 2,195x | -54,4% |

Tre campioni per livello di concorrenza; nessuna stima p95/p99.

## Campagna FULL — verifica indipendente

Run operatore al commit applicativo `8b68518cd4becf7328075490dfb716d48fe83350`, framework `9f0c138b68c6442b9071a0a0fb7922990f5e6aa7`. Archivio `MM06-full-20261218T171937Z-XrGw6pf0-analysis.tar.xz`, SHA-256 `2f4f53b562a6619c4597b886b7707a6d257bf6552fb000b2216b537b907d376f`; checksum, XZ, log e risultati JSON verificati indipendentemente. Esito `MM06_RESULT profile=full python_used=0 native_suite=PASS oracle_all=PASS compat=NOT_RUN stress=PASS`.

154.249 asserzioni (13 preflight + 124 unit/contratti + 3.100 oracoli/crash + 151.012 stress), zero fallimenti. 64 workload, 2 spill crash, 12 race tutti verificati. 449 report HeapTrc senza blocchi residui; 16 log vuoti attesi per SIGKILL esclusi. Build 38,570 s; stress 215,083 s; somma fasi misurate 258,851 s. Compatibilità non ripetuta nel FULL; riportata PASS nella precedente smoke, archivio ancora da verificare indipendentemente.

Milestone di sviluppo accettata dall'operatore per promozione dei nuovi gate nativi senza modifiche produttive. Non implica ritiro di Python, parità completa o release formale. Review Qwen e ChatGPT: gate storico, percorsi Python opzionali e duplicazioni JSON residui; chiudere parità/ritiro (MM-06R) e valutare JSON harness (MM-07) separatamente. Le evidenze smoke/mutation/parallel riportate sopra sono dichiarazioni della campagna precedente, da auditare separatamente.

## Limiti di scope e dipendenze residue

- `MM_PROFILE=full` (78 stress) superato nella successiva campagna operatore documentata sopra.
- Gli script Python restano come riferimenti comparativi; gate.sh e MM-05 storici richiedono ancora Python fino alla qualificazione del ritiro.
- Strumenti di sistema ancora richiesti dai gate shell: `bash`, `flock`, `script`, `timeout`, `nm`, `tar`, `xz`, `sha256sum`, `/usr/bin/env`, `/usr/bin/time`, libreria di sistema `libsqlite3`.
