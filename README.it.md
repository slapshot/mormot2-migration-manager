# mORMot2 Migration Manager

**Componente indipendente in fase pre-release — milestone SQLite qualificata.**

[English](README.md) · [Manuale tecnico](docs/TECHNICAL-MANUAL.it.md) · [Technical manual](docs/TECHNICAL-MANUAL.md)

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

## Stato

Leggere il [manuale italiano](docs/TECHNICAL-MANUAL.it.md) per BOM, UML, GRASP, SOLID, contratti, API, test, recovery e prestazioni. Review indipendente, Debian 13, compatibilità con il prodotto originale e licenza ancora aperti. Delphi/Windows non dichiarati supportati. Nessuna pubblicazione autorizzata.
