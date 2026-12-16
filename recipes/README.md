# Recipes

Recipes for running Windows games on Apple Silicon Macs, bundled into the
Amphora app. They began as a repository of their own, `amphora-recipes`, and
its history is part of this one's.

A recipe is a YAML file that declares the full configuration one game needs —
engine backend, graphics stack, DLL overrides, registry keys, interoperability
shims, launch order, and measured settings per Apple chip. Amphora applies it;
this folder is where the knowledge lives.

- Format: [`docs/schema-v1.md`](docs/schema-v1.md)
- Machine-readable schema: [`schema/recipe.schema.json`](schema/recipe.schema.json)
- Recipes: the `.yaml` files in this folder
- Recipes that must be rejected, which keep the validator honest: [`tests/invalid/`](tests/invalid/)

## What a recipe looks like

The parts that carry the work, from the Witcher 3 recipe:

```yaml
requires:
  engine:
    backend: whiskywine          # the Wine family this was made to run on
  graphics:
    stack: dxvk                  # what draws Direct3D here
    d3d_feature_level: d3d11

prefix:
  dll_overrides:
    - scope: app:witcher3.exe    # this game's executable, not the whole bottle
      overrides:
        d3d11: "native,builtin"
        d3d12: ""                # empty disables the DLL

game_files:                      # one named value in the game's own JSON
  - path: "$GAME_DIR/launcher-configuration.json"
    pointer: "/fallback"
    from: "DirectX 12"           # what the game ships
    to: "DirectX 11"
    why: "DXVK carries no D3D12 and this engine has no D3DMetal."

launch:
  target:
    kind: steam_app              # Steam passes the arguments to the game
    steam_appid: 292030
    args: ["--launcher-skip"]

unverified:                      # the honest gap list
  - path: game_files[0]
    why: "Only the combination was tested; the shipped value was never tried."
```

## Adding a recipe

You need Python, not Xcode. From this folder:

```bash
python3 -m venv .venv && ./.venv/bin/pip install pyyaml jsonschema
./.venv/bin/python tools/validate.py
```

Then push or open a pull request. CI runs the same script.

Write down what you measured, and mark what you did not. A recipe with an
honest `unverified` list is more useful than one that reads as finished and
is not — the format has `unverified` precisely so you do not have to choose
between silence and a guess.

## What will not be accepted

- Game files, cracks, DRM circumvention, anti-cheat bypasses, Steam emulators,
  or links to game-content hosts.
- Wine engine or D3DMetal binaries. Recipes say which engine and graphics stack
  a game needs; users obtain those themselves. Amphora verifies presence and
  version, and redistributes nothing.
- Personal data. Steam ID64s, real usernames in paths, and email addresses are
  rejected by the validator.
- Anything that works around an anti-cheat. A game whose anti-cheat refuses to
  load under Wine cannot be fixed by a recipe here, and making it load is not
  something this project will host.

These are checked automatically, so a pull request that trips one fails CI
rather than waiting on a reviewer to notice.

## Scope

Amphora does not fork, patch or ship Wine, does not bundle Apple's D3DMetal,
and does not write translation layers. CrossOver is a supported backend
alongside the free stacks, so a licensed user and a free-stack user can share
the same recipe.

## Status

Early. The schema is version 1 and is the thing to argue about now, while
changing it is still cheap. All three recipes here have empty `profiles`
because no frame rate has been measured yet.

The Witcher 3 recipe is the first one written from a setup that runs: a free
stack, Wine with DXVK, the game started through Steam. Writing it is what
added `whiskywine` as a backend, the `steam_app` launch target, and
`game_files` — three things the format needed because a real game needed them,
not because they sounded useful.

## License

MIT. See [LICENSE](../LICENSE). Recipe contributions are welcome under the same license.
