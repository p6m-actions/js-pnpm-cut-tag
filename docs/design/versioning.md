# Versioning

This document specifies what `js-pnpm-cut-tag` does: the permission it checks, how it bumps the
version in `package.json`, and what it hands to `p6m-actions/p6m-release-action` to commit, tag and
push. The logic is `scripts/cut-tag.sh`, one phase per bash step of `action.yml`.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/cut_tag.prova.lua`. The proofs build a bare "origin" and a clone of it (the workflow's
checkout), run the script in the clone with fake `pnpm` and `node` binaries first on `PATH`, and
read the outcome from both. The fake `pnpm` records its arguments and writes the next version into
`package.json`; the fake `node` reads it back.

One step is delegated and not proven here: `p6m-actions/p6m-release-action@v2` exchanges an OIDC
token for a GitHub App credential, commits the working tree's changes, tags the commit and pushes
both. What the proofs pin down is what this action hands it, and that nothing before it touches
git.

## The steps

<!-- claim: steps-wired -->
`action.yml` runs, in this order: the id-token check; the bump phase in `project-path`; then
`p6m-actions/p6m-release-action@v2`. The `version` and `tag` outputs are the bump phase's. Each bash
step hands its inputs to the script through `INPUT_*` environment variables and interpolates none
into its `run` line.

## The id-token permission

<!-- claim: id-token-required -->
When the job wasn't granted `id-token: write`, so that `ACTIONS_ID_TOKEN_REQUEST_TOKEN` or
`ACTIONS_ID_TOKEN_REQUEST_URL` is unset or empty, the action fails before it bumps anything, with an
error annotation that names the permissions block to add.

## The bump

<!-- claim: bump-via-pnpm -->
The bump phase runs `pnpm version LEVEL --no-git-tag-version` in `project-path`, where `LEVEL` is
`version-level` (default `patch`), so pnpm rewrites the version in that directory's `package.json`.

<!-- claim: level-is-data -->
`version-level` is split on whitespace into arguments for `pnpm version`, so a value such as
`prerelease --preid rc` passes its extra flags through. It is never run as shell code.

<!-- claim: outputs-from-package-json -->
After the bump, the `version` output is the `version` in `package.json`, and the `tag` output is
`v` followed by it.

<!-- claim: failed-bump-fails -->
When `pnpm version` fails, the action fails and sets neither output.

<!-- claim: bump-leaves-git-alone -->
The bump phase makes no commit, creates no tag and pushes nothing. It leaves the bumped
`package.json` as an uncommitted change in the checkout, for the release step to commit.

## The release

<!-- claim: release-delegated -->
The release step is `p6m-actions/p6m-release-action@v2`, given the `tag` output as its `tags`
and `[skip ci] Bump version to VERSION` as its `commit_message`.
