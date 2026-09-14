# amphora

A command-line tool for running Windows games on Apple Silicon Macs from
declarative recipes.

A recipe records the full configuration one game needs — engine backend,
graphics stack, DLL overrides, registry keys, interoperability shims, launch
order, and settings measured per Apple chip. Recipes live in
[amphora-recipes](../amphora-recipes); this repo is the tool that reads them.

## Status

Early, and deliberately narrow. This build **inspects, verifies and launches;
it changes no bottle and no setting on your Mac.**

| Command | State |
| --- | --- |
| `amphora doctor` | Works. Rosetta 2, engines, graphics stacks, CrossOver bottles, installed Steam and Epic games, and how each recipe fits this machine. Runs when the binary is started with no arguments. |
| `amphora verify` | Works. Schema and lint rules, same verdict as the recipe repo's CI. |
| `amphora launch` | Works for the `crossover` backend and `exe` targets. Finds the bottle, runs `launch.pre`, starts the target through the bottle's engine without opening the CrossOver app, and watches for the game's process. Store-URL targets are not supported yet. |
| `apply`, `export`, `engines` | Not yet. They come after the recipes they act on have been verified by running the games. |

## Build

Requires Xcode or a Swift 6 toolchain on an Apple Silicon Mac.

```bash
swift build -c release
.build/release/amphora --help
```

Or, for a standalone binary and zip in `dist/`:

```bash
make dist
```

`swift test` runs the suite. Tests that compare against `amphora-recipes` run
when that repo is checked out next to this one and are skipped otherwise.

## Use

```bash
# What does this Mac have, and what does each recipe still need?
amphora doctor --recipes-dir ../amphora-recipes/recipes

# The same as a Markdown report you can keep or share
amphora doctor --recipes-dir ../amphora-recipes/recipes --format markdown --output doctor.md

# Check recipes before opening a pull request
amphora verify ../amphora-recipes/recipes/*.yaml
amphora verify --strict recipe.yaml   # warnings fail too

# Start a game the way its recipe says; --dry-run prints every step and runs nothing
amphora launch red-dead-redemption-2 --dry-run
amphora launch red-dead-redemption-2 --hud   # with Apple's Metal Performance HUD
```

`launch` prints Windows process names as they appear, never their arguments:
store launchers put one-time login codes and account names there.

Reports show paths under your home folder as `~`, and never include Steam
account IDs.

`doctor` exits non-zero only for problems that block every game — no Rosetta 2,
no engine. A recipe that does not fit this machine is reported, not treated as
a failure.

## What Amphora will not do

- Fork, patch, or ship Wine. Engines come from their own distributors.
- Bundle or redistribute Apple's D3DMetal. Amphora checks that it is present.
- Write translation layers.
- Carry game files, cracks, DRM circumvention, or anti-cheat bypasses. The
  verifier rejects recipes that mention them.

CrossOver is a supported backend, not a competitor.

## Layout

| Path | What |
| --- | --- |
| `Sources/AmphoraKit/Recipe` | YAML loading, recipe verification, condition evaluation |
| `Sources/AmphoraKit/Schema` | JSON Schema validator and the embedded recipe schema |
| `Sources/AmphoraKit/Stores` | Steam `.acf`/`.vdf` and Epic `.item` parsers |
| `Sources/AmphoraKit/Doctor` | System, engine and bottle probes; the report |
| `Sources/amphora` | Command-line interface |
| `Tests/AmphoraKitTests/Fixtures` | Real files from a CrossOver install, sanitized |
| `docs/phase0` | Working notes from verifying recipes by hand |

The recipe schema is compiled into the binary so `amphora` stays a single file.
`amphora-recipes` holds the source of truth; after changing the schema there,
run `make schema`. A test fails if the two drift apart.

## License

MIT. See [LICENSE](LICENSE).
