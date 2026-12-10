#!/usr/bin/env python3
"""CI 静态门禁：校验 project.yml / project.pbxproj 双源同步与 xcstrings 双语完整度。

检查项：
  1. 所有 Swift 源文件在 project.pbxproj 中有 PBXFileReference + PBXBuildFile，
     且被加入正确 Target 的 PBXSourcesBuildPhase（Tests/ 下进单测 Target）。
  2. project.yml 中列出了全部源文件目录。
  3. Localizable.xcstrings 是合法 JSON，每条 key 的 en / zh-Hans 均已翻译。

用法：python3 scripts/verify_project_sync.py
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PBXPROJ = ROOT / "nexus_shell.xcodeproj" / "project.pbxproj"
PROJECT_YML = ROOT / "project.yml"
XCSTRINGS = ROOT / "Resources" / "Localizable.xcstrings"

APP_SOURCE_DIRS = ("App", "Models", "ViewModels", "Views", "Services", "Theme", "Utilities")
TEST_SOURCE_DIR = "Tests"
APP_SOURCES_PHASE = "14E69D5EB8244CC6E7867153"
TEST_SOURCES_PHASE = "A10500000000000000000001"

HEX_ID = r"[0-9A-F]{24}"
PHASE_RE = re.compile(
    rf"({HEX_ID}) /\* Sources \*/ = \{{\s*isa = PBXSourcesBuildPhase;(.*?)\n\s*\}};",
    re.S,
)

errors: list[str] = []


def report_error(message: str) -> None:
    errors.append(message)


def source_phase_ids(text: str, phase_id: str) -> set[str]:
    for matched_id, body in PHASE_RE.findall(text):
        if matched_id == phase_id:
            return set(re.findall(rf"({HEX_ID}) /\* \S+ in Sources \*/,", body))
    report_error(f"PBXSourcesBuildPhase {phase_id} not found")
    return set()


def check_pbxproj() -> int:
    text = PBXPROJ.read_text(encoding="utf-8")
    app_ids = source_phase_ids(text, APP_SOURCES_PHASE)
    test_ids = source_phase_ids(text, TEST_SOURCES_PHASE)
    checked = 0

    files = [
        (path, path.name, expected)
        for directory, expected in [(d, app_ids) for d in APP_SOURCE_DIRS] + [(TEST_SOURCE_DIR, test_ids)]
        for path in sorted((ROOT / directory).rglob("*.swift"))
    ]

    for path, name, expected_phase_ids in files:
        escaped = re.escape(name)
        reference = re.search(
            rf"({HEX_ID}) /\* {escaped} \*/ = \{{isa = PBXFileReference;[^}}]*path = {escaped};",
            text,
        )
        if reference is None:
            report_error(f"{name}: PBXFileReference missing")
            continue
        ref_id = reference.group(1)
        if text.count(f"{ref_id} /* {name} */,") != 1:
            report_error(f"{name}: PBXGroup child reference missing or duplicated")
        build_file = re.search(
            rf"({HEX_ID}) /\* {escaped} in Sources \*/ = \{{isa = PBXBuildFile; "
            rf"fileRef = {ref_id}(?:\s*/\*.*?\*/)?; \}};",
            text,
        )
        if build_file is None:
            report_error(f"{name}: PBXBuildFile missing")
            continue
        build_id = build_file.group(1)
        if build_id not in expected_phase_ids:
            report_error(f"{name}: not in the expected target's PBXSourcesBuildPhase")

        checked += 1

    return checked


def check_project_yml() -> None:
    text = PROJECT_YML.read_text(encoding="utf-8")
    for directory in APP_SOURCE_DIRS + (TEST_SOURCE_DIR,):
        if f"- path: {directory}" not in text:
            report_error(f"project.yml does not list source path: {directory}")


def check_localizations() -> int:
    catalog = json.loads(XCSTRINGS.read_text(encoding="utf-8"))
    strings = catalog.get("strings", {})
    for key, entry in strings.items():
        for language in ("en", "zh-Hans"):
            unit = entry.get("localizations", {}).get(language, {}).get("stringUnit", {})
            if unit.get("state") != "translated" or not unit.get("value", "").strip():
                report_error(f"Localizable.xcstrings: '{key}' missing {language} translation")
    return len(strings)


def main() -> int:
    try:
        file_count = check_pbxproj()
        check_project_yml()
        string_count = check_localizations()
    except (OSError, ValueError, json.JSONDecodeError) as error:
        report_error(f"static check crashed: {error}")

    if errors:
        for message in errors:
            print(f"ERROR: {message}", file=sys.stderr)
        print(f"FAILED: {len(errors)} problem(s)", file=sys.stderr)
        return 1

    print(f"OK: {file_count} Swift files synchronized, {string_count} localized strings (en + zh-Hans)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
