#!/usr/bin/env bash
# Called only by the release job, with packages from this workflow run.
set -euo pipefail
repo="repos/$GITHUB_REPOSITORY"
export GH_REPO="$GITHUB_REPOSITORY"
if [[ $GITHUB_REF == refs/heads/main ]]; then
  tag=nightly
elif [[ $GITHUB_REF =~ ^refs/tags/v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  tag=${GITHUB_REF#refs/tags/}
else
  echo "Unexpected release ref: $GITHUB_REF" >&2
  exit 1
fi

# A rerun of an older commit must never roll back the nightly.
current=$(gh api "$repo/commits/$GITHUB_REF" --jq .sha)
if [[ $current != "$GITHUB_SHA" ]]; then
  echo "Ref $GITHUB_REF has moved to $current. Skipping publication."
  exit 0
fi

cd dist
if [[ $tag == nightly ]]; then
  short=${GITHUB_SHA:0:12}
  for arch in x86_64 aarch64; do
    mv bloodvm-v*-nightly.g"$short-$arch.tgz" "bloodvm-nightly-$arch.tgz"
  done
fi
packages=("bloodvm-$tag-x86_64.tgz" "bloodvm-$tag-aarch64.tgz")
sha256sum "${packages[@]}" > SHA256SUMS
sha256sum --check SHA256SUMS
assets=("${packages[@]}" SHA256SUMS)

if [[ $tag != nightly ]]; then
  notes_args=(--generate-notes)
  if [[ -s ../docs/releases/$tag.md ]]; then
    notes_args=(--notes-file "../docs/releases/$tag.md")
  fi
  gh release create "$tag" --verify-tag --latest --title "BloodVM $tag" "${notes_args[@]}" "${assets[@]}"
  exit 0
fi

title="BloodVM nightly $(date -u +%F) ($short)"
notes="Experimental build from $GITHUB_SHA. Use trusted guests only. This prerelease follows main."
flags=(--prerelease --latest=false --title "$title" --notes "$notes")
# Distinguish an absent release from an API failure. Never delete a release or tag.
existing=$(gh api --paginate "$repo/releases?per_page=100" --jq '.[] | select(.tag_name == "nightly") | .prerelease')
case "$existing" in
  "")
    # A tag without a release may remain after a failed first publication.
    target=$(gh api "$repo/git/matching-refs/tags/nightly" --jq '.[] | select(.ref == "refs/tags/nightly") | .object.sha')
    if [[ -n $target && $target != "$GITHUB_SHA" ]]; then
      echo "An unrelated nightly tag already exists at $target" >&2
      exit 1
    fi
    gh release create nightly --target "$GITHUB_SHA" "${flags[@]}" "${assets[@]}"
    ;;
  true)
    gh release upload nightly --clobber "${assets[@]}"
    gh api --method PATCH "$repo/git/refs/tags/nightly" -f sha="$GITHUB_SHA" -F force=true --silent
    gh release edit nightly "${flags[@]}"
    ;;
  *) echo "Refusing to overwrite a non-prerelease named nightly" >&2; exit 1 ;;
esac
