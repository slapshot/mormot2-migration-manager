# Inventario — consumer indipendente del Migration Manager

Piccola applicazione console Object Pascal, con dipendenza Git submodule fissata al commit. Il prodotto possiede connessione, schema, registry e dati. Il componente gestisce ledger, transazioni, hash e versioni.

```bash
git submodule update --init --recursive
export MORMOT_DIR=/percorso/assoluto/mORMot2
export FPC_BIN="$(command -v fpc)"
bash scripts/gate.sh
```

Profilo previsto: Linux x86_64, FPC 3.2.5, mORMot2 upstream 18b2c462, SQLite dinamica 3.54.1. Il gate controlla gitlink e SHA, compila il consumer senza fault hook, verifica HeapTrc e stato fisico tramite Python. DELETE e WAL, avvii separati: baseline v1, migrazione v2, errore reale UNIQUE alla v3, rollback, correzione, retry, storico e replay. Rifiuta nuova init e downgrade. Report: build/evidence/MM-03-consumer.tar.xz. Nessun dato reale.

Per la dimostrazione manuale usare la sequenza nel [README inglese](README.md), esclusivamente in una directory privata nuova. Non condividere la connessione o eseguire processi contemporanei sullo stesso file. In caso di init fallita il file può rimanere; non cancellare automaticamente database sconosciuti.

Ownership: il manager SQLite possiede l'adapter; il consumer possiede DB e registry e libera prima il manager. Nessuna copia del codice del componente. Il consumer deve ancora essere compilato e qualificato; non è una release.
