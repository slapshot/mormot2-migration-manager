# Test e qualificazione

[English](testing.md) · Italiano

[MM-02](evidence-MM-02.md) ha qualificato la libreria standalone. [MM-03](evidence-MM-03.md) ha qualificato il consumer esterno di inventario. MM-04 ha qualificato separatamente l'integrazione nel prodotto alle revisioni registrate. [Stato della qualificazione](../README.it.md#stato-della-qualificazione)

## Gate corrente MM-06

Per compilazione e pin corrente vedi [README italiano](../README.it.md#compilazione-e-gate). Usare `scripts/gate-mm06.sh` per smoke/full, `scripts/gate-mm06-review.sh` per mutanti, `scripts/gate-mm06-parallel.sh` per parallelismo. Tutti senza Python obbligatorio. FULL: 154.249 asserzioni, 78 stress, 449 HeapTrc zero. [Evidenza e limiti MM-06](native-qualification-MM-06.it.md).

## Metodologia storica MM-02–MM-05

I conteggi, i comandi e i riferimenti Python seguenti documentano i gate storici, non il percorso MM-06 consigliato. Sono conservati per riproducibilità e confronto; ritiro Python non ancora completato.

## Test nativi

`migration-tests.lpr` invoca `TSynTestsLogged.RunAsConsole` da `mormot.core.test`. Il gruppo pubblicato `Migration` registra le due classi `TSynTestCase` tramite `AddCase`. Il framework individua i metodi `published`, conta le asserzioni e restituisce exit 1 in caso di asserzione fallita o eccezione imprevista.

| Caso | Metodi pubblicati | Asserzioni |
|---|---:|---:|
| `TMigrationManagerTests` | 6 | 56 |
| `TMigrationContractTests` | 8 | 57 |
| Totale | 14 | 113 |

La suite manager copre upgrade e retry, ispezione tipizzata, rollback atomico, drift, validazione del registry e baseline a una versione nota. La suite contratti copre errori SQL e UNIQUE, chiavi esterne differite, policy di connessione, registry sigillato, lacune e oggetti aggiuntivi nel ledger, confine del backend e isolamento dei fault per istanza. Entrambe usano database sintetici in memoria.

Il gate esegue il binario nativo senza filtri. `pipefail` di Bash propaga un codice di uscita diverso da zero attraverso `tee`. `preflight.py --native-log` controlla i risultati dei metodi in ordine, i conteggi esatti delle asserzioni, i subtotali, il totale e il marcatore finale di successo. Aggiornare le attese quando cambia intenzionalmente la copertura. La build con `-gh` deve riportare zero blocchi residui in un log HeapTrc separato.

L'unità fixture fornisce la CLI che l'oracle fisico esegue in processi figli. Il benchmark ottimizzato usa processi separati per misurazioni, crash deterministici e concorrenza. I demo e la CLI del consumer esercitano i rispettivi percorsi d'uso. Preservare questi confini di processo e l'indipendenza delle verifiche Python.

### Verifica del gate stesso

[MM-04-QA](evidence-MM-04-QA.md) verifica che un metodo pubblicato mancante, una classe filtrata, un'asserzione fallita e un'eccezione imprevista non superino silenziosamente il controllo di completezza. Gate full rieseguito sul candidato e ricompilazione/regressione separata dell'applicazione consumer.

## Integrazione e crash

`tests/integration/migration-oracle.py` avvia il runner Pascal per ogni azione e un altro processo Python per ogni snapshot SQL. Su due database fisici DELETE e WAL inizializza v1, provoca una postcondizione falsa dopo DDL/DML, verifica il rollback con snapshot esatto, modifica solo i dati che condizionano la postcondizione, riprova con lo stesso checksum, verifica commit e replay. Controlla schema, dati, ledger, application_id, user_version, FK e integrità. Sedici casi SIGKILL deterministici, otto per journal: prima del DDL, dopo DDL, DML, validazione, ledger e versione, prima e dopo commit. Il padre attende un marcatore con timeout, termina il figlio bloccato su stdin e ne attende l'uscita prima della riapertura. Il recovery avviene con i sidecar presenti. HeapTrc è richiesto per le uscite normali.

## Stress e benchmark

`tests/stress/migration-bench.lpr` e `migration-stress.py` usano un binario ottimizzato e strumentato senza HeapTrc, con timestamp preallocati e senza log durante le fasi misurate. Popolamento e oracle sono fuori dal timer di Apply. Cache di 10.000 pagine, ridotta a 64 per il dirty spill. FULL, FK ON, locking NORMAL, WAL autocheckpoint 1000. Richiedono contatore spill positivo e sidecar con byte effettivi, poi verificano SIGKILL prima del commit, recovery e retry. I worker sul file condiviso usano URI vfs=unix, connessioni separate e una barriera. L'oracle richiede una sola migrazione committata per database.

| Campagna | Smoke | Full |
|---|---:|---:|
| Benchmark volume/catena | 8 | 60 |
| Fallimento/retry | 4 | 4 |
| Crash con dirty spill | 2 | 2 |
| Gruppi concorrenti | 4 | 12 |
| Scenari stress totali | 18 | 78 |

Smoke usa 1k/10k righe e catene da 1/10 passi. Full usa 1k/10k/100k/1M/5M righe e 1/10/50/100/500 passi. Una replica per configurazione smoke, tre per full. Full usa 1M righe per dirty spill, 100k per DB concorrente e 2/4/8 worker. Spazio minimo 512 MiB per smoke e 5 GiB per full. Usare fixture sintetiche private. Misurare wall time, tempi di fase, CPU, RSS di picco, heap e dimensioni dei file. Con pochi campioni p95/p99 restano null. Per confrontare DB indipendenti considerare il lavoro aggregato.

## Compatibilità di riferimento

Il gate opzionale accetta un runner debug precompilato di fiducia con la stessa CLI sintetica e lo stesso SQLite source ID. Esegue quattro casi in entrambe le direzioni su DELETE e WAL. Un binario crea il baseline, il secondo fallisce e verifica il rollback, riprova la stessa definizione e fa commit, il primo riapre e verifica il replay. L'oracle Python ricalcola framing e checksum e verifica DDL, dati e ledger. Si registrano gli SHA-256 dei due binari. Impostare `MM_REFERENCE_ROOT_VAR` se la variabile per la radice delle fixture del runner di riferimento è diversa. Se manca il binario il gate registra `NOT RUN`.

```bash
MM_REFERENCE_BIN=/percorso/assoluto/reference-tests \
MM_REFERENCE_ROOT_VAR=MM_MIGRATION_LAB_ROOT \
MM_PROFILE=smoke bash scripts/gate.sh
```

Il runner di riferimento usa `--migration-manager-lab init|fail|apply|replay delete|wal`, marcatore di fixture, protocollo SQL/hash e HeapTrc equivalenti. La prova copre le definizioni sintetiche condivise. L'integrazione nel prodotto usa un gate proprio.

## Audit di release ed evidenze

Gli esempi ordinari usano directory di compilazione separate e sono compilati senza MM_NATIVE_TESTS. Il gate controlla con `nm` i simboli del manager, l'assenza degli hook di test nei demo e la presenza del probe nel binario nativo. Il benchmark strumentato è una build separata. Il gate archivia checkout, toolchain, hash dei binari, source ID, log e JSON in un tar.xz privato anche in caso di errore ordinario. I database e i sidecar sono rimossi dall'area di staging dopo l'uscita dei processi di test. Revisionare le evidenze prima di condividerle.

## Qualificazioni rimanenti

Restano aperti la review indipendente, Debian 13 e l'audit finale di release. Vedere la [checklist di qualificazione](QUALIFICATION-CHECKLIST.md). Ogni nuova qualifica registra revisione, toolchain, SQLite source ID, digest dei binari, codice di uscita e archivio. Il profilo smoke esercita un carico ridotto. Perdita di alimentazione, interruzione durante il commit, database cifrati, filesystem di rete, altri compilatori e backup/ripristino a caldo sono fuori dal perimetro di questa campagna.
