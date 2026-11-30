#!/usr/bin/env python3
"""Generate Swift constants so the installed app binary contains its brand marks."""
import base64
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parents[1]
assets = [
    ("claude", root / "src/assets/claude-spark.png"),
    ("codex", root / "src/assets/codex-mark.png"),
]
out = pathlib.Path(sys.argv[1])
lines = ["import Foundation", "", "enum BrandMarks {"]
for name, path in assets:
    encoded = base64.b64encode(path.read_bytes()).decode("ascii")
    lines.append(f'    static let {name} = Data(base64Encoded: "{encoded}")!')
lines.append("}")
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text("\n".join(lines) + "\n")
