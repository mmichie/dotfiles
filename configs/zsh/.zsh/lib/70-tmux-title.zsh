#!/bin/zsh

# Helpers for pinning a custom tmux window/pane title around a wrapped command
# (ssh, sudo -i, claude). Callers capture pane_id/window_id at start so cleanup
# targets the correct pane even if the user has since moved focus.
#
# Usage:
#   [[ -n "$TMUX" ]] || return
#   local pane_id=$(tmux display-message -p '#{pane_id}')
#   local window_id=$(tmux display-message -p '#{window_id}')
#   _tmux_title_push "$pane_id" "$window_id" "🔐 myhost"
#   trap "_tmux_title_pop '$pane_id' '$window_id'" INT TERM EXIT
#   ...run command...
#   trap - INT TERM EXIT
#   _tmux_title_pop "$pane_id" "$window_id"

_tmux_title_push() {
    local pane_id="$1" window_id="$2" title="$3"
    # Avoid even a tmux call when preexec runs in this shell. tmux checks
    # the window's priority title for commands from other panes.
    typeset -g _TMUX_TITLE_PINNED=1
    tmux set-option -t "$pane_id" -p @custom_title "$title" \; \
        set-option -t "$pane_id" -p @pinned_title "$title" \; \
        set-option -t "$window_id" -w @priority_title "$title" \; \
        set-option -t "$window_id" -w @priority_title_pane "$pane_id" \; \
        rename-window -t "$pane_id" '#{@pinned_title}' \; \
        set-window-option -t "$window_id" automatic-rename off
}

_tmux_title_pop() {
    local pane_id="$1" window_id="$2"
    unset _TMUX_TITLE_PINNED
    [[ -z "$pane_id" || -z "$window_id" ]] && return

    # P: loops over panes in this window. First choose a surviving pane in
    # pane order, then read only that pane's title.
    local next_pane='#{s/ .*//:#{P:#{?#{!=:#{@pinned_title},},#{pane_id} ,}}}'
    local next_title='#{P:#{?#{==:#{pane_id},#{@priority_title_pane}},#{@pinned_title},}}'
    local restore="set-option -Fw -t $window_id @priority_title_pane '$next_pane' ; \
        set-option -Fw -t $window_id @priority_title '$next_title' ; \
        rename-window -t $window_id '#{@priority_title}'"
    local clear="set-option -uw -t $window_id @priority_title ; \
        set-option -uw -t $window_id @priority_title_pane ; \
        rename-window -t $pane_id \"#{@dir_title}\" ; \
        set-window-option -t $window_id automatic-rename on"
    local owner="#{==:#{@priority_title_pane},$pane_id}"

    # Clear pane state even when another pane owns the window title. Keep
    # the owner check and handoff in tmux's command queue.
    tmux set-option -t "$pane_id" -p @custom_title "" \; \
        set-option -t "$pane_id" -p @pinned_title "" \; \
        set-option -t "$pane_id" -p @is_root "" \; \
        set-option -t "$pane_id" -p @claude_state "" \; \
        set-option -t "$pane_id" -p @dir_title "${PWD:t}" \; \
        if-shell -F -t "$window_id" "#{&&:$owner,#{!=:$next_pane,}}" "$restore" \; \
        if-shell -F -t "$window_id" "#{&&:$owner,#{==:$next_pane,}}" "$clear"
}

# Run a command with a pinned tmux title. Captures pane_id/window_id,
# pushes the title, traps INT/TERM/EXIT for cleanup, runs the command,
# then pops on normal exit. No-op (just runs the command) outside tmux.
#
# Usage: _tmux_title_wrap "🔐 host" command ssh ...
_tmux_title_wrap() {
    # Restore the caller's traps when the wrapper returns. LOCAL_OPTIONS keeps
    # LOCAL_TRAPS itself scoped without resetting any other inherited option.
    setopt localoptions localtraps

    local title="$1"; shift
    if [[ -z "$TMUX" ]]; then
        "$@"
        return
    fi
    local pane_id=$(tmux display-message -p '#{pane_id}')
    local window_id=$(tmux display-message -p '#{window_id}')
    _tmux_title_push "$pane_id" "$window_id" "$title"
    trap "_tmux_title_pop '$pane_id' '$window_id'" INT TERM EXIT
    "$@"
    local exit_code=$?
    trap - INT TERM EXIT
    _tmux_title_pop "$pane_id" "$window_id"
    return $exit_code
}
