# Confine del backend — milestone MM-02

Baseline precedente: commit 94a1713457380159fe1fee22d3e8ad1d322d2194. La revisione SQLite ha superato full gate e A/B: [evidenze MM-02](evidence-MM-02.md). SQLite rimane l'unico backend implementato.

Le unità `mormot.ext.migration.types`, `mormot.ext.migration.backend`, `mormot.ext.migration` e `mormot.ext.migration.sqlite` separano DTO, contratto di persistenza, coordinamento e adapter SQLite. Le unità storiche `mmigration.*` restano alias per i chiamanti SQLite pre-release. I test hook sono configurati sulla singola istanza del manager, solo con MM_NATIVE_TESTS.

Il manager generico prende in prestito backend e registry. Il manager SQLite possiede l'adapter e prende in prestito connessione e registry. Il chiamante conserva lease esclusivo, backup e validazione dello schema. Il reader del ledger è posseduto da chi invoca OpenHistory, legge in streaming righe ordinate e tipizzate, va liberato prima di mutare il DB. Il core non importa SQLite.

Il registry SQLite usa l'identico DDL precedente nella definizione dell'hash di baseline; il manager verifica che registry e backend concordino sull'identità del ledger. Framing, ID, JSON, confini transazionali, controlli SQL, schema e versioni sono preservati per progetto, da dimostrare con i gate. Non si introduce un traduttore SQL e non si dichiara ancora supporto PostgreSQL.

GRASP Controller per l'orchestrazione, Information Expert per definizioni e versioni, Protected Variations e Polymorphism per isolare il DBMS, Creator per l'adapter posseduto dal manager SQLite, Design by Contract per gli invarianti. Nessun service locator o hook globale nel componente.

Suite native, oracle, crash, compatibilità standalone e stress/A/B superati. Prima della release rimangono analisi statica e review indipendente. Nessuna modifica a Heartbeat o agli altri prodotti. I documenti storici descrivono la baseline salvo aggiornamento esplicito.

[English](backend-boundary.md)
