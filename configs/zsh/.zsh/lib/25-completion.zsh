#!/bin/zsh

# Completion system: compinit + completion styling. Must be sourced before
# 50-integrations.zsh — the cached tool inits there call compdef.

# Load completion system. compinit -C is fast but rescans nothing — neither
# the fpath list nor the directories on it; fingerprint both into a sidecar
# file and rebuild only when they shift. The sidecar (not a line appended
# to the dump) keeps the dump pristine for zcompile and costs a fork-free
# $(<...) instead of a grep.
# fpath is finalized in .zshrc before the module loop; if an earlier module
# ever shifted it, the fingerprint mismatch forces a rebuild rather than
# serving a stale dump.
ZSH_COMPDUMP="$SHELL_CACHE_DIR/.zcompdump"
autoload -Uz compinit
(( $+functions[_with_cache_lock] )) || source "${${(%):-%x}:A:h}/24-cache-lock.zsh"

_setup_compinit_cache() {
    local -a _fpath_stamps _fpath_dirs _fpath_mtime _reval_recent
    local _fpath_dir _fpath_fingerprint _fpath_recorded _compinit_rebuild
    local _compdump_complete=0
    # The fingerprint is the fpath LIST plus each entry's directory mtime. The
    # list alone is not enough: -C never rescans directory contents, so a
    # completion file dropped into an already-listed dir (nix's
    # generation-stable site-functions, $SHELL_FUNCTIONS_DIR) went unnoticed
    # until fpath itself moved. A directory's mtime changes on file
    # add/remove/rename — exactly the events that need a rebuild; editing an
    # existing _file's body does not. Cost is one stat per entry (~16), no
    # readdir: a glob per dir would eat what the -C path saves.
    # /nix/store mtimes are clamped to the epoch and startup writes nothing
    # into the config tree, so the signal does not churn between boots.
    #
    # Entries are stamped symlink-RESOLVED (:A, same trick as the tool-cache
    # sidecars in 50-integrations): stable strings like /run/current-system/...
    # hide a generation flip that only the resolved store path shows. That also
    # splits a mismatch into two causes with different service levels:
    #   - resolved dir LIST moved  -> a rebuild flipped the generation. The old
    #     dump describes the same tools at old paths, so serve it via -C
    #     (stale completions for this one shell) and hand the ~0.9s full
    #     rebuild to a forked background subshell. A fork, not a fresh zsh:
    #     it is this binary with this fpath, so it records the fingerprint
    #     this kind of shell checks. `zsh` on PATH can be another build (nix
    #     zsh vs the macOS login shell /bin/zsh) that never matches it, and a
    #     fresh interactive zsh in the background was stopped by job control.
    #     A stamp file age-gates the spawn so a burst of post-rebuild tabs
    #     cannot stampede. ZSH_CACHE_REVALIDATE=1 forces the synchronous path
    #     (the post-switch cache warm-up in the justfile).
    #   - same dirs, mtime moved   -> a completion file just landed in a live
    #     dir. The stale dump genuinely lacks it, so rebuild in THIS shell —
    #     same-boot registration is the guarantee that motivated the mtime
    #     signal (and is pinned by test_fault_injection).
    # A missing/corrupt dump takes the synchronous path regardless.
    zmodload -F zsh/stat b:zstat 2>/dev/null
    # (F) newline-join: a separator-free join could alias two different
    # fpaths whose element boundaries merely shifted. Computed once and reused
    # for the write below — the compare and the sidecar must never disagree.
    # Unreadable or missing dirs stamp a fixed placeholder: stable across
    # boots, and no mtime can collide with it. Include fractional seconds
    # so a completion installed in the same second still invalidates the dump.
    _fpath_stamps=()
    _fpath_dirs=()
    for _fpath_dir in $fpath; do
        _fpath_dirs+=("${_fpath_dir:A}")
        zstat -A _fpath_mtime -F '%s.%N' +mtime -- "$_fpath_dir" 2>/dev/null || _fpath_mtime=(none)
        _fpath_stamps+=("$_fpath_dirs[-1]:$_fpath_mtime[1]")
    done
    _fpath_fingerprint="${(F)_fpath_stamps}"
    _fpath_recorded=''
    [[ -r "$ZSH_COMPDUMP.fpath" ]] && _fpath_recorded="$(<"$ZSH_COMPDUMP.fpath")"
    _compinit_rebuild=1
    if [[ -f "$ZSH_COMPDUMP" && "$_fpath_recorded" == "$_fpath_fingerprint" ]]; then
        compinit -C -d "$ZSH_COMPDUMP"
        # Self-heal: -C trusts the dump blindly, and the fingerprint cannot see
        # corruption — a truncated/garbled dump (crashed shell, disk damage)
        # can leave _comps populated while dropping the autoload declarations.
        # The marker at the end confirms that the whole file was sourced.
        if (( _compdump_complete && ${#_comps} > 0 )); then
            _compinit_rebuild=0
            # One-time backfill after deploys: compile the dump if no wordcode yet.
            [[ -f "$ZSH_COMPDUMP.zwc" ]] || zcompile "$ZSH_COMPDUMP" 2>/dev/null
        fi
    elif [[ -z "$ZSH_CACHE_REVALIDATE" && -f "$ZSH_COMPDUMP" && -n "$_fpath_recorded" ]] \
        && [[ "${(F)${(@)${(f)_fpath_recorded}%:*}}" != "${(F)_fpath_dirs}" ]]; then
        # Generation flip (dir list moved): stale-while-revalidate, per the
        # header comment. The mtime is stripped off each recorded line at the
        # LAST colon, so a path containing a colon still compares whole.
        compinit -C -d "$ZSH_COMPDUMP"
        if (( _compdump_complete && ${#_comps} > 0 )); then
            _compinit_rebuild=0
            _reval_recent=("$ZSH_COMPDUMP.revalidating"(N.ms-120))
            if (( ${#_reval_recent} == 0 )); then
                # Stamp before spawning (banner-stamp discipline): a dying
                # revalidator costs one 120s window, never a spawn storm.
                builtin true >| "$ZSH_COMPDUMP.revalidating"
                # The fork does not hold this shell's fcntl lock; it waits
                # for the release that follows this function's return.
                ( _with_cache_lock "$ZSH_COMPDUMP" _rebuild_compdump "$_fpath_fingerprint" ) \
                    </dev/null &>/dev/null &!
            fi
        fi
    fi
    if (( _compinit_rebuild )); then
        _rebuild_compdump "$_fpath_fingerprint"
    fi
}

# Full rebuild under the caller's cache lock. The fingerprint is passed in so
# the sidecar records exactly the list the caller compared against.
_rebuild_compdump() {
    command rm -f "$ZSH_COMPDUMP" "$ZSH_COMPDUMP.zwc" || return
    compinit -i -d "$ZSH_COMPDUMP" || return
    print -r -- '_compdump_complete=1' >> "$ZSH_COMPDUMP" || return
    zcompile "$ZSH_COMPDUMP" 2>/dev/null
    print -r -- "$1" >| "$ZSH_COMPDUMP.fpath"
}

# Recheck the fingerprint after acquiring the lock, including on warm reads.
# If locking is unavailable or times out, initialize in memory without
# reading or writing shared dumps. Tool integrations similarly skip their
# cache on lock failure rather than racing an active writer.
_with_cache_lock "$ZSH_COMPDUMP" _setup_compinit_cache || compinit -i -D

setup_completions() {
    # Completion caching
    zstyle ':completion:*' use-cache on
    zstyle ':completion:*' cache-path "$SHELL_CACHE_DIR/compcache"

    # Case-insensitive and partial-word completion matching
    zstyle ':completion:*' matcher-list \
        'm:{a-zA-Z}={A-Za-z}' \
        'r:|[._-]=* r:|=*' \
        'l:|=* r:|=*'

    # Menu selection (arrow keys to navigate completions)
    zstyle ':completion:*' menu select
    zmodload zsh/complist

    # Command specific completions. kill and finger deliberately NOT
    # overridden: stock _kill completes signals, PIDs and jobs, and stock
    # _finger completes users and hosts. Both used to point at _signal and
    # _user, names carried over from bash's `complete -A signal|user` that no
    # zsh function has, so TAB printed "command not found: _signal". pinky
    # has no stock completer and takes users, hence _users.
    compdef _command command
    compdef _users pinky

    # Directory handling completions. cd/pushd deliberately NOT overridden:
    # stock _cd also completes directory-stack entries (cd -<TAB>), CDPATH,
    # and named directories, which _directories cannot.
    compdef _directories mkdir
    compdef _directories rmdir

    # File and job handling completions
    compdef _files ln chmod chown chgrp
    compdef _jobs fg bg disown jobs
}

setup_completions
