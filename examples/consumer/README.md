# External consumer example (MM-03)

This is a template for an **independent Git project**, not an example linked against the parent source tree. Generate it in a new directory outside the component checkout:

```bash
bash examples/consumer/create-project.sh /absolute/path/to/inventory-migration-demo
cd /absolute/path/to/inventory-migration-demo
export MORMOT_DIR=/absolute/path/to/mORMot2
export FPC_BIN="$(command -v fpc)"
bash scripts/gate.sh
```

Requires Git network access for the initial submodule fetch and local Git commit identity. The generator creates a new local repository, records `.gitmodules` and gitlink at 56b696a55e5273ecd34ac5dcdd4fca1a894025b3, and commits its initial source. No remote repository is created; a failed setup leaves its directory for inspection. Subsequent build uses only the pinned submodule and the explicitly configured official mORMot2 checkout. See [consumer README](template/README.md) and [Italiano](template/README.it.md).

No dependency on the component development checkout after generation. The same submodule technique will be used in a real consumer. The [MM-03 consumer gate](../../docs/evidence-MM-03.md) passed on the recorded environment. Existing examples remain useful as internal engine regression tests.
