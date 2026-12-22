#!/usr/bin/env python3
"""CI verification gate for libtorrent_flutter 2.x (ABI-2) native binaries.

Inspects Android `.so`, iOS `.xcframework` / static `.a`, macOS `.dylib`, or
Linux `.so` binaries using `nm`, `readelf`, or `objdump` and verifies that all
required ABI-2 C exports are present.

Exit codes:
  0 - All required ABI-2 symbols are exported by every inspected binary.
  1 - One or more required ABI-2 symbols are missing.
  2 - Invalid arguments, missing path, or no symbol-inspection tool found.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Dict, List, Set, Tuple

REQUIRED_ABI2_SYMBOLS: Tuple[str, ...] = (
    "lt_save_resume_data",
    "lt_load_resume_data",
    "lt_add_magnet_resume",
    "lt_add_torrent_file_resume",
    "lt_get_file_progress",
    "lt_get_file_priorities",
    "lt_get_trackers",
    "lt_add_tracker",
    "lt_remove_tracker",
    "lt_force_reannounce",
    "lt_set_sequential_download",
    "lt_set_piece_deadline",
    "lt_set_super_seeding",
    "lt_create_torrent",
    "lt_set_proxy",
    "lt_load_ip_filter",
    "lt_get_peers",
)

SUPPORTED_EXTENSIONS = {".so", ".a", ".dylib", ".dll"}


def discover_binaries(target: Path) -> List[Path]:
    """Collect inspectable native library files under target."""
    if target.is_file():
        return [target]
    if not target.is_dir():
        return []

    found: List[Path] = []
    for root, _, files in os.walk(target):
        root_path = Path(root)
        for name in sorted(files):
            candidate = root_path / name
            if candidate.suffix.lower() in SUPPORTED_EXTENSIONS:
                found.append(candidate)
            elif name.startswith("liblibtorrent_flutter"):
                found.append(candidate)
    return found


def _run_cmd(cmd: List[str]) -> Tuple[int, str]:
    proc = subprocess.run(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=False,
    )
    return proc.returncode, proc.stdout


def extract_defined_symbols(binary: Path) -> Tuple[str, Set[str]]:
    """Extract exported/defined symbol names using the best available tool."""
    tools = [
        ("nm", ["-g", "--defined-only", str(binary)]),
        ("nm", ["-gU", str(binary)]),
        ("readelf", ["-Ws", str(binary)]),
        ("objdump", ["-T", str(binary)]),
    ]

    last_error = ""
    for tool_name, args in tools:
        tool_path = shutil.which(tool_name)
        if not tool_path:
            continue
        rc, out = _run_cmd([tool_path, *args])
        if rc != 0:
            last_error = f"{tool_name} exited {rc} on {binary}"
            continue
        symbols: Set[str] = set()
        for line in out.splitlines():
            line = line.strip()
            if not line:
                continue
            tokens = line.split()
            for tok in tokens:
                cleaned = tok.lstrip("_")
                if cleaned.startswith("lt_"):
                    # Strip version suffixes like lt_foo@@Base
                    cleaned = cleaned.split("@", 1)[0]
                    symbols.add(cleaned)
        return tool_name, symbols

    if not any(shutil.which(t) for t in ("nm", "readelf", "objdump")):
        raise RuntimeError(
            "No symbol inspection tool found (install binutils: nm, readelf, or objdump)."
        )
    raise RuntimeError(last_error or f"Failed to inspect symbols in {binary}")


def verify_binary(binary: Path) -> Dict[str, object]:
    tool_used, symbols = extract_defined_symbols(binary)
    present = [s for s in REQUIRED_ABI2_SYMBOLS if s in symbols]
    missing = [s for s in REQUIRED_ABI2_SYMBOLS if s not in symbols]
    return {
        "binary": str(binary),
        "tool": tool_used,
        "required_count": len(REQUIRED_ABI2_SYMBOLS),
        "present_count": len(present),
        "missing_count": len(missing),
        "present": present,
        "missing": missing,
        "ok": len(missing) == 0,
    }


def main(argv: List[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify that libtorrent_flutter native binaries export all required ABI-2 symbols."
    )
    parser.add_argument(
        "paths",
        nargs="*",
        help="Paths to .so, .a, .dylib, .dll files or directories (e.g., .xcframework, jniLibs).",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="Emit machine-readable JSON report.",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="Only print failures.",
    )
    parser.add_argument(
        "--list-symbols",
        action="store_true",
        help="Print the required ABI-2 symbol manifest and exit 0.",
    )
    args = parser.parse_args(argv)

    if args.list_symbols:
        if args.json:
            print(json.dumps({"required_abi2_symbols": list(REQUIRED_ABI2_SYMBOLS)}, indent=2))
        else:
            for sym in REQUIRED_ABI2_SYMBOLS:
                print(sym)
        return 0

    if not args.paths:
        parser.error("Provide at least one binary or directory path (or --list-symbols).")

    binaries: List[Path] = []
    for raw in args.paths:
        p = Path(raw)
        if not p.exists():
            print(f"ERROR: path not found: {p}", file=sys.stderr)
            return 2
        discovered = discover_binaries(p)
        if not discovered:
            print(f"ERROR: no native libraries found under: {p}", file=sys.stderr)
            return 2
        binaries.extend(discovered)

    results: List[Dict[str, object]] = []
    all_ok = True
    try:
        for b in binaries:
            res = verify_binary(b)
            results.append(res)
            if not res["ok"]:
                all_ok = False
    except RuntimeError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    if args.json:
        print(json.dumps({"ok": all_ok, "results": results}, indent=2))
    else:
        for res in results:
            if args.quiet and res["ok"]:
                continue
            status = "PASS" if res["ok"] else "FAIL"
            print(
                f"[{status}] {res['binary']} (via {res['tool']}): "
                f"{res['present_count']}/{res['required_count']} ABI-2 symbols present"
            )
            missing = res["missing"]
            if missing:
                print("  Missing:", ", ".join(missing))

    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
