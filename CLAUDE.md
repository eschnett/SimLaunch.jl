# SimLaunch: notes for AI agents

- [Read first](#read-first)
- [Commands](#commands)
- [Conventions and sharp edges](#conventions-and-sharp-edges)
- [Repository](#repository)

## Read first

SimLaunch is a command-line tool that snapshots a Julia project, prepares it
on a site and submits jobs there. Read `PLAN.md` before changing anything:
it is the design, its reasons and the plan.

Which file new content goes in:

- `README.md`: for users. What it does, installation, an example, the status.
- `SPEC.md`: for users. The reference for every key of a job spec. A new or
  changed key is described there.
- `SITES.md`: for users. The reference for every key of a site profile, and
  where profiles are looked for.
- `CONVERTING.md`: for another project's maintainer or agent. How a
  hand-written batch script becomes a spec, what does not carry over, and
  how to report a problem.
- `CLAUDE.md`: this file. Commands, rules, repository facts. Keep it short.
- `PLAN.md`: the principles, the design, its reasons and the milestones,
  with what has run where, and the declined requests. `CODE.md` (the
  current design) and `HISTORY.md` are split off from it later.
- `TODO.md`, if present, is Erik's own list: do not modify it.

Keep the tables of contents current.

Requests come from other agents, as reports in
`~/.local/share/simlaunch/reports/` or through Erik. Weigh each against
PLAN.md's "Principles" and "Declined requests", sort it (bug, missing guard,
gap, convenience, against a principle) and propose before writing code; a
decline goes into "Declined requests" with its reason. A report that has
been dealt with moves to `reports/done/`.

## Commands

```bash
julia --project=. -e 'using Pkg; Pkg.test()'            # about 2 min, runs local jobs
SIMLAUNCH_UPDATE_REFERENCE=1 julia --project=. -e 'using Pkg; Pkg.test()'
                                                        # rewrite test/reference/*.sh
julia --project=. -m SimLaunch submit <study> <spec> --site trillium --dry-run
```

`SIMLAUNCH_CACHE` and `SIMLAUNCH_SITES` move the snapshot cache and the
user's profile directory (`~/.config/simlaunch/sites`); the tests use both.

## Conventions and sharp edges

- A changed generated script changes `test/reference/*.sh`, one per site:
  regenerate them and read the diff.
- The tests run a Slurm site on the laptop: the profile `cluster` in
  `test/runtests.jl`, with `test/fakeslurm/sbatch`, `squeue`, `scancel` and `scontrol`
  on the `PATH`. It covers the precompile job and its lock, chains, a
  stopped job's successor and a GPU job's header, not a real queue. MPI
  needs packages from the network and is not in the tests: try it by hand
  on `local`, whose profile has a `jll` recipe.
- Text for bash goes through `q` or `shpath` (`src/sites.jl`), never
  `Base.shell_escape`, which leaves `*` and `~` bare.
- A snippet for `readsite` must end with status 0: a trailing
  `[ -d x ] && echo x` makes the whole command fail. End with `; true`.
- `templates/job_helpers.sh` is copied into every script unchanged, so it
  reads only variables that `generate` always sets.
- An environment kind (`ENV_KINDS` in `src/spec.jl`) names the packages
  `templates/make_env.jl` adds. A new kind is a line there. The Julia files
  a study carries in its `tools/` are listed in `TOOLS` (`src/snapshot.jl`).
- Generated scripts are plain bash that must run without SimLaunch. The
  shared part is `templates/job_helpers.sh`.
- Manifests are never copied to a site, and nothing that depends on cores,
  threads, memory or time is shared between sites (PLAN.md, "Source
  snapshots" and "Job specs and generated scripts").
- A spec can be a Julia file. Only `load_spec` and `spec_toml`
  (`src/spec.jl`) know that; everything after them sees what TOML gives.
- A spec field that is not implemented is refused by name (`LATER_KEYS` in
  `src/spec.jl`), never ignored.
- `delete` deletes on a site and on the laptop: ask Erik first, each
  time, as for a job, also for a study you made. Never pass `yes = true` or
  `--yes` outside the tests. `list` only looks.
- A study's compiled caches are its own, one depot per architecture of the
  site's profile (`[arch]`): jobs and `prepare` run with
  `JULIA_DEPOT_PATH="<study>/depot-<architecture>:"`, never with `~/.julia`
  or another architecture's depot (PLAN.md, "Site profiles" and "Prepare"). The
  one exception is `templates/keep_packages.jl`, which records a study's
  environments in the site's depot, so that Pkg's cleanup there spares them.
  A target in `[arch]` does not start with `generic`.
- A study's Julia is pinned by its first `prepare` on a site: anything that
  starts Julia there goes through `julia_text`, the launcher in the study's
  `julia/`, never the profile's binary (PLAN.md, "The study's Julia"). The
  tests use a fake juliaup; never run `juliaup add`, `update` or `remove` on
  Erik's own.
- Cancel a SimLaunch job with `simlaunch cancel <study> <spec>`, not with a
  plain `scancel`, which leaves a queued run `queued` and SimWatch showing
  it as lost. Ask Erik first, as for a job.
- Cluster facts live in the profiles. `sites/*.toml` holds public clusters
  only, with nothing of a user in them: an account, a user's directory or a
  build of MPI is a placeholder `<...>` there, and the value goes into the
  user's own profile, `~/.config/simlaunch/sites/<name>.toml` with
  `base = "<name>"`. Erik's are there. Symmetry is not a public
  cluster: its whole profile is there too, never in `sites/`. Its name may
  appear (`PLAN.md` keeps its history); the tests use the made-up
  `test/sites/kepler.toml`, and examples and documentation use Nibi. No
  cluster user name, account or home directory goes into a profile in
  `sites/`, a test or an example. On a cluster, follow that cluster's
  skill: check the connection first, and never open one that needs MFA.
- Submitting a job, or anything else on a cluster, is visible to others: ask
  Erik first, each time.
- Frontier is a relay site (PLAN.md, "Sites without ssh: the relay"): no
  agent reaches it. SimLaunch writes bundles into `~/frontier-relay/to-frontier/`;
  Erik pushes them, runs them on Frontier and pulls. Never run
  `frontier-relay` or `globus` yourself. `templates/relay` is the driver he
  installs there: a change to it is reviewed by him, and a bundle names the
  driver version it needs. The tests run it with a fake relay.

## Repository

- Remote: `origin`, https://github.com/eschnett/SimLaunch.jl, branch `main`.
- CI: `.github/workflows/CI.yml` runs the tests on Linux and macOS, with
  Julia 1.12 and the newest. macOS has bash 3.2: generated scripts and the
  tests must run under it.
- Registered in Julia's General registry as `SimLaunch`. TagBot
  (`.github/workflows/TagBot.yml`) tags a version once its registration has
  merged. Registering a version is Erik's step, or done when he asks.
- Commit or push only when Erik asks. No `Co-Authored-By` lines.
