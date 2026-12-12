# mORMot2 integration — candidate v0.2
Applies only where mORMot2 is an explicit dependency. Generic OP libraries need not introduce it. Sources: ../research/FMT-02-upstream-style.md.

- M2-01: use pinned framework types for serialized contracts: RawUtf8 text, appropriate RawByteString/RawBlob binary, supported records and interfaces. Convert at RTL/UI boundaries as needed. Check actual APIs and RTTI support at the pinned revision.
- M2-02: search core helpers before implementing equivalent logic (text, JSON, UUID, time, collections, crypto); avoid duplicate processing and needless API surface.
- M2-03: use appropriate existing writers/containers (TTextWriter/TJsonWriter, TDynArray, TRawUtf8List, IDocDict) based on contract and workload. Do not prescribe one container for every use case.
- M2-04: use TSynLog for server diagnostics; keep secrets out of logs. CLI user-facing output is not server diagnostic logging.
- M2-05: choose service lifetime deliberately. For shared service instances protect mutable state; never share mutable TOrm or TRestBatch instances across threads. Make ownership and shutdown explicit; never manually Free a reference-counted interface. Release dependent interfaces/hidden temporaries before the underlying object.
- M2-06: maintain dependency direction, no UI dependencies in core/domain. Prefer IRestOrm at swappable storage boundaries where suitable. Composition root wires dependencies; interfaces must have a concrete substitution/testing/boundary rationale.
- M2-07: in hot paths parse once, reuse results, avoid unnecessary temporary managed strings and allocations, benchmark against simple baseline. Do not use packed records for C ABI mirrors unless required by the actual ABI.
- M2-08: use TSynTestCase native tests for framework-backed components; record compiler coverage, optional skips and regressions. For upstream contributions match neighbouring code, preserve encoding and use ASCII additions, verify supported FPC/Delphi targets where available. Never imply unexecuted target coverage.
- M2-09: use upstream naming and namespace conventions for integration; do not claim mormot.ext.* is an approved upstream namespace without maintainer agreement.

These are project adaptations of upstream defaults, not automatic refactoring rules.
