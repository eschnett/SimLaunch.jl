# SimLaunch: design and plan

2026-11-16 · Erik Schnetter

The design of SimLaunch, its reasons and its milestones. Milestones 1 to 3
are implemented, and milestone 4, the migration of the existing scripts, is
under way; [Plan and open questions](#plan-and-open-questions) says what has
run where.

**Contents**

- [Summary](#summary)
- [Principles](#principles)
- [The problem](#the-problem)
- [What the other packages need](#what-the-other-packages-need)
- [Concepts](#concepts)
- [Site profiles](#site-profiles)
- [Source snapshots](#source-snapshots)
- [Prepare](#prepare)
- [Job specs and generated scripts](#job-specs-and-generated-scripts)
- [Submit, status, fetch and restarts](#submit-status-fetch-and-restarts)
- [Immutable outputs and restarts](#immutable-outputs-and-restarts)
- [Sites without ssh: the relay](#sites-without-ssh-the-relay)
- [A session with the tool](#a-session-with-the-tool)
- [Implementation](#implementation)
- [Migrating the existing scripts](#migrating-the-existing-scripts)
- [Non-goals](#non-goals)
- [Declined requests](#declined-requests)
- [What has run where](#what-has-run-where)
- [Plan and open questions](#plan-and-open-questions)

## Summary

SimLaunch is one small command-line tool, `simlaunch`, that takes a Julia
project from the laptop to any of nine sites and back: `local`, `symmetry`,
`nibi`, `fir`, `rorqual`, `trillium` (CPU), `trillium-gpu`, `lumi` and, through a
relay, `frontier`. It copies an immutable snapshot
of every modified package, instantiates and precompiles in the right place,
generates the batch script from a short job spec and a site profile, submits
it with SimWatch, and fetches the results.

Symmetry is Perimeter Institute's cluster and is not public. Its profile is
not part of SimLaunch: it is with its users, in
`~/.config/simlaunch/sites/symmetry.toml`. This plan names it because much of
SimLaunch was first tried there; the profiles in `sites/` and the examples
are for public clusters.

The tool runs on the laptop only. On the clusters it leaves plain files: a
source tree, a bash batch script and an output directory. Nothing of its own
has to be installed or kept running there.

A study's sources are the same on every site; its setup is not. Each site
resolves its own manifests (the laptop takes Metal, Symmetry takes CUDA), and
a job spec keeps everything that depends on cores, threads, memory or time in
a table per site.

Everything a job writes is immutable once the job has ended. Every job writes
a directory of its own, a restart reads its predecessor's checkpoint without
touching its files, and combining a chain's outputs is a separate step. The
tool enforces this by default, with a per-spec opt-out for drivers not yet
converted.

It replaces knowledge that now lives in four skills and about forty
hand-written scripts across five projects: TreeAMR's 13 benchmark scripts,
TreeWaveOLDG's 11 job scripts, TreeGRRMHD's suite script,
TreeGeneralizedHarmonic's (`symmetry-run.sh`, `ci/full-suite-symmetry.sh`,
the `bench/symmetry_mpi_*.sh` family), XCTS (`copy-to-symmetry.sh`,
`launch.sh`, `run.sh`) and the per-study scripts written in scratch
directories. The design follows SimFactory's machine database and simulation
layout, without its Cactus-specific parts.

**Order of work:** a first version that runs step S1's sweep on Trillium and
the laptop (done); then the other sites and the device environments (done,
except for two runs that wait on Nibi and on Symmetry's CPU nodes); then
queue rules, status, fetch and restarts; then the existing scripts are
rewritten on top of it one at a time.

## Principles

What SimLaunch holds to. Every request, from Erik or from an agent that
uses SimLaunch, is weighed against these. A request that breaks one is
declined ([Declined requests](#declined-requests)), or it changes the
principle here, on purpose and with its reason.

1. **A study is one snapshot, never changed.** Its name stands for exactly
   the sources it was taken from, on every site, so a result can always be
   traced to its code. A changed source, even one script, is a new study.
   `prepare` and `submit` refuse a site's copy that is not the snapshot.
   Only `tools/`, SimLaunch's own files, is written again by `prepare`.
2. **Outputs are immutable once their job has ended.** Every job writes a
   directory of its own; a restart reads its predecessor's checkpoint
   without touching it; combining is a step of its own.
3. **Sources are shared between sites; setup is not.** Each site resolves
   its own manifests, and cores, threads, memory and time are in a table
   per site. Manifests and compiled caches never go from one site to
   another.
4. **A study compiles for itself:** one depot per architecture of the site,
   never `~/.julia` or another study's. The exception is PoCL's kernel
   cache, which keys a kernel by its content and is shared by a site's
   studies ([Prepare](#prepare), "PoCL's kernel cache").
5. **The laptop keeps the record; a site keeps plain files.** Nothing on a
   cluster has to be installed or kept running. Generated scripts are plain
   bash, for bash 3.2 too, and run without SimLaunch. There is no daemon
   and no database. The one exception is a relay site's driver, one bash
   script that the user installs and runs by hand
   ([Sites without ssh: the relay](#sites-without-ssh-the-relay)).
6. **Refuse, never guess, never ignore.** A key that is not implemented is
   refused by name. A job a site cannot hold is refused before it reaches
   the queue, with the reason and the way out. Where something is left out
   on purpose, a scan's thread counts that do not fit a node, it is said.
7. **Where and how, not what.** SimLaunch decides where and how a command
   runs, and nothing about what it computes. Drivers parse their own
   arguments. Repetition in a spec is written in Julia, not in a template
   language of SimLaunch's.
8. **What others see is the user's step.** Submitting, cancelling and
   deleting on a site happen when the user asks, and an agent asks the user
   first, each time. SimLaunch never pushes, posts or files anything.
9. **Facts about a cluster live in its profile**, not in the code. The
   profiles in `sites/` are public clusters with nothing of a user in them.
10. **Few concepts.** A new key, command or flag has to show that the
    existing ones cannot do the job. Extending a concept is better than
    adding one, and replacing one is better than both. A refusal with a
    clear message is better than a feature that makes a mistake convenient.

## The problem

Every new job re-derives the same cluster facts, and the mistakes show up
hours later in a queue. The sites differ in almost every dimension a job
script touches:

| | Symmetry | Nibi | Trillium CPU | Trillium GPU |
| --- | --- | --- | --- | --- |
| User | `eschnetter` | `eschnett` | `eschnett` | `eschnett` |
| Connection | local tunnel | MFA master | MFA master | via `trig-login01` |
| Account | none | `def-eschnett` | `def-eschnett` | `def-eschnett` |
| Partition | must be chosen | must not be given | `compute` or `debug` | `compute`, `debug`, `compute_h200`, … |
| Node | 64 cores, whole node | 192 cores, by core or node | 192 cores, whole node | 24 cores per H100 |
| Memory | `--mem` required on H200 | 256 MB/core default | whole node | fixed per GPU |
| Login node CPU | Intel, unlike compute | Sapphire Rapids, unlike compute | same as compute | same as compute |
| Precompile on | a compute node | a compute node | the login node | `trig-login01` |
| Compute internet | yes | yes | no | no |
| `/home` in jobs | writable | writable | read-only | read-only |
| Environment into job | passed | passed | `--export=NONE` | `--export=NONE` |
| Multi-GPU MPI | HPC-X, `--bind-to none` | system Open MPI, patched Julia | mpi_abi_wrapper, patched Julia | not yet set up |

Step S1 of TreeGeneralizedHarmonic alone (2026-11-15) hit five of these:

- XCTS takes six sibling checkouts through `../` path sources, and finding
  and copying them was done by hand, twice.
- The Nibi sweep had to be rewritten for Trillium: no precompile in the job
  (read-only depot), no core or memory requests, an offline flag.
- Both CPU clusters were down at once; moving a study meant a new tree, a new
  script and a new SimWatch directory.
- Symmetry's suite cannot run with `JULIA_EXCLUSIVE=1`, `mpi_tests.jl` needs
  `HYDRA_LAUNCHER=fork` inside SLURM, and a pre-empted `h200preq` job can end
  `FAILED` instead of requeued. Each is a line in `CLAUDE.md` that a new
  script must remember.
- Rsyncing changed sources into a directory whose jobs are running rewrites
  the package image they have mapped. Every long study therefore needs its own
  remote directory, which is a convention, not a guarantee.

## What the other packages need

TreeAMR (13 scripts), TreeGRRMHD (2) and TreeWaveOLDG (11) all fit the
design, and they need seven things beyond TreeGeneralizedHarmonic's and
XCTS's scripts. Each is in the section named in the last column.

| Need | Who | Example | Where |
| --- | --- | --- | --- |
| Several versions of a package in one job, on one node | TreeAMR, TreeWaveOLDG | `symmetry_nested.sh` with `TREEAMR_NESTED_VERSIONS="base=… step1=… step2=…"`; `benchmark.sh`'s baseline repository | Source snapshots: variants |
| An environment that develops the package and adds others, leaving its `Project.toml` alone | all three | CUDA beside the package (`symmetry_gpu.sh`, `gpu.sh`); the test dependencies with relative sources made absolute (`symmetry_copies.sh`); TreeWaveOLDG's `bin/Project.toml` | Prepare: environments |
| Runs one after another, each a SimWatch stage, rows kept as printed | TreeAMR, TreeWaveOLDG | thread scans at 1, 8, 16, 32 and 64; `prescribed.sh`'s stage per run | Job specs: sequential runs |
| Placement in a node: pinned threads, a rank per NUMA domain, a fixed node, perf counters | TreeAMR, TreeWaveOLDG | `symmetry_mpi.sh` binds rank i of R to domain i·8/R; `symmetry_affinity.sh` on cn099 | Job specs: placement |
| Several MPI builds, rank counts and nodes | TreeAMR | MPICH_jll under `srun --mpi=pmi2` against HPC-X's `mpiexec`; 1 to 8 ranks on one node, then 2 and 4 nodes | Job specs: MPI |
| A Julia version and flags per run | TreeGRRMHD | its suite at `julia +1.13` and at the release, and with `--check-bounds=yes` | Job specs: per-run fields |
| A step after the runs, inside the job | TreeAMR, TreeWaveOLDG | `mpitable.awk`'s weak-scaling table; rows echoed at the end of the log | Job specs: `[after]` |

The rest was covered already. TreeGRRMHD's per-commit suite is
TreeGeneralizedHarmonic's script with another queue (`amddebugq`, since its
suite takes 12–21 minutes). Every TreeWaveOLDG script already splits its work
as `prepare` does: develop on the login node, precompile on the node type that
runs. TreeAMR's Float32 device runs on the laptop's Metal are the `local` site
with a `metal` environment.

## Concepts

Five words carry the design: a **site** is where jobs run, described by its
profile; a **study** is one immutable snapshot of a project and its path
packages; a **job** is one batch allocation, generated from a spec; a **run**
is one command inside a job, with its own output directory and SimWatch
status; **fetch** brings a run's results home.

```
on the laptop
  project + its packages ──snapshot──▶ study snapshot          job spec   site profile
  (the worktree and its ../           (taken once, never         │            │
   siblings, as edited)                changed; SHAs and         └──submit────┤
                                       diffs recorded)                        │
                                            │ prepare                         │
on each site                                ▼                                 ▼
                                       prepared copy ───used by───▶ batch job (generated,
                                       (instantiated, precompiled,   then queued; one
                                        no network needed after)     allocation)
                                                                              │
                                                                              ▼
  results in simlaunch-data/<study>/<site>/<run>/ ◀────fetch───────── runs (a scratch
                                                                       directory each,
                                                                       SimWatch, logs)
```

A study may hold several variants of its packages, for comparisons inside one
job. It can be prepared on several sites at once. The sources are then
identical everywhere; the resolved packages and the resources are each
site's own. One spec is submitted to each site, with a table per site for
what differs, and the results come back to one directory per site in the
project.

## Site profiles

Each site is one TOML file, `<name>.toml`, and it is the single place a
cluster fact is written down. The skills then point at the profiles instead
of repeating them. [`SITES.md`](SITES.md) is the reference for every key.

Profiles are in two places. Those of public clusters come with SimLaunch, in
`sites/`, and describe the cluster only: what a user alone knows (the
account, the directories, a build of the cluster's MPI) is a placeholder
there, a string in `<...>`, and a site with a placeholder is refused by
name. A user's own profiles are in `~/.config/simlaunch/sites/` (or
`$SIMLAUNCH_SITES`) and come first. A profile with `base = "<name>"` holds
only what differs from that profile, so a user's `trillium.toml` is a few
lines on top of SimLaunch's. Until 0.1.0 all profiles were in the
repository, with one user's account and directories in them; a registered
package cannot work that way, since its `sites/` is replaced by every
update. A cluster that is not public has its profile with its users only;
the tests use a made-up cluster, `test/sites/kepler.toml`, for what the
public profiles do not cover.

The profile below is the two files merged, as one user sees it.

A profile has six tables. `[connect]` says how to reach the site and how to
check first; `[paths]` where code and output go; `[slurm]` the account and the
kinds of node with their queues; `[julia]` which Julia, which modules and where to precompile;
`[mpi.<recipe>]` how MPI runs are set up and started; `[env]` what every job
exports. Trillium's CPU profile, abbreviated:

```toml
name = "trillium"

[connect]
host = "trillium"
check = "ssh -O check trillium"      # MFA: never open a new connection
hint = "run: ssh -fN trillium"

[paths]
code = "/home/USER/simlaunch/studies"     # read-only in jobs
scratch = "/scratch/USER/simlaunch/studies"

[slurm]
account = "def-NAME"
export_env = false                     # sbatch runs with --export=NONE

[[slurm.nodes]]                        # its one kind of node
name = "cpu"
cores = 192
numa = 8
whole = true
queues = [                             # in the order of preference
  { partition = "debug",   max_time = "1:00:00",  max_nodes = 4, one_at_a_time = true },
  { partition = "compute", min_time = "0:15:00", max_time = "24:00:00" },
]

[julia]
bin = "~/.juliaup/bin/julia"
modules = []                           # a pure Julia job needs none
# no [arch] table: one architecture, so the login node compiles for the compute nodes
compute_internet = false               # prepare fetches everything; jobs run offline

[mpi.mpiabi]                           # Open MPI 4.1.5 through mpi_abi_wrapper
julia = "~/julia-1.13.4-trillium/bin/julia"   # setrpaths-patched: juliaup's cannot load it
modules = ["StdEnv/2023"]
launcher = "srun"
launcher_args = ["--mpi=pmix"]
[mpi.mpiabi.preferences]               # the keywords of MPIPreferences.use_system_binary
library_names = ["/home/USER/openmpi-4.1.5-mpi-abi/lib64/libmpi_abi.so"]
abi = "MPIABI"

[env]
JULIA_PKG_OFFLINE = "true"
```

The other profiles differ where the table above says they do. Symmetry's
has several kinds of node, none of them with the login node's architecture,
which makes `prepare` submit a short precompile job for each it needs, and
per-partition rules: `amddebugq` up to an hour, `amdq` beyond, `h200preq`
only for runs that checkpoint (`preempt = true`), and `h200debugq` never
chained (`chain = false`). Nibi's and Fir's kinds of node have no queues
but a `max_time`, since their submit filters choose the partition. `local`
has no `[slurm]` table at all: its jobs run as background processes under
the same layout.

**Kinds of node.** A cluster's nodes come in kinds that differ in their
shape and their CPU: Symmetry has AMD nodes of 64 cores and 8 NUMA domains,
one AMD node of another generation (cn112) with 384 GB, Intel nodes of 40
cores and 2 domains, H200 nodes and RTX 2080 nodes. A profile lists them as
`[[slurm.nodes]]`, in the order of preference, each with its name, its
shape (`cores`, `numa`, `whole`, `header`, or for GPU nodes a `gpus` table
with the batch option, the cores and memory that go with each GPU and the
most a job gets), its architecture and its queues. A job runs on one kind:
the first CPU kind for a CPU job and the first GPU kind for a GPU job,
unless the spec names another with `node_type`. Symmetry's GPU nodes:

```toml
[[slurm.nodes]]                        # H200, 141 GB
name = "h200"
gpus = { request = "--gres=gpu:h200:%d", cores = 8, mem = "64G", max = 8 }
arch = "h200"
queues = [
  { partition = "h200debugq", max_time = "1:00:00",  max_gpus = 2, chain = false },
  { partition = "h200q",      max_time = "24:00:00" },
  { partition = "h200preq",   max_time = "24:00:00", preempt = true },
]
```

Until 2026-11-19 a profile had one kind of CPU node (`[slurm] node`) and one
of GPU node (`[slurm.gpu]`), and a queue could name another architecture
(`arch`) and be taken only by name (`on_request`), which is how cn112 was
described. That could not describe the Intel nodes, whose cores and NUMA
domains differ too, and a job sent to such a queue with `--queue` could not
be prepared for, since `prepare` had no queue. A queue now belongs to one
kind of node, and a kind other than the first is used only when named, so
`on_request` is not needed.

An MPI recipe names the binary (`jll`: MPICH_jll; `system`: the site's MPI),
the launcher (`srun` with its arguments, or `mpiexec`: the binary's own,
found through MPI.jl), the modules and variables its runs need, a Julia that
can load the site's MPI where juliaup's cannot, and whether its ranks can be
spread over several nodes. Symmetry has three: `jll` (MPICH_jll under
`srun --mpi=pmi2`), `jll-fork` (MPICH_jll's `mpiexec` with Hydra forking the
ranks, for one node and for GPU jobs) and `mpiabi` (HPC-X through mpi_abi_wrapper).

**Architectures.** A site's nodes are not one CPU type, and a compiled cache
is for one. A profile names its architectures in `[arch]`, each with its
`JULIA_CPU_TARGET` (`"native"` for the node's own CPU); each kind of node
names its own as `arch`, and the login node as `[julia] login_arch`:

```toml
[arch]
amd = "znver2"                         # Symmetry's EPYC 7532 and 7543 nodes
zen4c = "native"                       # cn112, an EPYC 8534P, in largememq
intel = "skylake-avx512"               # its Xeon Gold 6148 nodes
h200 = "native"                        # its H200 nodes: Sapphire Rapids
```

- A study has one depot of compiled caches per architecture, and a job sees
  only its own (see "The study's depot").
- `prepare` compiles on the login node for the nodes that share its
  architecture, and in a job on a node of the kind for the others. Fir's
  login and CPU nodes are both Zen 5 (`login_arch = "zen5"`) and its GPU
  nodes Zen 4. A login node that names no architecture has its own,
  `login`: Symmetry's is Intel, and none of its nodes is.
- A profile without `[arch]` has one architecture, `default`, as Trillium's
  two sites, whose login nodes are their compute nodes' CPU.
- An architecture need not be one CPU model. Code for a named CPU runs on
  every CPU with that CPU's features, so neighbouring generations of one
  vendor can share one: Zen 2 code serves Zen 3; Sapphire Rapids code
  should serve Granite Rapids. What a newer node loses that way is not
  measured, so Nibi and Fir keep an architecture per node type for now.
- A precompile job for an architecture runs on the kind of node the jobs
  will use, in the first of its queues that fits. A queue's `header` adds
  batch options to every job in it.
- Symmetry's AMD partitions list cn112, which is another machine: Zen 4c
  with AVX-512, 384 GB and fewer NUMA domains, where the others are Zen 2
  and Zen 3 with 256 GB and 8 domains. The profile keeps every job in them
  off cn112 (`header = ["--exclude=cn112"]`) and describes cn112 as a kind
  of node of its own, `largemem`, with `largememq`, which holds only it. The AMD architecture
  is then Zen 2 code alone. Partitions without cn112 would be the simpler
  fix; that is the site's to make.
- A target does not start with `generic`. A node that cannot run the code
  must refuse the cache, and its job then stops at its precompile check; a
  `generic` part runs everywhere, slowly and without a word.

The reason, found by TreeAMR on Symmetry on 2026-11-17: there was one depot
per study, the AMD nodes compiled into it with
`generic;znver2,clone_all;znver4,clone_all`, and the H200 nodes with their
own CPU. Julia loads any cache that the host can run, whatever
`JULIA_CPU_TARGET` says, which only decides what is built. So the H200
precompile job (601141) found FastPower's cache from the AMD job (601139)
valid through its `generic` part, built nothing, and the H200 jobs ran
x86-64 code without FMA.

Trillium's GPU cluster is a Slurm cluster of its own with its own login node,
so it is a site of its own, `trillium-gpu`. Its `[connect]` table has
`host = "trillium"` for files, since both clusters see the same file systems,
and `via = "trig-login01"` for commands, which run there through the first
connection. Its directories are not the CPU cluster's, since the two prepare
for different CPUs.

A known trap of a site is to become data the generator acts on, for example
`exclusive_breaks_threaded_subprocess = true` on Symmetry, so a test-suite
job is written without `JULIA_EXCLUSIVE`. None is implemented yet: the first
suite job brings the first.

## Source snapshots

A snapshot is a copy of the project and every package it takes by path,
written once and never changed. It is taken once on the laptop, into
`~/.cache/simlaunch/<study>/`, and `prepare` copies that same tree to each
site, so every site of a study runs identical sources. A changed source makes
a new study, so a running job never sees its package image rewritten;
`simlaunch snapshot` refuses a study name that already exists.

The site's copy is checked against the snapshot, by its files' contents
(`cksum`, `check_site_copy` in `src/actions.jl`), by `prepare` and
before each `submit`. Two cases are refused. A file changed on the site by
hand would run code the study's record does not describe, so a script
cannot be refreshed in place: the fix is a new study. And a snapshot taken
again under the name of one whose laptop copy was removed would find the
old one's `prepared` lines and compiled caches on the site and pass for
compiled; `prepare` names both snapshots' times and `simlaunch delete
<study> --site <site>` clears the old one. Files only on the site, such as
manifests and environments, are not compared, nor is `tools/`.

One part of a study does change: its `tools/`, the Julia files of SimLaunch
that set up and check environments and start MPI ranks (`TOOLS` in
`src/snapshot.jl`). Each `prepare` writes the current SimLaunch's copies over
them on the site, so a study snapshotted earlier gets their fixes. They
compute nothing a run reports, and a job that is running has read them
already.

**What goes in.** The tool reads `Project.toml` and `Manifest.toml` and
collects every package with a `path` entry: `[sources]` paths such as XCTS's
six siblings. A package added with `Pkg.develop` alone is named in the
manifest only, and is refused until it has a `[sources]` entry. It follows those
packages' own path sources too. GitHub-pinned packages stay pins by default,
so a run resolves what CI tests; `--snapshot-pins` copies the local checkouts
of named pins instead, for an unpushed change to TreeAMR or SpacetimeMetrics.
When a pinned package has a checkout beside the project (`../<Name>`) whose
commit or working tree differs from the pin, `snapshot` prints a warning that
names the package and the option.

**Layout.** Packages keep their relative positions, so `../HexCGSEM` still
resolves:

```
<code root>/<study>/
  src/XCTS-harmonic/        the project
  src/HexCGSEM/  src/HexMeshes/  src/SpacetimeMetrics/  …
  variants/<name>/src/…     further versions, for comparisons in one job
  envs/<variant>-<kind>/    environments written by prepare
  depot-<architecture>/     the study's compiled caches, one depot per architecture
  snapshot.toml             what was copied, from where, at which commit
  jobs/                     generated batch scripts
<scratch root>/<study>/
  <run>/                    one directory per run, and one per job inside it
```

**Variants.** A study can hold several named versions of the same packages,
for comparisons that must run in one job on one node (two nominally identical
Symmetry nodes have measured 20 % apart).
`simlaunch snapshot . --study nested --variant base=~/src/jl/TreeAMR-main`
writes the second version to `variants/base/src/`, with its own entry in
`snapshot.toml`. A run names its variant; each variant gets its own
environments and its own precompiled image, so the versions differ only in
the package.

**A commit.** `simlaunch snapshot . --study s-a1b2c3d --rev a1b2c3d` copies
the project as a commit holds it, for a suite whose result is that commit's
status. The commit's tracked files are exported with `git archive` into a
temporary directory, so the working tree, its uncommitted changes and its
untracked files do not matter, and nothing in the repository changes. Path
packages in the same repository come from the commit too, also one the working
tree no longer has; a path package in another repository comes from its
working tree, as without `--rev`. Submodules are not exported. Until
2026-11-18 a commit needed a temporary `git worktree` of its own.

**Provenance.** `snapshot.toml` records, per package, the local path, the git
branch and SHA, and whether the tree was dirty; a dirty tree also gets its
`git diff` saved beside it. A package copied from a commit records the SHA
and the `rev` it was given instead. A result can then always be traced to the
exact code that made it, including uncommitted changes, which is the normal
state while a study is being developed.

**What is excluded.** `.git`, every `Manifest.toml`, editor backups, `out/`,
checkpoints and anything listed in a `.simlaunchignore` file.

**Manifests are not copied.** A manifest names what one machine resolved, for
one Julia version: Metal on the laptop, CUDA on Symmetry. Each site therefore
resolves its own in `prepare`, also for a project that tracks its manifest
(XCTS). Identical sources thus do not guarantee identical dependency
versions; `prepare` records what each site resolved and reports the
differences ([Prepare](#prepare)).

**Cost.** A snapshot is a few tens of MB (XCTS's seven trees: 36 MB) and a few
seconds of rsync. A study that is reused for many runs pays it once. Old
snapshots are never removed automatically: `simlaunch delete <study>` removes
one with the study's directories on its sites ("Delete" below).

## Prepare

`simlaunch prepare` makes a snapshot runnable at its site: after it, a job
needs no network, writes nothing to the depot and compiles nothing it did not
compile before. It runs once per study and site, for the specs it is given,
and again only when a spec adds an environment, a Julia version or Julia
flags. Before anything else it pins the study's Julia ("The study's Julia"
below).

1. **Registry and instantiate**, on the login node, with
   `JULIA_PKG_PRECOMPILE_AUTO=0`: `Pkg.Registry.update()`, then
   `Pkg.instantiate()`. The login nodes of all three clusters reach GitHub and
   the package server.
2. **Environments.** A run executes in an environment the tool writes inside
   the study, `envs/<variant>-<kind>/Project.toml`. It `Pkg.develop`s the
   snapshot's packages by path and adds what the spec names: CUDA or Metal,
   MPI and MPIPreferences set to the site's binary, the package's test
   dependencies (its `test/Project.toml`, relative `[sources]` made absolute,
   its `[compat]` bounds kept beside the package's as under `Pkg.test`,
   so a suite runs on a device), a script environment such as TreeWaveOLDG's
   `bin/Project.toml`, or single packages such as `OrdinaryDiffEqLowOrderRK`
   for a benchmark's comparison rows. The package's own `Project.toml` never
   changes, since CI must not install a device package. The default kind is
   the project itself, as the snapshot holds it. A run at another Julia
   version, such as TreeGRRMHD's floor run at 1.13, gets its own copy of its
   environment, since a manifest is written per version. A site's
   `[julia.preferences]` go into every environment the tool writes, in its
   `LocalPreferences.toml` (the package under `[extras]` where the
   environment does not name it), before any package is added: Pkg reads
   them when it picks a package's artifacts, so they cannot wait until the
   package is installed. Frontier's makes AMDGPU.jl use the site's ROCm
   ("ROCm from the site", under the relay below).
3. **Downloads that happen at first use**, fetched now on sites without
   compute-node internet: CUDA's runtime artifacts
   (`using CUDA; CUDA.versioninfo()` on `trig-login01`), and the test
   dependencies. A suite job runs `test/runtests.jl` in the prepared `test`
   environment, not `Pkg.test`, whose sandbox resolves and precompiles when
   the job runs.
   Where a site's nodes are several CPU types under one partition, as
   Symmetry's AMD nodes, their architecture's target makes one cache serve
   them all (`JULIA_CPU_TARGET`, set for the precompile job and for every
   job).
4. **Precompile for each architecture**, once for every combination of
   environment, Julia version and Julia flags the specs name, since
   `--check-bounds=yes` has its own cache. On Trillium, on the login node of
   the matching cluster. On Symmetry and Nibi, whose login nodes have an
   architecture of their own, `prepare` submits a short precompile
   job on the target partition, on the node type of the job that will use it.
   `prepare` can be interrupted while that job waits in the queue; run again,
   it finds the job and continues. An environment that a compute node has
   compiled is not written again by a later `prepare`: the login node would
   compile MPIPreferences anew, and the compute node's caches of MPI would
   be stale (Symmetry, job 600484, which stopped at its check with "not
   precompiled"). The `prepared` file of a depot names each combination
   with the Julia build that compiled it (`julia 1.14.0-beta1`), which
   `prepare` and `submit` ask of the study's pinned Julia: where that no
   longer runs, the combination is not prepared.

**The study's Julia.** A run depends on its Julia version as on its package
versions, and a manifest and a compiled cache are for one Julia. The first
`prepare` on a site therefore pins the exact version of each Julia that the
study uses there, and nothing later moves it: a newer Julia is a new study
(principle 1). Until 2026-12-29 a script called juliaup's launcher, which
chose the version when the job started. Tried on the laptop with 1.12.7 and
1.13.6, a change of the default

- stopped a queued job at its check, with "not precompiled";
- moved a running job to the new Julia at its next run, which compiled inside
  the job and was reported as finished, since only the job's start was checked;
- was hidden by `prepare` run again, which compiled for the new Julia beside
  manifests that still named the old one.

And `juliaup update` deletes the version it replaces at once, also under a
job that runs it, unless another channel names it.

The pin is a file on the site, `<study>/julia/<name>`, a bash script of one
command such as `exec ~/.juliaup/bin/julia +1.13.6 "$@"`, with the version
in a comment (`templates/pin_julia.sh`). `<name>` is `default` for the site's
own Julia, `julia-1.13` for a run's `julia`, `mpi-<recipe>` for a recipe's.
Everything starts Julia through it: `prepare`, precompile jobs, batch
scripts, ranks and `combine`. It is on the site, not in the generated script,
because the laptop cannot ask a relay site for a version, and a bundle that
prepares and submits is written before anything is pinned.

- Where the Julia is juliaup's, `prepare` runs `juliaup add <version>`: a
  channel of an exact version does not move, and an update does not delete
  what it names. The channel must be the same build as the one asked for (its
  `Sys.BINDIR` is compared), so a nightly or a linked channel is refused.
- Any other binary, such as a patched copy, is pinned by its path and its
  version.
- A script checks the version at the job's start and again before every run,
  since a binary can be replaced under a job. `simlaunch-job.toml` records it.
- `prepare` installs a version again that is gone.
- Each site pins its own, as it resolves its own manifests: two sites
  prepared at different times can differ, which `prepare` reports with the
  packages.
- A study prepared before there were pins gets them at its next `prepare`,
  which `submit` asks for: the Julia that is the site's then.
- SimLaunch removes no Julia, since other studies and the user may use it.

**The study's depot.** Every study has Julia depots of its own on each site,
one per architecture of the site's profile,
`<code root>/<study>/depot-<architecture>/`. A job runs with
`JULIA_DEPOT_PATH="<depot>:"`: the study's depot for its nodes'
architecture, then the depots that come with Julia, and not `~/.julia` nor
another architecture's. What the login node compiles for itself while it
writes the environments goes into the login node's depot. Its `compiled/` directory holds the study's
precompiled caches; `packages`, `artifacts`, `registries`, `clones` and
`scratchspaces` are links into the site's depot, since what is installed
there is written once and never changes. The reason is a failure seen on
Trillium on 2026-11-16: with one shared depot, preparing a second study wrote
a newer cache of a package both use (SpecialFunctions), and the first study's
caches, built against the older one, were then rejected and compiled again.
A study's caches are now touched only by its own `prepare`, so they are as
immutable as its sources, and `delete` removes them with the study. The cost
is disk space in the code root: each study compiles its dependencies again
(XCTS-harmonic on Trillium: 104 MB, half a minute).

Pkg cleans a depot by itself about once a week (`Pkg.gc`), and the links make
that dangerous in both directions:

- *The site's depot*, cleaned by any Julia that uses it, loses every package
  and artifact that no environment in the depot's own record
  (`logs/manifest_usage.toml`, `logs/artifact_usage.toml`) needs; in Julia
  1.13 at once, without the week's delay of older ones. A study's environments were recorded in
  the study's depot alone. On Symmetry on 2027-01-02 a run of TreeGRRMHD that was
  pre-empted found four of its packages gone when it started again. `prepare`
  therefore records each environment in the site's depot too
  (`templates/keep_packages.jl`, run with that depot first, the one place where
  SimLaunch does). When a study is deleted its manifest is gone, and the next
  cleanup may take what only it used.
- *The study's depot*, cleaned by a Julia of the study's, would delete through
  the links every package that the study does not use, the user's own among
  them. Every script sets `JULIA_PKG_GC_AUTO=false`.

`prepare` also installs again what such a cleanup has deleted, also in an
environment that is otherwise left as it is. A study prepared before this is
recorded at its next `prepare`.

**PoCL's kernel cache.** KernelAbstractions 0.10 (TreeAMR 0.4) runs its CPU
kernels through PoCL, which compiles each kernel when it is first launched
and caches it on disk, by default in `~/.cache/pocl`. On Trillium the home is
read-only in jobs, PoCL cannot make that directory, and then offers no device
at all: every kernel failed with `type Nothing has no field
max_compute_units` (TreeWaveOLDG's gate, job 3138203, and
TreeGeneralizedHarmonic's, 3138194, 2026-12-16), and a probe job with
`POCL_CACHE_DIR` on scratch found the device (3138204). Every job and every
`prepare` therefore exports `POCL_CACHE_DIR=<scratch root>/.pocl/<architecture>`,
on every site: on scratch, which jobs can write everywhere, and shared by
the site's studies, the one compiled cache that is shared (principle 4).

For a few days it was each study's own, as the depot is. That made every
gate, a new study for each commit, compile all its kernels again, and
TreeGRRMHD's tabulated kernels take 14 minutes cold in PoCL against a gate
job of 20 (474 s warm). Unlike Julia's caches, PoCL's is not invalidated
by another study's, since it looks a kernel up by a hash of

- the kernel's SPIR-V, byte for byte, which every change of the Julia code,
  a package or Julia version, or a flag such as `--check-bounds` changes;
- PoCL's build: its version, which the jll tags with a hash of its patch
  series for this purpose (`7.2~julia-<hash>`), the LLVM version and its
  kernel library's hash (the build time is fixed in the jll);
- the build options, `POCL_EXTRA_BUILD_FLAGS`, `POCL_WORK_GROUP_METHOD`;
- the CPU, by LLVM's name for it, which is all code generation is given;
- per kernel, the local size it was specialized for.

Writes are renamed into place, so parallel jobs are safe. Two inputs are
not in the key, read in PoCL 7.2 (the jll's source, 2026-12-16): `POCL_VECTORIZER_FORCE_VECTOR_WIDTH`
(and the rarely used `POCL_KERNELLIB_NAME`, `POCL_BITCODE_FINALIZER`), so a
run that sets it names a `POCL_CACHE_DIR` of its own in its `vars`; and a
rebuild of the jll that moves PoCL's source or a build flag without changing
a patch, which keeps the key and would load what the earlier build compiled.
`POCL_MAX_WORK_GROUP_SIZE` is safe: it limits the local sizes a launch uses,
and nothing compiled depends on it. The directory is hidden, so that `list`
does not take it for a study. `delete` leaves it, and nothing else removes
it: it is emptied by hand, also after a doubtful PoCL update.

**The precompile lock.** Two of the tool's jobs never precompile into one
depot at once. The lock is a directory in the study's depot for the
architecture, `depot-<architecture>/precompile.lock`, made by `prepare` over
ssh (`mkdir` is atomic), holding the precompile job's ID and removed by that
job's exit trap; a lock whose job `squeue` no longer knows is stale and is
taken over. It is held from before the job is submitted, so also while the
job waits in the queue. Another study, or the same study's jobs for another
architecture, are not kept waiting: the lock was one per site while all
studies shared a depot, and a job that waited 14 minutes in `h200debugq`
then held up every other `prepare` on Symmetry. What a precompile job
fetches into the site's own depot (packages, artifacts) is not locked, as
it never was against the login node's part of a `prepare`. The lock binds only what the tool submits. A hand-written script
that precompiles, such as `ci/full-suite-symmetry.sh` before it is migrated,
does not see it.

**Resolved versions.** The manifests `prepare` writes stay on the site, in
the study's `envs/` and beside the project for the default kind. They are not
resolved again once prepare has succeeded, and they are fetched with every
run's results. `prepare` prints the packages whose versions differ from the
study's other prepared sites, so a difference is seen before the jobs run.
It cannot remove one: a site may be unable to install what another resolved.

Prepare writes its log to `<scratch root>/<study>/prepare.log`. `submit`
refuses a job whose study is not prepared on that site, or whose spec names a
combination prepare has not compiled, and says which. The generated script
checks the same when the job starts (`Base.isprecompiled` under each run's
Julia and flags) and fails at once, since a stale cache on a read-only depot
otherwise means a silent compile in every run.

## Job specs and generated scripts

A job spec says what to run and what it needs; the site profile turns it into
a batch script. What to run is the same on every site. What it needs is not:
time, threads, memory, the split of a node among the runs and the device
environment follow the site's hardware, so they sit in a table per site.
Moving a study to another site means adding that site's table, not writing a
new script.

The spec is a TOML file kept with the study's sources, for example
`jobs/s1-sweep.toml`. Its scripts run in the study's project, or with
`project` in another project of the study, named by its path from the
study's project as in `[sources]`: `"coupled"` for a subproject, as
TreeGRRMHD has, or `"../HexCGSEM"` for a sibling. A spec in the repository
then works from every checkout, whose folder names the project's directory in
the snapshot (`src/markdown-cleanup-b56a27/` from a worktree). Until
2026-11-18 `project` was relative to the study's `src/`. Step S1's sweep, which ran on Nibi and Trillium
from two hand-written scripts:

```toml
name = "sweep1"
# project = "coupled"               # another project of the study, relative to its own
checkpoints = false                 # true: a chain of jobs, one directory each
blas_threads = 1

[site.trillium]                     # a 192-core node: the six runs side by side
time = "3:00:00"
resources = { nodes = 1 }           # or { gpus = 1 }, { gpus = 4 } with ranks per run
mode = "parallel"                   # default "sequential"
threads = 32                        # per run
pin = false                         # true: JULIA_EXCLUSIVE + srun --cpu-bind=none
env = "default"                     # or "cuda", "test", "test+cuda", … built by prepare

[site.nibi]                         # the same node size
time = "3:00:00"
resources = { nodes = 1 }
mode = "parallel"
threads = 32

[site.local]                        # the laptop: one run after another
mode = "sequential"

[[run]]
label = "p6"
cmd = "examples/harmonic_single.jl p=6"

[[run]]
label = "p8r2"
cmd = "examples/harmonic_single.jl p=8 M=4 M_h=4 M_f=4 M_i=4 M_s=8"
# … four more
```

**A spec in Julia.** A spec file that ends in `.jl` is evaluated, and the
value of its last expression is the spec, as named tuples or dictionaries.
`load_spec` turns it into what a TOML file gives, and nothing after it
knows the difference. The need is TreeAMR's: its `nested-gpu` spec was 241
lines of `[[run]]` tables that differ in version, GPUs, MPI, path and
round. A key for a product of runs was considered and rejected: it needs
substitution and quoting, then exclusions, then conditions and variables,
which is a language. Julia is one already, and data, not text put into a
TOML string, needs no quoting. The file is evaluated in a module of its
own with the standard library only, must give the same spec each time, and
`submit` keeps what it evaluated to, as TOML, beside the batch script.

**Per site.** `time`, `resources`, `mode`, `threads`, `pin`, `env`, memory
and the placement fields are read from `[site.<name>]`. A value at the top
level is a default for every site, meant for what does not depend on
hardware. A site without a table gets its profile's defaults (one node,
sequential runs, the default environment) and must be given a `time`.
`threads` defaults to the allocation's cores in sequential mode, and to the
cores divided by the runs in parallel mode. `submit` checks the result
against the profile and refuses a job that asks for more cores, memory or
GPUs than its allocation holds, such as six runs of 32 threads on a 64-core
Symmetry node.

**Parallel or sequential.** `mode = "parallel"` starts every run at once with
its share of the cores, as the S1 sweep did. `mode = "sequential"`, the
default, runs them in order, each a SimWatch stage of the job, as every
TreeAMR and TreeWaveOLDG script does. Either way each run's output goes to its
own directory as it is printed, so a job that runs out of time keeps what it
measured, and the job log echoes it at the end.

**Per-run fields** override the job's: `variant`, `env`, `threads` (a list
expands into a scan, `threads = [1, 8, 16, 32, 64]`), `julia_args`
(`["--check-bounds=yes"]`), `ranks`, `nodes`, `placement`, `mpi`, `prefix`,
and `vars` for environment variables a script reads, such as TreeWaveOLDG's
`TREEWAVEOLDG_RUNS`. A run's `julia` (`"1.13"`, a version or a juliaup
channel) runs it with the binary the site's profile names for that version
in `[julia.versions]`, or else as juliaup's channel, `<bin> +1.13`, at the
exact version the study's first `prepare` found there, in an
environment of its own per version (`envs/default-julia1.13/`). An MPI
recipe with a Julia of its own excludes it. An `[after]` table names one shell command run inside
the job after the last run, for a table such as TreeAMR's `mpitable.awk`. It
runs in the study's output directory, with `PROJECT` and
`SIMLAUNCH_JOBDIRS` (this job's directories) exported, and its output goes
to the job's log. `simlaunch after <study> <spec>` runs the command again
on the login node over each run's newest job directory, for a table that
is wanted again. A script that was wrong when the snapshot was taken runs,
corrected, on the laptop over what `fetch` brought back. Until 2026-11-19
`after --checkout` ran it on the site from a copy of the project as it was on
the laptop; that was dropped, since only a shell command could run there
without instantiating the copy, and its output came from code in no
snapshot.

**Environments.** `env` names kinds joined by `+`: `cuda` and `metal` add
the device package, `test` the project's test dependencies, `mpi` MPI.jl set
to the run's recipe. A run with `mpi` gets the `mpi` kind by itself, and an
environment of its own per recipe, `envs/<variant>-<kinds>-<recipe>/`.

**Placement.** `pin = true` is `JULIA_EXCLUSIVE=1` with
`srun --cpu-bind=none` and `-t N,0`. `placement = "numa"` binds rank i of
the R on its node to the D/R NUMA domains from i·D/R on, with
`numactl --cpunodebind --membind`; a run without ranks gets domain 0.
Until 2026-11-18 a rank had one domain whatever R was, so 2 ranks used 2
of 8 domains; TreeIOHDF5's checkpoint benchmark, with 1, 2 and 4 ranks a
node, left those runs unbound instead. R must divide D. TreeAMR's scaling
benchmark wants the opposite, one domain a rank at 1, 2, 4 and 8 ranks, so
that only the number of ranks changes: `domains_per_rank = k` binds a rank
to k domains from ⌊i·D/R⌋ on, needs only R·k ≤ D, and is checked again on
the node. Named at the job's level it is for the runs that have a
placement, since a spec also holds runs that bind themselves. D is counted on
the node when the run starts (`numactl -H`), and a node whose domains the
ranks cannot share evenly ends the run at once. The profile's count (8 on Symmetry's EPYC 7543
nodes and on Trillium, 6 on Nibi) is what `submit` checks and what the
default of `threads` comes from. The reason is Symmetry's cn112 (EPYC
8534P), which has fewer than the profile's 8: TreeAMR's nested benchmark
landed there on 2026-11-17, rank 1 asked `numactl` for domain 4 and
exited, and the other ranks waited in MPI for 35 minutes. Ranks under
`srun` are therefore also started with `--kill-on-bad-exit=1`. The two exclude
each other: `JULIA_EXCLUSIVE` binds threads to the cores from 0 on, whatever
`numactl` allows, so a run with `ranks` or `placement` is not pinned.
`node = "cn095"` fixes the node for a benchmark, `sbatch_args =
["--exclude=cn112"]` keeps a job off one, and every job directory records
its Julia version, its host and `lscpu`'s model in `simlaunch-job.toml`, which `fetch` copies
with the results.

**MPI.** `mpi` names a recipe in the site profile, and `ranks` the number of
ranks; `threads` is then per rank. Runs of one job may use different recipes
and rank counts, which is how TreeAMR compares MPICH_jll with HPC-X at 1 to
8 ranks. The batch header asks for as many tasks per node as the largest run
starts there. A run's `nodes` spreads its ranks over that many of the job's
nodes; `resources.nodes` above 1 restricts the queue choice to queues that
allow it (on Symmetry `amdq`, since `amddebugq` takes one node). A recipe
that starts its ranks with `srun` is refused in a GPU job, whose allocation
is one task; such a job uses a recipe with the binary's own `mpiexec`.

A run's ranks go to the job's first `nodes` nodes, `ranks / nodes` on each.
`srun` is told so by `--nodes` and `--cpus-per-task`. An `mpiexec` is told
in its own words, which the recipe's `implementation` says: Open MPI's
`--host n1:R,n2:R`, Hydra's `-ppn R -hosts n1,n2`, with the nodes from
`scontrol show hostnames` when the job runs. Until 2026-11-19 an `mpiexec`
was given only `-n`, and Open MPI filled each node's Slurm slots in turn:
right for the run with the most ranks on a node, which sets
`--ntasks-per-node`, and wrong for a run with fewer, or on fewer nodes than
the job. A rank's place on its node comes from Open MPI's
`OMPI_COMM_WORLD_LOCAL_RANK` or Hydra's `MPI_LOCALRANKID`; Hydra's
`PMI_RANK`, used before, counts over all nodes.

This ran on 2026-11-19 with a probe study on two nodes, each rank printing its
node and the cores `numactl` bound it to. Every run placed every rank right,
each on its own NUMA domains:

| Site | Job | Runs |
| --- | --- | --- |
| Symmetry | 606150 (cn102, cn103) | `mpiabi` and `hpcx` (HPC-X's `mpiexec`) 2×8, 2×4, 1×4; `jll` (`srun`) 2×4 |
| Nibi | 27992789 (c269, c522) | the wrapper's `mpiexec` 2×6, 2×3, 1×3; `mpiabi` (`srun`) 2×6; `jll` 2×3 |
| Trillium | 2892603 (tri0096, tri0291) | the wrapper's `mpiexec` 2×8, 2×4, 1×4; `mpiabi` (`srun`) 2×8; `jll` 2×4 |

On the Alliance sites the `mpiexec` recipe was a probe in a copy of the
profile (`implementation = "openmpi"`, `StdEnv/2023`); their profiles keep
`srun`. Fir's job (4584316) waited behind a maintenance reservation. Hydra
across nodes has not run: no profile has such a recipe.

**The default recipe.** A profile's `[mpi]` table names a default, and a run
with `ranks` that names no recipe gets it, so a spec without `mpi` runs on
every site. The default is meant to be the standard MPI ABI everywhere
(MPI.jl's `abi = "MPIABI"`), and is in a user's profile once its wrapper
is built; until then a cluster's profile in `sites/` defaults to `jll`
(Trillium's GPU profile has no `jll`). On a cluster the site's own MPI through mpi_abi_wrapper,
which has the site's interconnect and, where the site's MPI has it, CUDA; on
the laptop MPIABI_jll, since there is no site MPI to wrap. One ABI means one
way MPI.jl is built on every site, and the wrapper costs nothing measurable
(ping-pong on Trillium, Nibi and Fir: the same as Open MPI loaded directly).
The recipe is named `mpiabi` on every site, the laptop included, so that a
spec's `mpi = "mpiabi"` means the same everywhere; until 2026-11-18 it was
`system` on the clusters and `abi` on the laptop, which read as if a cluster
did not use the ABI. A recipe's `binary` is `"system"` with the keywords of
`MPIPreferences.use_system_binary` as its `preferences`, `"jll"` for
MPICH_jll, or the name of another binary MPIPreferences knows.

| Site | Default recipe | Wraps | Launcher | Other recipes |
| --- | --- | --- | --- | --- |
| `local` | `mpiabi` | MPIABI_jll (MPICH 5) | its `mpiexec` | `jll` |
| Symmetry | `mpiabi` | HPC-X's Open MPI 4.1.7, CUDA-aware | `mpiexec` | `hpcx` (the same MPI without the wrapper), `jll`, `jll-fork` |
| Trillium | `mpiabi` | Open MPI 4.1.5 of StdEnv/2023 | `srun --mpi=pmix` | `jll` |
| Trillium GPU | `mpiabi` | the same, built with CUDA | `mpiexec` | |
| Nibi | `mpiabi` | Open MPI 4.1.5 of StdEnv/2023 | `srun --mpi=pmix` | `jll` |
| Fir | `mpiabi` | Open MPI 4.1.5 of StdEnv/2023 | `srun --mpi=pmix` | `jll` |
| Rorqual | `mpiabi` | Open MPI 4.1.5 of StdEnv/2023 | `srun --mpi=pmix` | `jll` |
| Rorqual, Nibi, Fir: GPU jobs | `mpiabi`, in the h100 kind's `launch` | the same, with `cuda/12.9` | `srun --gpus-per-task --gpu-bind=none --mpi=pmix` | |
| LUMI | `cray` | Cray MPICH 8.1.32 of PrgEnv-cray, host buffers | `srun` | `cray-gpu` (the same with the GTL and `MPICH_GPU_SUPPORT_ENABLED=1`, for device buffers) |
| LUMI GPU jobs | `cray-gpu`, named by the spec, in the mi250x kind's `launch` and `wrap` | the same | `srun --gpus-per-task --gpu-bind=none`, each task narrowed by `ROCR_VISIBLE_DEVICES` | |

On the Alliance sites the recipe names a copy of Julia patched with
`setrpaths.sh`, since juliaup's cannot load libraries of the site's software
stack (on Rorqual, 2026-12-12: the wrapper needs `libze_loader.so.1`, which
only the prefix's loader finds). The GPU jobs of Rorqual, Nibi and Fir start
their ranks with `srun`, through the h100 kind's `gpus.launch`, as Frontier's
do; Trillium GPU's and Symmetry's with the wrapper's `mpiexec`. Every GPU
recipe sets `JULIA_CUDA_MEMORY_POOL=none` (see "CUDA.jl's memory pool and
UCX").

The defaults ran on 2026-11-17 with a toy study whose spec names no recipe:
a ring exchange and a reduction over four ranks, and in a GPU job two ranks
on one GPU that exchange host buffers and then device buffers.

| Site | Job | Result |
| --- | --- | --- |
| `local` | L20261117-135044 | 4 ranks, MPIABI_jll |
| Symmetry, AMD node | 601884 on cn107 | 4 ranks, the wrapper around HPC-X |
| Symmetry, H200 | 601886 on cn113 | host and device buffers |
| Trillium | 2878504 on tri0518 | 4 ranks, the wrapper around Open MPI 4.1.5 |
| Trillium GPU, H100 | 1355034 on trig0001 | host and device buffers |
| Nibi | 27652961 on c249 | 4 ranks; precompile job 27652919 |
| Fir | not run | its login node could not read Julia's library that day (a Lustre error) |

What these runs found:

- **Device buffers need the UCX that knows GPU memory.** On Trillium GPU
  the first job (1355026) passed with host buffers and crashed in UCX with
  device buffers. Loading `cuda/12.9` beside `StdEnv/2023` swaps that UCX
  in, under the same Open MPI and the same wrapper; the recipe names both.
- **MPI.jl's `has_cuda()` says false through the wrapper** on both GPU
  sites, although device buffers work: the wrapper does not pass Open MPI's
  own query on. A code that asks before it hands MPI a device buffer needs
  `JULIA_MPI_HAS_CUDA=true`; no recipe sets it yet.
- **A precompile job that waited held the site's lock.** Symmetry's GPU
  precompile job waited 14 minutes in `h200debugq` behind the group's
  limit, and every other `prepare` on Symmetry waited with it. The lock is
  now one per study and architecture (see "The precompile lock").

**MPI with GPUs** ran on Symmetry on 2026-11-16 (job 601126, cn111, two
H200s): a toy study, two ranks with one GPU each, exchanging a small and a
32 MiB message and checking what arrives.

| Run | MPI | Buffers handed to MPI | Result |
|-----|-----|-----------------------|--------|
| `fork-staged` | MPICH_jll, `jll-fork` | host copies | ok |
| `hpcx-staged` | HPC-X, `mpiabi` | host copies | ok |
| `hpcx-direct-nopool` | HPC-X, `mpiabi` | device, `JULIA_CUDA_MEMORY_POOL=none` | ok |
| `hpcx-direct` | HPC-X, `mpiabi` | device, CUDA.jl's default pool | ok |

A spec asks for it with `resources = { gpus = 2 }`, `env = "cuda"`, and
`mpi` and `ranks = 2` in a run; a rank chooses its GPU itself
(`CUDA.device!(rank % ndevices)`), since both ranks see both. Each rank had
all 16 cores of the job: a recipe's `launcher_args` now go to an `mpiexec`
too, and HPC-X's are `--bind-to none`, without which Open MPI binds a rank
and all its threads to one core. What is left open:

- `JULIA_CUDA_MEMORY_POOL=none` is what MPI.jl's "Known issues" ask for with
  a CUDA-aware MPI (CUDA.jl's allocator against the library's `cuIpc*`
  calls; the symptoms are `cuIpcGetMemHandle failed` or a segmentation
  fault in `gdr_pin_buffer`). The toy run did not need it. It is in the
  GPU recipes now, since 2026-12-13, for speed: see the next paragraph.
- The HPC-X module puts its own CUDA 12 libraries on the library path, and
  CUDA.jl, with its own 13.4 runtime, then warns that `libcusparse.so.12`
  and `libnvJitLink.so.12` "were loaded from a system path". The runs
  finished all the same. Using the site's toolkit throughout
  (`CUDA.set_runtime_version!(local_toolkit = true)`, a step of `prepare`
  as `set_mpi.jl` is for MPI, with a key in the recipe) is the answer if a
  real code trips over the mixture; it is not implemented.

**CUDA.jl's memory pool and UCX.** With CUDA.jl's default stream-ordered
pool, UCX takes a device buffer for `cuda-managed` memory, never maps it
through `cuda_ipc`, and stages every message through the host; with
`JULIA_CUDA_MEMORY_POOL=none` it sees plain `cuda` memory and copies GPU to
GPU over NVLink (`UCX_PROTO_INFO=y` names both). Found on Rorqual, then
measured on every GPU site on 2026-12-13 with a probe of four ranks on four
GPUs of one node (a ping-pong between rank 0 and each other rank, and a
ring exchange in which every rank sends to both neighbours at once):

| Site | MPI, UCX | GPUs, link | Job | 16 MiB between two GPUs, pool / none | Ring of 16 MiB, pool / none |
| --- | --- | --- | --- | --- | --- |
| Rorqual | Open MPI 4.1.5, UCX 1.14.1 | 4 H100, NV6 | see "What has run where" | 35 / 123 GB/s | 2181 / 184 µs |
| Trillium GPU | the same | 4 H100, NV6 | 1555790 | 24 / 123 GB/s | 2779 / 151 µs |
| Nibi | the same | 4 of 8 H100, NV18 | 30301117 | 39 / 320 GB/s | 2575 / 184 µs |
| Fir | the same | 4 H100, NV6 | 10457895 | 24 / 123 GB/s | 2695 / 151 µs |
| Symmetry | HPC-X 2.20: Open MPI 4.1.7, UCX 1.17.0 | 4 of 8 H200, NV18 | 637692 | 39 / 320 GB/s | 2337 / 191 µs |

Small messages are not helped: in the four-rank runs 8 B between device
buffers take 15 to 17 µs a way either way, against 0.6 µs between host
buffers. Without the pool a
device ping-pong at 64 KiB is already as fast as a host one. CUDA.jl's own
`copyto!` between two GPUs in one process is slowed by the pool too (23 to
38 GB/s against 132 on NV6 and 386 on NV18): pool memory is not open to the
other GPUs. TreeAMR's MPI+GPU run on Rorqual gained 11% at 4 GPUs. The
variable costs nothing in a CPU job, so the recipes that serve both set it
always. One run on Fir chose otherwise: with `UCX_PROTO_ENABLE=y` (the new
protocol selection, which `UCX_PROTO_INFO` needs and UCX 1.14 does not use
by default) two ranks sent GPU to GPU through the InfiniBand cards
(GPUDirect RDMA, 21 GB/s); with UCX's default selection, as in a job, the
same messages took `cuda_ipc`.

**Escape hatch.** `sbatch_args` adds lines to the batch header as written,
a run's `prefix` is put before its Julia command, each word quoted, and
`launcher_args` adds arguments to a run's MPI launcher. A run's `vars`
are set for the launcher and, under an `mpiexec`, again for each rank, so
that they reach every node whatever the launcher forwards. A need that
one script has, such as `symmetry_affinity.sh`'s perf counters, uses these
and becomes a field of its own only when a second script needs it.

A benchmark of two versions in one job, as `symmetry_nested.sh` runs it. Its
node, ranks and placement are Symmetry's, so it names its one site and the
tool refuses any other:

```toml
name = "nested-ab"
site = "symmetry"                   # written for this hardware only
time = "1:00:00"
resources = { nodes = 1 }
node = "cn095"
env = "test"                        # the benchmark needs the test dependencies

[[run]]
label = "base-8r"
variant = "base"
cmd = "bench/nested.jl"
ranks = 8
threads = 8
placement = "numa"
mpi = "jll"

[[run]]
label = "new-8r"
variant = "default"
cmd = "bench/nested.jl"
ranks = 8
threads = 8
placement = "numa"
mpi = "jll"
# … 1, 2 and 4 ranks, both variants
```

Both runs execute the study's own `bench/nested.jl`, each in its variant's
environment, so they differ in the package only.

**What the generator writes**, for every site, so no script forgets it:

- the `#!` line, the account, the time, and resources in the site's terms
  (whole nodes on Trillium, `--mem` always on Symmetry, no partition on Nibi);
- every `module load` and variable inside the script, since Trillium passes
  no environment;
- the study's pinned Julia, plain, patched or a juliaup channel, the run's
  environment, and `JULIA_LOAD_PATH` for a stacked one;
- thread and BLAS counts, and pinning only when asked and safe (never for a
  test suite on a site with the `JULIA_EXCLUSIVE` trap);
- the output directory under scratch, a new one for every job and made
  read-only when the job ends, and an absolute `--output` path beside it;
- a check when the job starts that every environment is precompiled for its
  Julia and these flags, and before each run that its Julia is the pinned one;
- SimWatch: one live status file per run, marked running, then finished or
  failed with the exit code. The job cannot know a program's progress, which
  SimWatch's Iter, Time, %, Speed and ETA columns show: a program writes its
  own SimWatch file into `$SIMLAUNCH_SIMWATCH_DIR`, hidden in its job
  directory so that SimWatch does not show it as a second simulation, and
  the job merges it into the run's file every minute, its own keys winning
  (Erik, 2026-11-20). A run's SimWatch `name` is `<spec>/<label>` and its
  `group` the study: SimWatch cuts names longer than about 30 characters,
  and `<study> <spec>/<label>` repeated the Group column (2026-11-20;
  `--run` still reads the older names);
- for `checkpoints = true`: `--no-requeue`, the earlier job directories made
  read-only, the newest complete checkpoint among them passed as the restart
  source, the restart and walltime arguments, and on pre-emption a successor
  that starts only after this job has ended
  ([Immutable outputs and restarts](#immutable-outputs-and-restarts)).

**Queue choice.** The tool picks the first queue of the job's kind of node,
in the profile's order, that fits the spec: its time, its nodes or GPUs, and three rules a queue can
carry. `one_at_a_time`: skipped while the user has a job there, which
`submit` asks the site; `preempt`: only for a job with checkpoints;
`prefer`: taken first by a job with checkpoints (`h200preq`, since `h200q`
is often full; not `amdpreq`); `chain = false`: not for a job with
checkpoints; `min_gpus`: a
queue for whole GPU nodes takes no smaller job. Trillium's GPU cluster has
such queues: a job with all 4 GPUs of a node is refused in `debug` and
`compute` and belongs in `debug_full_node` (1 hour) or `compute_full_node`,
and a smaller job the other way round. TreeAMR's 4-GPU jobs found that on
2026-11-17, when the profile knew only the first two. The
result:

| Site | Fits in 1 h | Longer | GPU, no checkpoints | GPU with checkpoints |
| --- | --- | --- | --- | --- |
| Symmetry | `amddebugq` | `amdq` | `h200q` (`h200debugq` once, never chained) | `h200preq` |
| Nibi | chosen by the submit filter | same | same | same |
| Trillium | `debug` if no other debug job | `compute` | `compute` (H100) | `compute` |

`--queue` overrides the choice; the tool then still checks the spec against
that queue's limits and refuses with the limit it breaks. When no queue
fits, the refusal lists each queue with its reason.

## Submit, status, fetch and restarts

**Submit** copies the generated script into the study's `jobs/`, submits it
from the right login node (`trig-login01` for Trillium's GPUs), and marks
every run's SimWatch directory queued with the job ID before returning. A
study's runs are therefore visible in SimWatch from the moment they exist.
Every status file of a Slurm job names its cluster (`[slurm] cluster`): a
job's `$SLURM_CLUSTER_NAME`, and at submit time `ClusterName` of
`scontrol show config` on the submit host. Trillium is the reason: its CPU
and GPU clusters are two Slurms (`trillium` and `grillium`) with separate
databases on one file system, and SimWatch, which asked only the CPU
side, showed queued GPU jobs as lost (TreeAMR, 2026-11-18). SimWatch
compares a job with its own cluster's queue from the version after 1.5.0,
with a `[slurm_clusters.grillium]` entry in its configuration on Trillium.

**Status** reads SimWatch's files: `simlaunch status <study>…` prints one
table of the runs on every site the study is prepared on, with each run's
status, job and message. A run that says queued or running while the queue
no longer knows its job is shown as `lost`. It reads the files itself, in
one ssh call per site, and does not run `simwatch --print`, which would need
SimWatch installed on every site. Erik's own view stays
`simwatch <site>:<dir>`, which the tool prints at submission and with the
table.

**Cancel.** `simlaunch cancel <study> <spec>` cancels the spec's jobs and
marks every run that has not ended as `cancelled` in its SimWatch file,
with `--message` as the reason. SimWatch 1.5.0 has that state: final, grey,
hidden with the finished runs. A plain `scancel` cannot say it: a job
cancelled while it waits writes nothing, its runs stay `queued`, and
SimWatch shows them as lost. The command marks the runs through the batch
script (`<script> --cancelled <message>`), cancels the jobs, including a
successor that a stopped job submitted, and marks again what a job wrote
while it ended. A finished or failed run stays as it is. Every batch script
of the spec marks its runs, not only the newest: jobs submitted with
`--run` hold different runs, and an older one may still be queued.

A job that is told to stop without the command says what it can tell.
Without checkpoints: `failed`, "killed at the time limit", within a minute
of the limit, and `cancelled` otherwise, also for the runs that had not
started. With checkpoints a run is `stopped`, as before, since a later job
can continue it; only the command makes it `cancelled`, and a job whose run
is marked submits no successor.

Ran on Symmetry on 2026-11-17 with a toy study: the command on a running
job (602617) and on a job waiting in the queue (602618) left both runs
`cancelled` with the message given, and a plain `scancel` of a running job
(602619) left its running run "cancelled in 001-602619 on cn103" and the run
that had not started "cancelled before this run finished".

**Wait.** `simlaunch wait <study> <spec>` watches until no job of the spec
is queued or running, printing each run's status as it changes, and exits
with 0 only when every run has finished; `submit --wait` is `submit` followed
by it. It covers a chain, also a successor that a stopped job submits. It
asks the queue over ssh and reads the runs' SimWatch files, since Slurm's
own state does not tell a job whose run failed from one that finished. It
holds no session open: interrupted, it is started again. This is also how a
spec runs in a project's CI, as `--site local`. `wait --once` looks once and
does not wait, for a script that checks a suite now and then, such as
TreeGRRMHD's commit status: it exits with 3 while a job is queued or
running, so that the script need not parse `status`'s table. An error exits
with 2 in every command, never with the 1 of runs that did not finish, so
that a site that cannot be reached is not posted as a failed suite.

**Fetch** copies a run's results back to
`simlaunch-data/<study>/<site>/<run>/` in the project the study came from
(until 0.1.0 `.claude/data/…`, which only suits a project driven by an agent):
logs, CSVs, `records.csv`, `simwatch.toml`, plots, `snapshot.toml` and the
site's resolved manifests. The site is part of the path, so the same spec run
on two sites never lands in one directory. Checkpoints (`ck/`) stay on the
cluster unless `--with-checkpoints` is given, and so do files above
`--max-size` (100 MB by default). The copied files are read-only, as on the
site; their directories are writable, so that a later fetch can add to them.
`--to` names another directory, and `--run` single runs. A snapshot leaves
`simlaunch-data/` out, and a project keeps it out of git. The analysis
scripts that read `.claude/data` (`test/aligned_study.jl`,
`test/harmonic_spin_study.jl` and the rest) read a run's directory as they
do now, from the new place or through `--to .claude/data/<study>`.

A run with checkpoints comes back as its job directories, unchanged, with its
`combined-<n>/` directories beside them. An analysis script that wants one
series reads a combined directory.

**Restart chains.** A run with `checkpoints = true` is a chain of jobs, each
in a directory of its own;
[Immutable outputs and restarts](#immutable-outputs-and-restarts) has the
layout and the rules. `simlaunch resubmit <study> <spec>` submits the next
job of the chain, and `--chain N` submits N jobs with
`--dependency=afterany`, which suits Trillium's and Nibi's 24 h limits. A
job of a chain whose runs have all finished ends at once. A run with
checkpoints has one job at a time: `submit` refuses a second while one is
queued or running.

**What there is, and its age.** Studies pile up: agents make one per
commit or experiment, on several sites, and the session that made one may be
archived long before anyone looks at its output. `simlaunch list` is one
table of every study, oldest first, so that what is old can be found
without remembering it:

- one row per study and site, and one for a study that is only on the
  laptop. The studies come from the laptop's cache and from a listing of
  each site's study directories, so a study whose snapshot is gone, but
  which still holds space on a site, shows too. The sites are those any
  study was prepared on, and those named with `--site`;
- each row: the project and its commit, when the snapshot was taken, the
  last activity, the runs by status, the disk the study holds there (the
  compiled caches, the checkpoints, the rest), its live jobs, the snapshot's
  note and the session that made it;
- the last activity is the newest of the snapshot, the site's `prepared`
  files and the runs' SimWatch `updated`. A study with a job in the queue,
  waiting or running, is live: such a job may not have written anything
  yet. A live study counts as active now;
- the sizes of the outputs are the ones each job recorded
  (`diskusage.toml`), so that `list` does not walk the output on a
  parallel file system; the caches are measured, which is quick;
- one ssh call per site, and a site that cannot be reached is a row that
  says so, not an error. `--older-than 14d` and `--site` narrow the table.

**Delete.** `simlaunch delete <study>…` lists what it would delete, with
sizes, site by site, and deletes after one confirmation. It refuses on a
site where a job of the study is queued or running. Without `--site` it
deletes on every site the study is on, and the snapshot on the laptop with
it; with `--site`, only there. `--older-than <age>` instead of names takes
the studies that `list --older-than` shows. It has levels:

| Option | Deletes | Afterwards |
| --- | --- | --- |
| `--caches` | the compiled caches (`depot-<arch>/` with the packages, or `depot/` in a study from before 2026-11-17) | `prepare` again before another job |
| `--old-checkpoints` | the checkpoints of every job but each run's newest | the runs can continue |
| `--checkpoints` | every checkpoint | the runs cannot continue |
| `--large` | files above `--max-size` (100 MB), outside `ck/` | |
| (none) | the study: sources, caches and output | |

`--run` narrows the checkpoint levels and `--large` to some runs. A large
file is one that `fetch` leaves on the site, so deleting it loses it; the
confirmation says so. A deletion inside a job directory restores its write
permission for the deletion only, and is recorded in the run's
`diskusage.toml`, so that `usage` and `list` stay right. Caches are not
deleted when a job ends: a study often gets several specs one after
another, and `combine` and `after` use its environments, so that deleting
them at once would mean compiling again for each. Nothing is ever deleted
automatically, and an agent asks Erik before each deletion: step H1's
checkpoints alone reached 94 GB, and deleting checkpoints has been Erik's
decision each time. The snapshot on the laptop is not needed: a study whose
snapshot is gone can still be deleted on a site. Until 2026-11-19 the
command was `clean`, with only the whole study and `--old-checkpoints`.

**What a study is for.** `snapshot --note "…"` keeps a line in
`snapshot.toml`, and `snapshot` records the Claude Code session it ran in
(`CLAUDE_CODE_SESSION_ID`), for information only: after a session is
archived, `list` still says which session made a study, and so which
transcript to read. A spec may have a `description`; every run's SimWatch
file carries it, or else the study's note, as `description`, which
SimWatch shows from the version after 1.6.0.

## Immutable outputs and restarts

Everything a job writes is immutable once the job has ended: no later job,
restart or requeue appends to it or rewrites it, and it can only be deleted.
The tool enforces this for every job through the layout and file
permissions: a job gets a new directory and makes it read-only when it ends.
For a spec with `checkpoints = true` the same holds along the chain; a spec
can opt out of that part while its driver is converted.

Enforcing it now costs little. Every package's job scripts are rewritten for
the tool anyway, and today only TreeGeneralizedHarmonic's drivers checkpoint
(`octant_runs.jl`, `binary_runs.jl`, `hole_runs.jl`), so they are the only
code that has to change.

**Layout.** A run with checkpoints is a chain of jobs, each in a directory of
its own:

```
<scratch root>/<study>/<run>/
  simwatch.toml          live status of the whole run, updated by every job (exempt)
  diskusage.toml         what each ended job holds (exempt)
  001-2864584/           the first job: its logs, CSVs, plots, ck/
  002-2864611/           a restart: reads 001-2864584/ck/, writes only here
  combined-1/            written by a combine step, never by a job
<scratch root>/<study>/logs/
  <spec>-2864584.out     Slurm's own log of one job ID, for all its runs
```

**What the generated script does.**

- Each job writes only into its own new directory, numbered in order and named
  with its job ID. It never opens an earlier one for writing.
- Before it starts, a job makes its predecessor's directory read-only
  (`chmod -R a-w`), so a driver that tries to append to an old file fails at
  once instead of silently changing a result. A job does the same to its own
  directory in its exit trap; when a job is killed before its trap runs, its
  successor does it.
- No job runs twice under one job ID. Every job is submitted with
  `--no-requeue`, and `--open-mode=append` is never used. A pre-empted job
  submits its successor from its SIGTERM handler, before it stops its runs,
  within the 30 s grace. The successor is submitted with
  `--dependency=afterany:` and the job's own ID, so it cannot start, and
  cannot make this directory read-only, while this job still writes. A node
  failure ends the chain, and
  `simlaunch resubmit` or a pending `--chain` successor continues it.
- Slurm cannot tell a job why it is stopped: pre-emption, the time limit
  and `scancel` all arrive as SIGTERM. The handler therefore submits a
  successor only on a queue the profile marks `preempt`, only more than a
  minute before the time limit, only when no job of the same name is pending
  already, and not while the file `<scratch root>/<study>/STOP` exists. To
  stop such a chain for good, create that file and then cancel the job.
- Slurm's `--output` goes to `logs/<spec>-<jobid>.out` in the study's output
  directory, since a job can hold several runs and Slurm cannot write into a
  directory that does not exist yet. With unique job IDs it, too, is written
  by one job only.
- `simwatch.toml` is live status, not output: each job updates the run's one
  file, and SimWatch's `previous_job_ids` records the chain.

**The driver's side.** A restartable driver takes two separate arguments,
named in the spec: where to read the newest checkpoint from, and where to
write its own.

```toml
[restart]
from = "restart_from"    # an earlier job's ck/, read-only
to = "checkpoint"        # this job's own ck/
walltime = "walltime"    # seconds: the job's time limit minus a startup margin
```

The arguments are passed as `<name>=<value>` after the run's own. The first
job gets only `to`. A driver writes its CSVs and records into its working
directory, which is the job directory, so a restart starts new files rather
than extending old ones. `margin` (5 minutes by default) is the part of the
time limit kept back from `walltime`. `continue_code` is the driver's exit
code when it stopped at its walltime (3 for TreeGeneralizedHarmonic's
drivers): the run is then `stopped`, not failed, and the next job continues
it. A run that an earlier job finished is not run again.

`from` is not always the predecessor's `ck/`: a job killed before its first
checkpoint leaves none. The script passes the `ck/` of the newest job
directory that holds a complete checkpoint, and no `from` when there is none.
The tool cannot tell a complete checkpoint from a partial one by itself, so
the driver must write each checkpoint under a temporary name and rename it
when it is whole; the tool then ignores temporary names (`*.tmp`, `*.tmp.*`
and names that start with a dot, or the patterns in `[restart] temporary`).
This is a requirement on the driver that the tool can test but not enforce.

**Checking a driver.** `simlaunch check-restart <study> <spec>` runs the
spec's runs twice on one site, under new labels: once in one job, and once
with the first job stopped after its first complete checkpoint and continued
by further jobs. It passes when the stopped job's directory is unchanged
afterwards (file list and checksums), the second job started from the first
one's checkpoint, and the project's own compare script, `[restart] compare`,
accepts the chain's job directories against the uninterrupted one. The
comparison runs as a job, in the prepared environment, with the directories
as its last arguments. What "the same result" means stays with the project.
That a restart never reads a temporary name cannot be observed from outside;
the check reports whether the stopped job left one, since only then was the
restart exposed to it.

**Storage.** Each job keeps its own checkpoints, where a shared directory
kept one set, so a chain of N jobs holds up to N sets. A driver should keep
only its newest checkpoint in its `ck/`. SimLaunch never deletes checkpoints
by itself, and neither does a job: whoever runs the jobs deletes them.
`simlaunch delete <study> --site <site> --old-checkpoints` lists the
checkpoints of every job but each run's newest, with sizes, and deletes them
after confirmation; the deletion is recorded in the run's `diskusage.toml`. The
clusters' scratch purges apply to these files as to any others: fetch what
must be kept.

**Disk usage.** Each job measures itself when it ends: its exit trap runs
`du` on its own directory and on its `ck/`, and appends the two numbers to
`diskusage.toml` beside `simwatch.toml`. A job killed before its trap is measured
by its successor, as with the read-only step. The measurement walks one job's
files only, and runs under a time limit (60 s); when it does not finish, the
entry says `unknown` and the job still ends. `simlaunch usage <study>` adds
up the recorded numbers per run, per job and per site. It reads only these
small files and never walks a tree, so it answers at once.
`simlaunch usage --measure` walks the trees for entries that are `unknown`
or for a job still running, and is the only slow path. `delete` measures
what it is about to delete.

SimWatch shows a run while it runs, when the running job's size is not known
yet, so it is not where disk usage is asked for. It gets what is known at no
cost: each job's last status update, the one that marks it finished or
failed, also writes a `[diskusage]` table with the run's recorded total. During a
chain SimWatch therefore shows the size of the jobs that have ended, and
after the run its full size.

**Combining.** Reading a run as one series is a later step.
`[combine] cmd = "…"` names a project script that reads the job directories in
order and writes a new `combined-<n>/`; `simlaunch combine <study> <spec>`
runs it on the site's login node, with the job directories as its last
arguments and the new directory as its working directory. It runs with a
depot of its own in front of the study's depot for the login node's
architecture, so what it compiles goes there and the study's caches stay
untouched. Each combine writes a
new directory, so its output is immutable too. Running it on the laptop
after a fetch is not implemented.

**Opting out.** `mutable_restarts = true` keeps today's behaviour for a driver
that is not converted yet: one shared directory for all jobs of a run
(`<run>/mutable/`), its `ck/` passed as the single argument `to`, appended
CSVs, no read-only step, and requeue under the same job ID with
`--open-mode=append`. `simlaunch submit` prints a warning for such a
spec. TreeGeneralizedHarmonic's three checkpointing drivers use it until
they are converted, all three together, in that repository.

## Sites without ssh: the relay

Every site so far is reached with `ssh` and `rsync` through a connection the
user opened. OLCF's Frontier cannot be: its logins need a one-time code
each, and the user does not hand a shell on it to an agent. Files can reach
it, though, through Globus, and a person can run one command there. A
**relay site** is a site that SimLaunch reaches that way: it never runs a
command there itself; it writes what it would have run into a **bundle**,
the user carries the bundle over and runs it, and what comes back is read
from a local copy. `prepare`, `submit`, `status`, `wait`, `fetch` and
`cancel` work for such a site; the rest refuse it by name until they are
needed.

**What exists** (built for TreeAMR on 2026-12-10, outside SimLaunch, and
used to run its GPU tests on an MI250X):

- two folders on each side, named for the direction files travel:
  `~/frontier-relay/{to-frontier,from-frontier}` on the laptop and
  `<relay root>/{to-frontier,from-frontier}` on Orion. Globus Connect
  Personal shares only `~/frontier-relay`;
- `frontier-relay` on the laptop: `bundle DIR` packs a directory as
  `to-frontier/NAME.tar.gz` with its `.sha256`; `push`, `pull` and `sync` are
  Globus transfers with `--sync-level checksum`, which copy what is new or
  changed and delete nothing; `timers` makes Globus push and pull every 15
  minutes. The user runs them, under their own Globus login;
- `relay` on Frontier, in the user's `~/bin`: `relay submit NAME` checks the
  checksum, refuses entries outside `NAME/`, `..` and links, unpacks to
  `<relay root>/studies/NAME`, shows `MANIFEST`, `prepare.sh` and
  `jobs/*.sbatch` with `cat -v`, asks, runs `prepare.sh` in a login shell
  (log to `from-frontier/NAME/prepare.log`), submits each script with the
  project's account and records the job IDs in
  `from-frontier/NAME/submitted.txt`. `relay status` writes `sacct`'s view
  into `from-frontier/NAME/status.txt`; `relay cancel NAME` cancels after
  asking.

Nothing runs on Frontier that the user has not seen and confirmed, and the
relay holds no credentials. SimLaunch keeps it that way: it writes bundles,
transfer lists and reads what came back, and never runs `frontier-relay` or
Globus itself.

**Where things are.** Three places on Frontier, and their counterparts on
the laptop:

| On Frontier | What | On the laptop |
| --- | --- | --- |
| `paths.code`, on Orion | snapshots, environments, compiled caches, batch scripts | nothing |
| `paths.scratch`, on Orion, outside the relay | the runs' output: job directories, checkpoints | what `fetch` asked for, in `simlaunch-data/` |
| `<remote>/from-<site>/simlaunch/`, the **report tree** | what the laptop reads: the runs' SimWatch and disk-usage files, the job logs, each ended job's list of files, the answers of bundles | its copy as of the last pull, under `<relay>/from-<site>/simlaunch/` |

Output is never copied on Frontier, and a pull brings only the small report
tree, whatever the runs write. A run of many GB costs nothing on the
laptop until its files are fetched, and then only the files asked for.

**The profile.** A relay site is a Slurm site whose `[connect]` names a
relay instead of a host:

```toml
[connect]
relay = "~/frontier-relay"                      # this machine's end
remote = "/lustre/orion/PROJ/scratch/USER/relay"  # the site's end
hint = "frontier-relay push; on Frontier: relay submit <bundle>; frontier-relay pull"
```

The folders are `to-<site>` and `from-<site>` on both ends. `paths.code` and
`paths.scratch` are anywhere the site's Globus collection can read; on
Frontier both are on Orion, beside the relay.

**The report tree.** A job on a relay site keeps a copy of each run's small
files in the report tree, `<report>/<study>/<run>/`: `simwatch.toml`,
`diskusage.toml` and `.simlaunch-job`, copied each time the job writes them,
so every minute while a run runs. Slurm's log of the job goes there directly
(`--output=<report>/<study>/logs/<spec>-%j.out`); it is small, and it ends
with every run's output, as on every site. When a job ends, its exit trap
writes the list of its directory's files with their sizes beside the copies,
`files-<jobdir>.txt`, where it measures the directory for `diskusage.toml`
now; a job killed before its trap is listed by its successor, as it is
measured. This is a few lines in `templates/job_helpers.sh`, switched on by
a variable, `REPORT`, that only a relay site's scripts set. A site reached
with ssh writes no report tree.

**Commands that write become bundles.** On an ssh site a command runs a
mixture of three kinds of remote step; on a relay site each kind goes
somewhere else:

| Step | Examples | On a relay site |
| --- | --- | --- |
| Something done there | copy the snapshot, write the tools and scripts, run the prepare script, `sbatch`, `--queued` | a step of the bundle |
| A check that may refuse | the site's copy is the snapshot; the study is prepared for the spec; the script's name is free; a debug queue is free; a spec with checkpoints has no job queued | done on Frontier, in the bundle, before anything is submitted. A refusal ends the bundle with its message in `prepare.log`, and nothing is submitted |
| An answer the laptop needs | job IDs; the resolved manifests; the `prepared` lines; the queue | written into the report tree, read after a pull |

The site's copy is compared with the snapshot as now, by `cksum`: the
bundle carries the laptop's list of sums, and its script compares the copy
on Orion with it before it copies anything.

One command makes one bundle, named `<study>-<spec>-<time>` (`prepare`:
`<study>-prepare-<time>`), packed as `frontier-relay bundle` packs one, into
`to-<site>/`. Its contents:

```
<bundle>/
  RELAY           the driver version it needs: 2
  MANIFEST        what it does, the jobs, the queue, the node-hours at most
  prepare.sh      the site step: check, copy, prepare, check again
  study/          the snapshot, as prepare would rsync it
  tools/          SimLaunch's tools
  batch/          the generated batch scripts, as `submit` would write them
  jobs.list       which scripts to submit, in order, with dependencies
  after-submit.sh the `--queued` step, given the job IDs
```

- `prepare` makes a bundle without jobs: copy, the generated prepare script,
  and the manifests and `prepared` files copied into
  `<report>/<study>/.simlaunch/`. Run again after the pull, it reads them
  there, reports the versions as now, and says whether the study is
  prepared, so that a second bundle is not needed.
- `submit` always includes the prepare step, which does nothing when every
  combination is prepared already: one round trip instead of two. A chain
  (`--chain N`) is N entries of `jobs.list`, each `afterany` the one before.
  `--wait` is refused: the job has not been submitted when the command
  ends.
- `cancel` makes a bundle without jobs whose site step does what `cancel`
  does now: marks the runs, cancels the spec's jobs (found by their name in
  `squeue`), waits for them to leave the queue and marks again.
- `submit` and `prepare` print the bundle's name and the three steps that
  carry it: `frontier-relay push`, `relay submit <bundle>` on Frontier,
  `frontier-relay pull`.

**Commands that read use the report tree.** `status` and `wait` read it as
they read a site's scratch root now, and `simwatch <report tree>` shows the
runs on the laptop. `usage` adds up its `diskusage.toml` files; `--measure`
is refused. The queue is the one thing the jobs do not report: `relay
status` writes `squeue`'s view of the user's jobs, with its time, to
`from-<site>/queue.txt`, and a run that says queued or running is `lost` only
when that file is newer than the run's own last update. The same
comparison the other way round frees a queue that takes one job at a time:
`submit` takes it as busy when the file lists a job there, unless the
report tree shows that job ended after the file was written (it has runs,
none of them queued or running, and the last updated later). Without that,
a job that ended and was pulled kept the queue busy until the next `relay
status`, and `submit` refused, or took the next queue (seen on Frontier's
debug queue, 2026-12-11). A job that is not SimLaunch's, or that was killed
before its runs could say so, stays busy; the bundle checks `squeue` on the
site in any case. `status` says how
old the report tree and the queue are, and lists the bundles in `to-<site>/`
that have not been submitted. `wait` polls the report tree, every minute by
default, so it ends once pulls bring the runs' last state, by hand or by
the Globus timers. For a run that did not finish it prints the end of its
job's log, which holds the run's output.

**Fetch is a Globus transfer of named files.** `simlaunch fetch --site
frontier` chooses files from the ended jobs' lists by the rules it has now:
no `ck/` without `--with-checkpoints`, nothing above `--max-size` (100 MB),
only the runs `--run` names. It writes a Globus batch file of source and
destination paths, from the scratch root to `<relay>/fetched/<study>/`, and
prints the one command that runs it, `frontier-relay fetch <file>`. Run
again, it moves what has landed into `simlaunch-data/<study>/<site>/`, with
the job logs, the snapshot's record and the manifests as now, and names
what is still missing. A transfer with `--sync-level checksum` moves only
what the laptop lacks, so the same command can be run again after a
failure. A job that has not ended has no list yet, and its files are not
fetched; an ssh site can fetch them. `frontier-relay` gets the subcommand
`fetch FILE`, a `globus transfer --batch` from the site's collection to the
laptop's that waits, as `pull` does; it stays the user's script.

**Precompiling.** A relay site compiles on its login node only: a profile
whose GPU or CPU nodes have another architecture than `login_arch` is
refused, since a precompile job and its lock need answers within one
command. Frontier's login nodes are "similar in terms of hardware" to the
compute nodes (the user guide): login08 is an EPYC 7763, Zen 3 as the
compute nodes' CPU is (the first bundle's `prepare.log`, 2026-12-11). The
profile names one architecture, `znver3`, for both, so that what the login
node compiles is code the compute nodes run, and every `prepare.log`
records the login node's CPU.

**The driver, version 2.** The driver moves into SimLaunch as
`templates/relay`, versioned, since SimLaunch's bundles depend on it. Its
changes over the first version:

- `jobs.list`: lines `<label> <script> [<dependency>]`, the dependency
  `afterok:<label>` or `afterany:<label>`, so that a chain is submitted in
  order. A bundle without it is submitted as before, `jobs/*.sbatch` in name
  order;
- `after-submit.sh`, run after the last `sbatch` with the job IDs as its
  arguments, in `jobs.list`'s order: SimLaunch's `--queued` step;
- a bundle with `prepare.sh` and no jobs is accepted: `prepare` and
  `cancel`;
- `--output` is given only to a script that names none: SimLaunch's jobs
  log into the report tree;
- `relay status` also writes `from-<site>/queue.txt`;
- `RELAY` in a bundle names the version it needs, and an older driver is
  refused by name. A driver of version 1 refuses a SimLaunch bundle anyway,
  since its scripts are in `batch/`, not `jobs/`.

SimLaunch puts the driver into `to-<site>/relay` when that copy differs from
its own; the user reviews it and installs it on Frontier by hand.

**Frontier's profile.** `sites/frontier.toml`, with the account and the
directories as placeholders, from the OLCF Frontier user guide:

- one kind of node, `mi250x`: 8 GCDs, 7 cores each (the default core
  specialization, `-S 8`, leaves 56 of 64), 512 GB. Nodes are whole; the
  guide's batch script asks for none of its GPUs, and a run gets its GCDs
  from an `srun` step, `--gpus-per-task` and `--gpu-bind=closest`, as the
  two bundles of 2026-12-10 did. A GPU kind's `gpus` gets two new keys:
  `request = ""` for a site that gives whole nodes, and `launch`, the
  command a run of such a job starts under, with `%d` for its GPUs and
  `%c` for their cores;
- queues: the `debug` QOS of `batch` (`-q debug`, 2 hours, one job per user
  in any state, no chains) first, then `batch` (1 to 91 nodes, 2 hours),
  then `extended` (24 hours, 64 nodes). A queue gets a key `qos`; its name,
  as `--queue` gives it, is the QOS where there is one;
- `bin = "~/.juliaup/bin/julia"`, `modules = ["rocm/7.0.2"]`, an
  environment kind `amdgpu` (AMDGPU.jl), and at first no MPI recipe
  (the recipe `cray` came on 2026-12-11, below);
- the GPU line of a job's log asks `rocm-smi` where `nvidia-smi` is absent.

**ROCm from the site (2026-12-16).** AMDGPU.jl 2.13.1, which TreeAMR 0.4's
KernelAbstractions 0.10 brought, depends on `ROCm_Runtime`, which downloads
AMD's TheRock ROCm as an artifact unless its `local` preference is set, and
Pkg's artifact hook reads that preference when the package is added. Study
`treeamr-frontier-ka010`'s prepare started downloading the 10.2 bundle for
`gfx90a` into the home depot (`artifacts` is linked there) and stopped at
its quota. The bundle is wrong on Frontier anyway: Cray MPICH's GTL links
the system HIP, and AMDGPU's FAQ says two ROCm releases in one process fail
to start or miscompile. A site profile now names preferences that every
environment gets before its packages, `[julia.preferences.<package>]` with
the package's `uuid` (Julia reads a preference only for a package the
environment names, so it goes under `[extras]`); Frontier's sets
`ROCm_Runtime`'s `local = true`, and the job reads the same
`LocalPreferences.toml`, so it loads the module's ROCm too. Checked here
against the hook of AMDGPU 2.13.1: asked for `gfx90a`, it selects no
artifact with the preference and the 10.2 bundle without it.

**Filling a Frontier node (2026-12-11; written and tested with the fake
Slurm, not yet run on Frontier).** Frontier charges a job
for its nodes times its wall time, whatever it uses of them (the guide's
"Node-Hour Calculation"): a run on one GCD pays for eight. Two ways fill a
node, and both take their GCDs from `srun` steps, as a run does now:

1. *Runs side by side, without MPI.* In a GPU job with `mode =
   "parallel"`, each run's step gets `gpus / runs` GCDs (which must
   divide) and 7 cores for each; the steps hold disjoint GCDs and run at
   once. Today every run's step asks for all the job's GCDs, so Slurm
   would start them one after another. TreeAMR's GPU tests, Float64 and
   Float32, would take one node for half the time.
2. *One run of up to 8 ranks, one GCD or more each*, under Cray MPICH.
   `--gpu-bind=closest` shows each rank its own GCDs only (it sets
   `ROCR_VISIBLE_DEVICES` per task), so a rank uses its first device
   rather than choosing one by rank.

`gpus.launch` stays the command of one step, and its placeholders become
per task: `%d` GPUs, `%c` cores, and new `%t`, the step's tasks, and `%n`,
its nodes. A run without ranks is one task; a run with `R` ranks is `R`
tasks of `gpus / R` GPUs each. Frontier's becomes
`srun --nodes=%n --ntasks=%t --cpus-per-task=%c --gpus-per-task=%d --gpu-bind=closest`.
A run with ranks appends its recipe's `launcher_args`, its own and
`--kill-on-bad-exit=1` to those words. The two refusals that stand in the
way now go for a GPU kind with `launch`: a recipe under `srun` is what
such a job needs, and a recipe with an `mpiexec` is refused there instead,
since nothing gives its ranks their GCDs. A `launch` without `%t` keeps
refusing ranks, so a profile written for 0.1.0 means what it meant.

The recipe, in `sites/frontier.toml`, with nothing of a user in it:

```toml
[mpi]
default = "cray"

[mpi.cray]                     # Cray MPICH, the programming environment's
binary = "system"
modules = ["craype-accel-amd-gfx90a"]   # puts the GTL, libmpi_gtl_hsa, into the PE's options
launcher = "srun"
env = { MPICH_GPU_SUPPORT_ENABLED = "1" }   # device buffers; also the switch of the GTL's preload
[mpi.cray.preferences]
vendor = "cray"                # MPIPreferences reads library, GTL preload and switch from `cc --cray-print-opts=all`
mpiexec = "srun"
```

`vendor = "cray"` is MPI.jl's documented way on Cray systems
(juliaparallel.org/MPI.jl, "Configuration"); `prepare` runs it on the
login node with the recipe's modules loaded, which is where it must run.
Not known until a job has run, and so checked by the first bundle:

- which ABI the library has. Some builds of Cray MPICH are MPICH's ABI
  and some are not; MPIPreferences records what it finds as `abi`, and
  MPI.jl's constants follow it, so a wrong one is wrong handles and
  datatypes rather than an error at load. `set_mpi.jl` prints what
  MPIPreferences chose (`binary`, `abi`, `libmpi`, `mpiexec`, `preloads`,
  `preloads_env_switch`), so every `prepare.log` shows it, on every site,
  and the `mpi` environment's warm step, after it is compiled, loads the
  library and prints `MPI.Get_library_version()`. If `vendor = "cray"`
  guesses wrong, the recipe names `library_names` and `abi`
  itself;
- that juliaup's Julia loads Cray's `libmpi` (on the Alliance clusters it
  could not load Open MPI, and a patched Julia did);
- that the GTL is preloaded with `rocm/7.0.2`;
- whether OLCF's optional `GTL_ENABLE_HSA_IPC_SIGNAL_CACHE` and
  `HSA_ENABLE_IPC_MODE_LEGACY` are wanted.

*The first bundle* (2026-12-11, TreeAMR's MPI+GPU acceptance run,
`jobs/mpi-gpu-frontier.toml`) answered the ABI: on login08, with the
default programming environment and `rocm/7.0.2`, MPIPreferences found Cray
MPICH 9.1.0 (ANL base 4.3.0a1), `libmpi_cray.so`, `abi = "MPICH"`, and
preloads `libmpi_gtl_hsa.so` under `MPICH_GPU_SUPPORT_ENABLED`; juliaup's
Julia loaded it. Its prepare then failed in `Pkg.precompile`: "Precompiled
image … Preferences not available". `set_mpi.jl` had loaded MPIPreferences
before `JULIA_CPU_TARGET` was set, which left caches of Preferences for the
login node's own CPU in the study's depot; `Pkg.precompile` took them as
current, and its `znver3` target could not load them. `set_mpi.jl` now runs
with `--compiled-modules=no` and leaves no caches. A site that compiles on
its login node with a target, as Trillium's do, could have met it too. The
failed study's depot keeps those caches, so the next bundle is a new study.

*The second bundle* (study `treeamr-frontier-3`, job 6158743 on
frontier01664, 2026-12-11, 23 minutes of the 1.5 hours) prepared and ran
all 16 runs: the recipe works. Every rank count started as one `srun`
step with its share of the GCDs, and every run of the workload exited 0.
The comparisons against the serial run, in Float64 and in Float32: through
host mirrors, 2, 4 and 8 ranks print what the serial run prints; with the
device buffers handed to Cray MPICH (`MPICH_GPU_SUPPORT_ENABLED=1`, the
GTL preloaded), 2, 4 and 8 ranks give wrong values, silently, more of them
with more ranks (1, 9 and 26 differing lines in Float64). On CUDA, Symmetry
and Trillium, the same comparison passed both ways. TreeAMR synchronizes
the backend before it hands a buffer to MPI. All ranks are on one node, so
Cray MPICH moves device buffers by GPU IPC.

*A third bundle* (spec `ipc-diag`, job 6159908 on frontier08440) ran the
direct path again in Float64 against job 6158743's serial run. As before,
2 ranks gave the same one wrong line, with the same hashes: the error is
deterministic. With `MPICH_GPU_IPC_ENABLED=0` it was no better (3 wrong
lines at 2 ranks, 26 at 8), nor with OLCF's `HSA_ENABLE_IPC_MODE_LEGACY=1`
and `GTL_ENABLE_HSA_IPC_SIGNAL_CACHE=1` (2 and 26). So GPU IPC is not the
cause, and no setting of the recipe tried fixes it. What is left lies
between TreeAMR, MPI.jl's AMDGPU extension and the GTL: how a buffer that
is a view of a device array reaches MPI as a pointer, whether the GTL
recognizes AMDGPU.jl's allocations as device memory, and stream order.
A small MPI.jl reproducer on Frontier, without TreeAMR, would tell.

*The reproducer* (`~/src/jl/AMDGPUMPIRepro`, MPI.jl and AMDGPU.jl 2.8.0
only, through this recipe) found the cause, and it is TreeAMR's, not the
recipe's. Its first bundle (study `amdgpu-mpi-repro-2`, job 6160394,
frontier07918) passed every case, element by element, at 2 and 8 ranks,
with GPU IPC on and off:
- **Allocations:** AMDGPU.jl's pool (reused and fresh), pools with and
  without an export handle type, `hipMalloc` and fine-grained memory.
- **Buffers and writers:** views at an offset, and buffers written by a
  kernel or from the host.
- **Readers:** a kernel or `hipMemcpy`.
- **Calls and partners:** `Isend`/`Irecv!` and `Send`/`Recv!`, one
  partner or all, and the host-staged control.

So Cray MPICH 9.1.0, its GTL and MPI.jl's AMDGPU extension move device
buffers correctly once they hold their data. HIP and HSA call every one of those
allocations device memory, so the pool problem reported with ROCm 7.1 and
later (AMDGPU.jl #1207, fixed in 2.11) does not arise with `rocm/7.0.2`, and
the CPU reads and writes MI250X memory coherently through a device pointer.

What breaks is the order TreeAMR uses (`send_stages!` in `src/ghosts.jl`).
A stage's first exchange makes its buffers with `new_stagebuffer`, which
allocates and zeroes them with `fill!`. That is asynchronous on the
task's stream: a GPUArrays kernel for `Float64`, `hipMemsetD32Async` for
`Float32`. TreeAMR then posts `irecv` into the device buffer at once, before
any `synchronize`. MPI writes a message that is already there outside the
stream, and the pending fill lands after it and zeroes the ghosts. The
second bundle (study `amdgpu-mpi-repro-3`, job 6160439) did just that:
- **Race:** a peer that is ahead, and a new receive buffer filled on the
  stream but not synchronized. Every element came back as the fill value,
  in nearly every round, at 2 and 8 ranks, with IPC on and off, also
  without other work on the stream.
- **Fix:** the same with a `synchronize` before posting the receive passed
  all 48 lines.

Host mirrors hide the race, since there the device buffer is written by a
`copyto!` ordered after the fill on the stream. It also explains why the
wrong lines followed regrids, which make new stage buffers, and why their
number moved with the GPU IPC settings, which change the timing. CUDA has
the same hazard, as CUDA.jl's `fill!` is asynchronous too, and passed by
timing alone.

The fix is TreeAMR's: synchronize the backend after making new stage
buffers and before posting receives into them. That means once in
`send_stages!` after the `stagebuffers` loop, or in `new_stagebuffer`
after its `fill!`. Any device buffer TreeAMR allocates and hands to MPI
before a synchronize, as `glue_buffers!` (`src/glue.jl`) does, needs the
same: a stream-ordered allocation is only safe for work after it on that
stream. TreeAMR's branch `eschnett-claude/device-recv-sync` synchronizes in
all three places. With it, TreeAMR's acceptance run passed on Frontier through
host mirrors and with device buffers, at 2, 4 and 8 ranks, in `Float64` and
`Float32` (study `treeamr-frontier-4`, job 6160847, 23 minutes). The recipe
needs no change and keeps `MPICH_GPU_SUPPORT_ENABLED=1`.

*Several nodes* (2026-12-11). Where a job gets whole nodes (`gpus.request = ""`)
and its runs their GPUs from `gpus.launch`, `gpus.max` is a node's GPUs,
and `resources = { gpus = 16 }` is two whole nodes; a number that is not a
multiple of a node's is refused. Elsewhere `max` stays what one job may
have. The job's `cores` are one node's, as for a CPU job. A run with ranks
spreads them over the job's nodes, or its own `nodes`, `ranks / nodes` on
each, every rank with an equal share of those nodes' GPUs (`%d`) and their
cores (`%c`), and `%n` is its nodes: 16 ranks of one GCD, 4 of four, or 8
ranks on one node. A run without ranks is on one node, with that node's
GPUs, or side by side with others with its share of the job's, which must
fit on one node. The queue is chosen for the nodes, so Frontier's `debug`
takes them as `batch` does.

*Both ran on Frontier* (study `treeamr-frontier-5`, TreeAMR `6314bbf`, with
its receive fix). Job 6161598 (`debug`, frontier08319): TreeAMR's GPU tests
in Float64 and Float32 side by side, one GCD each (`jobs/gpu-frontier.toml`),
both started at 21:43:52 UTC and passed, 1056 and 1052 tests, in 7.6
minutes for the two. Job 6161600 (`batch`, two nodes from frontier07930,
16 GCDs, spec `mpi-2nodes`): the MPI+GPU acceptance workload in Float64 at
16 ranks of one GCD through host mirrors and with device buffers, and at 8
ranks of two GCDs over both nodes with device buffers, each against the
serial run: all 101 checks passed, in 7 minutes.

*Checks.* The tests: Frontier's reference script for a job with a parallel
pair and a run of 8 ranks, and the refusals (GPUs that do not divide, an
`mpiexec` recipe, a `launch` without `%t`). On Frontier, through Erik:
TreeAMR's MPI+GPU acceptance workload (`test/mpi_device_workload.jl`, as
`jobs/mpi-gpu.toml` runs it on Symmetry) at 2, 4 and 8 ranks, through host
mirrors and with device buffers, against the serial run. It needs an
AMDGPU branch in TreeAMR's workload, as `test/gpu_tests.jl` got one.

Orion purges files older than 90 days. Since every `submit` bundle carries
the snapshot and the prepare step, it copies and compiles again what a purge
took. A cache purged while its `prepared` line stayed makes the job stop at
its precompile check, as on any site. Output is purged too: fetch what is to
be kept.

**Tests.** A fake relay: local folders for the two ends and for the scratch
root, a copy for a push, a pull and a fetch's transfer, and the driver run
with `sbatch`, `squeue`, `sacct` and `scancel` from `test/fakeslurm`, its
question answered on its input. A spec is prepared, submitted, pulled,
watched to the end and fetched by name, a chain keeps its order, a refusal
on the site submits nothing, and a cancel bundle marks its runs.

**The other commands** (2026-12-11). What
`list` and `delete` ask a site over ssh, every bundle's site step now
writes at its end, `from-<site>/holdings.txt`: the same survey
(`holdings_script`), with the time it was taken. `list` reads its copy and
says how old it is; where the relay's queue is newer, it says which jobs
are alive. `usage --measure` writes a bundle that runs `du` on every job
directory and leaves the sizes in the report tree (`.simlaunch/measured.txt`);
`usage` shows them after the pull for the jobs that recorded none. `delete`
asks here, from the survey, and writes a bundle whose site step refuses
while a job named `<study>-*` is in the queue, then deletes what the level
takes, found there with the same listings as over ssh, records it in the
runs' `diskusage.toml` and copies those into the report tree. `--caches`
also empties the report tree's `prepared-*`, since a pull deletes nothing
here and `prepare` must not trust the old copies. A whole study's deletion
removes the study's report tree there and writes `deleted.txt` into the
bundle's answers; `list` then removes the copy here and the manifests,
unless they are newer (a new study of the same name). The snapshot here
stays until then: `delete` again takes it. `resubmit` asks the report tree
whether a job of the spec has run, then writes a `submit` bundle; the job
finds its checkpoint on the site, as everywhere. No new driver: these are
bundles with a site step and no jobs, as `cancel`'s is.

On Frontier the same day: three bundles left surveys, and `list --site
frontier` showed its seven studies, their runs, caches and output; a
`usage --measure` bundle measured the 24 job directories of
`treeamr-frontier-3`, which `usage` showed after the pull; a `delete`
bundle removed what was left of `treeamr-frontier-2` there, after a yes
here and the driver's there, and the next `list` dropped it and this
machine's copy of its report tree. `resubmit` has not run there: no spec
for Frontier has checkpoints yet.

**Open:**

- MPI on Frontier is done, on one node and on two, and so are runs side by
  side on a node ("Filling a Frontier node" above);
- `list`, `usage --measure` and `delete` through the relay have run there;
  `resubmit` has not, for want of a spec with checkpoints; `combine`,
  `after` and `check-restart` do not work through a relay yet;
- fetched copies stay in `<relay>/fetched/` only until they are moved, but
  the report tree grows on both ends, since a pull deletes nothing; clearing
  it is the user's step.

## A session with the tool

The S1 sweep from start to finish, as it would have gone on 2026-11-15 with
Nibi down:

```bash
# the snapshot, from the XCTS worktree: finds and copies the six siblings
simlaunch snapshot ~/src/jl/XCTS-harmonic --study s1

# copy, instantiate, fetch, precompile on tri-login (checks ssh -O check first)
simlaunch prepare s1 --site trillium --spec jobs/s1-sweep.toml

# generate, show, submit; marks six SimWatch runs queued
simlaunch submit s1 jobs/s1-sweep.toml --site trillium

# one table across sites
simlaunch status s1

# copy results into simlaunch-data/s1/trillium/
simlaunch fetch s1
```

Moving the same study to Nibi when its nodes return is `prepare`, `submit`
and `fetch` again with `--site nibi`, using the spec's `[site.nibi]` table;
Nibi resolves and precompiles its own environment. Running it on the laptop
is `--site local`. `simlaunch submit --dry-run` prints the generated script and
the queue it chose without submitting, which is also how a new profile is
checked.

The Julia entry points stay the projects' own scripts: `test/octant_runs.jl`,
`examples/harmonic_single.jl`, `Pkg.test`. The tool never wraps or parses
them; it only decides where and how they run.

## Implementation

Julia (decided 2026-11-15), as a package with only standard-library dependencies:
`TOML` and `Dates`.

- The trickiest input is `Project.toml` and `Manifest.toml`: `[sources]`
  paths relative to the project, developed packages, manifest format versions,
  pins. The tool reads both files with `TOML`, following each path package's
  own `[sources]`. It does not use `Pkg.dependencies()`, which needs an
  instantiated environment and makes every command load `Pkg`. A package that
  only the manifest names by path (`Pkg.develop` without a `[sources]` entry)
  is refused, since a site gets no manifest and could not find it.
- Julia's backtick commands run `ssh`, `rsync` and `sbatch` without a shell,
  which removes a class of quoting bugs. `Base.shell_escape` covers the one
  place that still needs quoting: the command string for the remote shell.
- Installed as a Pkg app (`[apps]`, experimental in Julia 1.12), `simlaunch`
  is a command in `~/.julia/bin` with its own environment, separate from the
  projects it runs.
- Startup cost matters little: the tool runs a few times per study, not in a
  loop. It is to be measured with `Pkg` loaded. Status polling stays with
  SimWatch.
- Batch scripts are generated as text from templates kept beside the profiles,
  and tested by snapshot tests of the generated script for each site profile.

Rust would be the choice for a single fast binary used by people without
Julia, or called from SimWatch; neither applies. Bash is what the current
scripts use, and the reason they are hard to keep right: no data structures,
no TOML parser, and quoting through two shells.

## Migrating the existing scripts

Each script moves only when a run of it is due anyway, and its replacement is
checked against one run of the old one. Nothing that is running changes:
running jobs keep their scripts and directories, as SimWatch's rules already
require.

| Script | Becomes | Note |
| --- | --- | --- |
| TreeGH `.claude/orchestration/symmetry-run.sh` | a job spec per job kind (`suite1`, `suite4`, `hole:<section>`) | its `PART`, `TLIM` and `~` conventions become spec fields |
| TreeGH `ci/full-suite-symmetry.sh` | `simlaunch submit` of a suite spec on a `git archive` snapshot, then its `collect` step unchanged | each commit becomes a study of its own and compiles once; the fixed tree and its one cache slot go away. Posting the status stays a separate, asked-for step |
| TreeGH `bench/symmetry_mpi_gpu_env.sh` | the `mpi` and `cuda` environments, built by `prepare` per site | the HPC-X, Open MPI and mpi_abi_wrapper recipes move into the profiles |
| TreeGH `bench/symmetry_mpi_gpu.sh`, `_breakdown.sh`, `_steps.sh` | job specs with `ranks` and `mpi` | their comparisons stay as they are |
| XCTS `copy-to-symmetry.sh`, `launch.sh`, `run.sh` | `snapshot`, and a spec per task (`test`, `single`, `binary`, `adaptive`) | its tracked `Manifest.toml` stays for the laptop and CI; each site resolves its own |
| Scratch scripts of single studies (the S1 sweep, the harm-h1 to h3 batches) | specs under `jobs/` | written new for each study, as now, but a few lines long |
| The three skills | short pointers to the profiles, plus what is not a fact about a job (MFA, who to ask, cluster etiquette) | the profiles become the place a changed cluster fact is fixed |

The other packages' scripts move the same way:

| Script | Becomes | Note |
| --- | --- | --- |
| TreeAMR `bench/symmetry_*.sh` (11) | specs with variants, placement and MPI recipes | `symmetry_nested.sh`, `_mpi.sh` and `_affinity.sh` are the hardest cases, and the ones to try first |
| TreeAMR `bench/scan.sh`, `mpiscan.sh` | unchanged | laptop scans; their cluster versions become `threads` and `ranks` lists |
| TreeGRRMHD `ci/full-suite-symmetry.sh` | as TreeGeneralizedHarmonic's, its queue picked from the suite's time | its results already go to `full-suite/TreeGRRMHD/<sha>/` |
| TreeWaveOLDG `bin/symmetry/*.sh` (10) | specs; each script's `setup` becomes `prepare` | run lists move from environment variables into `[[run]]` tables, or stay as `vars` |
| The copies of `simwatch.sh` (TreeAMR, TreeGeneralizedHarmonic, TreeWaveOLDG, scratch copies) | one copy, carried by the tool | each project keeps its own until its last old script is retired |

SimLaunch does not convert drivers. A conversion is a change in the driver's
own package, reviewed and tested there, and whether a restarted run
reproduces an uninterrupted one is that package's property. SimLaunch states
the contract and checks it with `simlaunch check-restart`.
TreeGeneralizedHarmonic's checkpointing drivers, `test/octant_runs.jl`,
`test/binary_runs.jl` and `test/hole_runs.jl`, are converted together, as one
task in that repository that milestone 3 waits on. Until then they run with
`mutable_restarts = true`. Converting one means a `restart_from=`
argument beside `checkpoint=`, checkpoints written under a temporary name and
renamed, its CSVs started fresh in the job directory, and a
combine script that joins a chain's CSVs into the form `test/octant_study.jl`
and the other study scripts read. The packages without checkpoints today need
nothing: a run without `checkpoints = true` is one job in one directory.

`CLAUDE.md`'s command lines for the long runs stay as they are: they name the
Julia command, which the tool does not change.

## Non-goals

The tool decides where and how a command runs, and nothing about what it
computes. Explicitly out of scope:

- **A workflow engine.** No dependency graphs between runs, no
  parameter-sweep language, no retries by policy. A list of runs per job
  covers every study so far; a chain of restarts is the only dependency, and a
  threads list is the only expansion.
- **A daemon or a database.** State is the files on each site
  (`snapshot.toml`, the generated scripts, SimWatch's status files) and the
  cache on the laptop. A lost laptop cache costs a new snapshot, not a lost
  run.
- **Anything on the cluster that must be installed or kept running.**
  Generated scripts are plain bash and readable on their own.
- **Wrapping the Julia drivers.** Options such as `checkpoint=` and
  `walltime=` are passed through under the names the spec's `[restart]` table
  gives them; the drivers keep parsing their own arguments.
- **Pushing, tagging or posting.** The tool never runs `git push`, `gh` or a
  commit-status post. Those stay explicit, asked-for steps.
- **Hiding the cluster.** `--dry-run` shows every script, and a job can always
  be submitted by hand from the study's `jobs/` directory.

## Declined requests

Requests that were weighed and declined, with the reason and what is done
instead, so that they need not be argued again. A request that comes back
with a reason not given here is weighed again, and this list says the
outcome. Reports from agents come in as CONVERTING.md, "Reporting a
problem", describes; each is sorted as one of:

- **a bug**: SimLaunch broke its own rules or its documentation. Fixed.
- **a missing guard**: a mistake could go unnoticed. Usually a refusal with
  a message that names the right way, not a feature.
- **a gap**: a real use the concepts do not cover. An existing concept is
  extended where it can be.
- **a convenience**: waits until it comes up again.
- **against a principle**: declined, and listed here.

| Request | When, from | Why not | Instead |
| --- | --- | --- | --- |
| Refresh one script in a prepared study (`amend`) | 2026-11-20, TreeGRRMHD | Principle 1: runs from before and after the change would share a name but ran different code, and the study would no longer name its sources | A new study. `prepare` and `submit` refuse a copy changed on the site |
| A key for a product of runs | 2026-11-17, TreeAMR | It grows into a language: substitution, quoting, exclusions, conditions (principle 7) | A spec in Julia |
| `after --checkout`: run the after-script from the project as it is now | Dropped 2026-11-19 | Its output came from code in no snapshot (principle 1) | Run the corrected script on the laptop over what `fetch` brought back |
| Agents delete their own studies without asking | 2026-11-19, Erik | Which studies are an agent's own is hard to say once its session is gone | `delete` asks every time, and only Erik answers. Agents propose deletions after `simlaunch list` |
| Old checkpoints deleted by SimLaunch, or by a job, on its own | Open questions below, Erik | Deleting is the user's step (principle 8) | `delete --old-checkpoints` |
| A live measurement of disk usage in SimWatch | Open questions below, Erik | A measurement on a site is not SimWatch's to make, and would run all the time | `diskusage` written when a job ends; `simlaunch usage --measure` |

## What has run where

Milestones 1 to 3 of the plan's four are implemented.

- Run on clusters:
  - `trillium` (CPU): step S1's sweep of XCTS-harmonic, six runs side by
    side, a pinned thread scan of TreeWaveOLDG, 1 to 192 threads, and,
    with a toy project, MPI ranks on one and two nodes under MPICH_jll and
    under the system's Open MPI, each rank on its NUMA domain. On
    2026-12-16, TreeWaveOLDG's gate on TreeAMR 0.4 (PoCL), its three runs
    passing in job 3140496 with PoCL's cache in the study's scratch (36 MB
    after the gate), where it had failed without (3138203), and again in
    job 3140924 with the cache shared by the site's studies, in
    `<scratch>/.pocl/default` (35 MB after it). On 2026-12-29 the study's
    pinned Julia ("The study's Julia"), with a toy project in job 3253850
    of 15 seconds: `prepare` added the channel 1.13.5 to the site's juliaup
    beside `release`, and one run used it; four MPI ranks under `mpiabi`
    used the patched 1.13.4, pinned by its path. Both loaded the caches that
    `prepare` had compiled.
  - `fir`: S1's sweep from the same spec, with the same results, and the
    octant row below on one H100, after a precompile job on a GPU node. On
    2026-12-13 the MPI probe of "CUDA.jl's memory pool and UCX" on four
    H100s of fc10110 (job 10457895, after precompile job 10450455, which
    waited 55 minutes for a node): four ranks under the default recipe, as
    tasks of the h100 kind's new `launch` with `--gpu-bind=none`, each saw
    the step's four GPUs. The first run of the recipe under `srun` in a GPU
    job. Then a CPU job of four ranks on two nodes under the same recipe,
    which now loads `cuda/12.9` also there (job 10460010): between the nodes
    1.53 µs and 24.6 GB/s at 16 MiB, as without the module (1.47 µs, 24.6
    GB/s, 2026-11-15).
  - `nibi`: S1's sweep from the same spec, with the same results, after a
    precompile job on a compute node. On 2026-12-13 the MPI probe of
    "CUDA.jl's memory pool and UCX" on four H100s of g21 (job 30301117,
    after precompile job 30298664): four ranks under the default recipe, as
    tasks of the h100 kind's new `launch` with `--gpu-bind=none`, each saw
    the step's four GPUs, and device messages went over `cuda_ipc` once the
    pool was off. Then a CPU job of four ranks on two nodes under the same
    recipe, with `cuda/12.9` (job 30303282): between the nodes 2.74 µs and
    24.2 GB/s at 16 MiB, as without the module (2.64 µs, 24.2 GB/s).
  - `rorqual`: a toy project on one CPU node (rc13031, `znver4`, 192
    threads), job 29231941 of 1 h, 2026-12-12, after `prepare` compiled on
    the login node (rorqual1, the same EPYC 9654); and one H100 (rg31701,
    `sapphirerapids`, 16 threads) in the `cuda` environment, job 29232150,
    after a precompile job on a GPU node that found CUDA 13.5's runtime
    artifact without the compute nodes' internet. Then, after `mpiabi` was
    set up (Open MPI 4.1.5 through mpi_abi_wrapper 1.2.1), TreeAMR's gate-tier
    `mpi_tests` (passed in 224 s) and `bench/mpi.jl` at 16 ranks of 8
    threads on two nodes, one rank per NUMA domain, in job 29232654.
    With a profile of the session's own (`base = "rorqual"`, the recipe
    under the wrapper's `mpiexec` with `cuda/12.9`), TreeAMR's MPI+GPU run
    on four H100s of rg31602 (job 29235185): the device tests at 2, 3 and 4
    ranks, staged and direct, in Float64 and Float32, and `bench/mpi.jl` at
    1, 2 and 4 GPUs, all passed. CUDA.jl warned in each run that `ucx-cuda`
    had loaded the module's `libcudart.so.12` beside its own 13.5. A job of
    10 min (29234838) ran, though the documentation asks for 1 h.
    `StdEnv/2026` (Open MPI 5.0.10, UCX 1.22.0, `cuda/13.3`, a wrapper and a
    Julia patched for `gentoo/2026`) passed the same run (29241913); with
    CUDA.jl on the module's toolkit (`local = "true"` for `CUDA_Runtime_jll`
    and `CUDA_Compiler_jll`, both in the environment's `[extras]`, which
    SimLaunch cannot write yet) the warning went (29249397). Direct device
    messages were no faster than staged ones: UCX takes the memory of
    CUDA.jl's stream-ordered pool for `cuda-managed` and stages it through
    the host (35 GB/s between GPUs that NVLink joins). With
    `JULIA_CUDA_MEMORY_POOL=none` it uses `cuda_ipc`: on `StdEnv/2023` 123
    GB/s and 3.6 µs, a four-rank exchange of 16 MiB 184 µs instead of 2181;
    on `StdEnv/2026` 86 GB/s but 65–90 µs a message (probes 29248980,
    29248750, 29250183 and their `nopool` runs).
    TreeAMR's MPI+GPU run without the pool (29254216): direct now beats
    staged at 4 GPUs (two-level rhs 2.87 against 3.09 ms, 3.23 direct with
    the pool; regrid 7.2 against 8.3 ms), as on Symmetry (2.76); the
    messages were not most of a fill, so the gain is about 11%.
    Then under `srun`, through the h100 kind's `gpus.launch`, with the default
    recipe (job 29301047): the device tests passed, their own `mpiexec` one
    task of a step with `OMPI_MCA_rmaps_base_oversubscribe=1`. With
    `--gpu-bind=closest` a task saw only the GPU pair nearest its cores, and
    CUDA IPC reached only the other GPU of the pair (two-level rhs 3.17 ms
    direct at 4 GPUs; ping-pong 124 GB/s within a pair, 32 across); with
    `--gpu-bind=none` every task sees the four, each rank takes its own, and
    every pair gets 123 GB/s (probes 29302957 and 29303724, 2026-12-13).
    TreeAMR's MPI+GPU run with `--gpu-bind=none` (29308297): all passed, and
    direct at 4 GPUs is as fast as under the wrapper's `mpiexec` (two-level
    rhs 2.84 ms, 2.87 in 29254216; staged 3.09).
    With that final profile, the other combinations again: TreeAMR's CPU MPI
    job on two nodes (29311448; the recipe now loads `cuda/12.9`), `mpi_tests`
    passed and the 16-rank benchmark within 3% of 29232654; and a CUDA run
    without MPI on one H100 inside the `launch` step (29311349).
  - `trillium-gpu`: a TreeGeneralizedHarmonic octant row on one H100, in the
    `cuda` environment; and on 2026-12-13 the MPI probe of "CUDA.jl's memory
    pool and UCX" on the four H100s of trig0039, in `debug_full_node` (job
    1555790), under the wrapper's `mpiexec`.
  - `symmetry` (not a public cluster; its profile is not part of
    SimLaunch): the same row on one H200, after a precompile job on an H200
    node; TreeWaveOLDG's thread scan on an AMD node; and, with a toy
    project, a chain of three jobs, `check-restart`, a stopped job that
    submits its successor, and MPI ranks on one and two nodes under three
    recipes, each rank on its NUMA domain; two MPI ranks with one H200
    each, under MPICH_jll and under HPC-X with device buffers; TreeAMR's
    nested benchmark for two variants on one node; and on 2026-12-13 the MPI
    probe of "CUDA.jl's memory pool and UCX" on four H200s of cn111 in
    `h200q` (job 637692, after precompile job 637618), after which the
    profile's `mpiabi` and `hpcx` recipes set `JULIA_CUDA_MEMORY_POOL=none`.
  - `frontier`, through the relay: TreeAMR's GPU tests (`gpu_tests`, gate
    tier, on the device only) in Float64 and Float32 on one MI250X GCD of
    frontier06554 (EPYC 7A53), job 6156150 in the `debug` QOS, 2026-12-11.
    Both passed (1040 and 1036 tests, 400 s and 414 s). The bundle's
    prepare step compiled on login08 (EPYC 7763) for `znver3`, `status`
    read the runs from the report tree, and `fetch` brought the four output
    files with one Globus transfer. Found and fixed: the second `fetch`'s
    hint left out `--to`, and a study prepared within its `submit` bundle
    came back without its manifests. Later that day, with the Cray MPICH
    recipe, TreeAMR's MPI+GPU acceptance run passed at 2, 4 and 8 ranks on
    one node (job 6160847) and at 8 and 16 ranks on two (job 6161600), and
    its GPU tests ran side by side on two GCDs (job 6161598); `list`,
    `usage --measure` and `delete` ran through the relay ("Filling a
    Frontier node").
  - `lumi`, 2026-12-16 and -17: TreeAMR's gate tier prepared on the login node
    (uan04, EPYC 7742, `znver2`) for every node, with the packages in a depot
    under `/project` (the home has 20 GB and 100K files) and AMDGPU on the
    system's ROCm 6.3.4; MPIPreferences found Cray MPICH 8.1.32 with MPICH's
    ABI. Its GPU tests on two MI250X GCDs of `dev-g` (job 24583018) passed but
    ran one after the other: each step had taken both GCDs, from
    `SLURM_GPUS_PER_NODE`, which srun reads, and all 120G, since a step without
    `--mem` gets the job's. The MPI+GPU acceptance run on one node (job
    24583478) passed staged at 2, 4 and 8 ranks, and every direct run failed in
    the GTL, `hsa_amd_ipc_memory_attach`: with Frontier's
    `--gpu-bind=closest` a rank could not reach the other GCDs. A GPU kind's
    new `wrap` runs every task's command under a wrapper after the step's
    srun options; LUMI's step has `--gpu-bind=none`, drops the two variables,
    asks for `--mem-per-gpu`, and its `wrap` narrows each task to its share
    of the step's GCDs with `ROCR_VISIBLE_DEVICES`, in the order of their L3
    regions, as LUMI's `select_gpu` does. A probe (job 24584970) showed each
    task on its own GCD next to its cores, all GCDs in each task's reach, and
    two one-GCD steps side by side. Then the GPU tests ran side by side
    (job 24585184, 1056 and 1052 tests passed, 397 and 417 s) and the MPI+GPU
    run passed staged and direct at 2, 4 and 8 ranks in both types (job
    24585602, 20 min). CPU jobs cannot be submitted on the project, whose
    CPU hours are spent (`MaxSubmit = 0`), so the gate has not run there.
  - `local`: the one run of S1's sweep that fits into the laptop's memory.
- Tested on the laptop only, with stand-ins for `sbatch`, `squeue` and
  `scancel`: a precompile lock that is held or stale, a pre-empted job that
  submits its successor, and Nibi's GPU jobs.
- Run on the laptop by hand: two versions of a package in one job, with MPI
  ranks under MPICH_jll's `mpiexec`; on 2026-11-18, a suite of a commit
  (`snapshot --rev HEAD`) in one job at the site's Julia, 1.13.4, and at
  `julia = "1.14"`, juliaup's 1.14.0-beta1, each in its own `test`
  environment and with its own `compiled/v1.x` in the study's depot.
- Not yet run with a real code: restart chains. A real pre-emption
  has not happened, only its signal.
- Run on the laptop by hand, on 2026-12-29: the default of a real juliaup
  (a copy of its own) changed from 1.13.6 to 1.12.7 during a job, and the
  job's later runs stayed at 1.13.6.
- Not yet run on a cluster: a run's own Julia version, `snapshot --rev`, and
  a `juliaup update` under a queued job. The pinned Julia has not been
  through the relay to Frontier, only through the tests' fake one.
- Not yet: the memory part of the resource check; `--snapshot-pins`.

## Plan and open questions

Four milestones, each done when a real study has run through it on every
site it claims. The day counts are working time and exclude waits for queues
and for clusters that are down.

1. **One study, two sites.** Profiles for `local` and Trillium; snapshots with
   path sources and provenance; prepare on a login node; submit with SimWatch
   and `--dry-run`; per-site spec tables and the resource check. Done when
   step S1's sweep runs from one spec on `local` and on Trillium. About two
   days.

   Done on 2026-11-15: all six runs on Trillium (job 2865234), and on
   `local` the one run that fits into the laptop's 36 GB. Not implemented:
   the memory part of the resource check, and `--snapshot-pins`.
2. **The other sites and the device environments.** Profiles for Symmetry,
   Nibi and Trillium's GPUs; the remote precompile job and its lock; the
   `cuda` environment; the report of version differences between sites. Done
   when S1's sweep also runs on Nibi, a TreeGH octant smoke row runs on a
   Symmetry H200 and a Trillium H100, and a TreeWaveOLDG sequential job with
   a thread scan runs on Symmetry. About three days, most of it testing each
   site.

   Implemented on 2026-11-16, with a profile for Fir and the per-study depot
   in addition. Nibi's compute nodes and Symmetry's CPU nodes were down, so
   two of the runs went elsewhere:

   | Run | Site | Job | Result |
   | --- | --- | --- | --- |
   | S1's sweep | Fir (for Nibi) | 4362202 | six runs, `M_irr` identical to Trillium's |
   | Octant smoke row | Trillium, one H100 | 1342940 | finished |
   | Octant smoke row | Symmetry, one H200 | 599434 | finished, same values; precompile job 599432 |
   | TreeWaveOLDG thread scan, pinned | Trillium (for Symmetry) | 2869575 | 1 to 192 threads, `rhs` 40 times faster |
   | Octant smoke row | Fir, one H100 (fc10605) | 4409948 | finished, the same values as on Symmetry; precompile job 4409134 on a GPU node |
   | The same scan | Symmetry, cn102 (EPYC 7543) | 599475 | 1 to 64 threads, `rhs` 0.375 s to 0.020 s at 32; precompile job 599473 |
   | S1's sweep | Nibi, c143 | 27514859 | six runs in 27 minutes, `M_irr` identical to Trillium's and Fir's in all twelve digits; precompile job 27514148 on c151 |

   Nibi's nodes came back later that day, and the sweep ran there too,
   which completes this milestone. Seen on Symmetry and on Nibi: a version
   report that lists a difference (ForwardDiff 1.5.0 there, 1.4.8 on
   Trillium and Fir). Not yet seen on a cluster: a precompile lock
   that is held or stale.
3. **Queue rules, status, fetch, restarts.** SimLaunch delivers the restart
   contract and `simlaunch check-restart`. Converting TreeGeneralizedHarmonic's
   three checkpointing drivers is a separate task in that repository, done
   and tested there; this milestone waits on it and cannot finish before it.
   Done when `check-restart` passes for the converted drivers, a
   checkpointed GPU row survives a pre-emption on `h200preq` with the
   pre-empted job's directory unchanged (checksums before and after), a
   two-job chain runs on Trillium, its results land in `.claude/data` readable
   by the existing study scripts, and TreeAMR's nested benchmark runs as two
   variants with NUMA placement and two MPI recipes, on one node and on two.
   About three days.

   Implemented on 2026-11-16, and tested on the laptop only:

   | Part | Tested by |
   | --- | --- |
   | Queue choice by rule | the profiles of Trillium and Symmetry, without a queue |
   | A chain of three jobs with `--chain`, stopped at the walltime | a real driver under stand-ins for `sbatch`, `squeue` and `scancel` |
   | A stopped job on a pre-emptible queue submits its successor | the same, with SIGTERM to the job |
   | `check-restart`, passing and failing | real local jobs, a toy driver that follows the contract |
   | `status`, `fetch`, `usage`, `clean`, `combine` | the same runs |
   | Variants, test dependencies, MPI ranks under MPICH_jll's `mpiexec` | a run on the laptop, 2 and 3 ranks, by hand |
   | `srun` launchers, `numactl` placement, several nodes, the site's MPI | the generated scripts only (`test/reference/kepler-nested.sh`) |

   Run on Symmetry's AMD nodes on 2026-11-16, with a toy project (a
   counting driver that follows the restart contract, and an MPI hello that
   prints each rank's host and cores):

   | Run | Jobs | Result |
   | --- | --- | --- |
   | A chain of three jobs, `--chain 3`, `amddebugq` | 599478 to 599480 | the first stopped at its walltime after step 59, the second continued at 60 and finished, the third had nothing left to do |
   | `check-restart`, `amddebugq` | 599490, 599493, 599494, 599496 | passed: the stopped job's directory unchanged, the comparison accepted |
   | A job stopped on `amdpreq` (with `scancel`, as a pre-emption stops it) | 599500, 599502 | the stopped job submitted its successor from the compute node; that continued at step 17 and finished |
   | MPI on one node: 8 ranks × 8 threads for two variants, 2 ranks, under `srun --mpi=pmi2`; HPC-X's `mpiexec`; MPICH_jll's `mpiexec` | 599489, 599497 | every rank on its own NUMA domain, each variant its own version |
   | MPI on two nodes, `amdq`: 16 and 8 ranks under `srun`, 8 under HPC-X | 599491, 599498 | the ranks split evenly over cn095 and cn096, each on its domain |
   | `wait`, `status`, `usage`, `fetch` | the same | as on the laptop |

   Run on Trillium's CPU nodes on the same day, with the same toy project,
   prepared on the login node, both jobs in `debug`:

   | Run | Job | Result |
   | --- | --- | --- |
   | MPI on one node: 8 ranks × 24 threads for two variants under MPICH_jll and `srun --mpi=pmi2`; 8 × 24 and 2 × 4 under the system's Open MPI (mpi_abi_wrapper, the patched Julia, `srun --mpi=pmix`) | 2871423 on tri0494 | every rank on its own NUMA domain of 24 cores, each variant its own version |
   | MPI on two nodes: 16 × 24 under both recipes, 8 × 24 and 2 × 4 under the system's | 2871446 on tri0079 and tri0655 | the ranks split evenly over the nodes, each on its domain |

   Nothing had to be changed for Trillium. `srun` warns as on Symmetry when
   a step's `--cpus-per-task` exceeds the job's.

   TreeAMR's nested benchmark, on the same day: `bench/nested.jl` at
   `N = 16` for two variants, both `main` at bdb023f, so the two columns
   test the mechanism and the scatter, not a change
   ([`examples/treeamr-nested.toml`](examples/treeamr-nested.toml)). One
   node, job 599512 on cn099 (EPYC 7543), 7 minutes, precompile job 599510;
   the minimum time of a fill, in seconds:

   | Ranks × threads | `base` | `new` | Difference |
   | --- | --- | --- | --- |
   | 1 × 1 | 0.6008 | 0.6014 | 0.1 % |
   | 2 × 1 | 0.4632 | 0.4604 | −0.6 % |
   | 4 × 1 | 0.2367 | 0.2364 | −0.1 % |
   | 8 × 8, MPICH_jll under `srun` | 0.0566 | 0.0579 | 2.2 % |
   | 8 × 8, HPC-X | | 0.0439 | 24 % faster than MPICH_jll |

   Two nodes, 16 ranks × 8 threads, 8 ranks on each node
   ([`examples/treeamr-nested-2nodes.toml`](examples/treeamr-nested-2nodes.toml)):
   job 599511 on cn087 and cn099, `amdq`, 2 minutes:

   | Ranks × threads | `base` | `new` | Difference |
   | --- | --- | --- | --- |
   | 16 × 8, MPICH_jll under `srun` | 0.0433 | 0.0444 | 2.6 % |
   | 16 × 8, HPC-X | | 0.0298 | 33 % faster than MPICH_jll |

   What these runs found and fixed:

   - **A cache from one AMD generation is rejected on another.** The first
     precompile job ran on cn112 (EPYC 8534P) and the jobs on EPYC 7532
     nodes, which stopped at their precompile check (599483, 599484). A
     profile now names a target, exported as `JULIA_CPU_TARGET` where
     the caches are compiled and where they are used; the marker of what is
     prepared records it. Symmetry's was
     `generic;znver2,clone_all;znver4,clone_all`. It is `znver2` since
     the profiles name architectures and the AMD queues keep off cn112.
   - **A file written on a compute node shows on the login node late.**
     `prepare` found no marker right after precompile job 599476 had ended.
     It now looks again for up to a minute.
   - **Under an `mpiexec`, `SLURM_LOCALID` is the batch step's.** All ranks
     were bound to domain 0. The placement now reads the rank from Open MPI
     or Hydra there, and from `srun` only under `srun`.

   `srun` warned that a step's `--cpus-per-task` exceeds the job's ("may
   never run") when a run has fewer ranks than the job's largest; the step
   ran. A step is now started without the job's `SLURM_CPUS_PER_TASK`
   (`env -u`), which removes the warning and changes nothing else: probe
   job 601766 on cn083, which also saw `--kill-on-bad-exit=1` end three
   sleeping ranks at once and the placement give each of 8 ranks its own
   domain. Known and left: under HPC-X's `mpiexec` Julia writes terminal title sequences into the
   output.

   Open of the done-when list: `check-restart` for the converted drivers,
   a checkpointed GPU row on `h200preq`, and a chain on Trillium with its
   results read by the study scripts. A real pre-emption has not happened yet, only its signal. Not implemented: the
   memory part of the resource check, `--snapshot-pins`, `combine` on the
   laptop, and the removal of a snapshot from the laptop.
4. **Migration.** The tables above, one script at a time, each when a run of
   it is due. Done when `symmetry-run.sh` and XCTS's three scripts are retired
   and the skills point at the profiles.

   TreeAMR's nine scripts were converted first and ran on Symmetry. What
   that found, on 2026-11-17:

   - Done: a spec in Julia in place of a key for a product of runs; the
     NUMA domains counted on the node; `--kill-on-bad-exit=1`; the host and
     CPU model in every job directory; `simlaunch after`; `node` and
     `sbatch_args` described as the way to choose or avoid nodes.
   - `prepare` waits for its precompile jobs, but its last line was "precompile
     job … running", which read afterwards as if it had left the job
     behind. It now prints how each job ended and a closing line.
   - Compiled caches of two CPU types in one depot: see "Architectures" in
     "Site profiles". A study now has a depot per architecture. Ran on
     Symmetry on 2026-11-17 with a toy study:

     | Nodes | Jobs | What the job loaded |
     | --- | --- | --- |
     | AMD, cn083 (EPYC 7532) | precompile 601812, job 601814 | from `depot-amd` only; caches built for `znver2` and `znver4`, no `generic` |
     | H200, cn113 (Xeon Platinum 8452Y) | precompile 601816, job 601817 | from `depot-h200` only; caches built for `sapphirerapids`, with AVX-512 |

     The login node's depot holds MPIPreferences and Preferences only.
     Eight packages are in both jobs' depots, each compiled for its own
     nodes. The AMD job also ran 8 and 2 MPI ranks under `srun`, each rank
     on its own NUMA domain and without the `--cpus-per-task` warning.
     The AMD target was `znver2;znver4,clone_all` in these jobs. It is
     `znver2` since cn112 is kept out of the AMD queues, and that ran the
     same day: precompile job 601842 and job 601843, both with
     `--exclude=cn112`, on cn107 (EPYC 7543, Zen 3), which loaded caches
     built for `znver2` from `depot-amd`. `largememq` has not run: cn112
     was busy, and a precompile job waiting there would then have held the
     site's precompile lock against every other `prepare`. Not seen yet: a Zen 2
     node loading what a Zen 3 node compiled; a job on cn111, whose Xeon Gold 6442Y must accept what
     cn113 compiled; if it does not, the job stops at its precompile check.
   - Open, each to be designed:
     - a `depot` root in a profile's `[paths]`, since home is small on most
       sites and compiled caches need not live there;
     - a new study derived from one on the site, with its manifests and
       caches copied, so that a one-line fix does not compile everything
       again. One depot shared by all studies stays ruled out (see "The
       study's depot"), and so does changing a study's sources in place:
       its finished runs point at them;
     - a smoke run of every run of a spec on `local` before `submit`, which
       needs a convention for a tiny size;
     - the launcher for a GPU job chosen by the tool (the recipe names,
       `jll` and `mpiabi`, are the same on every site since 2026-11-18);
     - MPI recipes for the GPU jobs of Nibi and Fir, whose `mpiabi` recipe
       starts its ranks with `srun`.

**Open questions for Erik:**

- [x] **Language.** Julia.
- [x] **Pins by default.** Snapshots keep GitHub pins as pins, so runs match
  CI, and warn when a local checkout differs from its pin.
- [x] **Where specs live.** In each project's `jobs/`, committed with the
  study.
- [x] **Symmetry's suite tree.** One compile per commit: each commit is a
  study of its own, and the fixed tree goes away.
- [x] **Converting the drivers.** `octant_runs.jl`, `binary_runs.jl` and
  `hole_runs.jl` are converted together, as a task in TreeGeneralizedHarmonic
  and not by SimLaunch, which delivers the contract and `check-restart`.
  Milestone 3 waits on that task.
- [x] **Different versions on different sites.** Accepted. Each site resolves
  its own manifests; the tool reports the differences and does not prevent
  them.
- [x] **Old checkpoints.** Deleted by whoever runs the jobs, with
  `delete --old-checkpoints`; never by SimLaunch or a job on its own.
- [x] **Suites without `Pkg.test`.** Accepted on every site: a suite job runs
  `test/runtests.jl` in a prepared environment.
- [x] **Disk usage in SimWatch.** `simlaunch usage` is where it is asked
  for. SimWatch gets a `diskusage` key with what is known when a job ends,
  not a live measurement.
- [x] **Frontier through the relay.** The design in
  [Sites without ssh: the relay](#sites-without-ssh-the-relay): bundles
  for the commands that write, the report tree for those that read, the
  driver's second version in `templates/relay`, and `sites/frontier.toml`.
  Done on 2026-12-11: the fake relay runs a spec end to end in the tests,
  and TreeAMR's GPU tests ran on Frontier from a SimLaunch bundle and were
  fetched by a Globus transfer list ("What has run where").
