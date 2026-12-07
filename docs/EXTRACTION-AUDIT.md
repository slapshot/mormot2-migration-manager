# Static extraction audit — 7 December 2026

Author-side remote comparison, not compilation or an independent review.

- Engine: original vs standalone source equal after stripping comment-only lines/header and normalizing unit namespaces and test define. A reversible comment-translation comparison also passed at extraction.
- DTO: the five report-related type declarations equal to the original declarations; product-specific maintenance types excluded.
- Six original native test methods: source equal after stripping comments and normalizing unit names. The original 56 assertions are retained; gate requires original 56 PASS plus successful additional suite and matching total.
- Source scan: 14 Pascal, Python and shell files inspected at the pre-audit commit; no original product unit names, environment variables or private machine paths found; no trailing whitespace in those files. This is a targeted scan, not a complete security audit.
- Evidence: original A/B/full/race archive hashes and benchmark/race summary numbers checked directly against the supplied archives. Historical measurements are not standalone results.
- New gate adds Python compile, bash -n, relative-document-link checks and suite completeness validation at execution time. These checks are authored but not yet executed against the local clone. No FPC available in the authoring environment; no runtime PASS asserted.
- External independent review, public dependency installation, Debian and licensing still pending. No changes to original product, main, public visibility or tags.
