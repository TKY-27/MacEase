#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
code_path="${1%/}"
shift
[[ -e "$code_path" ]] || { echo "error: missing bundled code: $code_path" >&2; exit 1; }
if [[ $# -eq 2 && "$1" == --sign && "$2" == - ]] \
    && python3 "$root/scripts/verify-signing.py" "$code_path" --adhoc --quiet >/dev/null 2>&1; then
    echo "Bundled code signatures are up to date: $code_path"
    exit 0
fi

exec python3 "$root/scripts/verify-signing.py" "$code_path" --resign "$@"
