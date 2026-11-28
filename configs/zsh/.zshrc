#!/bin/zsh

# Early exit for non-interactive shells
[[ $- != *i* ]] && return

# Recovery shell: bypass even local settings, which may be the broken part.
# Check again after settings so this mode can also be a machine preference.
# Start a fresh shell; this does not unload hooks from an existing session.
if [[ "$ZSH_MINIMAL" != 1 && -f "$HOME/.zshrc.early.local" ]]; then
    source "$HOME/.zshrc.early.local"
fi
if [[ "$ZSH_MINIMAL" == 1 ]]; then
    PROMPT='%n@%m:%~%# '
    RPROMPT=''
    return 0
fi

# First thing: measure shell startup time if PROFILE_STARTUP is set.
# Set PROFILE_STARTUP_RESET=1 alongside to force a cold rebuild of the
# compinit dump (otherwise PROFILE_STARTUP measures the warm fast path,
# which is what you usually want).
if [[ -n "$PROFILE_STARTUP" ]]; then
  if [[ -n "$PROFILE_STARTUP_RESET" ]]; then
    rm -f "$HOME/.zcompdump" "$HOME/.cache/zsh/.zcompdump"{,.zwc,.fpath} 2>/dev/null
  fi
  zmodload zsh/zprof
fi

# Initialize essential variables
declare -gx SHELL_CONFIG_DIR="$HOME/.zsh"
declare -gx SHELL_LIB_DIR="$SHELL_CONFIG_DIR/lib"
declare -gx SHELL_FUNCTIONS_DIR="$SHELL_CONFIG_DIR/functions"
declare -gx SHELL_CACHE_DIR="$HOME/.cache/zsh"

# Set up fpath for zsh functions. (N-/) qualifier silently drops paths
# that don't exist or aren't directories, so no existence loop needed.
# -U keeps it duplicate-free so re-sourcing this file is idempotent (a
# changed fingerprint would otherwise force a compinit rebuild per reload).
typeset -gU fpath
fpath=(
    /usr/share/zsh/site-functions(N-/)
    /usr/local/share/zsh/site-functions(N-/)
    /opt/homebrew/share/zsh/site-functions(N-/)
    /usr/share/zsh/functions/Completion(N-/)
    /usr/share/zsh/functions/Completion/Unix(N-/)
    /usr/share/zsh/functions/Completion/Linux(N-/)
    /usr/share/zsh/vendor-functions(N-/)
    "$SHELL_FUNCTIONS_DIR"(N-/)
    $fpath
)

[[ -d "$SHELL_CACHE_DIR" ]] || mkdir -p "$SHELL_CACHE_DIR"

# No re-source guard: `source ~/.zshrc` is the documented reload path, so
# everything below is written to be idempotent — unique fpath/path, deduped
# hook registration, mtime-gated cache work, add-zsh-hook semantics.

# NOTE: do NOT manually source /etc/zshrc here. zsh already sources it for
# interactive shells (GLOBAL_RCS), and nix-darwin's guard makes a re-source
# a no-op only in that case — in a NO_GLOBAL_RCS shell the manual source
# re-runs the whole file, including a bare `compinit` that prompts (and
# aborts headless), clobbering the curated compinit in 25-completion.zsh.

# Autoload every file under $SHELL_FUNCTIONS_DIR. Each becomes a function
# defined on first call: zsh sources the file from $fpath, the definition
# inside is registered, and the function is dispatched with the original
# args. Skip *.zsh files (sourced explicitly elsewhere, if any).
# Registered ahead of the module loop so modules can call these at source
# time (90-banner.zsh calls tips).
zmodload zsh/parameter
for _fn in "$SHELL_FUNCTIONS_DIR"/*(N); do
    [[ "$_fn" == *.zsh ]] && continue
    # autoload leaves existing function bodies in memory. Reset only a
    # function loaded from this file, so a user definition still takes precedence.
    if [[ "${functions_source[${_fn:t}]}" -ef "$_fn" ]]; then
        unfunction "${_fn:t}"
    fi
    autoload -Uz "${_fn:t}"
done
unset _fn

# Load library modules in numeric-prefix order. Each module is self-contained:
# it defines its functions, sets its options, and runs its own setup at
# source time. Filename prefix (00-, 05-, 10-, ...) encodes the load order
# — no orchestrator function or module list needed. compinit runs inside
# 25-completion.zsh, ahead of the compdef-calling tool inits in 50-.
for module in "$SHELL_LIB_DIR"/[0-9]*.zsh; do
    source "$module"
done
unset module

# Never offer a dot-name as a spelling correction. zsh corrects a command word
# from two sources, each with its own filter: CORRECT_IGNORE covers command
# names (nix's .foo-wrapped binaries, the .. aliases) and CORRECT_IGNORE_FILE
# covers file names in the current directory. The second is the one that
# bites: next to a .claude/ directory, a command zsh could not find got
# "correct 'claude' to '.claude'?", a FILE candidate CORRECT_IGNORE never
# sees. Neither pattern names claude: listing it only stopped typos such as
# `claud` from being corrected to it.
CORRECT_IGNORE='.*'
CORRECT_IGNORE_FILE='.*'

# Source local config (not in dotfiles repo, for secrets/machine-specific settings)
# Login-only setup (e.g. macOS path_helper re-application) lives in .zprofile.
[ -f ~/.zshrc.local ] && source ~/.zshrc.local
[ -f ~/.zshrc-work-local ] && source ~/.zshrc-work-local

# Display profiling results if PROFILE_STARTUP is set (must be last to capture everything)
if [[ -n "$PROFILE_STARTUP" ]]; then
  zprof
fi
