# MM-04-QA — qualification evidence (11 December 2026)

Qualified candidate: `5925e6c9706e980a64edacdb3979a1bda891b013`. Consolidation `343906a0fadad86fc2eaea9a9d0e6df27f80bc3c` preserves its exact Git tree. Documentation added after qualification does not represent a new executable test run.

## Environment

Linux x86-64, FPC 3.2.5, official mORMot2 `18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff`, dynamic SQLite 3.54.1. Source ID: `2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6alt1`.

## Standalone full gate — PASS

14 native methods (6 + 8), 113 assertions (56 + 57), zero failures. Four build targets, two demos, release symbol audit. Two physical DELETE/WAL oracle profiles, 16 deterministic SIGKILL cases, four bidirectional standalone compatibility cases against 94a1713, 78 stress scenarios. 73 HeapTrc reports with zero unfreed blocks for normal exits. Killed processes do not provide normal-exit leak evidence.

Negative qualification on disposable copies: missing published method (107 assertions, runner exit 0), filtered case (56 assertions, runner exit 0), failed assertion and unexpected exception. New preflight rejects all four; the three full negative gate invocations returned 1. Filtered case was tested at runner/preflight level only.

## Downstream full product gate — PASS

Consumer rebuilt with the exact candidate gitlink and pin, 503120 lines compiled in 11.6 s. 5563 native assertions, zero failures, zero unfreed blocks. 64 black-box tests (13 legacy HTTP, 12 tenancy, 39 browser); scheduler and SMTP runtime fixture passed. This is consumer regression evidence, not additional library assertions. No repeat of historical production-data qualification is claimed.

## Formatting

14 files sampled on disposable copies using PToP 3.2.2/3.2.5 and JCF 2.44; no profile was approved. Idempotence 8/14 for both PToP versions, 10/14 for JCF. Exact token comparison rejected casing changes; experimental normalized comparison preserved remaining token bytes. PToP 3.2.5 and JCF copies compiled and passed native tests, not the full external oracle. pasfmt was not available locally. No Pascal sources modified. [Runbook](formatting.md).

## Evidence provenance

Raw archives remain private; the public record contains only summarized results and digests.

- Standalone MM-04-QA SHA-256: `7cd46d22f7e60f601a240f41227235afd6a3b58dd0754676dee484dfad48fca8`.
- Downstream full gate SHA-256: `03ffa51e20fe997b0c3e22962a716932f912c54dece8dac7f0a55b67970816aa`.

Independent review, Debian 13, formatter selection, PostgreSQL and formal release remain open.
