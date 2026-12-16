#!/usr/bin/env python3
"""Validate Amphora recipes: schema, lint rules, staleness.

The same checks run locally and in CI. Contributors need Python only -- no Xcode,
no Swift toolchain -- because the recipe repo has to stay open to people who will
never build the CLI.

Usage:
    tools/validate.py                 # every recipe under recipes/
    tools/validate.py recipes/x.yaml  # named files
    tools/validate.py --stale-days 90
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import pathlib
import re
import sys

import yaml
from jsonschema import Draft202012Validator

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCHEMA_PATH = ROOT / "schema" / "recipe.schema.json"

# --- Lint rules -----------------------------------------------------------------
#
# The schema says what shape a recipe has. These rules say what a recipe is not
# allowed to be, and they are the reason the repo can stay online: no game
# content, no DRM circumvention, no leaked personal data.

# Section 2 of the project plan: no cracks, no DRM circumvention, no anti-cheat
# bypass. Matched case-insensitively against the whole document text.
FORBIDDEN_TERMS = [
    r"\bcrack(ed|s)?\b",
    r"\bwarez\b",
    r"\brepack\b",
    r"\bkeygen\b",
    r"\bskidrow\b",
    r"\bcodex\b",
    r"\bfitgirl\b",
    r"\bdodi\b",
    r"\bempress\b",
    r"\bdenuvo[- ]?(bypass|removal|crack)\b",
    r"\bdrm[- ]?(free[- ]?patch|bypass|removal|strip)\b",
    r"\banti[- ]?cheat[- ]?(bypass|disable|defeat|patch)\b",
    r"\beac[- ]?bypass\b",
    r"\bbattleye[- ]?bypass\b",
    r"\bsteam[_ ]?emu\b",
    r"\bsteamless\b",
    r"\bgoldberg[- ]?emulator\b",
    r"\bcreamapi\b",
    r"\bsmartsteamemu\b",
    r"\bpirat(e|ed|ing|ebay)\b",
    r"\btorrent\b",
    r"\bnosteam\b",
    r"\bunlocker\b",
]

# Hosts that only ever serve game content or pirated material. An artifact URL
# pointing at any of these is rejected regardless of what the recipe claims.
FORBIDDEN_URL_HOSTS = [
    "1337x", "rutracker", "thepiratebay", "rarbg", "nyaa",
    "megaup", "gofile.io", "anonfiles", "pixeldrain", "mediafire",
    "mega.nz", "zippyshare", "krakenfiles", "buzzheavier",
]

# Data that must never leave a machine in a recipe. export must strip these and
# the lint is the backstop.
PRIVACY_PATTERNS = [
    (re.compile(r"\b7656119\d{10}\b"), "Steam ID64 (see export must never emit LastOwner)"),
    (re.compile(r"/Users/(?!<)[^/\s\"']+"), "absolute macOS home path with a real username"),
    (re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"), "email address"),
    # One or more separators of either kind: YAML hands us single backslashes,
    # but JSON-escaped and forward-slash spellings show up too.
    (re.compile(r"\bC:[\\/]+Users[\\/]+(?!(?:Public|Default|crossover)\b|<|\$)[^\\/\s\"']+", re.IGNORECASE),
     "Windows user profile path with a real username"),
    # Plain Wine names the prefix's user folder after the macOS account
    # (drive_c/users/<login>, verified 2026-09-14); CrossOver uses "crossover".
    (re.compile(r"drive_c[\\/]+users[\\/]+(?!(?:Public|Default|crossover)\b|<|\$)[^\\/\s\"']+", re.IGNORECASE),
     "Wine prefix user folder with a real username"),
]

# Variables a recipe may reference in paths. Anything else is a typo that would
# silently install a file into a literal '$FOO' directory.
KNOWN_VARS = {
    "GAME_DIR",     # the game's install directory inside the prefix
    "PREFIX",       # prefix / bottle root
    "DRIVE_C",      # $PREFIX/drive_c
    "BOTTLE",       # CrossOver bottle name
    "PROGRAM_FILES",
    "PROGRAM_FILES_X86",
    "PROGRAM_DATA",
    "APP_DATA",
    "TEMP",
}
VAR_RE = re.compile(r"\$(?:\{(\w+)\}|(\w+))")

# Stacks that expose no Direct3D 12 adapter, so a d3d12 game cannot use them.
# Verified from the DLLs CrossOver 26.3.0 ships (2026-09-14): lib/dxvk carries
# d3d9/d3d10/d3d11 only and there is no vkd3d-proton; lib/dxmt carries
# d3d10core/d3d11/dxgi. wined3d is deliberately absent: Wine ships its own
# vkd3d-based d3d12.dll, so ruling it out would be a guess.
NO_D3D12_STACKS = {"dxmt", "dxvk"}

# Backends the schema accepts but apply cannot honour today. Keeping them
# parseable while refusing them beats failing with a schema error on a recipe
# written against an older world.
UNIMPLEMENTABLE_BACKENDS = {
    "winecx": "Gcenx/winecx returned 404 on 2026-09-03 and the wine-crossover cask "
              "was removed; there is no download source, so apply must refuse it",
}


class Findings:
    def __init__(self) -> None:
        self.errors: list[str] = []
        self.warnings: list[str] = []

    def error(self, where: str, msg: str) -> None:
        self.errors.append(f"{where}: {msg}")

    def warn(self, where: str, msg: str) -> None:
        self.warnings.append(f"{where}: {msg}")


def walk_strings(node, path="$"):
    """Yield (dotted_path, string) for every string in the document."""
    if isinstance(node, dict):
        for k, v in node.items():
            yield from walk_strings(v, f"{path}.{k}")
    elif isinstance(node, list):
        for i, v in enumerate(node):
            yield from walk_strings(v, f"{path}[{i}]")
    elif isinstance(node, str):
        yield path, node


def resolve_path(doc, dotted: str):
    """Resolve 'prefix.must_stay_enabled[0]' against the document.

    Returns (found, value).
    """
    node = doc
    for part in re.findall(r"[^.\[\]]+|\[\d+\]", dotted):
        if part.startswith("["):
            idx = int(part[1:-1])
            if not isinstance(node, list) or idx >= len(node):
                return False, None
            node = node[idx]
        else:
            if not isinstance(node, dict) or part not in node:
                return False, None
            node = node[part]
    return True, node


def lint(doc, raw_text: str, path: pathlib.Path, f: Findings, stale_days: int) -> None:
    name = path.name
    lowered = raw_text.lower()

    for pattern in FORBIDDEN_TERMS:
        m = re.search(pattern, lowered)
        if m:
            f.error(name, f"forbidden term {m.group(0)!r} -- recipes never carry "
                          f"cracks, DRM circumvention or anti-cheat bypasses")

    # id must match filename, so a recipe is findable by the id people cite.
    rid = doc.get("id")
    if rid and name != f"{rid}.yaml":
        f.error(name, f"id {rid!r} requires the filename {rid}.yaml")

    # Artifact hygiene.
    for i, art in enumerate(doc.get("artifacts") or []):
        where = f"{name}: artifacts[{i}]"
        url = (art.get("url") or "").lower()
        for host in FORBIDDEN_URL_HOSTS:
            if host in url:
                f.error(where, f"url points at {host}, a game-content host")
        if not art.get("license"):
            f.warn(where, "no license field -- redistribution questions cannot be "
                          "answered without downloading the file")
        if art.get("install_to") and not art.get("backup_original_as"):
            dest = art["install_to"]
            if dest.lower().endswith((".dll", ".exe", ".ini", ".cfg")):
                f.warn(where, f"overwrites {dest.rsplit('/', 1)[-1]} with no "
                              f"backup_original_as -- uninstall will not be reversible")

    # Backends the schema tolerates but apply cannot honour.
    backend = ((doc.get("requires") or {}).get("engine") or {}).get("backend")
    if backend in UNIMPLEMENTABLE_BACKENDS:
        f.error(f"{name}: requires.engine.backend",
                f"{backend!r} cannot be applied -- {UNIMPLEMENTABLE_BACKENDS[backend]}")

    # A d3d12-only game on a stack with no D3D12 adapter is the Anno 117 failure
    # mode, and it is checkable statically.
    gfx = (doc.get("requires") or {}).get("graphics") or {}
    stacks = gfx.get("stack")
    stacks = stacks if isinstance(stacks, list) else ([stacks] if stacks else [])
    if gfx.get("d3d_feature_level") in {"d3d12", "d3d12-only"}:
        for st in stacks:
            if st in NO_D3D12_STACKS:
                f.error(f"{name}: requires.graphics.stack",
                        f"{st} exposes no D3D12 adapter, so it cannot run a d3d12 game")

    # An FPS number that does not name its stack is unattributable once a recipe
    # lists more than one.
    for i, prof in enumerate(doc.get("profiles") or []):
        st = prof.get("graphics_stack")
        if len(stacks) > 1 and not st:
            f.error(f"{name}: profiles[{i}]",
                    f"recipe lists {len(stacks)} graphics stacks, so this profile "
                    f"must name the one it was measured with")
        elif st and st not in stacks:
            f.error(f"{name}: profiles[{i}].graphics_stack",
                    f"{st!r} is not among requires.graphics.stack ({', '.join(stacks)})")

    # must_stay_enabled entries are counter-intuitive instructions; each needs a
    # citation or the next contributor will delete it.
    if (doc.get("prefix") or {}).get("must_stay_enabled"):
        claims = " ".join((s.get("claim") or "") for s in doc.get("sources") or [])
        unverified = " ".join(u.get("path", "") for u in doc.get("unverified") or [])
        for dll in doc["prefix"]["must_stay_enabled"]:
            if dll.lower() not in claims.lower() and "must_stay_enabled" not in unverified:
                f.warn(f"{name}: prefix.must_stay_enabled",
                       f"{dll!r} has no matching sources[] claim and is not listed in "
                       f"unverified[] -- an unexplained entry gets removed by someone later")

    # Game-file edits are the one thing a recipe may change inside a game's own
    # files, so the rules around them are tight.
    for i, edit in enumerate(doc.get("game_files") or []):
        where = f"{name}: game_files[{i}]"
        p = edit.get("path", "")
        if ".." in p:
            f.error(where, f"path {p!r} walks out of the directory it names")
        if not p.startswith(("$GAME_DIR", "$APP_DATA")):
            f.error(where, f"path {p!r} is not one of the game's own files -- v1 allows "
                           f"$GAME_DIR and $APP_DATA only")
        if edit.get("from") == edit.get("to"):
            f.error(where, "from and to are the same value, so the edit does nothing")
        if not edit.get("backup_as"):
            f.warn(where, "no backup_as -- the edit cannot be undone from the recipe")

    # A steam_app target and the game's store entries have to name the same appid.
    target = (doc.get("launch") or {}).get("target") or {}
    if target.get("kind") == "steam_app":
        appids = {s.get("steam_appid") for s in (doc.get("game") or {}).get("stores") or []}
        if target.get("steam_appid") not in appids:
            known = ", ".join(str(a) for a in sorted(a for a in appids if a)) or "none"
            f.error(f"{name}: launch.target.steam_appid",
                    f"{target.get('steam_appid')} is not among the game's Steam entries ({known})")

    # Unknown variables in paths.
    for dotted, value in walk_strings(doc):
        for m in VAR_RE.finditer(value):
            var = m.group(1) or m.group(2)
            if var not in KNOWN_VARS:
                f.error(f"{name}: {dotted}",
                        f"unknown variable ${var} (known: {', '.join(sorted(KNOWN_VARS))})")

    # Privacy leaks.
    for dotted, value in walk_strings(doc):
        for pattern, what in PRIVACY_PATTERNS:
            if pattern.search(value):
                f.error(f"{name}: {dotted}", f"looks like a {what}")

    # unverified[] paths must actually exist, or they are stale bookkeeping.
    for i, u in enumerate(doc.get("unverified") or []):
        found, _ = resolve_path(doc, u["path"])
        if not found:
            f.error(f"{name}: unverified[{i}]",
                    f"path {u['path']!r} does not resolve -- the claim it tracked is gone")

    # Staleness. Compatibility data rots; this is the whole reason verified_on
    # is mandatory.
    today = dt.date.today()
    for i, prof in enumerate(doc.get("profiles") or []):
        where = f"{name}: profiles[{i}]"
        try:
            when = dt.date.fromisoformat(prof["verified_on"])
        except (KeyError, ValueError):
            f.error(where, "verified_on is not a valid ISO date")
            continue
        if when > today:
            f.error(where, f"verified_on {when} is in the future")
        elif (today - when).days > stale_days:
            f.warn(where, f"verified_on {when} is {(today - when).days} days old "
                          f"(threshold {stale_days}) -- needs re-measuring")

    for i, src in enumerate(doc.get("sources") or []):
        try:
            when = dt.date.fromisoformat(src["accessed_on"])
        except (KeyError, ValueError):
            f.error(f"{name}: sources[{i}]", "accessed_on is not a valid ISO date")
            continue
        if when > today:
            f.error(f"{name}: sources[{i}]", f"accessed_on {when} is in the future")

    if doc.get("unverified"):
        f.warn(name, f"{len(doc['unverified'])} unverified claim(s) -- not ready to "
                     f"be marked stable")


def _display(path: pathlib.Path) -> str:
    """Path relative to the repo root when it lives inside it, else as given."""
    try:
        return str(path.resolve().relative_to(ROOT))
    except ValueError:
        return str(path)


def validate_file(path: pathlib.Path, validator, stale_days: int) -> Findings:
    f = Findings()
    raw = path.read_text(encoding="utf-8")
    try:
        doc = yaml.safe_load(raw)
    except yaml.YAMLError as exc:
        f.error(path.name, f"not parseable as YAML: {exc}")
        return f
    if not isinstance(doc, dict):
        f.error(path.name, "top level must be a mapping")
        return f

    for err in sorted(validator.iter_errors(doc), key=lambda e: list(e.path)):
        loc = "$" + "".join(
            f"[{p}]" if isinstance(p, int) else f".{p}" for p in err.path
        )
        f.error(f"{path.name}: {loc}", err.message)

    lint(doc, raw, path, f, stale_days)
    return f


def main() -> int:
    ap = argparse.ArgumentParser(description="Validate Amphora recipes.")
    ap.add_argument("files", nargs="*", type=pathlib.Path)
    ap.add_argument("--stale-days", type=int, default=180,
                    help="warn when a profile's verified_on is older than this")
    ap.add_argument("--strict", action="store_true",
                    help="treat warnings as failures")
    args = ap.parse_args()

    schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
    Draft202012Validator.check_schema(schema)
    validator = Draft202012Validator(schema)

    files = args.files or sorted((ROOT / "recipes").glob("*.yaml"))
    if not files:
        print("no recipes found under recipes/ -- nothing to validate")
        return 0

    total_err = total_warn = 0
    for path in files:
        f = validate_file(path, validator, args.stale_days)
        total_err += len(f.errors)
        total_warn += len(f.warnings)
        mark = "FAIL" if f.errors else ("WARN" if f.warnings else "ok")
        print(f"[{mark}] {_display(path)}")
        for e in f.errors:
            print(f"    error   {e}")
        for w in f.warnings:
            print(f"    warning {w}")

    print(f"\n{len(files)} recipe(s): {total_err} error(s), {total_warn} warning(s)")
    if total_err:
        return 1
    return 1 if (args.strict and total_warn) else 0


if __name__ == "__main__":
    sys.exit(main())
