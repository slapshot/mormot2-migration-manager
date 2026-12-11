# Pascal formatting procedure

English · [Italiano](#procedura-di-formattazione-pascal)

## Style review

Use the pinned mORMot2 source as the reference. In the sampled units, indentation is generally two spaces, `uses` starts a separate line with one unit per line, and local variables are declared below `var`. Operators and commas normally have surrounding or trailing spaces as appropriate, with compact expressions in some code. `begin` and `end` usually have their own lines, and executable statements generally occupy separate lines. Pascal keywords are lowercase and API names use mixed case. Public documentation uses `///` and `// -` for additional detail. A community-approved profile should specify exceptions and capitalization explicitly. [SQLite unit](https://github.com/synopse/mORMot2/blob/18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff/src/db/mormot.db.raw.sqlite3.pas) · [Test framework](https://github.com/synopse/mORMot2/blob/18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff/src/core/mormot.core.test.pas)

## Preview and check

After the community chooses a formatter and profile, record the executable version and SHA-256, profile digest and exact invocation. Provide a wrapper that writes one output file from two path arguments, input and output, using the chosen profile. For an in-place formatter, have the wrapper copy the input to the output path before invoking the tool.

Run the following from the repository root in an isolated checkout. The default `preview` mode prints the proposed diff. `FORMAT_MODE=check` returns 1 for formatting drift, token changes, failed formatting or an unstable second pass. The commands pass temporary copies to the wrapper.

```bash
set -euo pipefail
umask 077
: "${FORMAT_WRAPPER:?Set the absolute path to the formatter wrapper}"
mode="${FORMAT_MODE:-preview}"
case "$mode" in preview|check) ;; *) exit 2 ;; esac
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
git ls-files -z -- '*.pas' '*.lpr' '*.inc' > "$tmp/files"
drift=0
while IFS= read -r -d '' path; do
  for stage in original formatted repeated; do
    mkdir -p "$tmp/$stage/$(dirname "$path")"
  done
  cp -- "$path" "$tmp/original/$path"
  "$FORMAT_WRAPPER" "$tmp/original/$path" "$tmp/formatted/$path"
  python3 scripts/check-pascal-tokens.py "$path" "$tmp/formatted/$path"
  "$FORMAT_WRAPPER" "$tmp/formatted/$path" "$tmp/repeated/$path"
  cmp -- "$tmp/formatted/$path" "$tmp/repeated/$path"
  if cmp -s -- "$path" "$tmp/formatted/$path"; then
    continue
  fi
  drift=1
  if [[ "$mode" = preview ]]; then
    diff -u --label "a/$path" --label "b/$path" -- "$path" "$tmp/formatted/$path" || [[ $? = 1 ]]
  else
    printf 'Formatting differs: %s\n' "$path" >&2
  fi
done < "$tmp/files"
if [[ "$mode" = check ]]; then
  exit "$drift"
fi
```

The token check accepts layout changes for the Pascal constructs used in the component. It compares tokens byte for byte, including identifiers, string literals, directives and comments, and rejects unsupported syntax. If the agreed profile includes casing or comment changes, review those explicitly and validate published names, unit and API spellings, and compiler directive placement before adapting the check. Review `uses` order, SQL/check and ledger DDL bytes, SHA-256 framing and baseline IDs, API doc attachment, resource ownership and transaction boundaries. Compile all four targets and run the [full gate](testing.md) with the reference runner before approving the formatting diff, including the independent physical schema, ledger digest, rollback, recovery and replay checks. Commit the reviewed formatting diff separately from testing and functional changes.

---

## Procedura di formattazione Pascal

Il riferimento è il sorgente mORMot2 al pin qualificato. Nei campioni l'indentazione è tipicamente di due spazi. `uses` va a capo e dispone una unità per riga. Le variabili locali sono dichiarate sotto `var`. In genere ci sono spazi intorno agli operatori e dopo le virgole, con alcune espressioni compatte. `begin` ed `end` sono normalmente su righe proprie e le istruzioni sono in genere separate. Le parole chiave sono minuscole e le API usano maiuscole e minuscole. I commenti pubblici usano `///`, con dettagli aggiuntivi sotto `// -`. Le eccezioni e la capitalizzazione vanno concordate con la comunità. [Unità SQLite](https://github.com/synopse/mORMot2/blob/18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff/src/db/mormot.db.raw.sqlite3.pas) · [Framework di test](https://github.com/synopse/mORMot2/blob/18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff/src/core/mormot.core.test.pas)

Dopo la scelta del formatter e del profilo, registrare versione, SHA-256 del binario e del profilo e invocazione esatta. Il wrapper riceve due percorsi, input e output, e scrive un solo file di output. Per un formatter in-place, copiare l'input sull'output prima di eseguirlo. Usare il blocco Bash sopra dalla radice di un checkout isolato. Impostare `FORMAT_WRAPPER` al percorso assoluto del wrapper. La modalità predefinita `preview` mostra il diff. `FORMAT_MODE=check` restituisce 1 se il layout differisce, cambiano i token, fallisce il formatter o il secondo passaggio produce risultati diversi. Il wrapper riceve copie temporanee.

Il controllo lessicale accetta modifiche di layout per i costrutti Pascal usati nel componente. Confronta i token byte per byte, compresi identificatori, stringhe, direttive e commenti, e rifiuta sintassi non supportata. Se il profilo concordato cambia maiuscole, minuscole o commenti, rivedere esplicitamente le modifiche a nomi pubblicati, unità, API e posizione delle direttive prima di adattare il controllo. Controllare l'ordine dei `uses`, i byte di SQL, check e DDL del ledger, il framing SHA-256 e gli ID di baseline, l'associazione tra documentazione e API, ownership e transazioni. Compilare i quattro target e rieseguire il [gate full](testing.it.md) con il runner di riferimento prima di approvare il diff, inclusi i controlli indipendenti di schema fisico, checksum del ledger, rollback, recovery e replay. Tenere il commit di formattazione separato da test e modifiche funzionali.
