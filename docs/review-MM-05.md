# MM-05 — Test-suite review (KB-TESTING-04)

17 December 2026. Review against KB revision 2769663ce5754880020d16f494060a5bbf82a51d, specifically testing/test-suite-qualification.md, requirements-contracts-invariants.md, test-doubles-and-independent-oracles.md, advanced-testing-techniques.md. Review source revision 32067e5ccfb8f385fdfa0d0f9e9e5c28edccb784.

## Separate verdicts
- Product: PASS for recorded 01A transactional scenarios only; 113 existing assertions, 344 native oracle assertions, 404 parity assertions, 54/54 HeapTrc. Prior evidence archive SHA-256 3a09a9a35b8abbd09add161273e2f5c360a739f67b1a6509e479cad9ef62232b.
- Suite: gaps found; corrective candidate published, runtime qualification pending. Original RejectDrift contaminated subsequent stimuli with an already-invalid registry and accepted any exception. Version/family guards could be missing while another rejection satisfied the test. Split independent fixtures, verify exact rejection reason and healthy controls, cover version below and above the valid interval. Physical oracle and Python reference shared missing plan family, replay target and exact ledger DDL predicates. Added these to native oracle, exact baseline Item columns and order-independent JSON object comparisons (ordered arrays retained).
- Infrastructure: original positive gate passed; exact updated native assertion totals now required rather than merely positive count. Negative runner previously qualified in Lab54, component-specific mutation gate NOT_RUN.

Independent offline audit actually executed on all six archived profile/journal sequences, including ten same-fixture parity comparisons, exact ledger DDL, independent SHA-256 vectors, full rollback/gate/commit/replay predicates and plan family/target. Seven deliberately corrupted evidence variants (rollback DML, commit score, replay mutation, ledger hash, plan family, replay target, ledger DDL) rejected by the independent audit; reordered JSON object members accepted. This qualifies the offline audit only, not the compiled Pascal suite.

## Actual product mutation gate
scripts/gate-mm05-review.sh reruns healthy updated gate; builds isolated product copies with one changed line each. Expected: missing family guard rejected by RejectWrongFamily; missing version guard rejected by RejectUnsupportedVersion; wrong JSON family rejected by native physical oracle; wrong replay target rejected by native physical oracle. Equality operand reversal is equivalent control and must remain green. No mutation to expected values or working tree. Build failure, timeout, unexpected exit code or diagnostic are not counted as killed. The healthy counts derived from source are 124 existing-suite, 358 native-only and 418 parity; not yet observed. Bash syntax checked locally and exact script blob matched, all four original mutation anchors checked unique against pinned product source. FPC not available in reviewer environment. Real mutation gate and revised suite NOT_RUN. No claim of mutation score for the full suite, no Python removal, no production changes. Archives and SHA-256 remain in build/evidence/.


## Recorded mutation qualification — 17 December 2026

Healthy archive SHA-256 9d858ea5aec32e514b41fd87e5ec02361e00d6d114f3699c576abc2c9cc6549a; review archive SHA-256 33af8cda19ec03158e7fdb9fdb2e23b0021ca4c19dc7b536c9f58fb98f0e0c56. Both accompanying checksums and XZ integrity verified. Tested revision 5281f47ddee725279e0ef87bcc2564b338854388. Healthy 124 native + 358 physical oracle + 418 parity assertions = 900/900. Python normal-only 2 profiles PASS. Actual four isolated compilable mutants all KILLED with expected exit 1, equivalent control PASS. Family guard: 1/124 failures, Reject wrong family; version guard: 2/124, Reject unsupported version; wrong plan family: 2/98 with four failure entries, both journals; wrong replay target: 2/314 with four failure entries, both journals. Equivalent: 124/124. Recorded healthy native suite wall 168 ms; native oracle 572 ms; Python oracle 1100 ms (1.92x observed ratio, single run). Five mutation executions 1592 ms cumulative, excluding builds; builds 29562 ms. No broad performance claim.

## Separate operator gates and diagnostic contract

Run scripts/gate-mm05.sh for ordinary product testing; scripts/gate-mm05-review.sh only for explicit suite qualification (includes its own healthy control). Expected-negative product scenarios remain green when the contract is respected. Mutation execution logs remain unchanged and complete in build/evidence. Display a green PASS [EXPECTED FAILURE] only after verifying exact expected failed assertion totals, method/diagnostic, exit code, HeapTrc and binary hashes. Unexpected exit, surviving mutant, additional failed assertions, wrong diagnostics, build error, leak or other failed gate remains a nonzero failure, visible in red on shell; original run ANSI log and available heap log replayed on case failure. Ordinary gate output not suppressed. The presentation-only revised review script passed bash -n; the extracted classification checks replayed four real logs plus 20 negative variants (survival, timeout, extra failure, wrong diagnostic, leak), all expected outcomes and unexpected-error log replay verified. The revised full shell gate has not been rerun with FPC; no new Pascal source change. No Python removal or production pin promotion.


## Operator runbook — repeat both gates

The operator explicitly requested separate launches, ordinary product testing followed by suite qualification. Use the existing clean local feature checkout and the qualified reporting framework checkout (FPC 3.2.5, dynamic SQLite). Do not use a floating framework branch. The following workstation command checks the exact two script blobs rather than freezing a documentation-only HEAD. Both gates run sequentially; if the ordinary gate fails, qualification does not start. The review gate intentionally repeats the healthy control before building its isolated mutants, so running both incurs one extra healthy campaign. No concurrent launches against shared build output.

```bash
(
set -Eeuo pipefail
trap 'printf "\033[1;31mERROR line=%s: %s\033[0m\n" "$LINENO" "$BASH_COMMAND" >&2' ERR

BASE="$HOME/MyProjects/Dev-Projects"
cd "$BASE/components/mormot2-migration-manager"

[[ "$(git branch --show-current)" == feature/mm-05-native-oracle ]]
[[ -z "$(git status --porcelain)" ]]

git pull --ff-only origin feature/mm-05-native-oracle
git log -1 --oneline

bash -n scripts/gate-mm05.sh
bash -n scripts/gate-mm05-review.sh
[[ "$(git hash-object scripts/gate-mm05.sh)" == ff28ba2d816114378073dfef4f94962dab892097 ]]
[[ "$(git hash-object scripts/gate-mm05-review.sh)" == c75b35f6f635a941aa4a0b45853901117b02f44d ]]

PIN=fb7f175d1e6ad398e6a66dda417a6ceef5a192c9
MORMOT=""
for candidate in "$BASE"/labs/mormot2-labs/build/mtpatch-ab.*/reporting; do
  if [[ -d "$candidate" ]] &&
     [[ "$(git -C "$candidate" rev-parse HEAD)" == "$PIN" ]] &&
     [[ -z "$(git -C "$candidate" status --porcelain)" ]]; then
    MORMOT="$candidate"
    break
  fi
done
[[ -n "$MORMOT" ]] || { echo "Clean reporting checkout not found" >&2; exit 1; }

printf '\n===== PRODUCT TESTING =====\n'
bash scripts/gate-mm05.sh "$MORMOT"

printf '\n===== TEST SUITE QUALIFICATION =====\n'
bash scripts/gate-mm05-review.sh "$MORMOT"
)
```

Expected summaries:

```text
MM05_RESULT native_suite=PASS parity=PASS native=PASS python=PASS
MM05_REVIEW_RESULT healthy=PASS killed=4 equivalent=PASS
```

All genuine product failures and unexpected qualification failures remain visible in red on the shell and return nonzero. Expected mutation failures are displayed as green PASS [EXPECTED FAILURE] only after the classification gates succeed; raw ANSI diagnostics remain in the archive. Send the outer MM05-REVIEW-*-analysis.tar.xz (including its nested healthy-control archive) and its .sha256, plus the separate first MM05-*-analysis.tar.xz and its .sha256. On failure, send the matching failure archive and checksum if produced; preflight failures before staging instead require the shell diagnostic. Everything remains in repository-local build/evidence/. This is a runbook, not evidence of a new run: the revised presentation gate still requires the actual workstation run.

## Milestone closeout — 17 December 2026

Actual operator rerun at be8ba77afcfa4c2150be44287f34937e0020163c with downstream fb7f175d1e6ad398e6a66dda417a6ceef5a192c9. Independent archive checksum/XZ/log review:

| Archive | SHA-256 | Result |
|---|---|---|
| MM05-20261217T220916Z-nHe0q5vX-analysis.tar.xz | 0bf34872446bb636a14b3ddf7becaac383a32cd43d94dd7918398f2a09cd634d | 900/900 assertions; 54 HeapTrc zero |
| MM05-20261217T220932Z-kbjHwedO-analysis.tar.xz | fde0451738adfb3b199c8edf9287ef8e478dc0f5d2dc9292529d825c2f4ec20d | 900/900 assertions; 54 HeapTrc zero |
| MM05-REVIEW-20261217T220932Z-UwtP2XIg-analysis.tar.xz | 6fc96c3152d44852aaecff960be4859fd2810abde615e8e6b345b3dfb6f6adb8 | 4/4 mutants detected; equivalent 124/124; 31 additional HeapTrc zero |

Both healthy profiles include 124 native, 358 native oracle, 418 parity assertions and Python DELETE/WAL PASS. Updated presentation gate executed successfully; expected mutation failures recorded and classified. Native-only / Python wall times 290/850 ms and 294/824 ms; single observations, not statistical benchmarks. The healthy-control archive inside the review is not counted twice. User approved consolidation of this tested milestone to dev/main; default product gate and production dependency pins remain unchanged. No Python deletion. The new parallel campaign is separate and must not enter this milestone until qualified. On dev/main use the same commands above with the branch check/pull adjusted to the chosen branch; framework SHA and script hashes unchanged.
