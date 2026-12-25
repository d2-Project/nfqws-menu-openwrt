#!/usr/bin/env python3
"""Sync or verify MODULES_SUMS, MODULES_BUILD, SHA256SUMS, JSON manifests, and hosts."""
import argparse
import glob
import hashlib
import json
import os
import re
import sys

BIN_EXT = {
    ".bin",
    ".ipk",
    ".apk",
    ".gz",
    ".tar",
    ".xz",
    ".png",
    ".jpg",
    ".jpeg",
    ".ico",
    ".zip",
}
EXCLUDED_DIRS = {".git", ".workbuddy-ai", ".zcode"}
EXCLUDED_ANY_DIRS = {"__pycache__"}
EXCLUDED_ROOT_FILES = {"SHA256SUMS", "strategies/blobs/SHA256SUMS"}


def sha256_path(path: str) -> str:
    with open(path, "rb") as fh:
        raw = fh.read()
    if os.path.splitext(path)[1].lower() not in BIN_EXT:
        raw = raw.replace(b"\r\n", b"\n")
    return hashlib.sha256(raw).hexdigest()


def compute_modules_manifest() -> tuple[str, str]:
    entries = []
    for path in glob.glob("modules/*.sh"):
        if not os.path.isfile(path):
            continue
        name = os.path.splitext(os.path.basename(path))[0]
        entries.append(f"{name} {sha256_path(path)}")
    entries.sort()
    sums_str = "\n".join(entries) + "\n"
    build_str = hashlib.sha256(sums_str.encode("utf-8")).hexdigest()[:16]
    return build_str, sums_str


def sync_nfqws_menu_manifest(check_only: bool) -> list[str]:
    errors: list[str] = []
    build_str, sums_str = compute_modules_manifest()
    with open("nfqws-menu.sh", "r", encoding="utf-8", newline="") as fh:
        text = fh.read()
    text_lf = text.replace("\r\n", "\n")
    text2, n1 = re.subn(
        r'^MODULES_BUILD="[^"]*"',
        f'MODULES_BUILD="{build_str}"',
        text_lf,
        count=1,
        flags=re.M,
    )
    text2, n2 = re.subn(
        r'^MODULES_SUMS="\n[\s\S]*?\n"',
        f'MODULES_SUMS="\n{sums_str}"',
        text2,
        count=1,
        flags=re.M,
    )
    if n1 != 1 or n2 != 1:
        return [f"nfqws-menu.sh: missing MODULES_BUILD/MODULES_SUMS markers ({n1}, {n2})"]
    if text2 != text_lf:
        if check_only:
            errors.append(f"nfqws-menu.sh: MODULES_SUMS/MODULES_BUILD out of sync (expected {build_str})")
        else:
            with open("nfqws-menu.sh", "w", encoding="utf-8", newline="\n") as fh:
                fh.write(text2)
            print(f"Updated MODULES_BUILD={build_str}")
    else:
        print(f"MODULES_SUMS OK (build={build_str})")
    return errors


def build_blobs_sums() -> str:
    bins = sorted(glob.glob("strategies/blobs/*.bin"), key=os.path.basename)
    lines = [f"{sha256_path(p)}  {os.path.basename(p)}" for p in bins]
    return ("\n".join(lines) + "\n") if lines else ""


def build_root_sums() -> str:
    rel_paths: list[str] = []
    for dirpath, dirnames, filenames in os.walk("."):
        rel_dir = os.path.relpath(dirpath, ".").replace("\\", "/")
        if rel_dir == ".":
            rel_dir = ""
        if rel_dir == "":
            dirnames[:] = [d for d in dirnames if d not in EXCLUDED_DIRS and d not in EXCLUDED_ANY_DIRS]
        else:
            dirnames[:] = [d for d in dirnames if d not in EXCLUDED_ANY_DIRS]
        for fn in filenames:
            if fn.endswith(".pyc"):
                continue
            rel = f"{rel_dir}/{fn}" if rel_dir else fn
            if rel in EXCLUDED_ROOT_FILES:
                continue
            rel_paths.append(rel)
    rel_paths.sort(key=lambda s: s.encode("utf-8"))
    return "\n".join(f"{sha256_path(p)}  {p}" for p in rel_paths) + "\n"


def sync_text_file(path: str, expected: str, check_only: bool, label: str) -> list[str]:
    current = ""
    if os.path.isfile(path):
        with open(path, "r", encoding="utf-8", newline="") as fh:
            current = fh.read().replace("\r\n", "\n")
    if current != expected:
        if check_only:
            return [f"{path}: out of sync"]
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(expected)
        print(f"Updated {label}: {len(expected.splitlines())} entries")
    else:
        print(f"{label} OK: {len(expected.splitlines())} entries")
    return []


def validate_verification_and_hosts() -> list[str]:
    errors: list[str] = []
    conf_names = sorted(os.path.basename(p) for p in glob.glob("strategies/nfqws2/*.conf"))

    pm_path = "strategies/verification/profile-map.json"
    res_path = "strategies/verification/results.json"
    try:
        with open(pm_path, encoding="utf-8") as fh:
            pm = json.load(fh)
        pm_names = sorted(item["config"] for item in pm)
        if pm_names != conf_names:
            errors.append(f"{pm_path}: config mismatch ({len(pm_names)} vs {len(conf_names)} .conf)")
        else:
            print(f"{pm_path} OK ({len(pm_names)} configs)")
    except Exception as exc:
        errors.append(f"{pm_path}: {exc}")

    try:
        with open(res_path, encoding="utf-8") as fh:
            res = json.load(fh)
        res_names = sorted(item["config"] for item in res.get("configs", []))
        if res.get("total_configs") != len(conf_names) or res_names != conf_names:
            errors.append(
                f"{res_path}: mismatch (total_configs={res.get('total_configs')}, "
                f"entries={len(res_names)}, confs={len(conf_names)})"
            )
        else:
            print(f"{res_path} OK ({len(res_names)} configs)")
    except Exception as exc:
        errors.append(f"{res_path}: {exc}")

    seen_hosts: set[tuple[str, str]] = set()
    ip_re = re.compile(r"^[0-9a-fA-F.:]+$")
    with open("hosts", encoding="utf-8") as fh:
        for lineno, raw in enumerate(fh, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            if len(parts) < 2 or not ip_re.match(parts[0]) or "." not in parts[1]:
                errors.append(f"hosts:{lineno}: malformed entry: {line}")
                continue
            pair = (parts[0], parts[1])
            if pair in seen_hosts:
                errors.append(f"hosts:{lineno}: duplicate entry: {pair[0]} {pair[1]}")
            seen_hosts.add(pair)
    if not any(e.startswith("hosts:") for e in errors):
        print(f"hosts OK ({len(seen_hosts)} unique entries)")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify without writing files")
    parser.add_argument("--skip-validate", action="store_true", help="Skip JSON/hosts checks")
    args = parser.parse_args()

    errors: list[str] = []
    if not args.skip_validate:
        errors.extend(validate_verification_and_hosts())
    errors.extend(sync_nfqws_menu_manifest(args.check))
    errors.extend(sync_text_file("SHA256SUMS", build_root_sums(), args.check, "Root SHA256SUMS"))
    errors.extend(
        sync_text_file(
            "strategies/blobs/SHA256SUMS",
            build_blobs_sums(),
            args.check,
            "Blobs SHA256SUMS",
        )
    )
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
