#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ANDROID_RULES="${1:-$ROOT_DIR/../ClashMetaForAndroid/service/src/main/res/raw/default_rules.yaml}"
MAC_RULES="$ROOT_DIR/ClashX/Resources/default_rules.yaml"

if [ ! -f "$ANDROID_RULES" ]; then
  echo "Android default_rules.yaml not found at: $ANDROID_RULES" >&2
  exit 1
fi

python3 - "$ANDROID_RULES" "$MAC_RULES" <<'PY'
import sys

src, dst = sys.argv[1], sys.argv[2]
with open(src, "r", encoding="utf-8") as f:
    lines = f.readlines()

out = []
skip_next = False
for i, line in enumerate(lines):
    if i == 0:
        out.append("# ClashX Meta (Personal Enhanced) Optimized Default Config for macOS\n")
        continue
    if line.strip() == "clash-for-android:":
        skip_next = True
        continue
    if skip_next:
        if line.startswith("  ") or line.strip() == "":
            if line.strip() == "":
                skip_next = False
            continue
        skip_next = False
    if line.strip() == "unified-delay: true":
        out.append(line)
        out.append("find-process-mode: always\n")
        continue
    out.append(line)

with open(dst, "w", encoding="utf-8") as f:
    f.writelines(out)

print(f"Synced {len(out)} lines -> {dst}")
PY
