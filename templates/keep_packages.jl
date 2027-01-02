# Run by `prepare` in each environment of a study, with the site's own depot first:
# the study's packages and artifacts are links into that depot, and Pkg's cleanup there
# (`Pkg.gc`, which Julia also runs by itself) deletes what no environment in the depot's
# own record needs. This puts the environment there, and installs again what is gone.
using Pkg
Pkg.instantiate()                                    # Pkg records the manifest as it reads it
# The artifacts are kept by the file that lists them, which Pkg records only when it
# installs them: the packages that are there already would be kept without theirs.
lists = [joinpath(info.source, name) for info in values(Pkg.dependencies()) if info.source !== nothing
         for name in ("JuliaArtifacts.toml", "Artifacts.toml")]
filter!(isfile, lists)
record = Pkg.Types.write_env_usage                   # not public: one file a call before it took several
applicable(record, lists, "artifact_usage.toml") ? record(lists, "artifact_usage.toml") :
    foreach(f -> record(f, "artifact_usage.toml"), lists)
println("kept in the site's depot: ", length(Pkg.dependencies()), " packages, ", length(lists), " lists of artifacts")
