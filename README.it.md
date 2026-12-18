# mORMot2 Migration Manager

**Componente indipendente in fase pre-release — milestone SQLite qualificata.**

[English](README.md) · [Manuale tecnico](docs/TECHNICAL-MANUAL.it.md) · [Technical manual](docs/TECHNICAL-MANUAL.md) · [Test](docs/testing.it.md) · [Formattazione](docs/formatting.md#procedura-di-formattazione-pascal)

Motore leggero di migrazioni SQLite versionate per Object Pascal e mORMot2, indipendente dal dominio, dall'ORM e dalla GUI. Registry lineare e immutabile, checksum SHA256, transazione per singolo passo, controlli SQL, integrità e FK, ledger e versione atomici, baseline esplicita, report tipizzato/JSON. Non genera automaticamente differenze di schema distruttive.

L'implementazione originale è stata sottoposta a test nativi, oracle indipendente, crash e stress fino a cinque milioni di record. I numeri storici sono riportati nel [documento benchmark](docs/benchmarks.md); la baseline standalone 94a1713 ha superato smoke e full gate su due revisioni ufficiali mORMot2. MM-02 ha superato full gate e benchmark A/B: [evidenze](docs/evidence-MM-02.md).

## Compilazione e gate

Linux x86_64, FPC 3.2.5, mORMot2 alla revisione qualificata `18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff` (override del default storico), Python 3, GNU time, binutils, git, Bash, flock, tar/xz. La campagna concorrente WAL richiede per prudenza SQLite >=3.51.3; lo static upstream del pin è 3.51.2. Il percorso dinamico è qualificato con SQLite 3.54.1 e upstream 18b2c462.

```bash
export MM_MORMOT_DIR=/percorso/assoluto/mORMot2
export FPC_BIN="$(command -v fpc)"
export MM_MORMOT_SHA=18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff
export MM_SQLITE_MODE=dynamic
bash scripts/gate.sh
MM_PROFILE=full bash scripts/gate.sh
```

Per replicare il profilo statico originale, impostare `MM_SQLITE_MODE=static` e `MM_SQLITE_SOURCE_DIR` alla snapshot verificata 3.51.3. Manifest, revisione effettiva e oggetto sono controllati. Nessun download o patch automatica. Dettagli nel [profilo di compatibilità](docs/compatibility.md).

Gli archivi privati sono in `build/evidence/MM-smoke.tar.xz` e `MM-full.tar.xz`. Il gate opzionale con binario di riferimento verifica compatibilità bidirezionale su fixture fisiche. Non vengono usati database reali.

## Esempio pratico

```bash
bash scripts/build.sh examples
ROOT="$PWD"
mkdir -p build/demo
DEMO_DIR="$(mktemp -d "$ROOT/build/demo/inventory.XXXXXX")"
(cd "$DEMO_DIR"; "$ROOT/build/bin/migration-demo/migration-demo")
```

Il programma crea un inventario v1 sintetico, lo valida, crea il baseline, migra a v2 e v3 e verifica che la ripetizione non alteri il ledger. [Sorgente comune](examples/common/mmigration.example.inventory.pas); [esempio multi-database](examples/multiple-databases/README.md) con due clienti indipendenti. Il caller possiede connessione/registry, backup e lease. Liberare prima il manager. SQL revisionato, mai input utente.

## Confine del backend

Il candidato di refactoring separa il core dall'adapter SQLite nelle unità `mormot.ext.migration.*`. Le unità alias storiche sono state rimosse; usare i nomi canonici. Per responsabilità, contratti e limiti vedere [Confine del backend](docs/backend-boundary.it.md). La revisione MM-02 è qualificata nel profilo documentato.

## Progetto consumer indipendente

[Template MM-03](examples/consumer/README.md): genera un repository Git separato, con submodule fissato e test di migrazione su inventario sintetico. La [qualifica MM-03](docs/evidence-MM-03.md) è superata nel profilo documentato.

## Strategia di testing

Tutti i test unitari e di contratto Pascal utilizzano il framework nativo mORMot2, `mormot.core.test`, con `TSynTestsLogged`, `TSynTestCase`, `Check` e `CheckEqual`. Il runner senza filtri registra entrambe le classi: 14 metodi pubblicati, 113 asserzioni. Il gate verifica ogni metodo, il conteggio esatto delle asserzioni, i subtotali, il totale, il marcatore di successo, il codice di uscita e zero blocchi residui HeapTrc.

Python è volutamente complementare: oracle SQL indipendente, orchestrazione di processi esterni, verifica dei database fisici DELETE/WAL, recovery deterministico SIGKILL, compatibilità, concorrenza e stress. Non sostituisce i test nativi Pascal: verifica indipendentemente i binari reali e lo stato del database.

Vedere [test nativi e oracle esterni](docs/testing.it.md), [documentazione inglese](docs/testing.md) ed [evidenze MM-04-QA](docs/evidence-MM-04-QA.md). Scelta del formatter ancora aperta: [procedura di formattazione](docs/formatting.md).

## Stato della qualificazione

- MM-02: 113 asserzioni native, 78 scenari stress, 16 test di terminazione del processo, quattro casi di compatibilità bidirezionale standalone e 40 workload A/B alternati. Nessuna regressione mediana materialmente rilevante nei quattro scenari misurati ([evidenze](docs/evidence-MM-02.md)).
- MM-03: consumer inventario indipendente con Git submodule fissato, DELETE/WAL, errore UNIQUE reale, rollback, retry e replay; 19 processi conclusi con zero blocchi residui HeapTrc ([evidenze](docs/evidence-MM-03.md)).
- MM-04: integrazione in un'applicazione esistente, sostituendo il motore duplicato. Superate 2.029 asserzioni native del prodotto e 55 test black-box. Qualifica su tre database esistenti: tutte le 16 righe storiche conservate, nuove migrazioni di prova sulle copie isolate con rollback, retry e replay. Hash dei database originali invariati; smoke GUI su dati ripristinati superato. Questi sono risultati del prodotto consumer, non asserzioni aggiuntive della libreria.

- MM-04-QA (11 dicembre 2026): gate standalone full e regressione dell'applicazione consumer superati; 113 asserzioni native in 14 metodi, 78 scenari stress, 16 checkpoint SIGKILL, quattro casi di compatibilità, 73 report HeapTrc senza blocchi residui. Qualifica separata consumer: 5.563 asserzioni native e 64 test black-box. Sorgenti Pascal invariati. [Evidenze](docs/evidence-MM-04-QA.md).
- MM-05 / MM-05P (17–18 dicembre 2026): oracolo fisico nativo (`migration-oracle-native`, 358/418 asserzioni, 4/4 mutanti rilevati) e qualifica di esecuzione parallela isolata a 1/2/4 job (9 batch, 36 run, 8.100 asserzioni ripetute, 462 gate HeapTrc a zero leak; mediana 2.539 ms → 1.057 ms, speedup 2,402x a 4 job). [MM-05](docs/native-oracle-MM-05.md) · [MM-05P](docs/parallel-MM-05P.md).
- MM-06 (18 dicembre 2026): qualifica nativa completa zero-Python (`scripts/gate-mm06.sh`, `gate-mm06-review.sh`, `gate-mm06-parallel.sh`) su mORMot2 upstream ufficiale `9f0c138b` (EP01-A7 `TExternalProcess.CallbackFailures`): preflight nativo + self-test (13), suite unit/contratti (124), oracolo fisico + 16 crash recovery SIGKILL (3.100), compatibilità bidirezionale (692), stress/spill/concorrenza smoke (3.898) — 7.827 asserzioni totali, 0 leak, 5/5 mutanti rilevati + equivalente PASS, speedup parallelo a 4 job 2,195x (1.489 gate HeapTrc). Script Python conservati temporaneamente come riferimento comparativo. [Qualifica MM-06](docs/native-qualification-MM-06.it.md).

Profilo qualificato: Linux x86-64, FPC 3.2.5, mORMot2 ufficiale 18b2c462, SQLite 3.54.1 dinamica. PostgreSQL è pianificato, non ancora implementato. Restano review indipendente, Debian 13, altri compilatori/piattaforme e release formale.

## Namespace

La convenzione `mormot.ext.*` segue la proposta di flydev per le estensioni indipendenti, discussa nel [forum Synopse](https://synopse.info/forum/viewtopic.php?id=7572). Vedere [architettura e UML](docs/architecture.md).

## Licenza

Open source con la stessa tripla licenza disgiuntiva di mORMot2: MPL 1.1+, GPL 2.0+ oppure LGPL 2.1+ con eccezione di linking Free Pascal. Documentazione GPL 3.0. [Termini e testi integrali](LICENSE.md). Milestone di sviluppo indipendente, non estensione ufficiale Synopse né release con tag.
