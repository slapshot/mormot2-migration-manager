# MM-03 — Independent consumer qualification

Executed 2026-12-08 11:55:50 CET, Linux x86_64, exit 0.
- Consumer commit: b7c31095c0ce3e800f88a7bf650473984cac657a.
- Component gitlink: 56b696a55e5273ecd34ac5dcdd4fca1a894025b3.
- Generator/template: 5546bf2f288e19d99c633bc3a24568b39de73c41.
- FPC 3.2.5, SHA256 1720852b9415e8db1257310527223fd2868e0c3246f2e4756acfb59e19bcc07b.
- Official mORMot2 18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff.
- Native and Python SQLite 3.54.1, identical source ID: 2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6alt1.
- Consumer binary SHA256 5cc5ad50fb97682a9097ee10b2010b4f5405834c04c8e238f61202f9cd77385c.
- MM-03-consumer.tar.xz SHA256 d97ccdc950274418e7f1f33ddf7cdfa3ed6421775fa2cc192194db0b32f915fb.

Compilation: 237066 lines, 4.8 s, 57 warnings, 80 notes. The migration definition private constructor warning is intentional. All four canonical engine units compiled from the consumer dependency checkout without MM_NATIVE_TESTS. Symbol audit passed.

DELETE and WAL: 9 process invocations per profile plus runtime probe (19 total). All expected results, including rejection of duplicate init and downgrade and a real UNIQUE constraint violation during v3, passed. Independent physical snapshots confirm v1/v2/v3 with 1/2/3 ledger rows, rollback, repair, retry and unchanged replay. All 19 HeapTrc logs report zero unfreed memory blocks.

The four engine source blobs are unchanged from MM-02. Only unused pre-release alias units were removed. The consumer qualification does not replace the MM-02 full gate, independent review, Debian qualification, product-specific integration or licensing approval. No public release/tag implied. Next: isolate and qualify the product's upstream dependency upgrade before substituting the internal engine with the pinned component.
