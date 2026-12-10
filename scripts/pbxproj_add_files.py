#!/usr/bin/env python3
"""把新增 Swift 文件同步写入 nexus_shell.xcodeproj/project.pbxproj。

每个文件自动补齐四处引用：
  - PBXFileReference（文件引用）
  - PBXBuildFile（编译产物）
  - 所属 PBXGroup 的 children
  - 对应 Target 的 PBXSourcesBuildPhase

用法：
    python scripts/pbxproj_add_files.py Models/Foo.swift Views/Servers/Bar.swift

ID 由文件名 SHA1 派生，保证同一文件重复执行结果一致（幂等），并自动避让已存在的 ID。
`Tests/` 下的文件写入单元测试 Target，其余写入 App Target，分组按父目录名匹配。
"""

from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path

PBXPROJ = Path("nexus_shell.xcodeproj/project.pbxproj")
APP_SOURCES_ID = "14E69D5EB8244CC6E7867153"
TEST_SOURCES_ID = "A10500000000000000000001"
ID_RE = re.compile(r"\b[0-9A-F]{24}\b")


def stable_id(seed: str, used: set[str]) -> str:
    counter = 0
    while True:
        digest = hashlib.sha1(f"{seed}#{counter}".encode("utf-8")).hexdigest().upper()
        candidate = digest[:24]
        if candidate not in used:
            used.add(candidate)
            return candidate
        counter += 1


def group_id(text: str, directory: str) -> str | None:
    pattern = re.compile(
        r"(\w{24}) /\* " + re.escape(directory) + r" \*/ = \{\n\t\t\tisa = PBXGroup;"
    )
    match = pattern.search(text)
    return match.group(1) if match else None


def insert_after(text: str, anchor: str, line: str) -> str:
    index = text.index(anchor) + len(anchor)
    return text[:index] + line + text[index:]


def insert_into_group(text: str, gid: str, child_line: str) -> str:
    pattern = re.compile(
        r"(" + gid + r" /\* [^*]+ \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \(\n)"
    )
    match = pattern.search(text)
    if not match:
        raise SystemExit(f"group {gid} children not found")
    return text[: match.end()] + child_line + text[match.end():]


def insert_into_phase(text: str, phase_id: str, build_line: str) -> str:
    pattern = re.compile(r"(" + phase_id + r" /\* Sources \*/ = \{[^}]*?files = \(\n)", re.S)
    match = pattern.search(text)
    if not match:
        raise SystemExit(f"sources phase {phase_id} not found")
    return text[: match.end()] + build_line + text[match.end():]


def main(paths: list[str]) -> int:
    text = PBXPROJ.read_text(encoding="utf-8")
    used_ids = set(ID_RE.findall(text))
    added: list[str] = []

    for raw in paths:
        path = Path(raw)
        name = path.name
        if f"/* {name} */" in text:
            print(f"skip (already referenced): {raw}")
            continue

        directory = path.parent.name
        gid = group_id(text, directory)
        if gid is None:
            raise SystemExit(f"PBXGroup for directory '{directory}' not found ({raw})")

        file_ref_id = stable_id(f"file:{path.as_posix()}", used_ids)
        build_id = stable_id(f"build:{path.as_posix()}", used_ids)

        build_line = (
            f"\t\t{build_id} /* {name} in Sources */ = {{isa = PBXBuildFile; "
            f"fileRef = {file_ref_id} /* {name} */; }};\n"
        )
        text = insert_after(text, "/* Begin PBXBuildFile section */\n", build_line)

        ref_line = (
            f"\t\t{file_ref_id} /* {name} */ = {{isa = PBXFileReference; "
            f"lastKnownFileType = sourcecode.swift; path = {name}; sourceTree = \"<group>\"; }};\n"
        )
        text = insert_after(text, "/* Begin PBXFileReference section */\n", ref_line)

        text = insert_into_group(text, gid, f"\t\t\t\t{file_ref_id} /* {name} */,\n")

        phase_id = TEST_SOURCES_ID if directory == "Tests" else APP_SOURCES_ID
        text = insert_into_phase(text, phase_id, f"\t\t\t\t{build_id} /* {name} in Sources */,\n")

        added.append(raw)

    PBXPROJ.write_text(text, encoding="utf-8")
    for item in added:
        print(f"added: {item}")
    print(f"total added: {len(added)}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    raise SystemExit(main(sys.argv[1:]))
