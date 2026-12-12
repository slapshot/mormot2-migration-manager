# Naming — candidate v0.2
- NAM-01: TClassName, TRecordName, IInterfaceName, PPointerName, fFieldName. Private/protected fields use lowercase f (mORMot convention); methods/properties use PascalCase.
- NAM-02: descriptive camelCase locals; prefer aName/aValue for new method parameters when disambiguation is useful. Match existing names at integration boundaries. Do not mechanically add prefixes.
- NAM-03: PascalCase constants by default for new authored code. Keep existing UPPER_SNAKE_CASE constants and external/ABI names; uppercase build defines remain conventional. This revises the v0.1 proposed uppercase constant default to align with Delphi guidance.
- NAM-04: use mORMot-style acronym spellings in new identifiers (Utf8, Json, Http, Sql, Rest; two-letter acronyms may remain uppercase where appropriate). Preserve established exceptions and public API spelling, e.g. RawUtf8, TID, ID. Never mechanically rename a public API, serialized property, export, external symbol or unit.
- NAM-05: give enum members a short domain-specific prefix where it improves clarity and avoids unscoped collisions. Use descriptive names, no type-encoding Hungarian prefixes beyond established Pascal conventions.
- NAM-06: use dotted lowercase unit names for new units when supported by the project compiler matrix and namespace policy. Do not assume mormot.ext.* has upstream approval.

See ../research/FMT-02-upstream-style.md. These are authoring/review rules; no automated identifier rename.
