# Inventory example

Build with `bash scripts/build.sh examples` from the repository root, using the dependency settings in the main README. Run the `migration-demo` binary without arguments in a new private directory. It creates a synthetic v1 database, validates its known schema, explicitly baselines, migrates v1→v2→v3, prints plan/history and verifies replay. It refuses to overwrite an existing DB. See `examples/common/mmigration.example.inventory.pas` for the registry and ownership example. This is a console demo, not a production schema adoption tool.
