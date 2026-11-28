#!/usr/bin/env zsh
# tmux config tests: boot real servers on isolated sockets against a sandbox
# HOME (empty resurrect state, so continuum's auto-restore is a no-op) and
# assert on parse cleanliness, option state, bindings, hooks, and the
# zsh<->tmux title-protocol surface. The double-source assertion pins the
# update-environment accumulation bug found on the live server (29 entries).

source "${0:A:h}/lib.zsh"

if ! have tmux; then
    t_skip "tmux config" "tmux not in PATH (PATH=${PATH:0:250})"
    t_finish
fi

typeset TMUX_CONF="$REPO_ROOT/configs/tmux/tmux.conf"
typeset SOCK="tmuxtest-$$"
typeset SOCK2="tmuxtest2-$$"
typeset SOCK3="tmuxtest3-$$"
typeset SOCK4="tmuxtest4-$$"

# Sandbox HOME: ~/.config/tmux must resolve for source-file/tpm paths.
typeset thome=''
thome="$(mktemp -d "$T_SCRATCH/tmuxhome.XXXXXX")"
mkdir -p "$thome/.config"
ln -s "$REPO_ROOT/configs/tmux" "$thome/.config/tmux"

# Kill test servers on any exit; keep lib.zsh's scratch cleanup.
trap 'tmux -L "$SOCK" kill-server 2>/dev/null; tmux -L "$SOCK2" kill-server 2>/dev/null; tmux -L "$SOCK3" kill-server 2>/dev/null; tmux -L "$SOCK4" kill-server 2>/dev/null; _cleanup_test_scratch' EXIT

# -u: some assertions read UTF-8 back (the ✓ and … Claude marks). Without it,
# tmux treats the client as UTF-8 only when LC_ALL/LC_CTYPE/LANG says so (the
# nix build sandbox sets none) and prints _ for each non-ASCII character.
tm() { tmux -u -L "$SOCK" "$@"; }

# ── Boot: parse gate ─────────────────────────────────────────────────
# TMUX_LEVEL= explicitly: the test runner may itself live inside a tmux
# session (TMUX_LEVEL=1 inherited), which would flip this "outer" server
# into the nested %if branch.
typeset boot_err=''
boot_err=$(HOME="$thome" TMUX_LEVEL= tmux -L "$SOCK" -f "$TMUX_CONF" new-session -d -x 80 -y 24 2>&1)
if [[ $? -eq 0 && -z "$boot_err" ]]; then
    t_pass "config parses with no errors"
else
    t_fail "config parses with no errors" "$boot_err"
fi
tm run-shell true 2>/dev/null   # sync barrier: queue behind tpm's run-shell

# Config errors (failed source-file, nonzero run-shell exits) are queued to
# the server message log, NOT the booting client's stderr — the boot_err
# gate above cannot see them. The log also records routine client commands,
# so match error shapes only.
typeset srvmsgs=''
# tpm probes TMUX_PLUGIN_MANAGER_PATH before first setting it — benign.
srvmsgs=$(tm show-messages 2>/dev/null \
    | grep -v "unknown variable: TMUX_PLUGIN_MANAGER_PATH" \
    | grep -iE "no such file|returned [1-9]|error|failed|unknown" | head -3)
if [[ -z "$srvmsgs" ]]; then
    t_pass "no errors in server message log after boot"
else
    t_fail "no errors in server message log after boot" "$srvmsgs"
fi

# ── Core options ─────────────────────────────────────────────────────
assert_eq "$(tm show -gv prefix)"            "C-o"  "prefix is C-o"
assert_eq "$(tm show -gv allow-passthrough)" "on"   "allow-passthrough on (chevron banner)"
assert_eq "$(tm show -gv set-titles)"        "on"   "terminal titles enabled"
assert_eq "$(tm show -gv renumber-windows)"  "on"   "windows renumber on close"
assert_eq "$(tm show -gsv escape-time)"      "10"   "escape-time 10ms"
assert_eq "$(tm show -gv status-interval)"   "60"   "status polling matches minute-resolution content"
assert_eq "$(tm show -gwv mode-keys)"        "vi"   "vi copy mode"
assert_eq "$(tm show -gsv set-clipboard)"    "on"   "OSC52 clipboard enabled (set-clipboard on)"

# ── update-environment: idempotent across reloads (regression) ───────
typeset -i env1 env2
env1=$(tm show -g update-environment | wc -l)
tm source-file "$TMUX_CONF" 2>/dev/null
tm run-shell true 2>/dev/null
env2=$(tm show -g update-environment | wc -l)
assert_eq "$env2" "$env1" "update-environment does not grow across config reloads"
typeset envlist=''
envlist=$(tm show -g update-environment)
assert_contains "$envlist" "CHEVRON_WEATHER_LOCATION_CMD" "chevron weather var forwarded"
assert_contains "$envlist" "PATH"                         "PATH forwarded"
assert_contains "$envlist" "SSH_AUTH_SOCK"                "default entries retained after reset"

# ── terminal-features: idempotent, and modified keys requested ───────
# Read after the reload above, so a bare -ga shows up as a duplicate entry.
typeset -a tfeat rgbfeat
tfeat=(${(f)"$(tm show -s terminal-features)"})
rgbfeat=(${(M)tfeat:#*:RGB:usstyle:overline})
assert_eq "${#rgbfeat}" "1" "terminal-features does not grow across config reloads"
assert_contains "${(F)tfeat}" "xterm*:extkeys" \
    "extended keys requested from xterm-like terminals (Shift+Enter in Claude Code)"
assert_contains "${(F)tfeat}" "xterm-ghostty:sync" "synchronized updates enabled for Ghostty"

# ── Title protocol (zsh<->tmux contract) ─────────────────────────────
# tmux 3.6 quirk: a bare `show-hooks -g` does not list set hooks — they
# must be queried by name (hooks are arrays; entries show as name[0]).
assert_contains "$(tm show-hooks -g pane-focus-in)" "pane-focus-in[0]" \
    "pane-focus-in title hook installed"
assert_contains "$(tm show-hooks -g pane-exited)" "pane-exited[0]" \
    "dwm pane-exited layout hook installed"
typeset arf=''
arf=$(tm show -gv automatic-rename-format)
assert_contains "$arf" "@priority_title" "rename format consumes @priority_title"
assert_contains "$arf" "@dir_title"      "rename format consumes @dir_title"
# Stale-title regression: at a shell prompt the focus hook must prefer
# @dir_title over a leftover @custom_title from an exited command.
typeset fhook=''
fhook=$(tm show-hooks -g pane-focus-in)
typeset dir_pos='' custom_pos=''
dir_pos=${fhook[(i)@dir_title]}
custom_pos=${fhook[(i)@custom_title]}
if (( dir_pos < custom_pos )); then
    t_pass "focus hook checks @dir_title before @custom_title (stale-title regression)"
else
    t_fail "focus hook checks @dir_title before @custom_title (stale-title regression)" \
        "dir@$dir_pos custom@$custom_pos"
fi
# An external tool titles windows through @fleet_title, which must outrank
# the shell wrappers' @priority_title in the rename format and in the focus
# hook alike. set-hook -R runs the global hook now, as if the pane named by
# -t had gained focus.
typeset twin='' tpane=''
twin=$(tm new-window -d -P -F '#{window_id}')
tpane=$(tm list-panes -t "$twin" -F '#{pane_id}')
tm set -w -t "$twin" @priority_title "wrapper title"
tm set -w -t "$twin" @fleet_title "external title"
assert_eq "$(tm display -p -t "$twin" '#{E:automatic-rename-format}')" "external title" \
    "rename format prefers @fleet_title to @priority_title"
tm set-hook -R -t "$tpane" pane-focus-in
assert_eq "$(tm display -p -t "$twin" '#{window_name}')" "external title" \
    "focus hook prefers @fleet_title to @priority_title"
tm set -w -t "$twin" -u @fleet_title
assert_eq "$(tm display -p -t "$twin" '#{E:automatic-rename-format}')" "wrapper title" \
    "rename format falls back to @priority_title without @fleet_title"
tm set-hook -R -t "$tpane" pane-focus-in
assert_eq "$(tm display -p -t "$twin" '#{window_name}')" "wrapper title" \
    "focus hook falls back to @priority_title without @fleet_title"
# Those titles can carry #[...] styles for the status line; the terminal's
# title gets the name without them, and other text unchanged.
tm rename-window -t "$twin" '#[fg=colour117]X#[default] fleet [1] #2'
assert_eq "$(tm display -p -t "$twin" "$(tm show -gv set-titles-string)")" "X fleet [1] #2" \
    "terminal title drops the window name's #[] styles"
tm kill-window -t "$twin"

# Two independent shell panes share one window name and priority title.
typeset title_probe
title_probe=$(
    unset TMUX TMUX_PANE
    tmux() { command tmux -u -L "$SOCK" "$@"; }
    source "$ZSH_CONF/.zsh/lib/70-tmux-title.zsh"
    source "$ZSH_CONF/.zsh/lib/75-tmux-emoji.zsh"
    pin_window=$(tmux new-window -P -F '#{window_id}')
    first_pane=$(tmux display-message -p -t "$pin_window" '#{pane_id}')
    second_pane=$(tmux split-window -t "$first_pane" -P -F '#{pane_id}')
    window_state() { tmux display-message -p -t "$pin_window" '#{window_name}/#{@priority_title}'; }

    _tmux_title_push "$first_pane" "$pin_window" 'SSH host-A'
    ( unset _TMUX_TITLE_PINNED; TMUX=test _tmux_emoji_preexec 'nvim notes.md' )
    print -r -- "OTHER_COMMAND=$(window_state)"
    _tmux_title_push "$second_pane" "$pin_window" 'Claude project-B'
    _tmux_title_pop "$first_pane" "$pin_window"
    print -r -- "OLDER_EXIT=$(window_state)"

    _tmux_title_push "$first_pane" "$pin_window" 'SSH host-A'
    _tmux_title_pop "$first_pane" "$pin_window"
    print -r -- "NEWER_EXIT=$(window_state)"
    _tmux_title_pop "$second_pane" "$pin_window"
    print -r -- "LAST_EXIT=$(tmux display-message -p -t "$pin_window" '#{@priority_title}')"
    TMUX=test _tmux_emoji_preexec 'nvim notes.md'
    print -r -- "UNPINNED_COMMAND=$(window_state)"
    tmux kill-window -t "$pin_window"
)
assert_contains "$title_probe" "OTHER_COMMAND=SSH host-A/SSH host-A" \
    "a mapped command in another pane leaves a pinned window title intact"
assert_contains "$title_probe" "OLDER_EXIT=Claude project-B/Claude project-B" \
    "exiting an older pane's wrapper preserves the newer pane's title"
assert_contains "$title_probe" "NEWER_EXIT=Claude project-B/Claude project-B" \
    "exiting the newest wrapper restores the remaining pane's title"
assert_contains "$title_probe" $'LAST_EXIT=\n' "exiting the final wrapper clears the priority title"
assert_contains "$title_probe" "UNPINNED_COMMAND=📝 nvim/" "a mapped command still titles an unpinned window"

# dwm's chips: where dwm-chips is installed (the VM), the focus hooks run it
# with the server's socket; elsewhere they aren't installed at all.
if ! have dwm-chips; then
    assert_eq "$(tm show-hooks -g pane-focus-in | grep -c dwm-chips)" "0" \
        "no chips hooks where dwm-chips isn't installed"
fi
typeset chipsbin="$T_SCRATCH/chipsbin" chipslog="$T_SCRATCH/chips.log"
make_stub "$chipsbin" dwm-chips 'echo "$*" >> "$CHIPS_LOG"'
: > "$chipslog"
CHIPS_LOG="$chipslog" PATH="$chipsbin:$PATH" HOME="$thome" TMUX_LEVEL= \
    tmux -L "$SOCK4" -f "$TMUX_CONF" new-session -d -x 80 -y 24 2>/dev/null
for h in pane-focus-in session-window-changed client-session-changed; do
    assert_contains "$(tmux -L "$SOCK4" show-hooks -g "$h")" "dwm-chips --tmux" \
        "$h runs dwm-chips where it is installed"
done
tmux -L "$SOCK4" set-hook -R pane-focus-in
for _ in {1..30}; do [[ -s "$chipslog" ]] && break; sleep 0.1; done
assert_contains "$(<"$chipslog")" "--tmux $(tmux -L "$SOCK4" display -p '#{socket_path}')" \
    "the focus hook passes dwm-chips the server's socket"
tmux -L "$SOCK4" kill-server 2>/dev/null

# ── Plugins: declared implies vendored, and yank owns drag-copy ──────
typeset -a declared missing
declared=(${(f)"$(grep -E "^set -g @plugin" "$TMUX_CONF" | sed -E "s/.*'[^/]+\/([^']+)'.*/\1/")"})
missing=()
# The empty assignment is load-bearing: a bare `typeset p` PRINTS p=value when
# the name already exists, and nix-darwin's /etc/zshenv leaks its
# `for p in $NIX_PROFILES` loop variable into every zsh process.
typeset p=''
for p in "${declared[@]}"; do
    [[ "$p" == tpm ]] && continue
    [[ -d "$REPO_ROOT/configs/tmux/plugins/$p" ]] || missing+=("$p")
done
if (( ${#missing} == 0 )); then
    t_pass "every declared @plugin is vendored (${#declared} declared)"
else
    t_fail "every declared @plugin is vendored" "missing: ${(j:, :)missing}"
fi
typeset dragbind=''
dragbind=$(tm list-keys -T copy-mode-vi 2>/dev/null | grep MouseDragEnd1Pane | head -1)
if [[ -n "$dragbind" ]]; then
    t_pass "mouse drag-copy bound (tmux-yank)"
else
    t_fail "mouse drag-copy bound (tmux-yank)" "no MouseDragEnd1Pane binding"
fi

# ── Status line: no junk #() commands ────────────────────────────────
typeset sleft=''
sleft=$(tm show -gv status-left)
assert_not_contains "$sleft" '#( ' "status-left has no broken #() command (regression)"

# ── Status line: Claude Code state marks ─────────────────────────────
# Hooks set @claude_state per pane; each window-status format shows one mark
# per Claude pane in its window.
typeset mwin=''
typeset -a mpanes
mwin=$(tm new-window -d -P -F '#{window_id}')
tm split-window -d -t "$mwin"
mpanes=(${(f)"$(tm list-panes -t "$mwin" -F '#{pane_id}')"})
marks() { tm display -p -t "$mwin" "#{E:window-status-$1format}"; }
assert_not_contains "$(marks)" "✓" "no mark without Claude state"
tm set -p -t "$mpanes[1]" @claude_state waiting
tm set -p -t "$mpanes[2]" @claude_state done
assert_contains "$(marks)" "#[fg=colour220]#[bold]!#[default] ✓" \
    "window marks a waiting pane and a finished pane"
tm set -p -t "$mpanes[1]" @claude_state working
assert_contains "$(marks)" " … ✓" "window marks a working pane"
assert_contains "$(marks current-)" " … ✓" "current-window format carries the marks too"
tm set -p -t "$mpanes[1]" -u @claude_state
tm set -p -t "$mpanes[2]" -u @claude_state
assert_not_contains "$(marks)" "…" "marks clear with the state"
tm kill-window -t "$mwin"

# ── Keybindings: dwm + nested toggle ─────────────────────────────────
typeset rootkeys='' offkeys=''
rootkeys=$(tm list-keys -T root 2>/dev/null)
# tmux 3.7 `list-keys -T <table>` returns nothing for user-defined tables
# (builtin root/prefix still enumerate), so pull the off table out of the
# full dump instead.
offkeys=$(tm list-keys 2>/dev/null | grep -- '-T off')
assert_contains "$rootkeys" "M-n" "dwm newpane binding present"
assert_contains "$rootkeys" '"M-;"' "nested-toggle binding in root table"
assert_contains "$rootkeys" "session_attached" \
    "nested toggle refuses session-wide mutation with multiple clients"
assert_contains "$offkeys"  '"M-;"' "nested-toggle binding in off table"
typeset prefixkeys=''
prefixkeys=$(tm list-keys -T prefix 2>/dev/null)
assert_contains "$prefixkeys" "confirm-before" "kill-window asks for confirmation"
assert_contains "$prefixkeys" "display-popup" "prefix-f sessionizer opens in a popup (TTY for fzf)"
# prefix-P/Y use pbpaste/pbcopy, guarded behind `if-shell uname = Darwin` in
# tmux.conf — present on macOS, absent on Linux. CI runs this suite on both.
if [[ "$(uname)" == Darwin ]]; then
    assert_contains "$prefixkeys" "pbpaste" "prefix-P/Y clipboard binds present on macOS"
else
    assert_not_contains "$prefixkeys" "pbpaste" "prefix-P/Y clipboard binds guarded off on Linux"
fi

# ── tmux.d: drop-in snippets ─────────────────────────────────────────
# tmux holds a config error from boot until a client attaches, so the boot
# checks above never see one; a control client gets each as %config-error.
# XDG_DATA_HOME keeps resurrect's directory in the sandbox too.
typeset dhome='' snippetkey=''
dhome="$(mktemp -d "$T_SCRATCH/tmuxdhome.XXXXXX")"
mkdir -p "$dhome/.config"
ln -s "$REPO_ROOT/configs/tmux" "$dhome/.config/tmux"
# boot_errors: boot a fresh $SOCK3 against $dhome; print its config errors.
boot_errors() {
    tmux -L "$SOCK3" kill-server 2>/dev/null
    HOME="$dhome" XDG_DATA_HOME="$dhome/.local/share" TMUX_LEVEL= \
        tmux -L "$SOCK3" -f "$TMUX_CONF" new-session -d -x 80 -y 24 2>&1
    tmux -L "$SOCK3" run-shell true 2>/dev/null # sync barrier, as above
    tmux -L "$SOCK3" -C attach-session </dev/null 2>&1 | grep '^%config-error'
}
assert_eq "$(boot_errors)" "" "the config boots without errors when ~/.config/tmux.d is absent"
mkdir -p "$dhome/.config/tmux.d"
print -r -- 'bind b display-message "tmux.d snippet"' > "$dhome/.config/tmux.d/probe.conf"
print -r -- 'not tmux syntax' > "$dhome/.config/tmux.d/notes.txt"
assert_eq "$(boot_errors)" "" "a file in ~/.config/tmux.d not named *.conf is not sourced"
# Read after TPM, which loads after the snippets. ${=...} re-joins the
# fields: list-keys pads the key column.
snippetkey=$(tmux -L "$SOCK3" list-keys -T prefix b 2>/dev/null)
assert_eq "${${=snippetkey}[*]}" 'bind-key -T prefix b display-message "tmux.d snippet"' \
    "a ~/.config/tmux.d snippet loads, and its binding outlasts TPM's plugins"
tmux -L "$SOCK3" kill-server 2>/dev/null

# ── Nested branch: %if TMUX_LEVEL styles with orange accent ──────────
typeset boot2_err=''
boot2_err=$(HOME="$thome" TMUX_LEVEL=1 tmux -L "$SOCK2" -f "$TMUX_CONF" new-session -d -x 80 -y 24 2>&1)
if [[ $? -eq 0 && -z "$boot2_err" ]]; then
    t_pass "nested config branch parses"
else
    t_fail "nested config branch parses" "$boot2_err"
fi
assert_contains "$(tmux -L "$SOCK2" show -gwv window-status-current-style 2>/dev/null)" \
    "colour208" "nested server uses orange accent"
assert_contains "$(tm show -gwv window-status-current-style)" \
    "colour39" "outer server uses blue accent"

# ── DWM kill-window vs automatic renumbering ─────────────────────────
# With renumber-windows on, tmux has already shifted later indexes by the time
# the helper's old manual loop ran. It then targeted stale windows and logged
# `can't find window` after every non-final deletion.
typeset -i dwm_original_count dwm_before_errors dwm_after_errors
dwm_original_count=$(tm list-windows -F '#{window_index}' | wc -l)
dwm_before_errors=$(tm show-messages | grep -cF "can't find window")
tm new-window -d -t :$dwm_original_count -n dwm-one
tm new-window -d -t :$(( dwm_original_count + 1 )) -n dwm-two
tm select-window -t :$dwm_original_count
tm killwindow
assert_eq "$(tm list-windows -F '#{window_index}' | wc -l | tr -d ' ')" \
    "$(( dwm_original_count + 1 ))" "dwm killwindow removes exactly one window"
dwm_after_errors=$(tm show-messages | grep -cF "can't find window")
assert_eq "$dwm_after_errors" "$dwm_before_errors" \
    "dwm killwindow does not target stale indexes after renumbering"

tm kill-server 2>/dev/null
tmux -L "$SOCK2" kill-server 2>/dev/null

t_finish
