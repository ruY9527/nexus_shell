#!/usr/bin/env python3
"""把新增文案批量补进 Resources/Localizable.xcstrings（en + zh-Hans）。

用法：
    python scripts/add_localizations.py scripts/l10n/phase2_1.json

JSON 格式：{"<英文原文（即 key）>": "<简体中文>", ...}
已存在的 key 会被跳过，不会覆盖既有翻译。写入前会校验 JSON 合法性。
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

XCSTRINGS = Path("Resources/Localizable.xcstrings")


def main(spec_path: str) -> int:
    spec = json.loads(Path(spec_path).read_text(encoding="utf-8"))
    catalog = json.loads(XCSTRINGS.read_text(encoding="utf-8"))
    strings = catalog.setdefault("strings", {})

    added = 0
    skipped = 0
    for key, zh in spec.items():
        if key in strings:
            skipped += 1
            continue
        strings[key] = {
            "comment": "",
            "extractionState": "manual",
            "localizations": {
                "en": {"stringUnit": {"state": "translated", "value": key}},
                "zh-Hans": {"stringUnit": {"state": "translated", "value": zh}},
            },
        }
        added += 1

    catalog["strings"] = dict(sorted(strings.items(), key=lambda item: item[0]))
    XCSTRINGS.write_text(
        json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=False) + "\n",
        encoding="utf-8",
    )
    print(f"added: {added}, skipped (already present): {skipped}, total: {len(catalog['strings'])}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    raise SystemExit(main(sys.argv[1]))
