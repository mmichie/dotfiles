#!/bin/zsh

# LS aliases + BSD-ls fallback. LS_COLORS comes from vivid in setup_integrations.
setup_ls_colors() {
    if is_osx; then
        if command -v gls &>/dev/null; then
            alias ls="gls --color=auto -F"
        else
            export CLICOLOR=1
            export LSCOLORS="ExGxFxdaCxDaDahbadacec"
            alias ls="ls -F"
        fi
    elif is_linux; then
        alias ls="ls --color=auto -F"
    fi

    # Common ls aliases
    alias ll="ls -lh"
    alias la="ls -A"
    alias l="ls -CF"
}

# Setup eza if available
setup_eza() {
    # Only proceed if eza is installed
    if ! command -v eza &>/dev/null; then
        setup_ls_colors
        return
    fi

    export EZA_COLORS="ur=0:uw=0:ux=0:ue=0:gr=0:gw=0:gx=0:tr=0:tw=0:tx=0:su=0:sf=0"

    # Core eza aliases with standard formatting
    alias ls='_ls_command'  # Override ls with our custom function
    alias ll='_eza_listing --long --header --icons --git --group-directories-first'
    alias la='_eza_listing --long --header --icons --git --group-directories-first --all'
    alias lt='_eza_listing --tree --level=2 --icons'
    alias ltt='_eza_listing --tree --level=3 --icons'
    alias lttt='_eza_listing --tree --level=4 --icons'
    alias l='_eza_listing --long --header --icons --git --group-directories-first'
    alias l.='_ls_dotfiles'

    # Simple alias for the common pattern
    alias lstr='_eza_listing --long --all --sort=modified --reverse'

    # Additional aliases for different views
    alias lm='_eza_listing --long --header --icons --git --sort=modified'
    alias lk='_eza_listing --long --header --icons --git --sort=size'
    alias lc='_eza_listing --long --header --icons --git --sort=created'
    alias lx='_eza_listing --long --header --icons --git --sort=extension'
    alias lr='_eza_listing --long --header --icons --git --recurse'
    alias ld='_eza_listing --only-dirs --icons'

    # Git-specific aliases
    alias lg='_eza_listing --long --header --icons --git --git-ignore'
    alias lsg='_eza_listing --long --header --icons --git --git-ignore --sort=size'
}

_eza_listing() {
    if [[ -t 0 ]] || (( ${@[(Ie)--stdin]} )); then
        eza "$@"
    else
        # eza reads stdin when its operand list is empty. Supply "." as
        # that fallback and let eza itself parse options and explicit paths.
        EZA_STDIN_SEPARATOR=$'\n' eza "$@" <<< .
    fi
}

_ls_dotfiles() {
    local -a dotfiles=(.*(N))
    (( ${#dotfiles} )) || return 0
    eza --long --header --icons --git --all --group-directories-first "${dotfiles[@]}" "$@"
}

# GNU-ls muscle memory: translate short-flag clusters (ls -altr, -lt, -lS,
# any permutation) onto eza's argument language. The tools disagree on sort
# direction — GNU -t/-S list newest/largest FIRST, eza sorts ascending, so
# the reverse bit is (GNU-descending XOR r) — and on letters: -h is human
# sizes in GNU (eza's default) but --header in eza, so it is dropped.
# Returns 0 with the eza argv in $reply, or 1 for any flag outside the map;
# the caller must then run real ls, so unmapped GNU flags keep GNU semantics
# instead of hitting eza errors or silently wrong order. Long options pass
# through untranslated: they are typed deliberately, not muscle memory, and
# the common ones (--color, --time-style, --group-directories-first) agree.
_ls_gnu_to_eza() {
    reply=()
    local -a out paths argv=("$@")
    local arg c sort='' gnu_desc=0 rev=0 ddash=0
    local -i i arg_i
    for (( arg_i = 1; arg_i <= ${#argv}; arg_i++ )); do
        arg="${argv[arg_i]}"
        if (( ddash )) || [[ "$arg" != -?* ]]; then
            paths+=("$arg")
            continue
        fi
        if [[ "$arg" == -- ]]; then
            ddash=1
            continue
        fi
        if [[ "$arg" == --* ]]; then
            # Eza's required-value long options accept either --opt=value or
            # --opt value. Keep a separate value attached here so the paths
            # bucket below cannot move it behind `--` and turn it into a file.
            case "$arg" in
                --level|--width|--color-scale-mode|--ignore-glob|--sort|--time|--time-style)
                    (( arg_i < ${#argv} )) || return 1
                    (( arg_i++ ))
                    out+=("$arg=${argv[arg_i]}")
                    ;;
                # --color/--icons take an OPTIONAL value (always/auto/never).
                # Only the valid values may be consumed: treating it as
                # required makes bare --icons fall back to real ls (which
                # errors on it) and turns --color --all into --color=--all.
                --color|--icons|--classify)
                    if (( arg_i < ${#argv} )) && [[ "${argv[arg_i+1]}" == (always|auto|never) ]]; then
                        (( arg_i++ ))
                        out+=("$arg=${argv[arg_i]}")
                    else
                        out+=("$arg")
                    fi
                    ;;
                *)
                    out+=("$arg")
                    ;;
            esac
            continue
        fi
        for (( i = 2; i <= ${#arg}; i++ )); do
            c="${arg[i]}"
            case "$c" in
                a) out+=(--all) ;;
                A) out+=(--almost-all) ;;
                l) out+=(--long) ;;
                1) out+=(--oneline) ;;
                d) out+=(--list-dirs) ;;
                F) out+=(--classify) ;;
                R) out+=(--recurse) ;;
                i) out+=(--inode) ;;
                h) ;;
                t) sort=modified; gnu_desc=1 ;;
                S) sort=size; gnu_desc=1 ;;
                U) sort=none; gnu_desc=0 ;;
                r) rev=1 ;;
                *) return 1 ;;
            esac
        done
    done
    [[ -n "$sort" ]] && out+=(--sort="$sort")
    (( gnu_desc ^ rev )) && out+=(--reverse)
    reply=("${out[@]}")
    (( ${#paths} )) && reply+=(-- "${paths[@]}")
    return 0
}

# ls dispatcher: translated clusters go to eza (house style); anything the
# translator refuses goes to real GNU ls so semantics never silently drift.
_ls_command() {
    local -a reply
    if _ls_gnu_to_eza "$@"; then
        # eza can read filenames from a pipe when no operand is present.
        # Use ls's default directory unless stdin was explicitly requested.
        if (( ! ${reply[(Ie)--]} && ! ${reply[(Ie)--stdin]} )); then
            reply+=(-- .)
        fi
        eza --group-directories-first --icons "${reply[@]}"
    elif (( $+commands[gls] )); then
        command gls --color=auto "$@"
    elif [[ "$OSTYPE" == darwin* ]]; then
        CLICOLOR=1 command ls "$@"
    else
        command ls --color=auto "$@"
    fi
}

# eza has internal fallback to setup_ls_colors when eza is absent
setup_eza
