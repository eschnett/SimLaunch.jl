# Sites reached through a relay: SimLaunch writes bundles, the user carries
# them over and runs them, and what comes back is read from the report
# tree's copy on this machine (PLAN.md, "Sites without ssh: the relay").

"The version of `templates/relay` that SimLaunch's bundles need."
const RELAY_VERSION = 2

"""
A relay site's report tree on this machine, as a site of its own: its runs'
files are read there as a local site's are. It cannot run anything on the
site, and its scratch root is the report tree's copy.
"""
function relay_view(site::Site)
    isrelay(site) && !site.mirror || return site
    names = fieldnames(Site)
    values = Any[getfield(site, f) for f in names]
    values[findfirst(==(:scratch), names)] = report_local(site)
    values[findfirst(==(:mirror), names)] = true
    return Site(values...)
end

relay_from(site::Site) = joinpath(site.relay.root, site.relay.from)
relay_to(site::Site) = joinpath(site.relay.root, site.relay.to)
"What a study's bundles answered, in the report tree's copy on this machine."
reported(site::Site, study) = joinpath(report_local(site), study, ".simlaunch")

"The driver as it goes to the site: the template, with the site's relay and account."
relay_driver(site::Site) = replace(read(joinpath(PKGROOT, "templates", "relay"), String),
                                   "@SITE@" => site.name, "@ROOT@" => site.relay.remote,
                                   "@ACCOUNT@" => something(site.account, ""))

"Put the driver into `to-<site>/` when the copy there is not SimLaunch's, and say what to do with it."
function offer_driver(site::Site, io::IO)
    file = joinpath(relay_to(site), "relay")
    text = relay_driver(site)
    isfile(file) && read(file, String) == text && return
    mkpath(dirname(file))
    write(file, text)
    chmod(file, 0o755)
    println(io, "SimLaunch's relay driver, version $RELAY_VERSION, is in $file; the bundles need it. Read it, push it, and ",
            "install it on $(site.name): install -m 755 $(joinpath(site.relay.remote, site.relay.to, "relay")) ~/bin/relay")
    return
end

# The queue, as `relay status` or `relay submit` last wrote it.

"""
The user's jobs in the site's queue as the relay last saw them: the time it
looked (or `nothing`) and the jobs, ID => name.
"""
function relay_queue(site::Site)
    file = joinpath(relay_from(site), "queue.txt")
    isfile(file) || return nothing, Dict{String,String}()
    lines = readlines(file)
    when = isempty(lines) ? nothing : utc_time(chopprefix(lines[1], "# "))
    jobs = Dict{String,String}()
    for l in lines[2:end]
        w = split(l)
        length(w) >= 2 && (jobs[w[1]] = w[2])
    end
    return when, jobs
end

"""
Whether a run that says queued or running has lost its job: the queue, as
the relay last saw it, is newer than the run's own last word and does not
hold the job.
"""
relay_lost(when, jobs, job, updated) = when !== nothing && updated !== nothing && updated < when && !haskey(jobs, job)

"""
Whether the report tree shows that job `job`, named `jobname` (`<study>-<spec>`),
ended after the relay last saw the queue at `when`: it has runs, none of them
queued or running, and the last of them was updated after `when`. A job that
is not SimLaunch's, or that was killed before its runs could say so, has not.
"""
function relay_ended(site::Site, when, job, jobname)
    when === nothing && return false
    view = relay_view(site)
    root = report_local(site)
    isdir(root) || return false
    last = nothing
    for study in readdir(root)
        isdir(joinpath(root, study)) && startswith(jobname, study * "-") || continue
        for (_, text) in run_files(view, study, "simwatch.toml")
            t = try TOML.parse(text) catch; continue end
            string(get(get(t, "slurm", Dict{String,Any}()), "job_id", "")) == job || continue
            get(t, "status", "") in ("queued", "starting", "running") && return false
            updated = utc_time(string(get(t, "updated", "")))
            updated === nothing && return false
            last = last === nothing ? updated : max(last, updated)
        end
    end
    return last !== nothing && last > when
end

"""
The queues that take one job at a time and, as the relay last saw it, hold one
of the user's. A job there that the report tree shows ended since does not count.
"""
function relay_busy(site::Site)
    when, _ = relay_queue(site)
    file = joinpath(relay_from(site), "queue.txt")
    busy = Set{String}()
    isfile(file) || return busy
    for l in readlines(file)[2:end], qu in all_queues(site)
        w = split(l)
        qu.one_at_a_time && qu.name ∉ busy && length(w) >= 4 && w[4] == qu.partition &&
            (qu.qos === nothing || (length(w) >= 5 && w[5] == qu.qos)) &&
            !relay_ended(site, when, w[1], w[2]) && push!(busy, qu.name)
    end
    return busy
end

"The spec's jobs that are queued or running, as the runs' files in the report tree and the relay's queue say."
function relay_active(view::Site, study, name)
    when, jobs = relay_queue(view)
    ids = String[]
    for (_, text) in run_files(view, study, "simwatch.toml")
        t = try TOML.parse(text) catch; continue end
        startswith(get(t, "name", ""), name * "/") || continue
        get(t, "status", "") in ("queued", "starting", "running") || continue
        job = string(get(get(t, "slurm", Dict{String,Any}()), "job_id", ""))
        isempty(job) && continue
        relay_lost(when, jobs, job, utc_time(string(get(t, "updated", "")))) && continue
        push!(ids, job)
    end
    return unique!(ids)
end

"The bundles in `to-<site>/` that have not been run there, as far as the pulls tell."
function waiting_bundles(site::Site)
    dir = relay_to(site)
    isdir(dir) || return String[]
    names = [chopsuffix(f, ".tar.gz") for f in readdir(dir) if endswith(f, ".tar.gz")]
    return sort!(filter(n -> !isfile(joinpath(relay_from(site), n, "submitted.txt")) &&
                             !isfile(joinpath(relay_from(site), n, "prepare.log")), names))
end

"A line on how old the report tree's copy and the relay's queue are."
function relay_age(site::Site, io::IO)
    when, _ = relay_queue(site)
    println(io, "$(site.name), through the relay: ", when === nothing ? "no queue has come back yet" :
                                                      "the queue as of $(Dates.format(when, "yyyy-mm-dd HH:MM")) UTC",
            "; runs as of the last pull")
    for b in waiting_bundles(site)
        println(io, "$(site.name): bundle $b waits to be pushed and run (relay submit $b)")
    end
    return
end

# Bundles

"""
    make_bundle(fill, site, name; io) -> name

Write a bundle: `fill(dir)` writes its files into `dir`, then it is packed
into `to-<site>/<name>.tar.gz` with its checksum, as `frontier-relay bundle`
packs one, and the driver is offered if the site's copy is not SimLaunch's.
"""
function make_bundle(fill, site::Site, name; io::IO)
    checkname("a bundle's name", name)
    out = mkpath(relay_to(site))
    tarball = joinpath(out, name * ".tar.gz")
    ispath(tarball) && fail("$tarball exists already; wait a second and try again")
    mktempdir() do tmp
        dir = mkpath(joinpath(tmp, name))
        write(joinpath(dir, "RELAY"), "$RELAY_VERSION\n")
        fill(dir)
        # the driver takes plain files and directories only
        odd = filter(!isempty, split(read(`find $dir ! -type f ! -type d`, String), '\n'))
        isempty(odd) || fail("the relay takes plain files and directories only, and the bundle holds ",
                             join(relpath.(odd, dir), ", "), ". A snapshot with links cannot go through the relay")
        flags = Sys.isapple() ? ["--no-mac-metadata", "--no-xattrs"] : String[]
        run(addenv(`tar $flags -czf $tarball -C $tmp $name`, "COPYFILE_DISABLE" => "1"))
    end
    sum = first(split(read(`bash -c "if command -v sha256sum > /dev/null; then sha256sum $(q(tarball)); else shasum -a 256 $(q(tarball)); fi"`, String)))
    write(tarball * ".sha256", "$sum  $name.tar.gz\n")
    println(io, "bundle $name: $tarball, ", kb_string(cld(filesize(tarball), 1024)))
    offer_driver(site, io)
    return name
end

"What carries a bundle to the site and back."
function bundle_steps(site::Site, name; io::IO)
    println(io, "next: push it, run it on $(site.name) and pull what comes back:")
    println(io, "  1. ", isempty(site.hint) ? "push $(relay_to(site))" : "on this machine, push $(site.relay.to)/ ($(site.hint))")
    println(io, "  2. on $(site.name): relay submit $name")
    println(io, "  3. pull $(site.relay.from)/, then run `simlaunch status` or `simlaunch wait`")
    return
end

"The sums of the snapshot's files, as `cksum` gives them, but for `tools/`: what the site's copy is checked against."
function snapshot_sums(study)
    here = joinpath(cache_root(), study)
    tops = filter(!=("tools"), readdir(here))
    return read(`bash -c "cd $(q(here)) && find $(join(q.(tops), " ")) -type f -exec cksum {} +"`, String)
end

"Copy the snapshot, its sums and SimLaunch's tools into a bundle."
function bundle_snapshot(dir, study)
    run(`rsync -a $(joinpath(cache_root(), study) * "/") $(joinpath(dir, "study") * "/")`)
    write(joinpath(dir, "study.cksum"), snapshot_sums(study))
    mkpath(joinpath(dir, "tools"))
    for tool in TOOLS
        cp(joinpath(PKGROOT, "templates", tool), joinpath(dir, "tools", tool); force = true)
    end
    mkpath(joinpath(dir, "batch"))
    return
end

"The start of a bundle's site step: paths, and the login node's CPU for the record."
function site_step_start(io::IO, site::Site, study, what)
    print(io, """
          #!/bin/bash
          # Generated by SimLaunch $VERSION_STRING: $what, on site $(site.name), through the relay.
          # It runs on the login node, in the unpacked bundle. A refusal ends it, and then nothing is submitted.
          set -euo pipefail

          B=\$PWD                                  # the unpacked bundle
          CODE=$(shpath(study_code(site, study)))
          SCRATCH=$(shpath(study_scratch(site, study)))
          REPORT=$(shpath(study_report(site, study)))       # comes back with every pull
          JULIA=$(shpath(site.julia_bin))
          refuse() { echo "simlaunch: \$*" >&2; exit 1; }

          echo "=== $what, on \$(hostname -s), \$(date -u +%FT%TZ) ==="
          lscpu 2>/dev/null | grep -m1 'Model name' || true
          """)
    return
end

"Bash text that checks the site's copy against the snapshot and copies the bundle's into place."
function site_step_copy(io::IO, site::Site, study)
    created = get(load_snapshot(study), "created", "another time")
    print(io, """

          # The site's copy must be this snapshot: the same snapshot.toml, and no file changed there.
          if [ -f "\$CODE/snapshot.toml" ] && ! cmp -s "\$B/study/snapshot.toml" "\$CODE/snapshot.toml"; then
              refuse "$(site.name) holds another snapshot named $study, taken" \\
                  "\$(sed -n 's/^created = "\\(.*\\)"\$/on \\1/p' "\$CODE/snapshot.toml"); this one was taken on $created." \\
                  "Its environments and compiled caches are not this one's. Snapshot again under another name"
          fi
          if [ -d "\$CODE" ]; then
              changed=\$(cd "\$CODE" && while read -r a b p; do
                  s=\$(cksum "\$p" 2>/dev/null | cut -d' ' -f1,2) || true
                  if [ -n "\$s" ] && [ "\$s" != "\$a \$b" ]; then echo "\$p"; fi
              done < "\$B/study.cksum")
              [ -z "\$changed" ] || refuse "the copy of study $study on $(site.name) differs from its snapshot in" \\
                  \$changed": it was changed there. A changed source is a new study: snapshot it under another name"
          fi
          mkdir -p "\$CODE/tools" "\$CODE/jobs" "\$SCRATCH/logs" "\$REPORT/logs" "\$REPORT/.simlaunch"
          rsync -a "\$B/study/" "\$CODE/"
          cp -f "\$B"/tools/* "\$CODE/tools/"
          """)
    return
end

"""
Bash text that prepares the combinations unless every one is prepared
already, checks that they are, and copies the answers into the report tree:
the manifests resolved there and the prepared combinations.
"""
function site_step_prepare(io::IO, site::Site, study, needed, script)
    line(c) = prepared_line_text(site, c)
    file(c) = shpath(prepared_file(site, study, c.arch))
    println(io)
    println(io, "# Prepare: instantiate and precompile on this node, unless it was done for every combination already.")
    for m in site.modules
        println(io, "set +u; module load $(q(m)); set -u")
    end
    println(io, "cp -f \"\$B/batch/$script\" \"\$CODE/jobs/\"")
    println(io, "if ", join(["grep -qxF $(line(c)) $(file(c)) 2>/dev/null" for c in needed], " && "), "; then")
    println(io, "    echo ", q("=== study $study is prepared on $(site.name) already ==="))
    println(io, "else")
    println(io, "    bash \"\$CODE/jobs/$script\"")
    println(io, "fi")
    for c in needed
        println(io, "grep -qxF $(line(c)) $(file(c)) 2>/dev/null || refuse ",
                q("study $study is not prepared on $(site.name) for $(combo_text(c)); the log above says why"))
    end
    println(io, "mkdir -p \"\$REPORT/.simlaunch/manifests\"")
    for envdir in unique!([c.envdir for c in needed])
        m = "\"\$CODE\"/$(q(envdir))/Manifest.toml"
        println(io, "if [ -f $m ]; then cp -f $m \"\$REPORT/.simlaunch/manifests/\"$(q(replace(envdir, "/" => "--") * ".toml")); fi")
    end
    for arch in unique!([c.arch for c in needed])
        println(io, "cp -f $(shpath(prepared_file(site, study, arch))) \"\$REPORT/.simlaunch/prepared-$arch\"")
    end
    return
end

"The combinations of `needed` that the report tree says are prepared, whichever Julia build compiled them."
function reported_prepared(site::Site, study, needed)
    return filter(needed) do c
        file = joinpath(reported(site, study), "prepared-$(c.arch)")
        isfile(file) && any(l -> startswith(l, combo_line(c) * "\tjulia "), readlines(file))
    end
end

"""
Copy every manifest the site resolved, as the report tree holds them, into
the laptop's store, where `fetch` and the version report find them. A study
prepared within a `submit` bundle has had no `prepare` on the laptop to do
it.
"""
function collect_manifests(site::Site, study)
    dir = joinpath(reported(site, study), "manifests")
    isdir(dir) || return
    store = mkpath(joinpath(manifest_store(study), site.name))
    for f in readdir(dir)
        endswith(f, ".toml") && cp(joinpath(dir, f), joinpath(store, f); force = true)
    end
    return
end

"Copy the manifests the site resolved from the report tree into the laptop's store; false if it holds none."
function copy_reported_manifest(site::Site, study, envdir, mine)
    src = joinpath(reported(site, study), "manifests", replace(envdir, "/" => "--") * ".toml")
    isfile(src) || return false
    mkpath(dirname(mine))
    cp(src, mine; force = true)
    return true
end

"""
`prepare` on a relay site: if the report tree shows every combination
prepared, report the versions and stop; else make a bundle that copies the
study and prepares it.
"""
function relay_prepare(study, s::Site, needed; io::IO)
    check_connection(s)
    done = reported_prepared(s, study, needed)
    if length(done) == length(needed)
        report_versions(io, s, study, needed)
        println(io, "study $study is prepared on $(s.name), as the last pull shows")
        return needed
    end
    isempty(done) || println(io, "prepared on $(s.name) already, as the last pull shows: ", join(combo_text.(done), ", "))
    name = "$study-prepare-$(stamp())"
    script = "prepare-$(stamp()).sh"
    make_bundle(s, name; io) do dir
        bundle_snapshot(dir, study)
        write(joinpath(dir, "batch", script), prepare_script(s, study, needed))
        write(joinpath(dir, "MANIFEST"), """
              $name: prepare SimLaunch's study $study on $(s.name).

              Made by SimLaunch $VERSION_STRING on $(Dates.format(now(), "yyyy-mm-dd HH:MM")).
              study/     the study's snapshot, as `simlaunch snapshot` took it ($(snapshot_label(study)))
              tools/     SimLaunch's tools, for study/tools/
              batch/$script   SimLaunch's prepare script for the combinations below

              prepare.sh, on the login node: checks that $(study_code(s, study))
              holds this snapshot or nothing of it, copies it there, runs the prepare
              script (instantiate, precompile), and copies the resolved manifests and
              the prepared combinations into $(study_report(s, study))/.simlaunch/.
              It submits no job.

              Combinations: $(join(combo_text.(needed), "; "))
              """)
        open(joinpath(dir, "prepare.sh"), "w") do f
            site_step_start(f, s, study, "prepare study $study")
            site_step_copy(f, s, study)
            site_step_prepare(f, s, study, needed, script)
            println(f, "echo ", q("=== study $study is prepared on $(s.name) ==="))
            site_step_survey(f, s)
        end
    end
    bundle_steps(s, name; io)
    println(io, "then `simlaunch prepare` again reports the versions it resolved")
    return needed
end

"A study's project and commit, for a bundle's MANIFEST."
snapshot_label(study) = string(project_label(load_snapshot(study)), ", taken ", get(load_snapshot(study), "created", "?"))

"""
`submit` on a relay site: a bundle that copies and prepares the study where
needed, checks what `submit` checks, submits the job (a chain: one after
another) and marks its runs queued. Returns the bundle's name.
"""
function relay_submit(job::Job, spec; chain::Integer = 1, io::IO = stdout)
    s, study = job.site, job.study
    report_left_out(io, job)
    job.checkpoints && job.mutable &&
        @warn "$(job.name): mutable_restarts = true. Its jobs share one directory and append to earlier output; nothing is made read-only."
    needed = combos(job)
    code = study_code(s, study)
    when = stamp()
    base = "$(job.name)-$when"
    name = "$study-$base"
    remote = joinpath(code, "jobs", base * ".sh")
    prep = "prepare-$when.sh"
    hours = something(job.time, 0) * job.nodes * chain / 3600
    refusals = ["if the script's name is taken"]
    job.queue !== nothing && job.queue.one_at_a_time && push!(refusals, "if queue $(job.queue.name) holds a job of yours")
    job.checkpoints && push!(refusals, "if a job of this spec is queued")
    make_bundle(s, name; io) do dir
        bundle_snapshot(dir, study)
        write(joinpath(dir, "batch", prep), prepare_script(s, study, needed))
        write(joinpath(dir, "batch", base * ".sh"), generate(job; script = remote))
        write(joinpath(dir, "batch", base * ".toml"), spec_toml(spec))
        endswith(spec, ".jl") && cp(spec, joinpath(dir, "batch", base * ".jl"))
        open(joinpath(dir, "jobs.list"), "w") do f
            for k in 1:chain
                println(f, "job$k batch/$base.sh", k == 1 ? "" : " afterany:job$(k - 1)")
            end
        end
        write(joinpath(dir, "MANIFEST"), string("""
              $name: submit spec $(job.name) of SimLaunch's study $study on $(s.name).

              Made by SimLaunch $VERSION_STRING on $(Dates.format(now(), "yyyy-mm-dd HH:MM")).
              study/     the study's snapshot ($(snapshot_label(study)))
              tools/     SimLaunch's tools, for study/tools/
              batch/     the prepare script, the batch script $base.sh, and the spec as read

              prepare.sh, on the login node: checks that $code holds this snapshot or
              nothing of it, copies it there, prepares what is not prepared yet, and
              refuses $(join(refusals, ", ", " or ")).
              jobs.list: $(chain == 1 ? "one job" : "$chain jobs, each after the one before has ended").
              after-submit.sh: marks the runs queued for SimWatch.

              At most $(round(hours; digits = 2)) node-hours$(job.gpus == 0 ? "" : job.nodes > 1 ? " ($(job.gpus) GPUs of $(job.nodes) whole nodes)" : " ($(job.gpus) GPU$(job.gpus == 1 ? "" : "s") of a whole node)").
              Output: $(study_scratch(s, study)); logs and status: $(study_report(s, study)).

              """, sprint(describe, job)))
        open(joinpath(dir, "prepare.sh"), "w") do f
            site_step_start(f, s, study, "submit spec $(job.name) of study $study")
            site_step_copy(f, s, study)
            site_step_prepare(f, s, study, needed, prep)
            println(f)
            println(f, "# What `submit` checks, here and now.")
            println(f, "[ ! -e $(shpath(remote)) ] || refuse ", q("the script $remote exists already: make the bundle again"))
            if job.queue !== nothing && job.queue.one_at_a_time
                println(f, "busy=\$(squeue -h -u \"\$(id -un)\" $(queue_filter(job.queue)) -o %i 2>/dev/null | head -n 1)")
                println(f, "[ -z \"\$busy\" ] || refuse \"queue $(job.queue.name) takes one job at a time and holds job \$busy:\" ",
                        q("make the bundle again with --queue and another queue"))
            end
            if job.checkpoints
                println(f, "active=\$(squeue -h -u \"\$(id -un)\" -n $(q("$study-$(job.name)")) -o %i 2>/dev/null | paste -sd, -)")
                println(f, "[ -z \"\$active\" ] || refuse \"job \$active of spec $(job.name) is queued or running: a run with checkpoints has one job at a time\"")
            end
            println(f, "cp -f \"\$B\"/batch/$(q(base)).* \"\$CODE/jobs/\"")
            site_step_survey(f, s)
            println(f, "echo ", q("=== ready to submit $base.sh ==="))
        end
        write(joinpath(dir, "after-submit.sh"), """
              #!/bin/bash
              # Generated by SimLaunch $VERSION_STRING: the runs of job(s) "\$@" are marked queued for SimWatch,
              # and the job IDs recorded for the laptop.
              set -euo pipefail
              first=\$1
              shift
              rest=
              for id in "\$@"; do rest=\${rest:+\$rest, }\$id; done
              bash $(shpath(remote)) --queued "\$first" "\$rest"
              mkdir -p $(shpath(joinpath(study_report(s, study), ".simlaunch", "submitted")))
              echo "\$first \$*" > $(shpath(joinpath(study_report(s, study), ".simlaunch", "submitted", base)))
              """)
    end
    describe(io, job)
    bundle_steps(s, name; io)
    return name
end

"`cancel` on a relay site: a bundle that marks the spec's runs, cancels its jobs and marks again."
function relay_cancel(study, name, s::Site, text; io::IO = stdout)
    check_connection(s)
    stamped = "[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]"
    scripts = "$(shpath(joinpath(study_code(s, study), "jobs")))/$(q(name))-$stamped.sh"
    bundle = "$study-$name-cancel-$(stamp())"
    make_bundle(s, bundle; io) do dir
        write(joinpath(dir, "MANIFEST"), """
              $bundle: cancel the jobs of spec $name of SimLaunch's study $study on $(s.name).

              Made by SimLaunch $VERSION_STRING on $(Dates.format(now(), "yyyy-mm-dd HH:MM")).
              prepare.sh, on the login node: marks the spec's runs that have not ended as
              cancelled ("$text"), cancels your jobs named $study-$name with scancel,
              waits for them to leave the queue, and marks again what they wrote.
              It submits no job.
              """)
        open(joinpath(dir, "prepare.sh"), "w") do f
            site_step_start(f, s, study, "cancel spec $name of study $study")
            print(f, """

                  mark() {
                      for f in $scripts; do
                          [ -f "\$f" ] || continue
                          if grep -q -- --cancelled "\$f"; then bash "\$f" --cancelled $(q(text)); fi
                      done
                  }
                  ls $scripts > /dev/null 2>&1 || refuse $(q("no job of spec $name has been submitted on $(s.name)"))
                  echo "marked as cancelled: \$(mark | sort -u | paste -sd' ' -)"
                  for round in 1 2 3; do              # a job told to stop may have submitted a successor
                      ids=\$(squeue -h -u "\$(id -un)" -n $(q("$study-$name")) -o %i 2>/dev/null | paste -sd' ' -)
                      [ -n "\$ids" ] || break
                      echo "cancelling job(s) \$ids"
                      scancel \$ids
                      for k in \$(seq 60); do
                          [ -z "\$(squeue -h -u "\$(id -un)" -n $(q("$study-$name")) -o %i 2>/dev/null)" ] && break
                          sleep 5
                      done
                  done
                  echo "marked as cancelled afterwards: \$(mark | sort -u | paste -sd' ' -)"
                  """)
            site_step_survey(f, s)
        end
    end
    bundle_steps(s, bundle; io)
    return bundle
end

# Fetch: a Globus transfer of the files that the ended jobs listed.

"A size such as `100M` in bytes, as rsync reads it."
function size_bytes(text)
    m = match(r"^(\d+)([KMG]?)$", text)
    m === nothing && fail("--max-size is a number and K, M or G: $(repr(text))")
    return parse(Int, m[1]) * 1024^(m[2] == "" ? 0 : findfirst(m[2], "KMG")[1])
end

"Move the files that a transfer brought into `landing` to `dest`, read-only as the site's; returns how many."
function move_landed(landing, dest)
    isdir(landing) || return 0
    n = 0
    for (dir, _, files) in walkdir(landing), f in files
        src = joinpath(dir, f)
        dst = joinpath(dest, relpath(src, landing))
        mkpath(dirname(dst))
        if ispath(dst)
            chmod(dst, (filemode(dst) & 0o7777) | 0o200)
            rm(dst)
        end
        mv(src, dst)
        chmod(dst, filemode(dst) & 0o7555)                 # read-only, as on the site
        n += 1
    end
    rm(landing; recursive = true)
    return n
end

"""
`fetch` on a relay site: move what earlier transfers brought, copy the
report tree's files, and write a Globus transfer list for the files the
ended jobs listed that are still missing here. Returns the directory written.
"""
function relay_fetch(study, s::Site, root; runs = String[], with_checkpoints = false, max_size = "100M", to = nothing,
                     io::IO = stdout)
    v = relay_view(s)
    limit = size_bytes(max_size)
    dest = mkpath(joinpath(root, s.name))
    landing = joinpath(s.relay.root, "fetched", study)
    moved = move_landed(landing, dest)
    moved == 0 || println(io, "$(s.name): $moved file$(moved == 1 ? "" : "s") that the transfer brought moved into $dest")
    mirror = study_scratch(v, study)
    isdir(mirror) || fail("study $study has no report tree from $(s.name) at $mirror yet: has a bundle of it run, and been pulled?")
    chosen = isempty(runs) ? sort!(filter(d -> isdir(joinpath(mirror, d)) && !startswith(d, ".") && d != "logs", readdir(mirror))) :
             first(chosen_runs(v, study, runs))
    isempty(runs) || !isempty(chosen) || fail("study $study has no run $(join(repr.(runs), " or ")) on $(s.name), as the last pull shows")
    # the report tree's own files: status, disk usage, job logs
    options = ["-a", "--chmod=Du+w", "--exclude=*.tmp.*", "--exclude=.simlaunch-job*", "--exclude=.simlaunch/",
               "--exclude=files-*.txt"]
    for d in (isempty(runs) ? [""] : chosen)
        success(pipeline(`rsync $options $(joinpath(mirror, d) * "/") $(joinpath(dest, d) * "/")`; stdout = devnull, stderr)) ||
            fail("copying the report tree of $study failed (rsync's message is above)")
    end
    cp(joinpath(cache_root(), study, "snapshot.toml"), joinpath(dest, "snapshot.toml"); force = true)
    collect_manifests(s, study)
    store = joinpath(manifest_store(study), s.name)
    if isdir(store)
        for f in readdir(store)
            cp(joinpath(store, f), joinpath(mkpath(joinpath(dest, "manifests")), f); force = true)
        end
    end
    # the files the ended jobs listed
    want, left, unlisted = Tuple{String,Int}[], 0, String[]
    skip(path) = occursin(r"(^|/)\.simlaunch-job|\.tmp\.|\.pid$|\.next$", path) ||
                 (!with_checkpoints && (path == "ck" || startswith(path, "ck/")))
    for run in chosen
        dir = joinpath(mirror, run)
        isdir(dir) || continue
        listed = Set{String}()
        for f in readdir(dir)
            m = match(r"^files-(.*)\.txt$", f)
            m === nothing && continue
            push!(listed, m[1])
            for l in readlines(joinpath(dir, f))
                w = split(l, ' '; limit = 2)
                length(w) == 2 || continue
                bytes, path = parse(Int, w[1]), String(w[2])
                skip(path) && continue
                if bytes > limit
                    left += 1
                    continue
                end
                rel = joinpath(run, m[1], path)
                have = joinpath(dest, rel)
                isfile(have) && filesize(have) == bytes && continue
                push!(want, (rel, bytes))
            end
        end
        # a job that has not ended has listed nothing yet
        jobs = isfile(joinpath(dir, ".simlaunch-jobs")) ? readlines(joinpath(dir, ".simlaunch-jobs")) : String[]
        for id in jobs
            any(d -> endswith(d, "-" * id), listed) || push!(unlisted, "$run (job $id)")
        end
    end
    isempty(unlisted) ||
        println(io, "$(s.name): not ended, or ended without listing its files, so not fetched: ", join(unlisted, ", "))
    left == 0 || println(io, "$(s.name): $left file$(left == 1 ? "" : "s") above $max_size stay on the site (--max-size)")
    if isempty(want)
        println(io, "$(s.name): fetched into $dest; nothing is missing",
                with_checkpoints ? "" : " (checkpoints stay on the site)")
        return dest
    end
    list = joinpath(mkpath(joinpath(s.relay.root, "fetch")), "$study-$(stamp()).txt")
    open(list, "w") do f
        println(f, "# Generated by SimLaunch $VERSION_STRING: $(length(want)) files of study $study from $(s.name), ",
                "for `globus transfer --batch`")
        for (rel, _) in want
            println(f, q(joinpath(study_scratch(s, study), rel)), " ", q(joinpath(landing, rel)))
        end
    end
    total = sum(last, want)
    println(io, "$(s.name): $(length(want)) file$(length(want) == 1 ? "" : "s"), $(kb_string(cld(total, 1024))), ",
            "are still to come; the transfer list is $list")
    println(io, "next: frontier-relay fetch $list")
    # the same command again, with what chose the files and where they go
    again = ["simlaunch fetch $study --site $(s.name)"; ["--run $(q(r))" for r in runs];
             with_checkpoints ? ["--with-checkpoints"] : String[]; max_size == "100M" ? String[] : ["--max-size $max_size"];
             to === nothing ? String[] : ["--to $(q(to))"]]
    println(io, "then `$(join(again, " "))` again moves them into $dest")
    return dest
end

# What the site holds: a survey that every bundle leaves, for `list` and `delete`.

"Where a bundle's site step leaves its survey of the site: there, and its copy here."
survey_remote(site::Site) = joinpath(site.relay.remote, site.relay.from, "holdings.txt")
survey_local(site::Site) = joinpath(relay_from(site), "holdings.txt")

"When a survey was taken, from its first line."
survey_time(text) = (m = match(r"^### time (\S+)"m, text); m === nothing ? nothing : utc_time(m[1]))

"Bash text at the end of a bundle's site step: what the site holds of every study, as `list` asks over ssh elsewhere."
function site_step_survey(io::IO, site::Site)
    file = shpath(survey_remote(site))
    print(io, """

          # What the site holds of every study, for `simlaunch list` and `delete` on the laptop.
          ( set +e
          echo "### time \$(date -u +%FT%TZ)"
          $(holdings_script(site))) > $file.tmp && mv -f $file.tmp $file
          """)
    return
end

"""
What a relay site holds of each study, as the last survey a bundle left
says. The relay's queue, where it is newer, says which jobs are alive.
"""
function relay_holdings(s::Site)
    relay_settle(s)
    file = survey_local(s)
    isfile(file) ||
        fail("no survey of $(s.name) has come back yet. Every bundle leaves one: ",
             "`simlaunch usage <study> --site $(s.name) --measure` writes a small one; push it, run it there and pull")
    text = read(file, String)
    when = survey_time(text)
    qwhen, jobs = relay_queue(s)
    queue = qwhen === nothing || (when !== nothing && qwhen < when) ? nothing :
            [name for (id, name) in jobs if !relay_ended(s, qwhen, id, name)]
    holdings = parse_holdings(text; queue)
    # the runs: the report tree's copy is newer than any survey, which a submit bundle takes before its job
    view, root = relay_view(s), report_local(s)
    for st in (isdir(root) ? readdir(root) : String[])
        isdir(joinpath(root, st)) || continue
        runs = Dict{String,Any}[]
        usage = Dict(run => usage_entries(t) for (run, t) in run_files(view, st, "diskusage.toml"))
        for (run, t) in run_files(view, st, "simwatch.toml")
            d = try TOML.parse(t) catch; Dict{String,Any}() end
            r = Dict{String,Any}("run" => "$st/$run", "status" => get(d, "status", "?"),
                                 "updated" => utc_time(string(get(d, "updated", ""))))
            haskey(usage, run) && (r["usage"] = usage[run])
            push!(runs, r)
        end
        isempty(runs) && !haskey(holdings, st) && continue
        h = get!(() -> Dict{Symbol,Any}(:top => Dict{String,Any}(), :sizes => Pair{String,Int}[], :prepared => DateTime[],
                                         :runs => Dict{String,Any}[], :live => 0, :code => false, :scratch => false), holdings, st)
        h[:runs] = runs
        isempty(runs) || (h[:scratch] = true)
    end
    return holdings
end

"A line on how old a relay site's survey is."
function survey_age(s::Site, io::IO)
    file = survey_local(s)
    isfile(file) || return
    when = survey_time(read(file, String))
    println(io, "$(s.name), through the relay: what it holds as of ",
            when === nothing ? "an unknown time" : Dates.format(when, "yyyy-mm-dd HH:MM") * " UTC",
            ", the last bundle that ran there")
    return
end

"""
Finish on this machine what a `delete` bundle did on the site: the report
tree's copy and the manifests of a study it deleted whole go too, unless
they are newer than the deletion (a new study of the same name).
"""
function relay_settle(s::Site)
    from = relay_from(s)
    isdir(from) || return
    for b in readdir(from)
        f = joinpath(from, b, "deleted.txt")
        isfile(f) || continue
        for l in readlines(f)
            w = split(l)
            length(w) == 2 || continue
            st, when = w[1], utc_time(w[2])
            when === nothing && continue
            for dir in (joinpath(report_local(s), st), joinpath(manifest_store(st), s.name))
                isdir(dir) || continue
                newest = maximum(mtime(joinpath(d, f)) for (d, _, fs) in walkdir(dir) for f in fs; init = 0.0)
                newest < datetime2unix(when) && rm(dir; recursive = true)
            end
        end
    end
    return
end

# `usage --measure`, `delete` and `resubmit` through the relay.

"Where a `usage --measure` bundle left its numbers: a line per job directory, `run/dir kb checkpoints_kb`."
function relay_measured(s::Site, study)
    file = joinpath(reported(s, study), "measured.txt")
    isfile(file) || return nothing, Dict{String,Tuple{Int,Int}}()
    lines = readlines(file)
    when = isempty(lines) ? nothing : utc_time(chopprefix(lines[1], "# "))
    sizes = Dict{String,Tuple{Int,Int}}()
    for l in lines[2:end]
        w = split(l)
        length(w) == 3 && (sizes[w[1]] = (parse(Int, w[2]), parse(Int, w[3])))
    end
    return when, sizes
end

"`usage --measure` on a relay site: a bundle that measures every job directory of the study there."
function relay_measure(study, s::Site; io::IO = stdout)
    name = "$study-measure-$(stamp())"
    make_bundle(s, name; io) do dir
        write(joinpath(dir, "MANIFEST"), """
              $name: measure what SimLaunch's study $study holds on $(s.name).

              Made by SimLaunch $VERSION_STRING on $(Dates.format(now(), "yyyy-mm-dd HH:MM")).
              prepare.sh, on the login node: runs `du` on every job directory of the
              study in $(study_scratch(s, study)), and writes the sizes to
              $(study_report(s, study))/.simlaunch/measured.txt. It changes and submits nothing.
              """)
        open(joinpath(dir, "prepare.sh"), "w") do f
            site_step_start(f, s, study, "measure study $study")
            print(f, """

                  cd "\$SCRATCH" 2>/dev/null || refuse $(q("study $study has no output on $(s.name)"))
                  mkdir -p "\$REPORT/.simlaunch"
                  { echo "# \$(date -u +%FT%TZ)"
                    for d in */; do d=\${d%/}
                        for j in "\$d"/[0-9][0-9][0-9]-* "\$d"/mutable; do
                            [ -d "\$j" ] || continue
                            ck=0; if [ -d "\$j/ck" ]; then ck=\$(du -sk "\$j/ck" | cut -f1); fi
                            echo "\$j \$(du -sk "\$j" | cut -f1) \$ck"
                        done
                    done; } > "\$REPORT/.simlaunch/measured.txt"
                  echo "measured \$((\$(wc -l < "\$REPORT/.simlaunch/measured.txt") - 1)) job directories"
                  """)
            site_step_survey(f, s)
        end
    end
    bundle_steps(s, name; io)
    println(io, "then `simlaunch usage $study --site $(s.name)` shows what it measured")
    return name
end

"Bash functions of a `delete` bundle's site step: delete below a read-only directory, and record it."
const RELAY_DELETE_FUNCTIONS = raw"""
    # delete a file or a tree, restoring write permission only for the deletion
    del() {
        local p w=1
        p=$(dirname "$2")
        [ -w "$p" ] || { w=0; chmod u+w "$p"; }
        if [ "$1" = tree ]; then chmod -R u+w "$2" && rm -rf "$2"; else rm -f "$2"; fi
        [ $w = 1 ] || chmod a-w "$p"
    }
    # record in a run's diskusage.toml what was deleted from one of its job directories
    record() { printf '[[deleted]]\ndir = "%s"\n%s = %s\n\n' "$2" "$3" "$4" >> "$SCRATCH/$1/diskusage.toml"; }
    # whether a run is one of those chosen (all, if none are)
    chosen() { [ ${#RUNS[@]} = 0 ] && return 0; local r; for r in "${RUNS[@]}"; do [ "$r" = "$1" ] && return 0; done; return 1; }
    """

"""
What `delete` would do of a study on a relay site: one item, its size as the
survey says where it knows it (else `nothing`), and the bash text that
deletes there what the level takes, as `delete_items` lists it elsewhere.
"""
function relay_delete_items(s::Site, study, level, row; runs = String[], max_size = "100M")
    chosen = String[]
    if !isempty(runs)
        chosen, missing = chosen_runs(relay_view(s), study, runs)
        isempty(missing) || fail("study $study has no run $(join(repr.(missing), " or ")) on $(s.name), as the last pull shows: ",
                                 "a run is named `<spec>-<label>`, or by its label")
    end
    code, scratch = study_code(s, study), study_scratch(s, study)
    pick = "RUNS=($(join(q.(chosen), " ")))\n"
    if level === :all
        return [(; what = "the whole study: sources, environments, compiled caches and every run's output, " *
                          "$code and $scratch", kb = row.caches + row.ck + row.out,
                 script = """
                     chmod -R u+w "\$CODE" "\$SCRATCH" 2>/dev/null || true
                     rm -rf "\$CODE" "\$SCRATCH" "\$REPORT"
                     echo "$study \$(date -u +%FT%TZ)" >> "\$ANSWER/deleted.txt"
                     echo "deleted \$CODE, \$SCRATCH and the study's report tree"
                     """)]
    elseif level === :caches
        return [(; what = "compiled caches  $code/depot-*", kb = row.caches,
                 script = """
                     for d in "\$CODE"/depot "\$CODE"/depot-*; do
                         [ -d "\$d" ] || continue
                         echo "compiled caches  \$d  \$(du -sk "\$d" | cut -f1) KiB"
                         chmod -R u+w "\$d" && rm -rf "\$d"
                     done
                     # the report tree's copies say nothing is prepared now (a pull deletes nothing on the laptop)
                     for f in "\$REPORT"/.simlaunch/prepared-*; do [ -f "\$f" ] && : > "\$f"; done
                     """)]
    elseif level in (:old_checkpoints, :checkpoints)
        return [(; what = (level === :checkpoints ? "every checkpoint" : "every checkpoint but each run's newest") *
                          (isempty(chosen) ? "" : " of $(join(chosen, ", "))") * "  $scratch/*/*/ck",
                 kb = level === :checkpoints && isempty(chosen) ? row.ck : nothing,
                 script = pick * """
                     $(checkpoint_listing(s, study, level === :old_checkpoints)) | while IFS=\$'\\t' read -r path kb; do
                         run=\${path%%/*}; dir=\${path#*/}
                         chosen "\$run" || continue
                         echo "checkpoints  \$path/ck  \$kb KiB"
                         ( cd "\$SCRATCH" && del tree "\$SCRATCH/\$path/ck" && record "\$run" "\$dir" checkpoints_kb "\$kb" )
                     done
                     """)]
    end
    limit = cld(size_bytes(max_size), 1024)
    return [(; what = "every file above $max_size outside the checkpoints" * (isempty(chosen) ? "" : " of $(join(chosen, ", "))") *
                      "  $scratch", kb = nothing,
             script = pick * """
                 ( cd "\$SCRATCH" 2>/dev/null && find . -type f -size +$(limit)k ! -path '*/ck/*' -exec du -k {} + ; true ) |
                 while IFS=\$'\\t' read -r kb path; do
                     path=\${path#./}; run=\${path%%/*}; rest=\${path#*/}; dir=\${rest%%/*}
                     chosen "\$run" || continue
                     echo "file  \$path  \$kb KiB"
                     del file "\$SCRATCH/\$path"
                     case "\$dir" in [0-9][0-9][0-9]-*|mutable) [ "\$dir" != "\$rest" ] && record "\$run" "\$dir" kb "\$kb";; esac
                 done
                 """)]
end

"""
`delete` on a relay site: a bundle whose site step refuses while a job of
the study is queued or running, then deletes what `items` say there, copies
the runs' disk-usage records into the report tree and leaves a survey.
"""
function relay_delete(s::Site, study, level, items; io::IO = stdout)
    name = "$study-delete-$(stamp())"
    make_bundle(s, name; io) do dir
        write(joinpath(dir, "MANIFEST"), string("""
              $name: delete $(level === :all ? "SimLaunch's study $study" : "part of SimLaunch's study $study") on $(s.name).

              Made by SimLaunch $VERSION_STRING on $(Dates.format(now(), "yyyy-mm-dd HH:MM")), after a yes on the laptop.
              prepare.sh, on the login node: refuses if a job of yours named $study-* is
              queued or running; else deletes, for good:
              """, join(("  - $(i.what)\n" for i in items)), """
              It prints each thing it deletes, and submits nothing.
              """))
        open(joinpath(dir, "prepare.sh"), "w") do f
            site_step_start(f, s, study, "delete $(level === :all ? "" : "$(level) of ")study $study")
            # the driver's folder for this bundle's answers, which the pull brings back
            println(f, "ANSWER=\${RELAY_RESULTS:-$(shpath(joinpath(s.relay.remote, s.relay.from)))/\$(basename \"\$B\")}")
            println(f, "mkdir -p \"\$ANSWER\"")
            print(f, RELAY_DELETE_FUNCTIONS)
            print(f, """

                  live=\$(squeue -h -u "\$(id -un)" -o '%i %j' 2>/dev/null | awk -v p=$(q(study * "-")) 'index(\$2, p) == 1 { print \$1 }' | paste -sd, -)
                  [ -z "\$live" ] || refuse "job(s) \$live of study $study are queued or running; nothing is deleted"
                  """)
            for i in items
                println(f)
                println(f, "# ", i.what)
                print(f, i.script)
            end
            level === :all || print(f, """

                  # the runs' records of what is gone, for `usage` and `list` on the laptop
                  for r in "\$SCRATCH"/*/; do
                      r=\${r%/}
                      [ -f "\$r/diskusage.toml" ] && mkdir -p "\$REPORT/\$(basename "\$r")" && cp -f "\$r/diskusage.toml" "\$REPORT/\$(basename "\$r")/"
                  done
                  true
                  """)
            println(f, "echo ", q("=== deleted on $(s.name) ==="))
            site_step_survey(f, s)
        end
    end
    bundle_steps(s, name; io)
    level === :all && println(io, "then `simlaunch list` shows it gone, and this machine's copy of its report tree goes too")
    return name
end

"Whether a job of a spec has run on a relay site, as the report tree's copy shows."
function relay_started(s::Site, study, job)
    view = relay_view(s)
    names = Set("$(job.name)-$(r.label)" for r in job.runs)
    return any(run in names for (run, _) in run_files(view, study, "simwatch.toml"))
end
