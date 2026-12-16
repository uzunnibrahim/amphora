# amphora

A command-line tool for running Windows games on Apple Silicon Macs from
declarative recipes, and the library behind the Amphora app.

A recipe records the full configuration one game needs — engine backend,
graphics stack, DLL overrides, registry keys, interoperability shims, launch
order, and settings measured per Apple chip. Recipes live in
[`recipes/`](recipes/), with their schema and validator; the rest of this repo is the tool that reads them.

## Status

Early, and deliberately narrow. Amphora keeps its engines and bottles under
`~/Library/Application Support/Amphora`, **never writes to your CrossOver
bottles, and keeps each bottle's Desktop, Documents and other user folders
inside the bottle** instead of linked to your Mac's.

| Command | State |
| --- | --- |
| `amphora doctor` | Works. Rosetta 2, engines, graphics stacks, bottles, installed Steam and Epic games, and how each recipe fits this machine. Runs when the binary is started with no arguments. |
| `amphora verify` | Works. Schema and lint rules, same verdict as the recipe repo's CI. |
| `amphora engines` | Works. Lists and installs sha256-pinned Wine builds. A beta, or a build carrying an experimental graphics layer, stays out of the lists and off the defaults until `--betas` asks for it. |
| `amphora bottles` | Works. `create` makes a prefix and adds the engine's own Wine Mono, `isolate` keeps user folders in the bottle, `graphics` switches an executable to DXVK, `remove` deletes a bottle after printing what is inside it. |
| `amphora stores` | Works. Installs and opens the official Steam and Epic clients, with the launcher fixes each needs: DXVK for their Chromium interfaces, per-app DLL overrides, the CEF environment, and Epic Online Services for the Epic launcher. |
| `amphora launch` | Works. Finds the bottle the game is in, takes the engine from that bottle, runs `launch.pre`, and starts the target: an executable, a Steam game through the bottle's own client (`-applaunch`, the only way to pass it arguments), or a store URL through the handler that store registered in the prefix. Watches for the game's process, and writes nothing to the bottle. |
| `amphora apply` | Works for Amphora bottles. Writes a recipe's registry entries and DLL overrides, sets the Windows version the bottle reports, keeps its environment variables in the bottle, places the engine's DXVK, downloads artifacts and refuses them unless their sha256 matches, and changes named values in the game's own JSON config, keeping what it replaces. It reads every value before writing it, so `--undo` puts back what was there rather than assuming it was unset. `--dry-run` prints every step. |
| `amphora install` | Works. Runs a setup file you downloaded (.exe or .msi) inside a bottle, with the installer's own window, and waits for it. |
| `amphora run` | Works. Starts a program already in a bottle, or lists the ones it holds — for anything installed outside a store, which no recipe names. |
| `amphora shortcut` | Works. Puts a game on the Desktop as a small application carrying its own store artwork; opening it starts the game. |
| `amphora monitor` | Works. CPU, GPU, memory and SoC temperature without root. |
| `amphora export` | Works for Amphora bottles. Writes a recipe from what a bottle holds: the engine it was made with, the DLL overrides that belong to the game's own executables, the graphics stack in its system32, the Windows version when it is not the default one, and the values in the game's config that differ from the backup beside them. What cannot be proven by reading lands in `unverified`, and the result is verified before it is printed. |

`make app` builds `dist/Amphora.app`, the app this library is for. It has two screens -- the games on this Mac, and the stores they come from -- and names none of what is below them: adding a store installs the Windows layer, makes the place to keep the games and puts the client in it, without asking anyone to choose any of that. The commands above are the developer's way into the same library.
Someone using it installs nothing else by hand: Amphora downloads its engines,
takes Wine Mono from the engine, and installs Rosetta 2 on its own. The one
exception is Apple's D3DMetal, which its license does not let Amphora ship, so
D3D12 games need Game Porting Toolkit installed by you.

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

`swift test` runs the suite, including the tests that hold the Swift verifier
to the same verdicts as the Python one in `recipes/tools`.

## Use

```bash
# What does this Mac have, and what does each recipe still need?
amphora doctor --recipes-dir recipes

# The same as a Markdown report you can keep or share
amphora doctor --recipes-dir recipes --format markdown --output doctor.md

# Check recipes before opening a pull request
amphora verify recipes/*.yaml
amphora verify --strict recipe.yaml   # warnings fail too

# Put what a recipe describes into the bottle its game is installed in
amphora apply the-witcher-3-wild-hunt --dry-run
amphora apply the-witcher-3-wild-hunt

# Write a recipe from a bottle where the game already works
amphora export --bottle Steam --game 292030 --output recipes/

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
| `Sources/AmphoraApp` | The app |
| `recipes` | The recipes, one `.yaml` per game |
| `recipes/schema`, `recipes/docs` | The recipe format: JSON Schema and its description |
| `recipes/tools`, `recipes/tests` | The Python validator CI runs, and recipes it must reject |
| `Tests/AmphoraKitTests/Fixtures` | Real files from a CrossOver install, sanitized |

The recipe schema is compiled into the binary so `amphora` stays a single file.
`recipes/schema` holds the source of truth; after changing the schema there,
run `make schema`. A test fails if the two drift apart.

## License

MIT. See [LICENSE](LICENSE). Third-party
components and their licenses are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); `make app` puts that file in
the app bundle.
