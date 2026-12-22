#!/usr/bin/env bash
set -euo pipefail

# Sync the v24-armv7 branch to a Node.js 24 upstream release tag and apply the
# ARMv7 cross-build patches. Intended to run inside a checkout of the fork.
#
# Environment:
#   UPSTREAM_URL   Git URL of nodejs/node (default: https://github.com/nodejs/node.git)
#   FORK_BRANCH    Branch to update (default: v24-armv7)
#   INPUT_TAG      Optional explicit upstream tag to sync to
#   PUSH           "true" to force-push the updated branch to origin (default: false)
#   GITHUB_OUTPUT  If set, tag/commit/changed/current_tag are written there.

REPO_DIR="${REPO_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || true)}"
if [ -z "$REPO_DIR" ]; then
  REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
fi
cd "$REPO_DIR"

UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/nodejs/node.git}"
FORK_BRANCH="${FORK_BRANCH:-v24-armv7}"
PUSH="${PUSH:-false}"
TAG="${INPUT_TAG:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --tag)
      TAG="${2:?--tag requires a value}"
      shift 2
      ;;
    --no-push)
      PUSH=false
      shift
      ;;
    --push)
      PUSH=true
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

MAJOR="$(sed -n 's/^v\([0-9][0-9]*\)\..*/\1/p' .github/armv7/upstream-tag 2>/dev/null | head -n 1)"
MAJOR="${MAJOR:-26}"

if [ -z "$TAG" ]; then
  # Stable Node.js ${MAJOR}.x.y release tags only (exclude -rc.* etc.).
  TAG="$(
    git ls-remote --tags --refs "$UPSTREAM_URL" "v${MAJOR}.*" \
      | sed -n "s#^[0-9a-f][0-9a-f]*[[:space:]]*refs/tags/\(v${MAJOR}\.[0-9][0-9]*\.[0-9][0-9]*\)\$#\1#p" \
      | sort -V \
      | tail -n 1
  )"
fi

if ! printf '%s\n' "$TAG" | grep -Eq "^v${MAJOR}\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$"; then
  echo "ERROR: refusing invalid Node.js ${MAJOR} tag: '${TAG}'" >&2
  exit 1
fi

OLD_SHA="$(git rev-parse HEAD)"
CURRENT_TAG="$(cat .github/armv7/upstream-tag 2>/dev/null || true)"

patch_markers_present() {
  local p patch
  local -a patches=()
  for p in .github/armv7/patches/*.patch; do
    [ -e "$p" ] && patches+=("$p")
  done
  [ "${#patches[@]}" -gt 0 ] || return 1
  for patch in "${patches[@]}"; do
    git apply --check --reverse "$patch" 2>/dev/null || return 1
  done
}

CHANGED=false
COMMIT="$OLD_SHA"

if [ "$CURRENT_TAG" = "$TAG" ] && patch_markers_present; then
  echo "Already synced to $TAG at $OLD_SHA"
else
  echo "Materializing $TAG with ARMv7 patches..."
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT

  # Preserve our workflow and patch/helper files while replacing the rest of
  # the tree with the upstream tag.
  cp -a .github/armv7 "$TMP_DIR/armv7"
  mkdir -p "$TMP_DIR/workflow"
  cp .github/workflows/sync-and-build-armv7.yml "$TMP_DIR/workflow/"

  git fetch --depth=1 "$UPSTREAM_URL" "refs/tags/$TAG"
  git checkout --detach FETCH_HEAD

  rm -rf .github/armv7 .github/workflows
  mkdir -p .github/workflows
  cp -a "$TMP_DIR/armv7" .github/armv7
  cp "$TMP_DIR/workflow/sync-and-build-armv7.yml" .github/workflows/

  shopt -s nullglob
  patches=(.github/armv7/patches/*.patch)
  shopt -u nullglob
  if [ "${#patches[@]}" -eq 0 ]; then
    echo "ERROR: no patch files found in .github/armv7/patches" >&2
    exit 1
  fi
  for patch in "${patches[@]}"; do
    echo "Applying $patch"
    git apply --check "$patch"
    git apply "$patch"
  done

  printf '%s\n' "$TAG" > .github/armv7/upstream-tag
  git add -A

  if git diff --cached --quiet "$OLD_SHA"; then
    # Same tree as before (e.g. re-running for an already materialized tag).
    git reset --hard "$OLD_SHA"
    git checkout -B "$FORK_BRANCH" "$OLD_SHA"
    CHANGED=false
    COMMIT="$OLD_SHA"
  else
    git commit -m "ARMv7: sync Node.js $TAG and apply patches"
    git checkout -B "$FORK_BRANCH" HEAD
    CHANGED=true
    COMMIT="$(git rev-parse HEAD)"

    if [ "$PUSH" = "true" ]; then
      git push --force-with-lease="refs/heads/$FORK_BRANCH:$OLD_SHA" \
        origin "refs/heads/$FORK_BRANCH:refs/heads/$FORK_BRANCH"
    fi
  fi
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "tag=$TAG"
    echo "commit=$COMMIT"
    echo "changed=$CHANGED"
    echo "current_tag=$CURRENT_TAG"
  } >> "$GITHUB_OUTPUT"
fi

echo "tag=$TAG"
echo "commit=$COMMIT"
echo "changed=$CHANGED"
