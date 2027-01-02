#!/usr/bin/env python3
"""Local sanity checks for the LCEdgeDock project.

There is no local Xcode here; compilation is verified by CI only.
This catches missing files and obvious inconsistencies before push.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
errors = []

required = [
    "project.yml",
    "README.md",
    "docs/DESIGN.md",
    "LCAdvancedBackgroundDylib/Bootstrap.m",
    "LCAdvancedBackgroundDylib/AdvancedBackground.swift",
    "LCAdvancedBackgroundDylib/CardSwitcher.swift",
    "LCAdvancedBackgroundDylib/SwitcherCardView.swift",
    "LCAdvancedBackgroundDylib/MaximizedObserver.swift",
    "LCAdvancedBackgroundDylib/FloatingOrb.swift",
    "LCAdvancedBackgroundDylib/GestureParams.swift",
    "LCAdvancedBackgroundDylib/Thumbnails.swift",
    ".github/workflows/build-dylib.yml",
]
for rel in required:
    if not (ROOT / rel).is_file():
        errors.append(f"missing file: {rel}")

project = (ROOT / "project.yml").read_text(encoding="utf-8")
for needle in ["LCAdvancedBackgroundDylib", "library.dynamic",
               "PRODUCT_NAME: LCAdvancedBackground",
               "PRODUCT_MODULE_NAME: LCAdvancedBackgroundDylib"]:
    if needle not in project:
        errors.append(f"project.yml missing: {needle}")

swift = (ROOT / "LCAdvancedBackgroundDylib/AdvancedBackground.swift").read_text(encoding="utf-8")
# Symbols verified to exist (source browser build history): the
# guessed UIScene.didConnectNotification must never come back.
if "didConnectNotification" in swift:
    errors.append("AdvancedBackground.swift uses nonexistent UIScene.didConnectNotification")
for needle in ["LCEdgeDockStart", "LP_HOME_PATH", "LC_HOME_PATH"]:
    if needle not in swift:
        errors.append(f"AdvancedBackground.swift missing: {needle}")

# Brace balance per Swift file (strings/comments stripped naively):
# an extra closing brace once slipped through to CI undetected.
for rel in ["LCAdvancedBackgroundDylib/AdvancedBackground.swift",
            "LCAdvancedBackgroundDylib/CardSwitcher.swift",
            "LCAdvancedBackgroundDylib/SwitcherCardView.swift",
            "LCAdvancedBackgroundDylib/MaximizedObserver.swift",
    "LCAdvancedBackgroundDylib/FloatingOrb.swift",
    "LCAdvancedBackgroundDylib/GestureParams.swift",
            "LCAdvancedBackgroundDylib/Thumbnails.swift"]:
    text = (ROOT / rel).read_text(encoding="utf-8")
    text = re.sub(r'"(?:\\.|[^"\\])*"', '""', text)
    text = re.sub(r"//[^\n]*", "", text)
    for open_c, close_c in [("{", "}"), ("(", ")"), ("[", "]")]:
        if text.count(open_c) != text.count(close_c):
            errors.append(
                f"{rel} {open_c}{close_c} imbalance: "
                f"{text.count(open_c)} open vs "
                f"{text.count(close_c)} close")

bootstrap = (ROOT / "LCAdvancedBackgroundDylib/Bootstrap.m").read_text(encoding="utf-8")
if "LCEdgeDockStart" not in bootstrap:
    errors.append("Bootstrap.m does not call LCEdgeDockStart")

workflow = (ROOT / ".github/workflows/build-dylib.yml").read_text(encoding="utf-8")
if "runs-on: macos-26" not in workflow:
    errors.append("workflow runner label is not macos-26")
if "paths: [project.yml]" not in workflow:
    errors.append("workflow is not filtered on project.yml")

version = re.search(r'MARKETING_VERSION:\s*"?([\d.]+)"?', project)
print(f"MARKETING_VERSION: {version.group(1) if version else '?'}")

if errors:
    for error in errors:
        print(f"ERROR: {error}")
    sys.exit(1)
print("validate: OK (compilation still unverified until CI passes)")
