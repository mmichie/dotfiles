#!/usr/bin/env zsh
# Behavioral regressions from the zshrc review; external tools are stubs.
source "${0:A:h}/lib.zsh"

typeset stubdir="$T_SCRATCH/bin" inner="$T_SCRATCH/probe.zsh" out=''
make_stub "$stubdir" claude 'printf "{\"ok\":true}\n"; exit 7'
cat > "$inner" <<'EOF'
path=("$2" $path)
unset TMUX
fpath=("$1/.zsh/functions" $fpath)
autoload -Uz claude
claude -p --output-format json > "$3"
print -r -- "RC=$?"
EOF
out=$(zsh --no-globalrcs -f "$inner" "$ZSH_CONF" "$stubdir" "$T_SCRATCH/output")
assert_eq "$(<"$T_SCRATCH/output")" '{"ok":true}' \
    "redirected claude output contains only the binary's output"
assert_eq "$out" 'RC=7' "claude preserves the binary's failure status"

# Trigger the actual lazy wrapper with a different JDK on PATH. The selected
# JAVA_HOME must reach the build tool, while unset/empty values still infer it.
make_stub "$stubdir" javac
make_stub "$stubdir" mvn 'printf "JH=<%s>\n" "$JAVA_HOME"'
typeset selected="$T_SCRATCH/selected-jdk"
make_stub "$selected/bin" javac
typeset sb="$(make_sandbox_home)"
out=$(run_sandbox_zsh "$sb" '
    path=("$STUBDIR" $path)
    export JAVA_HOME="$SELECTED"
    mvn
' STUBDIR="$stubdir" SELECTED="$selected" 2>/dev/null)
assert_contains "$out" "JH=<$selected>" "first Maven invocation preserves an explicit JAVA_HOME"
for mode in unset empty; do
    out=$(run_sandbox_zsh "$sb" '
        path=("$STUBDIR" $path)
        if [[ "$MODE" == unset ]]; then unset JAVA_HOME; else export JAVA_HOME=""; fi
        mvn
    ' STUBDIR="$stubdir" MODE="$mode" 2>/dev/null)
    assert_contains "$out" "JH=<${T_SCRATCH:A}>" "first Maven invocation infers $mode JAVA_HOME"
done

typeset java_only="$T_SCRATCH/java-only"
make_stub "$java_only" java 'printf "FIRST_JH=<%s>\n" "$JAVA_HOME"; exit 7'
make_stub "$java_only" mvn 'printf "RETRY_JH=<%s>\n" "$JAVA_HOME"'
out=$(run_sandbox_zsh "$sb" '
    unset JAVA_HOME
    path=("$JAVA_ONLY")
    java
    print -r -- "JAVA_RC=$?"
    path=("$SELECTED/bin" $path)
    mvn
' JAVA_ONLY="$java_only" SELECTED="$selected" 2>/dev/null)
assert_contains "$out" 'FIRST_JH=<>' "Java runs without a compiler on PATH"
assert_contains "$out" 'JAVA_RC=7' "Java forwards the command status after a failed JDK lookup"
assert_contains "$out" "RETRY_JH=<${selected:A}>" "a later Java command retries JAVA_HOME detection"

typeset reload_home="$(make_sandbox_home)"
# The harness normally links .zsh to the repo. Give this shell a private
# functions directory so the test can edit a helper while the shell runs.
command rm "$reload_home/.zsh"
mkdir -p "$reload_home/.zsh/functions"
ln -s "$ZSH_CONF/.zsh/lib" "$reload_home/.zsh/lib"
print -r -- 'review-reload() { print HELPER=before; }' > "$reload_home/.zsh/functions/review-reload"
out=$(run_sandbox_zsh "$reload_home" '
    review-reload
    print -r -- "review-reload() { print HELPER=after; }" > "$SHELL_FUNCTIONS_DIR/review-reload"
    source "$HOME/.zshrc"
    review-reload
' 2>/dev/null)
assert_contains "$out" 'HELPER=before' "the helper is loaded before editing"
assert_contains "$out" 'HELPER=after' "reloading zshrc picks up changes to a loaded helper"

if have python3; then
    typeset completion_home="$(make_sandbox_home)"
    mkdir -p "$completion_home/site-functions"
    print -r -- 'fpath=("$HOME/site-functions" $fpath)' > "$completion_home/.zshrc.early.local"
    # Set deterministic timestamps within the same second, regardless of
    # how long the cold boot takes.
    _set_completion_mtime() {
        python3 -I - "$completion_home/site-functions" "$1" <<'PY'
import os
import sys

stamp = 946684800_000_000_000 + int(sys.argv[2])
os.utime(sys.argv[1], ns=(stamp, stamp))
if os.stat(sys.argv[1]).st_mtime_ns != stamp:
    raise SystemExit("test requires subsecond directory mtimes")
PY
    }
    if _set_completion_mtime 100000000; then
        out=$(run_sandbox_zsh "$completion_home" '
            [[ -f "$ZSH_COMPDUMP" ]] && print -r -- "COLD=${_comps[review-same-second]:-missing}"
        ' 2>/dev/null)
        assert_contains "$out" 'COLD=missing' "the initial dump lacks the new completion"
        print -r -- '#compdef review-same-second' > "$completion_home/site-functions/_review_same_second"
        if _set_completion_mtime 200000000; then
            out=$(run_sandbox_zsh "$completion_home" '
                print -r -- "WARM=${_comps[review-same-second]:-missing}"
            ' 2>/dev/null)
            assert_contains "$out" 'WARM=_review_same_second' "a same-second fpath update invalidates the dump"
        else
            t_fail "set the updated directory mtime"
        fi
    else
        t_skip "same-second fpath update" "subsecond directory mtimes unavailable"
    fi
else
    t_skip "same-second fpath update" "python3 not in PATH"
fi

# Exercise real ZLE BUFFER/LBUFFER/RBUFFER semantics, with deterministic
# history and selection. zle-line-init drives the widget without keystrokes.
cat > "$inner" <<'EOF'
source "$1/.zsh/functions/atuin-fzf-history"
atuin() { print -rn -- 'echo selected'$'\0'; }
fzf() { local line; while IFS= read -r -d '' line; do print -rn -- "$line"$'\0'; done; }
probe() {
    BUFFER='ec --old-argument'
    CURSOR=2
    atuin-fzf-history
    result="$BUFFER"
    result_cursor=$CURSOR
    zle .accept-line
}
zle -N zle-line-init probe
result='' result_cursor=0 answer=''
vared answer
print -r -- "RESULT=<$result> CURSOR=$result_cursor"
EOF
if out=$(run_under_pty zsh --no-globalrcs -f "$inner" "$ZSH_CONF"); then
    typeset result_line="${${out##*RESULT=}/$'\n'/}"
    assert_eq "$result_line" '<echo selected> CURSOR=13' \
        "history selection replaces the whole ZLE buffer and moves cursor to end"
else
    t_skip "history selection in ZLE" "PTY unavailable"
fi

t_finish
