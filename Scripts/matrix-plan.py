#!/usr/bin/env python3
"""Deterministic pairwise matrix generator & validator for Reader (spec §§5.1, 10).

Generates and checks `testdata/matrix.json`, keeping top-level `tier` + `cells`
compatible with `Packages/ReaderE2E`'s `MatrixConfig` Swift decoder while also
recording full pairwise coverage for Mac, Android, and iOS/iPadOS plus the PR
tier (Mac mini x all formats x all storage modes).

Usage:
  Scripts/matrix-plan.py --generate [--output testdata/matrix.json]
  Scripts/matrix-plan.py --check    [--output testdata/matrix.json]
  Scripts/matrix-plan.py --summary  [--output testdata/matrix.json]
"""

from __future__ import annotations

import argparse
import itertools
import json
import pathlib
import sys
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_OUTPUT = ROOT / "testdata" / "matrix.json"

# Dimensions defined by spec §§5.1, 5.2, and 10.
DIMENSIONS: dict[str, dict[str, list[Any]]] = {
    "mac": {
        "os": ["macOS-15", "macOS-26"],
        "machine": ["mac-mini", "m1-8gb"],
        "displayScale": ["retina", "non-retina"],
        "appearance": ["light", "dark"],
        "reduceMotion": [False, True],
        "format": ["pdf", "epub", "markdown", "reader"],
        "storage": ["sidecar", "fallback", "vault"],
    },
    "android": {
        "apiLevel": ["api-oldest", "api-newest"],
        "formFactor": ["phone", "tablet"],
        "memoryClass": ["standard", "low-4gb"],
        "format": ["pdf", "epub"],
    },
    "ios": {
        "osVersion": ["ios-oldest", "ios-newest"],
        "formFactor": ["iphone", "ipad"],
        "format": ["pdf", "epub"],
    },
}

PR_MAC_DIMENSIONS: dict[str, list[Any]] = {
    "os": ["macOS-current"],
    "machine": ["mac-mini"],
    "displayScale": ["retina"],
    "appearance": ["light"],
    "reduceMotion": [False],
    "format": ["pdf", "epub", "markdown", "reader"],
    "storage": ["sidecar", "fallback", "vault"],
}


def all_pairs(dims: dict[str, list[Any]]) -> set[tuple[str, Any, str, Any]]:
    """Return every unordered 2-way combination across distinct dimensions."""
    keys = list(dims.keys())
    pairs: set[tuple[str, Any, str, Any]] = set()
    for i in range(len(keys)):
        for j in range(i + 1, len(keys)):
            k1, k2 = keys[i], keys[j]
            for v1 in dims[k1]:
                for v2 in dims[k2]:
                    pairs.add((k1, v1, k2, v2))
    return pairs


def pairs_in_row(keys: list[str], row: dict[str, Any]) -> set[tuple[str, Any, str, Any]]:
    covered: set[tuple[str, Any, str, Any]] = set()
    for i in range(len(keys)):
        for j in range(i + 1, len(keys)):
            k1, k2 = keys[i], keys[j]
            if k1 in row and k2 in row:
                covered.add((k1, row[k1], k2, row[k2]))
    return covered


def generate_pairwise(dims: dict[str, list[Any]]) -> list[dict[str, Any]]:
    """Deterministic greedy IPOG-style pairwise covering array generator.

    Orders dimensions by descending cardinality so the initial Cartesian product
    of the two largest dimensions seeds a near-minimal covering array, then
    horizontally extends each remaining dimension and vertically adds rows for
    any uncovered pairs.
    """
    ordered_keys = sorted(dims.keys(), key=lambda k: (-len(dims[k]), k))
    if len(ordered_keys) == 0:
        return []
    if len(ordered_keys) == 1:
        k0 = ordered_keys[0]
        return [{k0: v} for v in dims[k0]]

    k0, k1 = ordered_keys[0], ordered_keys[1]
    rows: list[dict[str, Any]] = [
        {k0: v0, k1: v1} for v0 in dims[k0] for v1 in dims[k1]
    ]

    placed = [k0, k1]
    for new_key in ordered_keys[2:]:
        new_vals = dims[new_key]
        uncovered: set[tuple[str, Any, str, Any]] = set()
        for prev in placed:
            for pv in dims[prev]:
                for nv in new_vals:
                    uncovered.add((prev, pv, new_key, nv))

        # Horizontal growth: assign a value of new_key to each existing row.
        for row in rows:
            best_val = new_vals[0]
            best_gain = -1
            for nv in new_vals:
                gain = sum(1 for prev in placed if (prev, row[prev], new_key, nv) in uncovered)
                if gain > best_gain:
                    best_gain = gain
                    best_val = nv
            row[new_key] = best_val
            for prev in placed:
                uncovered.discard((prev, row[prev], new_key, best_val))

        # Vertical growth: add compact rows for any remaining uncovered pairs.
        while uncovered:
            # Pick the uncovered pair deterministically (lexicographically smallest).
            target_prev, target_pv, _, target_nv = sorted(
                uncovered, key=lambda item: (item[0], str(item[1]), item[2], str(item[3]))
            )[0]
            new_row: dict[str, Any] = {target_prev: target_pv, new_key: target_nv}
            for other in placed:
                if other in new_row:
                    continue
                best_ov = dims[other][0]
                best_gain = -1
                for ov in dims[other]:
                    gain = 1 if (other, ov, new_key, target_nv) in uncovered else 0
                    if gain > best_gain:
                        best_gain = gain
                        best_ov = ov
                new_row[other] = best_ov
            rows.append(new_row)
            for prev in placed:
                uncovered.discard((prev, new_row[prev], new_key, new_row[new_key]))

        placed.append(new_key)

    # Restore canonical key order matching DIMENSIONS[platform].
    canonical_keys = list(dims.keys())
    return [{k: row[k] for k in canonical_keys} for row in rows]


def build_matrix() -> dict[str, Any]:
    mac_full_rows = generate_pairwise(DIMENSIONS["mac"])
    android_full_rows = generate_pairwise(DIMENSIONS["android"])
    ios_full_rows = generate_pairwise(DIMENSIONS["ios"])

    mac_full_cells = [
        {"id": f"mac-{idx:02d}", "platform": "mac", **row}
        for idx, row in enumerate(mac_full_rows, start=1)
    ]
    android_full_cells = [
        {"id": f"android-{idx:02d}", "platform": "android", **row}
        for idx, row in enumerate(android_full_rows, start=1)
    ]
    ios_full_cells = [
        {"id": f"ios-{idx:02d}", "platform": "ios", **row}
        for idx, row in enumerate(ios_full_rows, start=1)
    ]

    mac_pr_cells = [
        {
            "id": f"pr-mac-{idx:02d}",
            "platform": "mac",
            "os": "macOS-current",
            "machine": "mac-mini",
            "displayScale": "retina",
            "appearance": "light",
            "reduceMotion": False,
            "format": fmt,
            "storage": storage,
        }
        for idx, (fmt, storage) in enumerate(
            itertools.product(PR_MAC_DIMENSIONS["format"], PR_MAC_DIMENSIONS["storage"]),
            start=1,
        )
    ]

    summary = {
        "pr": {
            "macCells": len(mac_pr_cells),
            "formatStoragePairs": len(PR_MAC_DIMENSIONS["format"]) * len(PR_MAC_DIMENSIONS["storage"]),
        },
        "full": {
            "mac": {
                "cells": len(mac_full_cells),
                "cartesian": math_prod(len(v) for v in DIMENSIONS["mac"].values()),
                "totalPairs": len(all_pairs(DIMENSIONS["mac"])),
            },
            "android": {
                "cells": len(android_full_cells),
                "cartesian": math_prod(len(v) for v in DIMENSIONS["android"].values()),
                "totalPairs": len(all_pairs(DIMENSIONS["android"])),
            },
            "ios": {
                "cells": len(ios_full_cells),
                "cartesian": math_prod(len(v) for v in DIMENSIONS["ios"].values()),
                "totalPairs": len(all_pairs(DIMENSIONS["ios"])),
            },
        },
    }

    return {
        "schemaVersion": 1,
        "tier": "full",
        "outOfScope": ["web"],
        "dimensions": DIMENSIONS,
        # Top-level `cells` holds Mac full pairwise cells for Packages/ReaderE2E MatrixConfig.load().
        "cells": mac_full_cells,
        "tiers": {
            "pr": {
                "mac": mac_pr_cells,
            },
            "full": {
                "mac": mac_full_cells,
                "android": android_full_cells,
                "ios": ios_full_cells,
            },
        },
        "summary": summary,
    }


def math_prod(values: Any) -> int:
    total = 1
    for v in values:
        total *= v
    return total


def verify_pairwise(platform: str, dims: dict[str, list[Any]], cells: list[dict[str, Any]]) -> list[str]:
    errors: list[str] = []
    keys = list(dims.keys())
    expected_pairs = all_pairs(dims)
    covered_pairs: set[tuple[str, Any, str, Any]] = set()
    seen_ids: set[str] = set()

    for cell in cells:
        cid = cell.get("id")
        if not isinstance(cid, str) or not cid:
            errors.append(f"{platform}: cell missing non-empty id")
        elif cid in seen_ids:
            errors.append(f"{platform}: duplicate cell id '{cid}'")
        else:
            seen_ids.add(cid)
        for key, allowed in dims.items():
            if key not in cell:
                errors.append(f"{platform}/{cid}: missing dimension '{key}'")
            elif cell[key] not in allowed:
                errors.append(f"{platform}/{cid}: invalid value {cell[key]!r} for '{key}' (allowed: {allowed})")
        covered_pairs |= pairs_in_row(keys, cell)

    missing = expected_pairs - covered_pairs
    if missing:
        sample = sorted(missing, key=lambda x: (x[0], str(x[1]), x[2], str(x[3])))[:5]
        errors.append(f"{platform}: {len(missing)} uncovered pair(s), e.g. {sample}")
    return errors


def check_matrix(path: pathlib.Path) -> int:
    if not path.is_file():
        print(f"FAIL: matrix file missing at {path} (run Scripts/matrix-plan.py --generate)", file=sys.stderr)
        return 1
    try:
        actual_text = path.read_text(encoding="utf-8")
        data = json.loads(actual_text)
    except Exception as exc:
        print(f"FAIL: could not parse {path}: {exc}", file=sys.stderr)
        return 1

    errors: list[str] = []
    if data.get("outOfScope") != ["web"]:
        errors.append("outOfScope must be ['web'] per spec §14 Q2")

    tiers = data.get("tiers", {})
    pr_mac = tiers.get("pr", {}).get("mac", [])
    full = tiers.get("full", {})

    # Verify PR tier covers every (format, storage) pair on Mac mini.
    errors.extend(verify_pairwise("pr.mac", PR_MAC_DIMENSIONS, pr_mac))

    # Verify full tier covers every pair across Mac, Android, and iOS.
    for platform, dims in DIMENSIONS.items():
        cells = full.get(platform, [])
        errors.extend(verify_pairwise(f"full.{platform}", dims, cells))

    # Verify top-level cells match full.mac (ReaderE2E MatrixConfig compatibility).
    if data.get("cells") != full.get("mac"):
        errors.append("top-level 'cells' must match 'tiers.full.mac' for ReaderE2E compatibility")

    # Verify deterministic match against generator output.
    expected_text = json.dumps(build_matrix(), indent=2) + "\n"
    if actual_text != expected_text:
        errors.append(f"{path} is out of date with Scripts/matrix-plan.py --generate")

    if errors:
        print("FAIL: pairwise matrix check failed:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    mac_n = len(full["mac"])
    and_n = len(full["android"])
    ios_n = len(full["ios"])
    pr_n = len(pr_mac)
    print(
        f"PASS: matrix coverage verified (PR={pr_n} mac cells; "
        f"Full pairwise: mac={mac_n} [{len(all_pairs(DIMENSIONS['mac']))} pairs], "
        f"android={and_n} [{len(all_pairs(DIMENSIONS['android']))} pairs], "
        f"ios={ios_n} [{len(all_pairs(DIMENSIONS['ios']))} pairs]; web=out-of-scope)"
    )
    return 0


def print_summary(path: pathlib.Path) -> int:
    data = json.loads(path.read_text(encoding="utf-8"))
    summary = data["summary"]
    print(f"Matrix summary ({path.relative_to(ROOT) if path.is_relative_to(ROOT) else path}):")
    print(f"  PR tier   : {summary['pr']['macCells']} Mac mini cells ({summary['pr']['formatStoragePairs']} format x storage pairs)")
    for plat in ("mac", "android", "ios"):
        s = summary["full"][plat]
        print(f"  Full {plat:<7}: {s['cells']:2d} cells covering all {s['totalPairs']:2d} pairs (vs {s['cartesian']} full Cartesian)")
    print(f"  Out-of-scope: {', '.join(data.get('outOfScope', []))}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Reader pairwise matrix generator and validator")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--generate", action="store_true", help="Write deterministic matrix.json")
    mode.add_argument("--check", action="store_true", help="Validate matrix.json pairwise coverage and determinism")
    mode.add_argument("--summary", action="store_true", help="Print human-readable matrix coverage summary")
    parser.add_argument("--output", type=pathlib.Path, default=DEFAULT_OUTPUT, help="Path to matrix.json")
    args = parser.parse_args()

    if args.generate:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        payload = json.dumps(build_matrix(), indent=2) + "\n"
        args.output.write_text(payload, encoding="utf-8")
        print(f"Wrote {args.output}")
        return check_matrix(args.output)
    if args.check:
        return check_matrix(args.output)
    return print_summary(args.output)


if __name__ == "__main__":
    raise SystemExit(main())
