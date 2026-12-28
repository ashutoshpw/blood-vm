#!/usr/bin/env bash
# Exercise publication with a fake gh. No token, network or real tags needed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
export GITHUB_REPOSITORY=example/blood-vm GITHUB_SHA=0123456789abcdef0123456789abcdef01234567
export PATH="$work:$PATH" LOG="$work/calls"
cat > gh <<'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$LOG"
case "$*" in
  api*commits/*) echo "${HEAD_SHA:-$GITHUB_SHA}" ;;
  api*releases\?*) echo "${EXISTING:-}" ;;
  api*matching-refs*) echo "${ORPHAN:-}" ;;
  'release upload '*) exit "${UPLOAD_STATUS:-0}" ;;
esac
MOCK
chmod +x gh

publish() {
  : > "$LOG"
  rm -rf dist
  mkdir dist
  for arch in x86_64 aarch64; do
    if [[ $arch != "${SKIP:-}" ]]; then echo "$arch" > "dist/bloodvm-$2-$arch.tgz"; fi
  done
  GITHUB_REF=$1 "$root/tools/publish-release.sh"
}
no_write() {
  if grep -E '^release |^api --method' "$LOG"; then echo 'Unexpected publication' >&2; exit 1; fi
}
nightly=v0.1.0-nightly.g${GITHUB_SHA:0:12}
publish refs/heads/main "$nightly"
grep -F "release create nightly --target $GITHUB_SHA --prerelease --latest=false" "$LOG"
(cd dist && sha256sum --check SHA256SUMS)
EXISTING=true publish refs/heads/main "$nightly"
grep -F 'release upload nightly --clobber' "$LOG"
grep -F "git/refs/tags/nightly -f sha=$GITHUB_SHA" "$LOG"
grep -F 'release edit nightly --prerelease --latest=false' "$LOG"

publish refs/tags/v1.2.3 v1.2.3
grep -F 'release create v1.2.3 --verify-tag --latest' "$LOG" | grep -F -- '--generate-notes'
mkdir -p docs/releases
echo 'Release notes' > docs/releases/v1.2.3.md
publish refs/tags/v1.2.3 v1.2.3
grep -F -- '--notes-file ../docs/releases/v1.2.3.md' "$LOG"
if grep -q prerelease "$LOG"; then exit 1; fi

HEAD_SHA=stale publish refs/heads/main "$nightly"
no_write
for ref in refs/pull/42/merge refs/tags/v1.2.3-rc1 refs/tags/v01.2.3; do
  if publish "$ref" v1.2.3; then exit 1; fi
  no_write
done
if SKIP=aarch64 publish refs/tags/v1.2.3 v1.2.3; then exit 1; fi
no_write
if EXISTING=false publish refs/heads/main "$nightly"; then exit 1; fi
no_write
if ORPHAN=other publish refs/heads/main "$nightly"; then exit 1; fi
no_write
if EXISTING=true UPLOAD_STATUS=1 publish refs/heads/main "$nightly"; then exit 1; fi
if grep -E 'PATCH|release edit' "$LOG"; then exit 1; fi
echo PASS
