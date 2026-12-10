#!/usr/bin/env python3
"""扫描 Swift 源码中的用户可见文案，报告 Resources/Localizable.xcstrings 缺失的 key。

用法：
    python scripts/scan_missing_localizations.py                 # 全量扫描
    python scripts/scan_missing_localizations.py Views/Servers   # 只扫指定目录/文件

只识别字面量（含 `\\(` 插值的动态 key 会被跳过，避免误报）。
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

XCSSTRINGS = Path("Resources/Localizable.xcstrings")
PATTERNS = [
    r'String\(localized: "([^"\\]+)"',
    r'(?:Text|Label|Button|Picker|Toggle|Section|TextField|navigationTitle|alert)\(\s*"([^"\\]+)"',
    r'LocalizedStringKey\("([^"\\]+)"\)',
]
REGEXES = [re.compile(p) for p in PATTERNS]


def main(targets: list[str]) -> int:
    catalog = json.loads(XCSSTRINGS.read_text(encoding="utf-8"))
    known = set(catalog.get("strings", {}))

    roots = [Path(t) for t in targets] or [Path(p) for p in ("App", "Models", "ViewModels", "Views", "Services", "Theme", "Utilities")]
    files: list[Path] = []
    for root in roots:
        if root.is_dir():
            files.extend(sorted(root.rglob("*.swift")))
        elif root.suffix == ".swift":
            files.append(root)

    missing: dict[str, set[str]] = {}
    for file in files:
        text = file.read_text(encoding="utf-8", errors="ignore")
        for regex in REGEXES:
            for key in regex.findall(text):
                if key in known or not key.strip():
                    continue
                missing.setdefault(key, set()).add(str(file))

    if not missing:
        print(f"OK: no missing keys in {len(files)} files")
        return 0

    print(f"missing keys: {len(missing)} (scanned {len(files)} files)")
    for key in sorted(missing):
        print(f'  "{key}"  <- {", ".join(sorted(missing[key]))}')
    return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
