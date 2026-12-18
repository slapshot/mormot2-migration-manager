# mORMot2 Migration Manager

**Componente indipendente in fase pre-release — milestone SQLite qualificata.**

[English](README.md) · [Manuale tecnico](docs/TECHNICAL-MANUAL.it.md) · [Technical manual](docs/TECHNICAL-MANUAL.md) · [Test](docs/testing.it.md) · [Formattazione](docs/formatting.md#procedura-di-formattazione-pascal)

Motore leggero di migrazioni SQLite versionate per Object Pascal e mORMot2, indipendente dal dominio, dall'ORM e dalla GUI. Registry lineare e immutabile, checksum SHA256, transazione per singolo passo, controlli SQL, integrità e FK, ledger e versione atomici, baseline esplicita, report tipizzato/JSON. Non genera automaticamente differenze di schema distruttive.

L'implementazione originale è stata sottoposta a test nativi, oracle indipendente, crash e stress fino a cinque milioni di record. I numeri storici sono riportati nel [documento benchmark](docs/benchmarks.md); la baseline standalone 94a1713 ha superato smoke e full gate su due revisioni ufficiali mORMot2. MM-02 ha superato full gate e benchmark A/B: [evidenze](docs/evidence-MM-02.md).

## Compilazione e gate

Profilo MM-06 verificato: Linux x86_64, FPC 3.2.5, mORMot2 ufficiale al pin qui sotto, SQLite 3.54.1 dinamica. Servono Git, Bash, flock, script, timeout, binutils/nm, tar/xz, sha256sum, GNU time e libsqlite3; Python non serve per i nuovi gate MM-06. Usare un checkout pulito al pin indicato; gli script non scaricano né modificano dipendenze.

```bash
export MM_MORMOT_DIR=/percorso/assoluto/mORMot2
export MM_MORMOT_SHA=9f0c138b68c6442b9071a0a0fb7922990f5e6aa7
export FPC_BIN="$(command -v fpc)"
export MM_SQLITE_MODE=dynamic
bash scripts/gate-mm06.sh "$MM_MORMOT_DIR"
# Campagna completa stress e recovery:
MM_PROFILE=full bash scripts/gate-mm06.sh "$MM_MORMOT_DIR"
```

Qualificazione separata della suite (mutation testing) e del parallelismo, da lanciare in sequenza:

```bash
bash scripts/gate-mm06-review.sh "$MM_MORMOT_DIR"
bash scripts/gate-mm06-parallel.sh "$MM_MORMOT_DIR"
```

Il gate di prodotto ordinario non inietta mutanti; i fallimenti reali restano visibili e restituiscono exit non zero. Il profilo full richiede almeno 5 GiB liberi per le fixture sintetiche. `MM_REFERENCE_BIN` permette la verifica opzionale di compatibilità con un binario indipendente già qualificato; se assente, il gate indica NOT_RUN per quella parte. Archivi e checksum in `build/evidence/`, da trattare come evidenze private. [Dettagli MM-06](docs/native-qualification-MM-06.it.md).

I gate storici `scripts/gate.sh` e MM-05 richiedono ancora Python e restano disponibili come riferimento comparativo. Per i profili statici storici vedere [compatibilità](docs/compatibility.md); non attribuire loro la qualifica MM-06 dinamica.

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

I test unitari e di contratto usano `mormot.core.test`, `TSynTestsLogged`, `TSynTestCase`, `Check` e `CheckEqual`. MM-06 usa preflight nativo, oracoli SQLite in processi separati, crash recovery, stress e concorrenza nativi. La suite base ha 124 asserzioni; il gate verifica conteggi per metodo, status, exit e HeapTrc dei processi conclusi normalmente. La qualificazione della suite con mutanti intenzionali è distinta dal testing ordinario.

Python rimane nei gate storici e nei riferimenti comparativi opzionali, in attesa di verifica di parità e ritiro. [Qualifica e comandi MM-06](docs/native-qualification-MM-06.it.md) · [Test storici](docs/testing.it.md) · [Formattazione](docs/formatting.md).

## Stato della qualificazione

- MM-02: 113 asserzioni native, 78 scenari stress, 16 test di terminazione del processo, quattro casi di compatibilità bidirezionale standalone e 40 workload A/B alternati. Nessuna regressione mediana materialmente rilevante nei quattro scenari misurati ([evidenze](docs/evidence-MM-02.md)).
- MM-03: consumer inventario indipendente con Git submodule fissato, DELETE/WAL, errore UNIQUE reale, rollback, retry e replay; 19 processi conclusi con zero blocchi residui HeapTrc ([evidenze](docs/evidence-MM-03.md)).
- MM-04: integrazione in un'applicazione esistente, sostituendo il motore duplicato. Superate 2.029 asserzioni native del prodotto e 55 test black-box. Qualifica su tre database esistenti: tutte le 16 righe storiche conservate, nuove migrazioni di prova sulle copie isolate con rollback, retry e replay. Hash dei database originali invariati; smoke GUI su dati ripristinati superato. Questi sono risultati del prodotto consumer, non asserzioni aggiuntive della libreria.

- MM-04-QA (11 dicembre 2026): gate standalone full e regressione dell'applicazione consumer superati; 113 asserzioni native in 14 metodi, 78 scenari stress, 16 checkpoint SIGKILL, quattro casi di compatibilità, 73 report HeapTrc senza blocchi residui. Qualifica separata consumer: 5.563 asserzioni native e 64 test black-box. Sorgenti Pascal invariati. [Evidenze](docs/evidence-MM-04-QA.md).
- MM-05 / MM-05P (17–18 dicembre 2026): oracolo fisico nativo (`migration-oracle-native`, 358/418 asserzioni, 4/4 mutanti rilevati) e qualifica di esecuzione parallela isolata a 1/2/4 job (9 batch, 36 run, 8.100 asserzioni ripetute, 462 gate HeapTrc a zero leak; mediana 2.539 ms → 1.057 ms, speedup 2,402x a 4 job). [MM-05](docs/native-oracle-MM-05.md) · [MM-05P](docs/parallel-MM-05P.md).
- MM-06 (18 dicembre 2026): qualifica nativa completa zero-Python (`scripts/gate-mm06.sh`, `gate-mm06-review.sh`, `gate-mm06-parallel.sh`) su mORMot2 upstream ufficiale `9f0c138b` (EP01-A7 `TExternalProcess.CallbackFailures`): preflight nativo + self-test (13), suite unit/contratti (124), oracolo fisico + 16 crash recovery SIGKILL (3.100), compatibilità bidirezionale (692), stress/spill/concorrenza smoke (3.898) — 7.827 asserzioni totali, 0 leak, 5/5 mutanti rilevati + equivalente PASS, speedup parallelo a 4 job 2,195x (1.489 gate HeapTrc). Script Python conservati temporaneamente come riferimento comparativo. [Qualifica MM-06](docs/native-qualification-MM-06.it.md).

- FULL MM-06 (18 dicembre): 154.249 asserzioni, 78 scenari stress, 449 HeapTrc senza leak; compatibilità NOT_RUN in FULL, precedente smoke riportato PASS. Il ritiro Python e il refactoring JSON restano incrementi separati.

Profilo MM-06 qualificato: Linux x86-64, FPC 3.2.5, mORMot2 ufficiale 9f0c138b68c6442b9071a0a0fb7922990f5e6aa7, SQLite 3.54.1 dinamica. PostgreSQL è pianificato, non ancora implementato. Restano review indipendente, Debian 13, altri compilatori/piattaforme e release formale.

## Namespace

La convenzione `mormot.ext.*` segue la proposta di flydev per le estensioni indipendenti, discussa nel [forum Synopse](https://synopse.info/forum/viewtopic.php?id=7572). Vedere [architettura e UML](docs/architecture.md).

## Licenza

Open source con la stessa tripla licenza disgiuntiva di mORMot2: MPL 1.1+, GPL 2.0+ oppure LGPL 2.1+ con eccezione di linking Free Pascal. Documentazione GPL 3.0. [Termini e testi integrali](LICENSE.md). Milestone di sviluppo indipendente, non estensione ufficiale Synopse né release con tag.
