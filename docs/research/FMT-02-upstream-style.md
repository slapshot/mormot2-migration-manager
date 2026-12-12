# FMT-02 — Upstream style reference (initial sample)
Reviewed 2026-12-12. Candidate policy, not an endorsement by Synopse.

## Primary references
- https://github.com/synopse/mORMot2/blob/master/CLAUDE.md (reviewed blob c35a8b967ab3da0f2f303601dca1b2025ba462a7): framework reuse, nonredundant hot paths, measured performance, API comments, native tests, encoding compatibility.
- https://github.com/synopse/mORMot2/blob/master/docs/mORMot2-SAD-Recommended-Patterns.md (blob 2a60360e894cc430e74289197c1c30fa15bb6ed2, lines 1–180 reviewed): framework-wide defaults distinguished from optional application blueprint.
- https://github.com/synopse/mORMot2/blob/master/src/FOLDER-DEPENDENCIES.md (blob 710f295293928d1b883ab194a418ef6f4c14e4d3): dependency direction.
- https://synopse.info/forum/viewtopic.php?id=5701 (posts 19–20, 2020-12-31): maintainer adopted Kotlin-like acronym casing; preserve real upstream identifiers and exceptions.
- https://docwiki.embarcadero.com/RADStudio/Sydney/en/General_Rules : two spaces, lowercase keywords, descriptive names, PascalCase, no routine uppercase underscore constants.
- https://wiki.freepascal.org/Coding_style : compiler/RTL uses tighter operator spacing and indents routine blocks, unlike our chosen layout; Lazarus follows a Delphi-like style. Not a universal OP standard.
- https://wiki.freepascal.org/Fpsonar_layout and https://wiki.freepascal.org/Fpsonar_naming : configure lint rules to match project policy, not vice versa.

## Pinned sample at observed shop revision 18b2c462
Read excerpts of src/core/mormot.core.log.pas (blob b477dee8679b7c2b541e1bbdf0637e1d532b9128), src/core/mormot.core.interfaces.pas (7e74272ccc473f4e37c8341c997e9b7c162e8e53), src/rest/mormot.rest.memserver.pas (200ed1da6915a6c76413f71cca8941780623b3db). Observed: two-space levels, visibility aligned with class declaration, lowercase visibility and builtin types such as integer/boolean, f-prefixed fields, mixed a-prefixed and unprefixed parameters, PascalCase APIs, prefixed enum members, dotted lowercase units, /// API docs and // - continuations. Existing API spelling varies (e.g. TID, ID, RawUtf8). Not a statistical survey or a full corpus test.

## Policy differences
Our new FPC-only product files: UTF-8/LF, soft 100 columns and explicit begin/end for new control bodies. Upstream contributions: preserve existing layout, encoding (upstream guidance ANSI/Windows-1252, new content ASCII), supported compiler matrix, and nearby patterns including simple unbracketed statements. No conversion/rename of existing source or API. Our project should prefer PascalCase constants rather than requiring uppercase underscore naming; keep established constants and defines unchanged.

FMT-02 initial sample reviewed; full local pinned sample and formatter compatibility remain open.
