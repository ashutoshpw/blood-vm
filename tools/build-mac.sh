#!/bin/sh
# Builds .build/bloodvm for this Mac and signs it for Hypervisor.framework.
set -eu
cd "$(dirname -- "$0")/.."
mkdir -p .build
blood build bloodvm.main -o .build/bloodvm "$@"
codesign -s - -f --entitlements tools/hypervisor.entitlements .build/bloodvm 2>/dev/null
