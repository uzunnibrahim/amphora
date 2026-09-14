# Test fixtures

Real files captured from a CrossOver 26.3.0 install on macOS 26.6.2 (Apple M4 Pro),
2026-09-03, then sanitized. They exist so parsers are written against what these
formats *actually* look like, not against what we remember.

| File | Origin | Sanitization |
| --- | --- | --- |
| `steam/appmanifest_292030.acf` | Steam bottle, The Witcher 3 (partially downloaded) | `LastOwner` SteamID64 replaced with `76561198000000000` |
| `steam/libraryfolders.vdf` | Steam bottle | none needed |
| `epic/944DFE1E….item` | Epic bottle, Red Dead Redemption 2 | none needed |
| `epic/627DCD87….item` | Epic bottle, Tomb Raider GOTY | none needed |
| `registry/cx26.3-user-excerpt.reg` | `user.reg`, selected sections | usernames → `testuser` |
| `registry/cx26.3-default-dlloverrides.reg` | `user.reg`, full default `DllOverrides` of a fresh CrossOver 26.3 bottle | none needed |
| `crossover/cxbottle-excerpt.conf` | `cxbottle.conf` of the Steam bottle: header comments, `[Bottle]` Version/Template/WineArch, `[EnvironmentVariables]` (captured 2026-09-14) | every other key dropped; no personal data in what remains |

The `DllOverrides` file doubles as the **export baseline**: anything in it is
CrossOver's default and must not appear in an exported recipe.
