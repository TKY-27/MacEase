#!/bin/bash
set -euo pipefail

[[ $# -eq 2 && $1 =~ ^[0-9]+(\.[0-9]+){1,2}$ && $2 =~ ^[0-9a-f]{64}$ ]] || {
    echo "usage: $0 RELEASE_VERSION DMG_SHA256" >&2
    exit 1
}
sed -e "s/@MACEASE_VERSION@/$1/g" -e "s/@MACEASE_SHA256@/$2/g" "$(dirname "$0")/install-release.sh"
