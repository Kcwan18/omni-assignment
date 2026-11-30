#!/usr/bin/env python3
"""Work out WHICH (env, target) pairs a change touches, for CI to plan/apply.

  envs/<env>/<target>.tfvars     -> that one target
  envs/<env>/env.tfvars          -> every target of that env
  stacks/<stack>/**              -> every env's targets of that stack
  modules/<m>/**                 -> every stack using <m> (directly or via other modules)
  modules/registry, scripts/tf,
  stacks/_shared, policy/        -> everything

Output (JSON on stdout):
  {"matrix":    [{"env": "dev", "target": "network", "account_id": "222..."}, ...],   # PR plans, one job each
   "envs":      {"dev": {"account_id": "222...", "targets": ["network", ...]}, ...},  # applies, one job per env
   "env_names": ["dev", ...]}

Targets within an env are ordered network -> platform -> database -> ecr -> service/*,
which is the order they must be applied in.

Usage:
  changed-targets.py --base <git sha>     # diff base...HEAD
  changed-targets.py --all                # everything (nightly drift check)
"""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# internal first: it hosts ECR and the hub network the others depend on
ENV_ORDER = ["internal", "dev", "staging", "prod"]
STACK_ORDER = ["network", "platform", "database", "ecr", "service"]
EVERYTHING = ("modules/registry/", "scripts/tf", "stacks/_shared/", "policy/")


def account_ids() -> dict:
    text = (ROOT / "modules/registry/main.tf").read_text()
    return dict(re.findall(r'(\w+)\s*=\s*\{\s*account_id\s*=\s*"(\d+)"', text))


def all_targets() -> list:
    out = []
    for env_dir in (ROOT / "envs").iterdir():
        if not env_dir.is_dir():
            continue
        for f in env_dir.rglob("*.tfvars"):
            target = f.relative_to(env_dir).with_suffix("").as_posix()
            if target != "env":
                out.append((env_dir.name, target))
    return out


def module_sources(directory: Path) -> set:
    """Local module names referenced by .tf files in a directory."""
    names = set()
    for tf in directory.glob("*.tf"):
        for src in re.findall(r'source\s*=\s*"((?:\.\./)+[^"]+)"', tf.read_text()):
            names.add(Path(src).name)
    return names


def stacks_using_module(module: str) -> set:
    # Transitive closure: modules that (indirectly) include `module`.
    users = {module}
    changed = True
    while changed:
        changed = False
        for m in (ROOT / "modules").iterdir():
            if m.name not in users and module_sources(m) & users:
                users.add(m.name)
                changed = True
    return {s.name for s in (ROOT / "stacks").iterdir() if s.is_dir() and module_sources(s) & users}


def changed_files(base: str) -> list:
    out = subprocess.run(
        ["git", "diff", "--name-only", f"{base}...HEAD", "--", "."],
        cwd=ROOT, check=True, capture_output=True, text=True,
    ).stdout
    # Paths relative to this folder (it may sit inside a bigger repo)
    prefix = subprocess.run(
        ["git", "rev-parse", "--show-prefix"], cwd=ROOT, check=True, capture_output=True, text=True
    ).stdout.strip()
    return [line[len(prefix):] for line in out.splitlines() if line.startswith(prefix)]


def select(files: list, targets: list) -> set:
    chosen = set()
    for f in files:
        if f.startswith(EVERYTHING):
            return set(targets)
        parts = f.split("/")
        if parts[0] == "envs" and len(parts) >= 3:
            env = parts[1]
            target = "/".join(parts[2:]).removesuffix(".tfvars")
            chosen |= {t for t in targets if t[0] == env and (target == "env" or t[1] == target)}
        elif parts[0] == "stacks" and len(parts) >= 2:
            chosen |= {t for t in targets if t[1].split("/")[0] == parts[1]}
        elif parts[0] == "modules" and len(parts) >= 2:
            stacks = stacks_using_module(parts[1])
            chosen |= {t for t in targets if t[1].split("/")[0] in stacks}
    return chosen


def sort_key(t):
    env, target = t
    stack = target.split("/")[0]
    return (ENV_ORDER.index(env) if env in ENV_ORDER else 99,
            STACK_ORDER.index(stack) if stack in STACK_ORDER else 99,
            target)


def main() -> int:
    ap = argparse.ArgumentParser()
    group = ap.add_mutually_exclusive_group(required=True)
    group.add_argument("--base")
    group.add_argument("--all", action="store_true")
    args = ap.parse_args()

    targets = all_targets()
    chosen = set(targets) if args.all else select(changed_files(args.base), targets)
    ordered = sorted(chosen, key=sort_key)
    ids = account_ids()

    result = {
        "matrix": [{"env": e, "target": t, "account_id": ids[e]} for e, t in ordered],
        "envs": {
            e: {"account_id": ids[e], "targets": [t for e2, t in ordered if e2 == e]}
            for e in ENV_ORDER if any(o[0] == e for o in ordered)
        },
    }
    result["env_names"] = list(result["envs"])
    json.dump(result, sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())
