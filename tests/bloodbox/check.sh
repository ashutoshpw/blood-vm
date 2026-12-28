#!/usr/bin/env bash
# No root or KVM required. Use a new directory for each run.
set -euo pipefail
box=${1:?pass a new directory for BloodBox}
pin=cce03df3bc5455a9139b6724f4747fe2320fb193
patch=$(realpath "$(dirname "$0")/monitor.patch")
mkdir -- "$box"
cd "$box"
git init -q
git fetch --depth=1 https://github.com/tonychang04/bloodbox.git "$pin"
git checkout --detach "$pin"
git apply --check "$patch"
git apply "$patch"
bash -n scripts/e2e.sh
bash -n deploy/install.sh
cd rust
cargo test --locked --workspace
cargo build --locked --release -p bloodbox
../scripts/contract.sh target/release/bloodbox
