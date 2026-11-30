#!/usr/bin/env python3
"""Build a Rojo-compatible .rbxmx (Roblox model XML) from the src/ tree.

Hierarchy produced:
  Folder "ExpAnimatorStudio"
    └── Script "MainPlugin"
        └── Folder items for each src/ subfolder, with their module/script children.

Class mapping:
  *.server.luau  -> Script
  *.client.luau  -> LocalScript
  *.luau         -> ModuleScript

Output: dist/ExpAnimatorStudio.rbxmx (deterministic, sorted ordering).
"""

import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from xml.sax.saxutils import escape

REPO_ROOT = Path(__file__).resolve().parent.parent
SRC_DIR = REPO_ROOT / "src"
OUT_PATH = REPO_ROOT / "dist" / "ExpAnimatorStudio.rbxmx"

EXCLUDED_DIRS = {"scripts", "dist", ".git"}


def classify(file_path: Path) -> str:
    name = file_path.name
    if name.endswith(".server.luau"):
        return "Script"
    if name.endswith(".client.luau"):
        return "LocalScript"
    return "ModuleScript"


def instance_name(file_path: Path) -> str:
    """Strip .luau / .server.luau / .client.luau suffixes."""
    name = file_path.name
    for suffix in (".server.luau", ".client.luau", ".luau"):
        if name.endswith(suffix):
            return name[: -len(suffix)]
    return name


def add_properties(item: ET.Element, name: str, source: str | None) -> None:
    props = ET.SubElement(item, "Properties")
    ET.SubElement(props, "string", {"name": "Name"}).text = name
    if source is not None:
        ps = ET.SubElement(props, "ProtectedString", {"name": "Source"})
        # Keep raw text (including CDATA-like content) escaped for XML safety.
        ps.text = source


def build_item_for_path(path: Path) -> ET.Element:
    """Recursively build an <Item> element for a file or directory."""
    if path.is_dir():
        item = ET.Element("Item", {"class": "Folder"})
        add_properties(item, path.name, None)
        for child in sorted(path.iterdir(), key=lambda p: p.name):
            if child.name in EXCLUDED_DIRS and child.is_dir():
                continue
            item.append(build_item_for_path(child))
        return item

    if path.is_file() and path.suffix == ".luau":
        item = ET.Element("Item", {"class": classify(path)})
        add_properties(item, instance_name(path), path.read_text(encoding="utf-8"))
        return item

    return ET.Comment(f" skipped: {path.name} ")


def main() -> int:
    if not SRC_DIR.is_dir():
        print(f"ERROR: source directory not found: {SRC_DIR}")
        return 1

    root = ET.Element("roblox", {"version": "4"})
    root_item = ET.Element("Item", {"class": "Folder"})
    add_properties(root_item, "ExpAnimatorStudio", None)

    # MainPlugin entry (Script) becomes a child of the root folder.
    main_plugin = SRC_DIR / "MainPlugin.server.luau"
    if not main_plugin.is_file():
        print(f"ERROR: missing plugin entry: {main_plugin}")
        return 1
    root_item.append(build_item_for_path(main_plugin))

    # Folder Items for each src subfolder (sorted, deterministic).
    for sub in sorted(p for p in SRC_DIR.iterdir() if p.is_dir()):
        root_item.append(build_item_for_path(sub))

    root.append(root_item)

    tree = ET.ElementTree(root)
    ET.indent(tree, space="  ")
    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    tree.write(OUT_PATH, encoding="utf-8", xml_declaration=True)

    # ---- Verification: parse back and count ----
    verify = ET.parse(OUT_PATH)
    items = list(verify.iter("Item"))
    instance_count = len(items)

    src_files = sorted(
        p for p in SRC_DIR.rglob("*.luau")
        if not any(part in EXCLUDED_DIRS for part in p.parts)
    )
    expected = len(src_files) + 1 + len([p for p in SRC_DIR.iterdir() if p.is_dir()])

    scripts = sum(1 for i in items if i.get("class") == "Script")
    locals_ = sum(1 for i in items if i.get("class") == "LocalScript")
    modules = sum(1 for i in items if i.get("class") == "ModuleScript")
    folders = sum(1 for i in items if i.get("class") == "Folder")

    print("=== rbxmx build summary ===")
    print(f"Source .luau files      : {len(src_files)}")
    print(f"Folders in src/         : {len([p for p in SRC_DIR.iterdir() if p.is_dir()])}")
    print(f"Items in .rbxmx         : {instance_count} (expected {expected})")
    print(f"  Scripts               : {scripts}")
    print(f"  LocalScripts          : {locals_}")
    print(f"  ModuleScripts         : {modules}")
    print(f"  Folders               : {folders}")
    ok = instance_count == expected and modules == len(src_files) - scripts - locals_
    print(f"XML well-formed         : yes (parsed back successfully)")
    print(f"Match                   : {'OK' if ok else 'MISMATCH'}")
    print(f"Output                  : {OUT_PATH} ({OUT_PATH.stat().st_size} bytes)")
    return 0 if ok else 2


if __name__ == "__main__":
    sys.exit(main())
