# Multiple databases

Build with `bash scripts/build.sh examples`. Run `migration-multi` without arguments in a new private directory. Two synthetic customer databases use the same sealed registry sequentially, with independent connections and ledgers. This example does not imply thread-safe concurrent registry sharing. The stress suite covers independent-process execution and same-file contention. No cross-database atomicity is claimed.
