# amphora-recipes

Community recipes for running Windows games on Apple Silicon Macs.

A recipe is a YAML file that declares the full configuration one game needs —
engine backend, graphics stack, DLL overrides, registry keys, interoperability
shims, launch order, and measured settings per Apple chip. Amphora applies it;
this repo is where the knowledge lives.

- Format: [`docs/schema-v1.md`](docs/schema-v1.md)
- Machine-readable schema: [`schema/recipe.schema.json`](schema/recipe.schema.json)
- Recipes: [`recipes/`](recipes/)

## Contributing a recipe

You need Python, not Xcode.

```bash
python3 -m venv .venv && ./.venv/bin/pip install pyyaml jsonschema
./.venv/bin/python tools/validate.py
```

Then open a pull request. CI runs the same script.

Write down what you measured, and mark what you did not. A recipe with an
honest `unverified` list is more useful than one that reads as finished and
is not — the format has `unverified` precisely so you do not have to choose
between silence and a guess.

## What this repo will not accept

- Game files, cracks, DRM circumvention, anti-cheat bypasses, Steam emulators,
  or links to game-content hosts.
- Wine engine or D3DMetal binaries. Recipes say which engine and graphics stack
  a game needs; users obtain those themselves. Amphora verifies presence and
  version, and redistributes nothing.
- Personal data. Steam ID64s, real usernames in paths, and email addresses are
  rejected by the validator.
- Anything that works around an anti-cheat. A game whose anti-cheat refuses to
  load under Wine cannot be fixed by a recipe here, and making it load is not
  something this repo will host.

These are checked automatically, so a pull request that trips one fails CI
rather than waiting on a reviewer to notice.

## Scope

Amphora does not fork, patch or ship Wine, does not bundle Apple's D3DMetal,
and does not write translation layers. CrossOver is a supported backend
alongside the free stacks, so a licensed user and a free-stack user can share
the same recipe.

## Status

Early. The schema is version 1 and is the thing to argue about now, while
changing it is still cheap. All three recipes in the repo have empty `profiles`
because no frame rate has been measured yet.

The Witcher 3 recipe is the first one written from a setup that runs: a free
stack, Wine with DXVK, the game started through Steam. Writing it is what
added `whiskywine` as a backend, the `steam_app` launch target, and
`game_files` — three things the format needed because a real game needed them,
not because they sounded useful.

## License

MIT. See [LICENSE](LICENSE).
