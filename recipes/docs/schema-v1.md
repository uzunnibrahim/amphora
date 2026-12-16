# Amphora recipe format, version 1

A recipe is a YAML file that says how one Windows game is made to run under a
Wine-family backend on Apple Silicon. It is data, not a script: every field
describes a state to reach, so the same file can be validated in CI, diffed in
review, and applied by a tool that shows you what it will do before it does it.

One file per game, at `recipes/<id>.yaml`, where `<id>` matches the `id` field.
The machine-readable definition is [`schema/recipe.schema.json`](../schema/recipe.schema.json)
(JSON Schema 2020-12). Run `tools/validate.py` to check a recipe before opening
a pull request; CI runs the same script.

## What a recipe may not contain

These are enforced by `tools/validate.py`, not left to review:

- No game content, cracks, DRM circumvention, anti-cheat bypasses, or Steam
  emulators, and no download URLs pointing at game-content hosts.
- No Wine engine or D3DMetal binaries. A recipe states which engine and
  graphics stack it needs; obtaining them is the user's business and Amphora
  only verifies presence and version.
- No patched game binaries. The one change a recipe may make inside a game's
  own files is a named value in a JSON config file; see `game_files` below.
- No personal data. Steam ID64s, real usernames in absolute paths, and email
  addresses are rejected. `amphora export` strips them; the lint is the backstop.

## Top-level fields

| Field | Required | Purpose |
| --- | --- | --- |
| `schema` | yes | Format version. Always `1`. |
| `id` | yes | Slug, and the filename. |
| `game` | yes | Name and the stores it can be bought from. |
| `requires` | yes | Engine, graphics stack, macOS floor, Rosetta 2, disk. |
| `prefix` | no | State written into the prefix or bottle: registry, DLL overrides, Windows version, environment. |
| `artifacts` | no | Files fetched and installed at apply time. |
| `game_files` | no | Values inside the game's own JSON config that must change. |
| `launch` | no | What to clean up first, and what to start. |
| `profiles` | no | Measured settings, one per chip. |
| `in_game` | no | Settings only the user can change, inside the game. |
| `sources` | yes | Where each claim came from. |
| `unverified` | no | Claims nobody has confirmed yet. |
| `notes` | no | Prose for humans. |

## The four fields that make this format worth having

Anything can hold a list of DLL overrides. These are the parts that keep a
recipe true over time.

### `condition` — shims that switch themselves off

Engines advance and workarounds become unnecessary. A `condition` on an
artifact, override group, registry entry, game-file edit or launch step decides
at apply time whether it applies:

```yaml
condition: engine.version < 26.3.0
```

Grammar: `TERM (' and ' TERM)*`, where `TERM` is `field OP value`, `OP` is one
of `< <= > >= == !=`, and `field` is one of `engine.version`,
`engine.backend`, `graphics.stack`, `graphics.version`, `macos.version`,
`chip`. Version comparisons are semantic, not lexical: `26.10.0 > 26.3.0`.

This is the single biggest lever on maintenance burden. Without it, every
engine release turns every shim into a stale recipe that someone has to
hand-edit.

### `profiles` — measurement, per chip

An M4 Pro and an M5 Max do not share settings, so "works" is not a useful
label. A profile is a measurement and the schema refuses incomplete ones:
`chip`, `resolution`, `preset`, `verified_on` and `verified_by` are all
required, and `observed_fps` cannot appear without `measured_with`. When the
recipe lists more than one graphics stack, a profile must name the one it used.

A third-party number that lacks a resolution or a method does not become a
profile by being written down. Put it in `notes` and call it a report. All
three recipes in this repo currently do exactly that.

### `verified_on` — dates, because this data rots

Undated compatibility data is worthless: you cannot tell a current measurement
from one taken three engine releases ago. `verified_on` is mandatory on every
profile, `accessed_on` on every source, and `validate.py --stale-days` warns
when a profile ages past a threshold.

### `unverified` — the honest gap list

The successor to leaving `<VERIFY>` in prose. Each entry names a path into the
document and says why it is not trusted:

```yaml
unverified:
  - path: prefix.must_stay_enabled[0]
    why: "Comes from project notes and was never reproduced on this machine."
```

The validator checks that each path still resolves, so an entry cannot outlive
the claim it tracked. A recipe with a non-empty `unverified` is usable but not
stable, and CI says so.

## Two corrections to the original design

Both were found by writing real recipes against verified data rather than by
reasoning about the format.

### DLL overrides are scoped

The first draft carried a flat, prefix-wide `dll_overrides` map. The real-world
Anno 117 fix writes its overrides under
`HKCU\Software\Wine\AppDefaults\Anno117.exe\DllOverrides` — per executable, not
per prefix. A prefix-wide override changes DLL resolution for every other
application in the same bottle, which for a shared Steam bottle is a lot of
collateral. So overrides are a list of scoped groups:

```yaml
dll_overrides:
  - scope: app:Anno117.exe        # or: prefix
    overrides:
      amd_ags_x64: native,builtin
      amd_ags_orig: native
    condition: engine.version < 26.3.0
```

### `graphics.stack` accepts a list

Anno 117 is D3D12-only and works with exactly one stack. A D3D11 game under
CrossOver can run on D3DMetal, DXMT or DXVK, and which is faster is a real
question. A single value would have forced one recipe per stack, duplicating
everything else in the file, so a list means "any of these works" and
`profiles[].graphics_stack` attributes each measurement.

The first draft used RDR2 as the example of a two-stack game. It is not one:
its renderer is D3D12, and CrossOver's DXVK and DXMT carry no D3D12. Its real
alternative is its own Vulkan renderer through MoltenVK, which is not a
translation stack at all — and which this format cannot express yet.

## `game_files` — the game's own config, narrowly

Some games cannot start because of a value in their own configuration, not
because of anything in the prefix. The Witcher 3 is one: its launcher crashes
under Wine, so it has to be skipped, and then `launcher-configuration.json`
decides which executable runs — the DirectX 12 one, which no free stack on
macOS can render.

Patching game files is also exactly what a crack does, so this field is as
narrow as it can be while still describing that fix:

```yaml
game_files:
  - path: "$GAME_DIR/launcher-configuration.json"
    pointer: "/fallback"          # RFC 6901, into a JSON file only
    from: "DirectX 12"            # what the game ships
    to: "DirectX 11"
    backup_as: "$GAME_DIR/launcher-configuration.json.amphora-backup"
    reinstall_after: [game_update, verify_integrity]
    why: "DXVK carries no D3D12 and this engine has no D3DMetal."
```

Rules, enforced by the validator:

- JSON files only, under `$GAME_DIR` or `$APP_DATA`, and no `..` in the path.
- One string value at a time, named by a JSON Pointer.
- `from` is the value the game ships. Anything else in the file means the game
  has moved on, and apply reports it instead of overwriting it.
- `why` is required. An unexplained edit to someone's game files does not
  belong in a recipe.
- `backup_as` is a warning when missing, because without it the change cannot
  be undone.

`reinstall_after` matters here more than for artifacts: a store's
verify-integrity puts the shipped value straight back.

## Launch targets

| `kind` | Starts | For |
| --- | --- | --- |
| `exe` | A binary in the prefix, with optional `args` and `workdir` | Games that need no store client running |
| `store_url` | `steam://`, `com.epicgames.launcher://`, `uplay://`, `goggalaxy://` | Games whose entitlement check wants the client |
| `steam_app` | Steam with `-applaunch <appid>` and `args` | Steam games that need arguments |

`steam_app` exists because a `steam://rungameid/<appid>` URL carries no
arguments, and `--launcher-skip` is the whole reason The Witcher 3 starts at
all. Steam forwards what follows `-applaunch <appid>` to the game; that was
verified on the development machine on 2026-09-15, with the argument visible on
the game's command line in Steam's `console_log.txt`.

A `store_url` is opened the way Windows would open it: with the command under
`HKCR\<scheme>\shell\open\command`, which the store's own client writes into
the prefix when it installs. Steam registers
`"C:\Program Files (x86)\Steam\steam.exe" -- "%1"` and the Epic launcher
`"…\EpicGamesLauncher.exe" %1` (read from both bottles on 2026-09-15). An
applier substitutes the URL for `%1`; with no handler registered it has to
refuse, because the alternative is inventing a command line.

## Path variables

Recipe paths use forward slashes and these variables; the applier converts them
per backend. An unrecognised `$NAME` is a validation error, because the
alternative is silently installing a file into a directory literally named
`$NAME`.

| Variable | Meaning |
| --- | --- |
| `$GAME_DIR` | The game's install directory inside the prefix |
| `$PREFIX` | Prefix or bottle root |
| `$DRIVE_C` | `$PREFIX/drive_c` |
| `$BOTTLE` | CrossOver bottle name |
| `$PROGRAM_FILES` | `C:/Program Files` |
| `$PROGRAM_FILES_X86` | `C:/Program Files (x86)` |
| `$PROGRAM_DATA` | `C:/ProgramData` |
| `$APP_DATA` | The user's `AppData/Roaming` |
| `$TEMP` | Prefix temp directory |

## Backends

`crossover`, `gptk`, `whiskywine`, `wine-staging`, `wine-devel`, `wine-stable`.

`crossover` resolves to CrossOver Preview when it is installed and CrossOver
otherwise, because Preview ships newer D3DMetal — the same order the upstream
Anno 117 installer searches in.

`whiskywine` is the runtime frankea/Whisky publishes as `Libraries.tar.gz`:
Wine with DXVK-macOS, DXMT, MoltenVK, Wine Mono and Gecko inside one archive,
and no D3DMetal. It is what the free stack in this repo's Witcher 3 recipe
runs on, and the first one on which a store client's window was drawn on the
development machine (2026-09-15).

`winecx` is accepted by the schema so that older recipes still parse, but
`validate.py` rejects it and `apply` must refuse it: `Gcenx/winecx` returned 404
on 2026-09-03 and the `wine-crossover` cask was removed, so there is nothing to
download.

## Graphics stacks

| Value | Direct3D it covers | Where it comes from |
| --- | --- | --- |
| `d3dmetal` | D3D11, D3D12 | Apple's layer, shipped inside CrossOver and GPTK. Never redistributed by Amphora. |
| `dxmt` | D3D10, D3D11 | Ships inside CrossOver and inside the whiskywine runtime. |
| `dxvk` | D3D9 – D3D11 | Ships inside CrossOver over its bundled MoltenVK, and inside the whiskywine runtime. Other free Wine stacks need a Vulkan-on-Metal layer the user installs. |
| `wined3d` | Up to D3D11, plus Wine's own vkd3d-based D3D12 | The engine. |

The Direct3D column comes from the DLLs CrossOver 26.3.0 actually ships, not
from project documentation: `lib/dxvk` holds d3d9, d3d10, d3d10_1, d3d10core
and d3d11; `lib/dxmt` holds d3d10core, d3d11 and dxgi; there is no
vkd3d-proton.

So `dxmt` and `dxvk` expose no D3D12 adapter, and pairing either with
`d3d_feature_level: d3d12` or `d3d12-only` is a validation error. That pairing
is the Anno 117 failure mode, and it is worth catching in CI rather than in a
black screen. An earlier version of this rule named `wined3d` instead, which
was a guess: Wine ships its own `d3d12.dll`.

For the `crossover` backend, the stack is selected by `CX_GRAPHICS_BACKEND`
in the bottle's `cxbottle.conf` under `[EnvironmentVariables]`, with the values
above. When it is unset, CrossOver's Auto mode decides; on CrossOver 26.3.0 it
was observed choosing `d3dmetal`. For `whiskywine` there is no such switch:
DXVK is a set of DLLs placed in the prefix with per-executable overrides, which
is what `prefix.dll_overrides` in the Witcher 3 recipe records.

## Validating

```bash
python3 -m venv .venv && ./.venv/bin/pip install pyyaml jsonschema
./.venv/bin/python tools/validate.py                  # all recipes
./.venv/bin/python tools/validate.py recipes/x.yaml   # one recipe
./.venv/bin/python tools/validate.py --strict         # warnings fail too
```

Python only, deliberately: contributing a recipe must not require a Swift
toolchain or Xcode.

`tests/invalid/` holds recipes that are supposed to fail. They are how we check
that the validator can still say no.
