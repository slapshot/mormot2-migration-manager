# mORMot2 Migration Manager — Manuale tecnico

**Architettura, contratti, implementazione e validazione sperimentale**  
Milestone MM-02, 8 dicembre 2026  
[English](TECHNICAL-MANUAL.md) · [README italiano](../README.it.md)

> Stato: milestone SQLite qualificata su Omarchy, non release pubblica. [Evidenze MM-02](evidence-MM-02.md).

## Indice

1. [Problema e perimetro](#1-problema-e-perimetro)
2. [Requisiti](#2-requisiti)
3. [BOM e architettura](#3-bom-e-architettura)
4. [Pattern e principi ingegneristici](#4-pattern-e-principi-ingegneristici)
5. [Registry identità e versioni](#5-registry-identità-e-versioni)
6. [Ledger e protocollo checksum](#6-ledger-e-protocollo-checksum)
7. [Transazioni e contratti](#7-transazioni-e-contratti)
8. [Ownership e gestione dei fallimenti](#8-ownership-e-gestione-dei-fallimenti)
9. [Concorrenza e multi-database](#9-concorrenza-e-multi-database)
10. [API ed esempio pratico](#10-api-ed-esempio-pratico)
11. [Metodologia dei test](#11-metodologia-dei-test)
12. [Prestazioni e complessità](#12-prestazioni-e-complessità)
13. [Build compatibilità e qualifica](#13-build-compatibilità-e-qualifica)
14. [Limiti e roadmap](#14-limiti-e-roadmap)

## 1. Problema e perimetro

Le applicazioni persistenti evolvono: una nuova versione può aggiungere colonne, trasformare dati, creare indici e vincoli. La creazione automatica delle tabelle tramite ORM è utile, ma non esprime una migrazione ordinata e verificabile dei dati. Il componente esegue definizioni esplicite e revisionate, mantiene uno storico durevole e rifiuta versioni incompatibili o definizioni cambiate. È utilizzabile da applicazioni mORMot2 sia ORM sia raw SQL, purché il caller controlli l'accesso durante la manutenzione.

Una connessione SQLite per manager, una catena lineare per famiglia; file indipendenti possono migrare separatamente. Non è un generatore di schema diff, un'astrazione per qualsiasi DBMS, una sandbox SQL, un sistema di backup/downgrade o transazione distribuita, né un sostituto dell'ORM.

## 2. Requisiti

| ID | Requisito | Evidenza o prova prevista |
|---|---|---|
| F1 | Famiglia, baseline e catena ordinata | Registry, RejectRegistryErrors |
| F2 | Definizioni immutabili e checksum | RejectDrift, oracle hash |
| F3 | Adozione esplicita di schema verificato | BaselineAtCurrent |
| F4 | Atomicità DDL/DML/check/ledger/versione per passo | AtomicFailure, oracle fisico e fault injection |
| F5 | Piano/storico/report in sola lettura | TypedInspection |
| F6 | Retry e replay senza duplicati | UpgradeAndRetry, oracle |
| F7 | Rifiuto identità/versione/ledger incoerenti | RejectDrift, nuove prove ledger |
| F8 | Database multipli indipendenti | Esempio multi-db, stress concorrente |
| NF1 | Ownership esplicita e fixture isolate | try/finally, HeapTrc |
| NF2 | Durabilità FULL e controlli FK/integrità | BeginWrite/CheckIntegrity, test policy |
| NF3 | Misure separate dal tracciamento heap | Benchmark strumentato |
| NF4 | Evidenza riproducibile e tracciabile | Gate, pin, source ID, hash binario |
| NF5 | Riuso senza dipendenze applicative | Build standalone e compatibilità |

Le suite native, oracle e stress sono state eseguite sulla revisione indicata nelle evidenze MM-02.

## 3. BOM e architettura

Il core coordina la migrazione tramite un contratto astratto di persistenza. Registry e definizioni sono indipendenti da SQLite; il manager di convenienza possiede l'adapter e prende in prestito DB e registry.

```mermaid
classDiagram
 class TDatabaseMigration {
   +Id
   +DefinitionHash
   +FromVersion
   +ToVersion
 }
 class TMigrationRegistry {
   +Add()
   +Seal()
   +TargetVersion
 }
 class TDatabaseMigrationManager {
   +Inspect()
   +Baseline()
   +Apply()
   +ReadReport()
   +StatusJson()
   +HistoryJson()
 }
 class TMigrationBackend {
   <<abstract>>
   +LedgerIdentity()
   +BeginWrite()
   +CommitWrite()
   +RollbackWrite()
   +OpenHistory()
   +RecordSuccess()
 }
 class TMigrationHistoryReader {
   <<abstract>>
   +Next()
 }
 class TSqliteMigrationBackend
 class TSqliteMigrationHistoryReader
 class TSqliteMigrationRegistry
 class TSqliteMigrationManager
 class TSqlDataBase
 class TDatabaseMigrationReport
 TMigrationRegistry "1" *-- "0..*" TDatabaseMigration : owns
 TDatabaseMigrationManager --> TMigrationRegistry : borrows
 TDatabaseMigrationManager --> TMigrationBackend : borrows
 TDatabaseMigrationManager ..> TDatabaseMigrationReport : returns
 TMigrationBackend ..> TMigrationHistoryReader : creates
 TMigrationBackend <|-- TSqliteMigrationBackend
 TMigrationHistoryReader <|-- TSqliteMigrationHistoryReader
 TMigrationRegistry <|-- TSqliteMigrationRegistry
 TDatabaseMigrationManager <|-- TSqliteMigrationManager
 TSqliteMigrationManager *-- TSqliteMigrationBackend : owns
 TSqliteMigrationBackend --> TSqlDataBase : borrows
```

```mermaid
flowchart TD
 A[Application / lease / backups] --> S[SQLite convenience API]
 S --> C[Migration core]
 S --> B[SQLite adapter]
 C --> P[Abstract backend contract]
 C --> R[Report DTOs]
 B --> P
 B --> D[mORMot2 raw SQLite]
 A --> D
 D --> F[(Database)]
```

[Architettura completa](architecture.md) · [Confine del backend](backend-boundary.it.md).

## 4. Pattern e principi ingegneristici

| Concetto | Applicazione | Motivazione |
|---|---|---|
| GRASP Creator | TMigrationRegistry.Add/Destroy | Chi possiede la definizione la crea e distrugge |
| Information Expert | TDatabaseMigration e TMigrationRegistry | Definizione conosce SQL/hash; registry conosce ordine |
| GRASP Controller / Pure Fabrication | TDatabaseMigrationManager | Coordina il caso d'uso infrastrutturale |
| Registry | Collezione lineare per famiglia | Lookup deterministico, non Singleton |
| Constructor injection | Manager.Create(Backend, Registry, BuildId) | Ownership e configurazione esterne |
| Definizione immutabile | Array copiati, campi privati e proprietà read-only | Impedire modifica successiva |
| DTO | TDatabaseMigrationReport | Indipendenza da GUI e trasporto |
| Transaction Script | Apply / Execute per passo | Sequenza transazionale esplicita |
| Design by Contract | BeginWrite, Inspect, ValidateHistory, checks | Precondizioni, postcondizioni, invarianti |
| Observer-like test probe | Callback MM_NATIVE_TESTS | Fault injection, non event bus runtime |

SRP separa definizioni, orchestrazione e persistenza. DIP, Polymorphism/Strategy e Protected Variations isolano SQLite. Il ledger reader legge in streaming. Non si introduce Unit of Work con change tracking, né un traduttore SQL. I test hook sono per istanza. [Architettura](architecture.md).

## 5. Registry identità e versioni

Registry: Family (token ASCII <=80), ApplicationId positivo, BaseVersion positiva, BaseManifest stabile e non vuoto. Ogni passo ha Id univoco (token ASCII <=120, non prefisso baseline-), FromVersion/ToVersion consecutivi, SQL e check non vuoti e senza NUL. Ogni check deve restituire l'intero 1. Il costruttore del manager sigilla il registry. TargetVersion è base più numero di step. Identità errata o versione futura vengono rifiutate.

BaseManifest non è un'impronta dello schema vivo. Prima di Baseline il caller verifica schema e invarianti dei dati. Un baseline esplicito può adottare una versione nota più recente, senza creare falsi record di esecuzione storica. Una nuova applicazione può creare lo schema corrente; un DB più vecchio viene aggiornato tramite passi espliciti.

## 6. Ledger e protocollo checksum

`main.SchemaMigration`: DDL STRICT esatto, ToVersion PK, FromVersion, MigrationId UNIQUE, DefinitionHash, AppliedAtUtc, DurationMs non negativo, BuildId, vincolo FromVersion <= ToVersion. Sono attesi la tabella e il suo autoindice UNIQUE. Si verificano DDL, tipi delle righe, ordine, ID, checksum e forma dei metadati. Prima riga baseline; successive contigue, ultima uguale a user_version.

Frame(s) = lunghezza decimale in byte, due punti, byte UTF-8 originali. SHA256 sui frame concatenati. Protocollo step: "sql-v1", famiglia, ID, from, to, numero statement, statement ordinati, numero check, check ordinati. Tutti framed, numeri decimali. Hash base: "baseline-v1", famiglia, application ID, versione base, manifest, DDL ledger esatto. Hash baseline finale: frame(hash base), frame(versione adottata), frame degli hash degli step coperti dall'adozione. Non normalizzare spazi SQL, ID o UTF-8 prima dell'hash. L'oracle Python ricalcola indipendentemente. Consultare il sorgente per DDL esatto. È una verifica di coerenza, non una firma digitale contro chi controlla DB ed eseguibile. Timestamp/durata/build non sono nell'hash della definizione. DurationMs viene registrata prima del commit, quindi non è il tempo end-to-end.

## 7. Transazioni e contratti

```mermaid
sequenceDiagram
 participant C as Caller
 participant M as Core manager
 participant R as Registry
 participant B as Backend contract
 participant D as SQLite connection
 C->>C: Lease, backup, validate schema
 C->>M: Baseline (explicit adoption)
 C->>M: Apply
 loop One step or terminal idle transaction
  M->>B: BeginWrite
  B->>D: BEGIN IMMEDIATE
  M->>B: Inspect identity, version, history
  alt Pending
   M->>R: StepTo(current+1)
   M->>B: ExecuteStatement / CheckStatement
   M->>B: CheckIntegrity
   M->>B: RecordSuccess / SetVersion
   M->>B: Inspect again
  else No pending
   Note over M,B: No definition executed
  end
  alt Success
   M->>B: CommitWrite
   B->>D: COMMIT
  else Exception with active transaction
   M->>B: RollbackWrite
   B->>D: ROLLBACK
   M-->>C: Propagate error
  end
 end
```

Precondizioni: connessione e registry validi, uso esclusivo della connessione, nessuna transazione preesistente, FK ON, synchronous FULL, VFS appropriato e SQL fidato. BeginWrite usa tbImmediate solo dopo aver verificato assenza di transazione: TransactionBegin di mORMot può scartare quella precedente. Dopo ogni statement deve rimanere attiva; i check sono in sola lettura e restituiscono 1. Integrità, ledger e versione precedono COMMIT. Apply non crea baseline implicita. Il replay a versione corrente non esegue definizioni ma compie un breve giro transazionale. Una transazione per passo, non per catena: se v2 è committata e v3 fallisce, v2 resta.

Invarianti: identità costante, incremento versione unitario, storico coerente con le definizioni, nessuna alterazione delle migrazioni pubblicate, niente passo parziale dopo rollback riuscito. Esito incerto richiede riapertura e verifica. SQL revisionato, niente controllo transazioni, ATTACH/DETACH, VACUUM o PRAGMA di configurazione. Il motore non è una sandbox. [Contratti](contracts.md).

## 8. Ownership e gestione dei fallimenti

Liberare prima manager, poi registry e DB; try/finally per ogni acquisizione. Il manager prende in prestito entrambi, registry possiede le definizioni, DTO usa array/stringhe managed. File e apertura restano al caller. Il probe è per istanza e solo MM_NATIVE_TESTS: niente SQL o modifiche nel callback. Il benchmark registra timestamp monotoni in array preallocato. Hook assenti dalla build ordinaria; gate con controllo simboli.

```mermaid
stateDiagram-v2
 [*] --> SenzaBaseline
 SenzaBaseline --> Pronto: adozione verificata
 Pronto --> Migrazione: passo pending
 Migrazione --> Pronto: rollback del passo
 Migrazione --> Pronto: commit e ulteriori passi
 Migrazione --> Corrente: ultimo commit
 Pronto --> Corrente: niente pending
 Corrente --> Corrente: replay
 Migrazione --> Incerto: crash o esito ambiguo
 Incerto --> Pronto: riapri e verifica versione precedente
 Incerto --> Corrente: riapri e verifica versione committata
```

Stati concettuali, non FSM runtime. In caso di ledger/integrità non validi fermarsi; conservare file e sidecar, coordinare gli altri writer, riaprire e ispezionare. Restore da backup verificato se necessario; non cancellare sidecar o alterare user_version per simulare downgrade. [Recovery](recovery.md).

## 9. Concorrenza e multi-database

SQLite serializza i writer sullo stesso file. File separati consentono progresso concorrente. Ogni worker dovrebbe possedere connessione e registry propri; la condivisione concorrente dello stesso registry non è qualificata. Lease, budget IO/RAM, manutenzione e retry al caller; nessuna atomicità tra file.

```mermaid
flowchart LR
 S[Scheduler manutenzione] --> W1[Worker 1 / Manager]
 S --> W2[Worker 2 / Manager]
 S --> W3[Worker N / Manager]
 W1 --> D1[(Cliente 1)]
 W2 --> D2[(Cliente 2)]
 W3 --> D3[(Cliente N)]
```

Al pin mORMot2 verificato, DBOpen POSIX seleziona unix-excl per file non cifrati; il lock esclusivo OS dopo accesso può impedire lettura/apertura da altro processo. Il fallimento della query iniziale sqlite_master può diventare SQLITE_NOTADB, non prova di corruzione. locking_mode NORMAL non cambia VFS. La fixture concorrente usa `file:fixture.sqlite3?mode=rw&vfs=unix` con SQLITE_OPEN_READWRITE or SQLITE_OPEN_URI. Per path reali validare e codificare URI, non mescolare VFS, mai disabilitare locking. BusyTimeout dopo il costruttore non corregge errore di apertura. WAL non rende simultanei più writer nello stesso file. [Integrazione mORMot2 e fonti](integration-mormot2.md).

## 10. API ed esempio pratico

| Operazione | Responsabilità |
|---|---|
| Registry.Create / Add / Seal | Configurazione definizioni immutabili |
| Manager.Create | Risorse borrowed, sigillo registry |
| Inspect | Current/target/pending/history in sola lettura |
| StatusJson | Piano e checksum |
| HistoryJson | Storico verificato |
| ReadReport | DTO tipizzato |
| Baseline | Adozione esplicita |
| Apply | Upgrade e replay |

[API completa](api.md). Eccezioni ordinarie e native SQLite; il testo diagnostico non è un'API stabile di error code.

Il [progetto inventario](../examples/common/mmigration.example.inventory.pas) crea un file fisico v1 con Item(ID,Name), verifica schema sintetico, aggiunge Quantity a v2, indice UNIQUE Name a v3, stampa piano/storico e verifica replay. Estratto ownership:

```pascal
R := NewInventoryRegistry;
try
  // Solo per il DB sintetico nuovo creato dall'esempio.
  UpgradeInventory('demo.sqlite3', R);
finally
  R.Free;
end;
```

UpgradeInventory configura FK/FULL, verifica schema e seed, costruisce il manager, Inspect, Baseline esplicito, Apply, ReadReport e Apply di replay, libera manager prima di DB. L'esempio multi-db riusa registry sigillato sequenzialmente su due file cliente. Nessun overwrite di DB esistenti o file arbitrari. Per integrazioni vere verificare tutto lo schema e coordinare lease/backup. [Esecuzione](../README.it.md).

## 11. Metodologia dei test

I test nativi Pascal usano `mormot.core.test` (`TSynTestCase`, `TSynTestsLogged`, `Check`, `CheckEqual`). Il gate verifica ogni metodo pubblicato e i conteggi esatti, non soltanto il codice di uscita. MM-06 introduce preflight e oracoli nativi, crash, stress e parallelismo senza Python nei nuovi gate; la tabella seguente descrive la qualifica storica MM-02. I gate Python precedenti restano riferimenti comparativi fino a verifica di parità e ritiro. [MM-06](native-qualification-MM-06.it.md). [Evidenze MM-04-QA](evidence-MM-04-QA.md).

Lo unit test originale verificava già rollback dopo DDL, DML e postcondizione falsa. I test su DB fisici approfondiscono il comportamento con processi indipendenti, crash e grandi volumi, non sostituiscono i test unitari.

| Livello | Copertura candidata |
|---|---|
| Test nativi | 14 metodi pubblicati TSynTestCase in due suite, 113 asserzioni, HeapTrc |
| Integrazione fisica | 2 journal, snapshot rollback/retry/replay |
| Crash | 16 SIGKILL deterministici, 8 per journal |
| Dirty spill | 2 crash grandi, contatore e sidecar osservati |
| Volume/chain | 60 benchmark full + 4 failure/retry |
| Concorrenza | 12 gruppi full, 2/4/8 processi stesso file o file separati |
| Compatibilità | 4 scenari bidirezionali fisici opzionali |
| Release ordinaria | 2 programmi esempio, audit simboli hook |

Oracle in processo distinto con propria libreria SQLite, verifica righe, schema, versioni e digest indipendenti. Non si fida del solo output del manager. Fault injection: marker flush, stdin bloccato, SIGKILL e wait, nessuno sleep arbitrario. HeapTrc zero per uscite ordinarie, non per processo ucciso. Snapshot al primo reopen prima del retry. Solo fixture private sintetiche. Smoke ridotto, full prima della release. [Matrice e gate](testing.it.md).

## 12. Prestazioni e complessità

Per le misure correnti e il confronto A/B vedere [MM-02](evidence-MM-02.md). I dati precedenti sono storici.

Risultati storici sul motore originale, Linux x86_64/Ryzen 9 6900HX, FPC 3.2.5, pin mORMot2, SQLite 3.51.3, FULL, 10000 pagine di cache, payload 128 byte. Risultati standalone pendenti.

| Record | DELETE mediana | WAL mediana |
|---:|---:|---:|
| 1k | 19,597 ms | 6,299 ms |
| 10k | 35,472 ms | 24,162 ms |
| 100k | 169,436 ms | 197,965 ms |
| 1M | 1,541 s | 2,270 s |
| 5M | 7,612 s | 10,411 s |

A 5M ALTER + UPDATE completo + indice UNIQUE + postcondizioni + integrità/FK + ledger + commit, peak RSS ~116 MiB, file ~675→821 MiB. Circa 657k / 480k record migrati/s, non puro INSERT. Tre campioni, niente p95/p99. Catena 500 passi: 2,871s DELETE / 0,850s WAL. Inspect rilegge storico crescente: possibile costo quadratico cumulativo, misure totali non dimostrano complessità asintotica. Non indebolire i controlli. Dirty spill: 39336/38847 spill su 1M con 64 pagine, rollback/retry verificati. Otto DB indipendenti da 100k: 233ms DELETE / 303ms WAL, un campione, 800k record aggregati. Gruppi su file condiviso compiono meno lavoro utile; non confronto di speedup a parità di lavoro. [Tabelle complete e provenienza](benchmarks.md).

Binario benchmark -O2 con hook, senza HeapTrc; esempio ordinario senza hook. Timer monotoni in microsecondi e array preallocato, output dopo Apply. CPU/RSS/wall di processo includono startup/teardown; Apply esclude seed/oracle. Le mediane delle singole fasi non necessariamente sommano alla mediana del totale. Ripetere su hardware reale con stessa durabilità, cache e source ID. Nessuna SLA.

## 13. Build compatibilità e qualifica

Per l'uso corrente (MM-06, profilo dinamico), seguire il [quick start italiano](../README.it.md#compilazione-e-gate). `scripts/build.sh native-all` compila i 7 target; usare i tre gate MM-06 espliciti. Le note seguenti si riferiscono ai profili storici.

[README](../README.it.md), [profili](compatibility.md). Quattro output isolati: native HeapTrc, bench strumentato, esempio basic e multi-db ordinari. Linux x86_64, FPC 3.2.5 e pin mORMot2 esatto. Static richiede snapshot sorgenti/oggetto 3.51.3 esplicita e verificata; il profilo dinamico usa NOSQLITE3STATIC e una libreria compatibile >=3.51.3. Nessun download/patch. Gate smoke/full produce tar.xz privato anche in caso di errore ordinario. Opzionale reference gate old→new e new→old con definizioni sintetiche identiche, snapshot e hash. Estrazione preserva SQL, framing e DDL ledger esatto; confronto sorgente dopo normalizzazione di namespace, macro e commenti. MM-02 ha verificato la compatibilità binaria standalone.

MM-03 ha qualificato la configurazione indipendente delle dipendenze dinamiche. MM-04 ha qualificato l'integrazione nel prodotto. Per la release, rieseguire il gate full sulla revisione esatta da un clone pulito, completare la review indipendente, qualificare Debian 13 e verificare attribuzioni, evidenze e cronologia del repository. [Checklist di qualificazione](QUALIFICATION-CHECKLIST.md)

## 14. Limiti e roadmap

SQLite è l'unico backend implementato. La qualifica riguarda la revisione e l'ambiente documentati in [MM-02](evidence-MM-02.md), non ogni piattaforma o database applicativo. Consumer indipendente e integrazione prodotto superati (MM-03/MM-04, vedere README). Restano PostgreSQL, Debian 13 e review indipendente. Licenza approvata dal maintainer: [termini](../LICENSE.md). Nessuna release formale con tag.
