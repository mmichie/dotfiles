#!/bin/zsh

# Constants by convention, not readonly: `source ~/.zshrc` is the reload
# path, and readonly would error on every re-source.
typeset -g AGENT_SOCKET="$HOME/.ssh/.ssh-agent-socket"
typeset -g AGENT_INFO="$HOME/.ssh/.ssh-agent-info"
typeset -g ONEPASSWORD_SOCKET_MACOS="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
typeset -g ONEPASSWORD_SOCKET_LINUX="$HOME/.1password/agent.sock"
# Stable indirection for a forwarded agent. A forwarded SSH_AUTH_SOCK is
# per-login and ephemeral, so a tmux pane that outlives the login that spawned
# it is left pointing at a dead socket after re-attach. Every shell exports
# this one path and handle_ssh_agent keeps it pointed at the best agent, so a
# pane follows the newest login without re-exporting SSH_AUTH_SOCK by hand.
# (~/.ssh/rc repoints it as well, but only sshd runs rc: Tailscale SSH spawns
# login(1) directly, so the shell cannot leave this to rc.)
typeset -g AGENT_STABLE_LINK="$HOME/.ssh/ssh_auth_sock"
# Where servers put forwarded-agent sockets: sshd since OpenSSH 10.1, sshd
# before that, Tailscale SSH (gliderlabs/ssh NewAgentListener under the
# daemon's /tmp). Patterns, so a test can confine them to its scratch dir.
typeset -ga AGENT_FORWARDED_GLOBS=(
    "$HOME/.ssh/agent/s.*.sshd.*"
    "/tmp/ssh-*/agent.*"
    "/tmp/auth-agent*/listener.sock"
)
zmodload zsh/net/socket
(( $+functions[_with_cache_lock] )) || source "${${(%):-%x}:A:h}/24-cache-lock.zsh"

# Export SSH_AUTH_SOCK pointing at a 1Password agent if one is running.
# Returns 0 on hit, 1 on miss.
_use_1password_socket_if_present() {
    local sock
    for sock in "$ONEPASSWORD_SOCKET_MACOS" "$ONEPASSWORD_SOCKET_LINUX"; do
        if [[ -S "$sock" ]] && _agent_alive "${sock:A}"; then
            export SSH_AUTH_SOCK="$sock"
            return 0
        fi
    done
    return 1
}

# Is an agent listening at $1? A connect, not -S: a socket file outlives
# its listener (sshd leftovers after a crash) and a dangling link fails
# -S and connect alike. No fork: zsocket is a builtin.
_agent_alive() {
    local fd
    zsocket "$1" 2>/dev/null || return 1
    fd=$REPLY
    exec {fd}>&-
}

_is_forwarded_socket() {
    local pattern
    for pattern in "${AGENT_FORWARDED_GLOBS[@]}"; do
        [[ "$1" == ${~pattern} ]] && return 0
    done
    return 1
}

# Newest live forwarded socket of any login still alive, in $REPLY.
_find_live_forwarded_socket() {
    local pattern sock
    for pattern in "${AGENT_FORWARDED_GLOBS[@]}"; do
        for sock in ${~pattern}(N=om); do
            if _agent_alive "$sock"; then
                REPLY="$sock"
                return 0
            fi
        done
    done
    return 1
}

# The local ssh-agent at $AGENT_SOCKET, started if nothing listens there.
# A connect, not ssh-add -l: a keyless agent is alive, and restarting on
# one leaked a fresh agent per shell on machines with no id_* keys to add.
_ensure_local_agent() {
    local started_agent=0
    [[ -d "${AGENT_SOCKET:h}" && -d "${AGENT_INFO:h}" ]] || _prepare_agent_dir || return
    _with_cache_lock "$AGENT_SOCKET" _ensure_local_agent_locked || return
    # Key loading may prompt for a passphrase. Release the startup lock so
    # other shells can use the new agent while that happens.
    if (( started_agent )); then
        add_ssh_keys
    fi
}

_ensure_local_agent_locked() {
    if _agent_alive "$AGENT_SOCKET"; then
        [[ ! -s "$AGENT_INFO" ]] || source "$AGENT_INFO"
    else
        _start_local_agent || return
        started_agent=1
    fi
}

# Pick an SSH agent in preference order:
#   1. 1Password (macOS or Linux)
#   2. The forwarded socket this login arrived with (ssh -A, through sshd
#      or Tailscale SSH): the newest login wins the stable link
#   3. The stable link, while the login behind it is alive
#   4. An externally-set live SSH_AUTH_SOCK (systemd user socket)
#   5. Any other login's live forwarded socket, once the link's login ended
#   6. Traditional ssh-agent (Linux boxes without 1Password)
# All but 1 and 4 export the link itself, never its target, so a pane heals
# the moment the next login repoints it.
handle_ssh_agent() {
    _use_1password_socket_if_present && return 0

    if _is_forwarded_socket "$SSH_AUTH_SOCK" && _agent_alive "$SSH_AUTH_SOCK"; then
        ln -snf "$SSH_AUTH_SOCK" "$AGENT_STABLE_LINK" || return
    elif ! _agent_alive "$AGENT_STABLE_LINK"; then
        # The local agent's own path is not "external": a pane that
        # inherited it from tmux must still move to the link, or it would
        # miss the next login.
        if [[ "$SSH_AUTH_SOCK" != "$AGENT_SOCKET" ]] && _agent_alive "$SSH_AUTH_SOCK"; then
            return 0
        elif _find_live_forwarded_socket; then
            ln -snf "$REPLY" "$AGENT_STABLE_LINK" || return
        else
            _ensure_local_agent || return
            ln -snf "$AGENT_SOCKET" "$AGENT_STABLE_LINK" || return
        fi
    fi
    export SSH_AUTH_SOCK="$AGENT_STABLE_LINK"
}

restart_ssh_agent() {
    _prepare_agent_dir || return
    _with_cache_lock "$AGENT_SOCKET" _start_local_agent || return
    add_ssh_keys
}

_prepare_agent_dir() {
    mkdir -p "${AGENT_SOCKET:h}" "${AGENT_INFO:h}" || return
    chmod 700 "${AGENT_SOCKET:h}" "${AGENT_INFO:h}"
}

_start_local_agent() {
    # -e/-L, not -S: any stale file at the socket path (plain file, dead
    # symlink) makes ssh-agent's bind fail.
    if [[ -e "$AGENT_SOCKET" || -L "$AGENT_SOCKET" ]]; then
        rm -f "$AGENT_SOCKET" || return
    fi

    echo "Starting new SSH agent..."
    local agent_info
    agent_info=$(ssh-agent -s -a "$AGENT_SOCKET") || return
    print -r -- "$agent_info" > "$AGENT_INFO" || return
    source "$AGENT_INFO"
}

add_ssh_keys() {
    local key_count=0 key fingerprint
    for key in "$HOME/.ssh"/id_*(N); do
        [[ -f "$key" && "$key" != *.pub ]] || continue
        # An empty fingerprint (unreadable key, encrypted key with no .pub
        # sidecar) would make the grep below match everything and silently
        # skip the key forever.
        fingerprint=$(ssh-keygen -lf "$key" 2>/dev/null | awk '{print $2}')
        if [[ -z "$fingerprint" ]]; then
            echo "Skipping $key: cannot compute fingerprint" >&2
            continue
        fi
        if ! ssh-add -l | grep -qF "$fingerprint"; then
            ssh-add "$key" && ((key_count++))
        fi
    done
    echo "Added $key_count SSH key(s) to agent"
}

init_ssh() {
    # Fast path: 1Password agent present → skip agent-dir setup entirely
    _use_1password_socket_if_present && return

    # No 1Password — fall back to managed ssh-agent. Use zsh :h modifier
    # instead of $(dirname ...) subshells.
    _prepare_agent_dir || return
    handle_ssh_agent
}

init_ssh

# Parse the ssh destination out of an argv: skip flags (and the values of
# flags that take one), stop at the first bare word. Returns via $REPLY.
# The old "last arg" parse titled the window after the remote command for
# `ssh host uptime`.
_ssh_title_host() {
    local -a argv=("$@")
    local -i i=1 consumed
    local a host="" rest c
    while (( i <= ${#argv} )); do
        a="$argv[i]"
        case "$a" in
            --) host="${argv[i+1]:-}"; break ;;
            -*)
                # Short-flag cluster: booleans may precede one valued flag,
                # whose value is the rest of the cluster or, when it ends the
                # cluster, the next argument (-vp 2222, -4p2222, -vi key).
                rest="${a[2,-1]}"; consumed=1
                while [[ -n "$rest" ]]; do
                    c="${rest[1]}"; rest="${rest[2,-1]}"
                    if [[ "$c" == [BbcDEeFIiJLlmOoPpQRSWw] ]]; then
                        [[ -z "$rest" ]] && consumed=2
                        break
                    fi
                done
                (( i += consumed )); continue ;;
            *) host="$a"; break ;;
        esac
    done
    host="${host#ssh://}"
    host="${host#*@}"
    host="${host%%/*}"
    if [[ "$host" == \[*\]* ]]; then
        host="${host#\[}"
        host="${host%%\]*}"
    elif [[ "$host" != *:*:* ]]; then
        host="${host%%:*}"
    fi
    REPLY="${host:-ssh}"
}

# Undo terminal modes a remote session that died mid-app (broken pipe out
# of tmux/vim) can never restore itself: kitty keyboard protocol (pop),
# mouse tracking + SGR/urxvt encodings, focus reporting, bracketed paste,
# hidden cursor. Left enabled, every mouse move types \e[<35;x;yM garbage
# into the next prompt.
_ssh_reset_modes() {
    printf '\e[<u\e[?1000l\e[?1001l\e[?1002l\e[?1003l\e[?1004l\e[?1005l\e[?1006l\e[?1015l\e[?2004l\e[?25h'
}

# Hosts whose nix config ships ghostty's terminfo (homelab repo:
# environment.enableAllTerminfo) — ssh sends them the real TERM, keeping
# what xterm-256color lacks (undercurl, synchronized output).
typeset -ga GHOSTTY_TERM_HOSTS=(wintermute homelab)

# SSH wrapper to auto-rename tmux windows to hostname
unalias ssh 2>/dev/null
ssh() {
    local REPLY
    _ssh_title_host "$@"
    # Remotes rarely carry ghostty's terminfo, and an unknown TERM breaks
    # the login (NixOS set-environment errors on its TERM reload). Outside
    # the allowlist above, send the plain entry instead — the translation
    # ghostty's ssh-env integration would do if it could load here (it
    # can't: windows run tmux-attach-or-new, not a shell ghostty detects,
    # and this function would shadow its ssh wrapper anyway).
    local term="$TERM"
    if [[ "$term" == xterm-ghostty ]] && (( ! ${GHOSTTY_TERM_HOSTS[(Ie)$REPLY]} )); then
        term=xterm-256color
    fi
    TERM="$term" _tmux_title_wrap "🔐 $REPLY" command ssh "$@"
    local exit_code=$?
    # Repair only a live tty — never spill escapes into a pipe or file.
    [[ -t 1 ]] && _ssh_reset_modes
    return $exit_code
}

# Sudo wrapper to warn about persistent root shells
unalias sudo 2>/dev/null
# Resolve the real sudo binary once — NixOS needs /run/wrappers/bin/sudo (setuid)
_sudo_bin="${commands[sudo]:-sudo}"
[[ -x /run/wrappers/bin/sudo ]] && _sudo_bin=/run/wrappers/bin/sudo
sudo() {
    local is_interactive=0 arg
    local -a sudo_args=("$@")
    local -i i
    # Valued options consume the next argument (or the rest of their
    # cluster); their values must not be mistaken for the `su` command or
    # for -i/-s. Short set from sudo(8): -a type, -C num, -D dir, -g group,
    # -h host, -p prompt, -R dir, -r role, -t type, -T timeout, -U user,
    # -u user.
    local -a valued_long=(--auth-type --close-from --chdir --chroot --group --host \
                          --prompt --role --type --command-timeout --other-user --user)
    local rest c
    for (( i = 1; i <= ${#sudo_args}; i++ )); do
        arg="${sudo_args[i]}"
        case "$arg" in
            --login|--shell) is_interactive=1; break ;;
            --*) (( ${valued_long[(Ie)$arg]} )) && (( i++ )) ;;
            -?*)
                # Short cluster: booleans may precede -i/-s or one valued
                # option (-iu root, -Eu root -i, -Es). A valued option ends
                # the cluster; its value is the rest of it or the next arg.
                rest="${arg[2,-1]}"
                while [[ -n "$rest" ]]; do
                    c="${rest[1]}"; rest="${rest[2,-1]}"
                    case "$c" in
                        i|s) is_interactive=1; break 2 ;;
                        [aCDghpRrtTUu]) [[ -z "$rest" ]] && (( i++ )); break ;;
                    esac
                done
                ;;
            *)  # first bare word is the command; `su` without args is interactive
                [[ "$arg" == "su" ]] && is_interactive=1
                break ;;
        esac
    done

    if [[ -z "$TMUX" || $is_interactive -eq 0 ]]; then
        $_sudo_bin "$@"
        return
    fi

    # Mark pane as root-owned — _tmux_title_pop clears it during wrap exit.
    tmux set-option -t "$(tmux display-message -p '#{pane_id}')" -p @is_root "1"
    _tmux_title_wrap "⚠️ ROOT" "$_sudo_bin" "$@"
}
