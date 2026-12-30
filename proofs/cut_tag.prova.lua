-- Proofs for scripts/cut-tag.sh and the steps in action.yml that run it.
--
-- Each proof builds a bare "origin" and a clone of it (the workflow's checkout), then runs one
-- phase of the script in the clone with fake `pnpm` and `node` first on PATH. The outcome is read
-- from the clone's working tree and from origin: the release itself is p6m-release-action's job,
-- so origin must look exactly as it did before the script ran.
--
-- The fake pnpm appends one line per call to $FAKE_LOG (the directory it ran in, then its
-- arguments, joined by \31) and, for `version`, writes $FAKE_NEXT_VERSION into package.json, or
-- exits with $FAKE_PNPM_EXIT. The fake node answers `-p "require('./package.json').version"`
-- from package.json.
--
-- CUT_TAG_SCRIPT points the suite at another copy of the script (to see a proof go red against a
-- broken one).

local SCRIPT = os.getenv("CUT_TAG_SCRIPT") or (prova.root .. "/scripts/cut-tag.sh")
local D = "docs/design/versioning.md#"

-- Hermetic git: no user or system config (signing, hooks, default branch), a fixed identity.
local GIT_ENV = {
  GIT_CONFIG_GLOBAL = "/dev/null",
  GIT_CONFIG_NOSYSTEM = "1",
  GIT_AUTHOR_NAME = "prova",
  GIT_AUTHOR_EMAIL = "prova@example.invalid",
  GIT_COMMITTER_NAME = "prova",
  GIT_COMMITTER_EMAIL = "prova@example.invalid",
}

local FAKE_PNPM = [=[#!/usr/bin/env bash
( IFS=$'\037'; printf '%s\n' "$PWD$IFS$*" ) >> "$FAKE_LOG"
if [ "$1" = "version" ]; then
  [ "${FAKE_PNPM_EXIT:-0}" = "0" ] || { echo "ERR_PNPM_BAD_VERSION" >&2; exit "$FAKE_PNPM_EXIT"; }
  sed -i.bak "s/\"version\": *\"[^\"]*\"/\"version\": \"$FAKE_NEXT_VERSION\"/" package.json
  rm -f package.json.bak
  echo "v$FAKE_NEXT_VERSION"
fi
]=]

local FAKE_NODE = [=[#!/usr/bin/env bash
if [ "$1" = "-p" ] && [ "$2" = "require('./package.json').version" ]; then
  sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' package.json | head -n 1
  exit 0
fi
echo "fake node: unexpected arguments: $*" >&2
exit 1
]=]

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function split(s, sep)
  local out = {}
  for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
  return out
end

local function trim(s) return (s:gsub("%s+$", "")) end

local function git(dir, args)
  local argv = { "git", "-C", dir }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  return shell.run(argv, { env = GIT_ENV, check = true }).stdout
end

local function package_json(version)
  return '{\n  "name": "app",\n  "version": "' .. version .. '",\n  "private": true\n}\n'
end

-- A repository world: origin, the workflow's checkout, the fakes.
-- opts.dir: where package.json lives, relative to the repository root (default ".").
local worlds = 0
local function world(t, opts)
  opts = opts or {}
  worlds = worlds + 1
  local root = t:tempdir("world" .. worlds)
  local w = {
    root = root, origin = root .. "/origin.git", work = root .. "/work", bin = root .. "/bin",
    log = root .. "/calls.log", dir = opts.dir or ".",
  }
  fs.mkdir(w.bin)
  fs.write(w.bin .. "/pnpm", FAKE_PNPM)
  fs.write(w.bin .. "/node", FAKE_NODE)
  shell.run({ "chmod", "+x", w.bin .. "/pnpm", w.bin .. "/node" }, { check = true })
  fs.write(w.log, "")

  shell.run({ "git", "init", "-q", "--bare", "-b", "main", w.origin }, { env = GIT_ENV, check = true })
  local seed = root .. "/seed"
  shell.run({ "git", "init", "-q", "-b", "main", seed }, { env = GIT_ENV, check = true })
  fs.mkdir(seed .. "/" .. w.dir)
  fs.write(seed .. "/" .. w.dir .. "/package.json", package_json(opts.version or "1.4.2"))
  fs.write(seed .. "/README.md", "seed\n")
  git(seed, { "add", "-A" })
  git(seed, { "commit", "-q", "-m", "seed" })
  git(seed, { "tag", "-a", "v" .. (opts.version or "1.4.2"), "-m", "release" })
  git(seed, { "remote", "add", "origin", w.origin })
  git(seed, { "push", "-q", "origin", "main", "--tags" })
  shell.run({ "git", "clone", "-q", w.origin, w.work }, { env = GIT_ENV, check = true })
  w.project = w.work .. "/" .. w.dir

  -- Run one phase in the project directory. env: INPUT_*, ACTIONS_* and FAKE_* overrides.
  function w.run(phase, env)
    local output = root .. "/github_output"
    fs.write(output, "")
    local e = {
      PATH = w.bin .. ":/usr/bin:/bin",
      GITHUB_OUTPUT = output,
      FAKE_LOG = w.log,
      FAKE_NEXT_VERSION = "1.4.3",
    }
    for k, v in pairs(GIT_ENV) do e[k] = v end
    for k, v in pairs(env or {}) do e[k] = v end
    local r = shell.run({ "bash", SCRIPT, phase }, { cwd = w.project, env = e, merge_stderr = true, timeout = "30s" })
    local out = {}
    for _, l in ipairs(lines(fs.read(output))) do
      local k, v = l:match("^([%w_%-]+)=(.*)$")
      if k then out[k] = v end
    end
    return { code = r.code, log = r.stdout, out = out }
  end

  -- Every pnpm call so far: { dir, args... }.
  function w.calls()
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do out[#out + 1] = split(l, "\31") end
    return out
  end

  -- What git holds, locally and on origin, to compare before and after a run.
  function w.snapshot()
    return {
      head = trim(git(w.work, { "rev-parse", "HEAD" })),
      local_tags = git(w.work, { "tag", "-l" }),
      origin_main = trim(git(w.origin, { "rev-parse", "main" })),
      origin_refs = git(w.origin, { "for-each-ref", "--format=%(refname) %(objectname)" }),
      status = git(w.work, { "status", "--porcelain" }),
    }
  end

  return w
end

local function opts(covers)
  return { requires = { "bash", "git" }, covers = covers }
end

local function block(action, name)
  local s = action:find("    %- name: " .. name:gsub("%p", "%%%0") .. "\n")
  local e = action:find("\n    %- name:", s + 1) or action:find("\n# Define the branding", s + 1)
  return action:sub(s, e)
end

local TOKEN_ENV = {
  ACTIONS_ID_TOKEN_REQUEST_TOKEN = "token",
  ACTIONS_ID_TOKEN_REQUEST_URL = "https://token.invalid/request",
}

-- ── the steps ────────────────────────────────────────────────────────────────────────────────

prova.test("action.yml runs each step, in order", opts({ D .. "steps-wired" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")

  local order = {}
  for step in action:gmatch("\n    %- name: ([^\n]+)") do order[#order + 1] = step end
  t:expect(table.concat(order, " | ")):equals(
    "Check id-token permission | Bump Version and Compute Tag | Commit and Tag Release")

  local phases = {}
  for phase in action:gmatch('scripts/cut%-tag%.sh" ([%a%-]+)') do phases[#phases + 1] = phase end
  t:expect(table.concat(phases, " ")):equals("check-id-token bump")

  for run in action:gmatch("run: ([^\n]+)") do
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end
  t:expect(action, "no step is conditional"):never():contains("\n      if:")

  local bump = block(action, "Bump Version and Compute Tag")
  t:expect(bump):contains("id: version")
  t:expect(bump):contains("working-directory: ${{ inputs.project-path }}")
  t:expect(bump):contains("INPUT_VERSION_LEVEL: ${{ inputs.version-level }}")
  t:expect(block(action, "Check id-token permission"), "the check runs in the repository root")
    :never():contains("working-directory")

  t:expect(action):contains("  version:\n    description: \"The new version number\"\n    value: ${{ steps.version.outputs.version }}")
  t:expect(action):contains("  tag:\n    description: \"The new tag that was created\"\n    value: ${{ steps.version.outputs.tag }}")
  t:expect(action):contains("  version-level:\n    description: \"Version level to bump (patch, minor, or major)\"\n    required: true\n    default: \"patch\"")
end)

-- ── the id-token permission ──────────────────────────────────────────────────────────────────

prova.test("without id-token: write, the action stops before the bump", opts({ D .. "id-token-required" }), function(t)
  local w = world(t)
  local missing = {
    {},
    { ACTIONS_ID_TOKEN_REQUEST_TOKEN = "token" },
    { ACTIONS_ID_TOKEN_REQUEST_URL = "https://token.invalid/request" },
    { ACTIONS_ID_TOKEN_REQUEST_TOKEN = "", ACTIONS_ID_TOKEN_REQUEST_URL = "https://token.invalid/request" },
  }
  for i, env in ipairs(missing) do
    local r = w.run("check-id-token", env)
    t:expect(r.code, "case " .. i):equals(1)
    t:expect(r.log):contains("::error title=Missing id-token: write permission::js-pnpm-cut-tag requires 'id-token: write'")
    t:expect(r.log):contains("  permissions:\n    contents: write\n    id-token: write\n")
  end
  local ok = w.run("check-id-token", TOKEN_ENV)
  t:expect(ok.code, ok.log):equals(0)
  t:expect(ok.log):equals("")
  t:expect(#w.calls(), "the check ran pnpm"):equals(0)

  -- The check is the first step, so a failure there stops the job before the bump.
  local action = fs.read(prova.root .. "/action.yml")
  t:expect(action:find("check%-id%-token") < action:find('cut%-tag%.sh" bump'), "the check comes first"):is_true()
end)

-- ── the bump ─────────────────────────────────────────────────────────────────────────────────

prova.test("each level runs pnpm version LEVEL --no-git-tag-version", opts({ D .. "bump-via-pnpm" }), function(t)
  for _, level in ipairs({ "patch", "minor", "major" }) do
    local w = world(t)
    local r = w.run("bump", { INPUT_VERSION_LEVEL = level })
    t:expect(r.code, r.log):equals(0)
    local calls = w.calls()
    t:expect(#calls, level):equals(1)
    t:expect(table.concat(calls[1], " ", 2)):equals("version " .. level .. " --no-git-tag-version")
    t:expect(r.log):contains("Bumping version with level: " .. level)
  end
end)

prova.test("in a monorepo, pnpm runs in project-path and bumps only that package.json", opts({ D .. "bump-via-pnpm" }), function(t)
  local w = world(t, { dir = "packages/web", version = "0.9.0" })
  local r = w.run("bump", { INPUT_VERSION_LEVEL = "minor", FAKE_NEXT_VERSION = "0.10.0" })
  t:expect(r.code, r.log):equals(0)
  t:expect(w.calls()[1][1]):contains("/work/packages/web")
  t:expect(w.snapshot().status):equals(" M packages/web/package.json\n")
  t:expect(r.out.version):equals("0.10.0")
end)

prova.test("version-level is split into arguments, never run", opts({ D .. "level-is-data" }), function(t)
  local w = world(t)
  local r = w.run("bump", { INPUT_VERSION_LEVEL = "prerelease --preid rc", FAKE_NEXT_VERSION = "1.4.3-rc.0" })
  t:expect(r.code, r.log):equals(0)
  t:expect(table.concat(w.calls()[1], "|", 2)):equals("version|prerelease|--preid|rc|--no-git-tag-version")

  local marker = w.root .. "/pwned"
  w.run("bump", { INPUT_VERSION_LEVEL = "patch$(touch " .. marker .. ")" })
  t:expect(fs.exists(marker), "version-level ran as shell code"):is_false()
end)

prova.test("version and tag are read back from package.json", opts({ D .. "outputs-from-package-json" }), function(t)
  local w = world(t)
  local r = w.run("bump", { INPUT_VERSION_LEVEL = "major", FAKE_NEXT_VERSION = "2.0.0" })
  t:expect(r.code, r.log):equals(0)
  t:expect(fs.read(w.project .. "/package.json")):contains('"version": "2.0.0"')
  t:expect(r.out.version):equals("2.0.0")
  t:expect(r.out.tag):equals("v2.0.0")
end)

prova.test("a failed pnpm version fails the step and sets no output", opts({ D .. "failed-bump-fails" }), function(t)
  local w = world(t)
  local r = w.run("bump", { INPUT_VERSION_LEVEL = "sideways", FAKE_PNPM_EXIT = "1" })
  t:expect(r.code):never():equals(0)
  t:expect(r.out.version):equals(nil)
  t:expect(r.out.tag):equals(nil)
  t:expect(fs.read(w.project .. "/package.json")):equals(package_json("1.4.2"))
end)

prova.test("the bump commits, tags and pushes nothing", opts({ D .. "bump-leaves-git-alone" }), function(t)
  local w = world(t)
  local before = w.snapshot()
  t:expect(before.status):equals("")
  local r = w.run("bump", { INPUT_VERSION_LEVEL = "patch" })
  t:expect(r.code, r.log):equals(0)
  local after = w.snapshot()
  t:expect(after.head, "a commit was made"):equals(before.head)
  t:expect(after.local_tags, "a tag was made"):equals(before.local_tags)
  t:expect(after.origin_main, "origin's main moved"):equals(before.origin_main)
  t:expect(after.origin_refs, "origin's refs changed"):equals(before.origin_refs)
  t:expect(after.status):equals(" M package.json\n")
  t:expect(trim(git(w.work, { "diff", "--numstat" }))):equals("1\t1\tpackage.json")
end)

-- ── the release ──────────────────────────────────────────────────────────────────────────────

prova.test("the release step gets the tag and the commit message", opts({ D .. "release-delegated" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")
  t:expect(block(action, "Commit and Tag Release")):contains(table.concat({
    "      uses: p6m-actions/p6m-release-action@v2",
    "      with:",
    "        tags: ${{ steps.version.outputs.tag }}",
    '        commit_message: "[skip ci] Bump version to ${{ steps.version.outputs.version }}"',
  }, "\n"))
end)
