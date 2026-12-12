# Formatting — candidate v0.2
Scope: newly authored product Object Pascal code. For upstream contributions follow neighbouring source and upstream policy; preserve existing file encoding and layout outside the intended change.

- FMT-S01: two spaces per indentation level, no indentation tabs. Lowercase language keywords, visibility specifiers and language directives. Prefer lowercase builtin type spellings for new mORMot-oriented code (integer, boolean, string); preserve actual declared type names and existing spelling in automatic formatting.
- FMT-S02: top-level unit sections and routine implementations start at column 1; align the routine's var/const/begin/end with its header. Class visibility aligns with class declaration; members are indented two additional spaces. Nested routines and control bodies add an indentation level.
- FMT-S03: begin/end on separate lines, aligned with the controlling if/while/for; explicit blocks for new control bodies are our stricter project policy, not a universal Synopse rule. Align else with if. Do not automatically add/remove blocks.
- FMT-S04: spaces around binary operators and after commas/colons, none before a declaration colon or inside parentheses. No space between routine identifier and opening parenthesis. Soft 100-column limit; wrap readable expressions manually without splitting literals. No blanket column alignment.
- FMT-S05: blank line between routine implementations; one unit per uses line preferred for multiline lists, preserve dependency order. Do not restructure existing uses clauses automatically.
- FMT-S06: UTF-8/LF for new FPC-only product files; upstream mORMot contributions preserve encoding (upstream guidance ANSI/Windows-1252 and ASCII additions). Never convert existing encoding, BOM or line endings as an implicit formatter action.
- FMT-S07: preserve literals, comments, compiler directives, include paths, identifier spelling and uses order in conservative mode. No regex-based source rewrites or structural transformations.
- FMT-S08: qualify each tool/profile/dialect before product use. Local formatter, diff, compile, regression, idempotence; no AI calls for mechanical whitespace. FMT-03B tests visibility and top-level indentation, not every rule.

References: ../research/FMT-02-upstream-style.md. Distinguish rules for authoring new code from safe automatic formatting.
