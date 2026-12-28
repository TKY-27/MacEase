#!/bin/sh
set -eu

repository=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
destination="$repository/Vendor/build/macease-age"
mkdir -p "$(dirname "$destination")"
cd "$repository/Vendor/AgeBridge"
GOTOOLCHAIN=local CGO_ENABLED=1 MACOSX_DEPLOYMENT_TARGET=26.0 \
    go build -mod=readonly -trimpath -buildvcs=false -ldflags="-s -w -linkmode=external" -o "$destination" .
otool -l "$destination" | grep -Eq '^[[:space:]]*minos 26\.0$' || {
    echo "error: macease-age must target macOS 26.0" >&2
    exit 1
}
"$repository/scripts/sign-bundled-code.sh" "$destination" --sign -
