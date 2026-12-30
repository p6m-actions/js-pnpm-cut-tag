#!/usr/bin/env bash
# The logic of p6m-actions/js-pnpm-cut-tag, one phase per invocation:
#
#   cut-tag.sh check-id-token | bump
#
# action.yml runs each phase as its own step; bump runs in `project-path`. The commit, tag and
# push are p6m-actions/p6m-release-action's, the step after these. Inputs arrive as INPUT_*
# environment variables, never interpolated into the script:
#
#   INPUT_VERSION_LEVEL  version-level, split on whitespace into `pnpm version` arguments
#
# Outputs go to $GITHUB_OUTPUT. The specification is docs/design/versioning.md.
set -eo pipefail

output="${GITHUB_OUTPUT:-/dev/null}"
phase="${1:-}"

case "$phase" in
  check-id-token)
    if [ -z "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ] || [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; then
      echo "::error title=Missing id-token: write permission::js-pnpm-cut-tag requires 'id-token: write' so p6m-release-action can mint a GitHub App token via OIDC. Add the following to your workflow's permissions block:"
      echo ""
      echo "  permissions:"
      echo "    contents: write"
      echo "    id-token: write"
      echo ""
      echo "See: https://github.com/p6m-actions/js-pnpm-cut-tag#required-permissions"
      exit 1
    fi
    ;;

  bump)
    level="${INPUT_VERSION_LEVEL-patch}"
    # Bump version using pnpm
    echo "Bumping version with level: $level"
    # Unquoted on purpose: the level was always word-split into arguments (e.g. `prerelease
    # --preid rc`). As a variable it is split, but never parsed as shell code.
    # shellcheck disable=SC2086
    pnpm version $level --no-git-tag-version

    # Get the new version
    NEW_VERSION=$(node -p "require('./package.json').version")
    echo "version=$NEW_VERSION" >> "$output"

    # Create tag with v prefix
    TAG="v$NEW_VERSION"
    echo "tag=$TAG" >> "$output"
    ;;

  *)
    echo "usage: cut-tag.sh check-id-token|bump" >&2
    exit 2
    ;;
esac
