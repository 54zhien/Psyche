#!/usr/bin/env bash
set -euo pipefail
patches="$(cd "$(dirname "$0")" && pwd)"
ish="${1:?expected iSH source directory}"
for patch in "$patches"/*.patch; do
    if git -C "$ish" apply --reverse --check "$patch" 2>/dev/null; then
        continue
    fi
    git -C "$ish" apply --check "$patch"
    git -C "$ish" apply "$patch"
done
