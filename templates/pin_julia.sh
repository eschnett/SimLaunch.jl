# pin_julia NAME HINT JULIA [+CHANNEL]: fix the exact version of a Julia for this study. The first `prepare`
# writes $CODE/julia/NAME, a small script that runs that version and no other; everything the study does on
# this site starts Julia through it. juliaup is told to keep the version: `juliaup update` deletes one that
# no channel names. A later call changes nothing, and installs the version again if it is gone.
# HINT is what to say if the Julia does not run.
pin_julia() {
    local f=$CODE/julia/$1 hint=$2 version channel= bin real link juliaup here there tmp
    local where='print(VERSION, " ", Sys.BINDIR)'
    shift 2
    if [ -f "$f" ]; then
        version=$(sed -n 's/^# version: //p' "$f")
        channel=$(sed -n 's/^# juliaup channel: //p' "$f")
        juliaup=$(sed -n 's/^# juliaup: //p' "$f")
        if [ "$("$f" --version 2>/dev/null)" = "julia version $version" ]; then return 0; fi
        if [ -n "$channel" ]; then
            echo "Julia $version, which this study is pinned to, is gone: installing it again"
            "$juliaup" add "$channel" || true
            if [ "$("$f" --version 2>/dev/null)" = "julia version $version" ]; then return 0; fi
        fi
        echo "this study is pinned to Julia $version, which $f no longer runs." \
             "Install that version again; for another Julia, snapshot a new study" >&2
        return 1
    fi

    bin=$(command -v "$1") || { echo "$hint" >&2; return 1; }
    shift
    here=$("$bin" "$@" --startup-file=no -e "$where") || { echo "$hint" >&2; return 1; }
    version=${here%% *}
    # juliaup's launcher, also behind a symbolic link, has juliaup beside it
    real=$bin
    while [ -L "$real" ]; do
        link=$(readlink "$real")
        case $link in /*) real=$link ;; *) real=$(dirname "$real")/$link ;; esac
    done
    juliaup=$(dirname "$real")/juliaup
    if [ -x "$juliaup" ]; then
        channel=$version
        case ${1:-} in *"~"*) channel=$channel~${1##*"~"} ;; esac      # such as 1.13~x64
        "$juliaup" add "$channel" || true
        there=$("$bin" "+$channel" --startup-file=no -e "$where" 2>/dev/null) || there=
        if [ "$there" != "$here" ]; then
            echo "cannot pin Julia $version (${here#* }): juliaup has no channel \"$channel\" that is this build," \
                 "as for a nightly or a linked one. Name a released version, or a binary in [julia.versions] of the site's profile" >&2
            return 1
        fi
    fi
    mkdir -p "$CODE/julia"
    tmp=$f.tmp.$$
    {
        echo "#!/bin/bash"
        echo "# The Julia of this study on this site, pinned by its first \`simlaunch prepare\`."
        echo "# version: $version"
        if [ -n "$channel" ]; then
            echo "# juliaup channel: $channel"
            echo "# juliaup: $juliaup"
        fi
        printf 'exec %q%s "$@"\n' "$bin" "${channel:+ +$channel}"
    } > "$tmp"
    chmod 555 "$tmp"
    mv -n "$tmp" "$f" 2>/dev/null || true       # another prepare of the study may have been first: its pin stays
    rm -f "$tmp"
    echo "pinned Julia $(sed -n 's/^# version: //p' "$f") for this study: $f"
}
