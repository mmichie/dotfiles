#!/usr/bin/env zsh
# Unit tests for pure helper functions: _urlencode_path, _tmux_emoji_get_command,
# _ls_gnu_to_eza, _refresh_cache, and the autoloaded extract/mkcd/hgrep/recalls
# functions.

source "${0:A:h}/lib.zsh"

# ── _urlencode_path (lib/60-prompt.zsh) ──────────────────────────────
# Source with a stub chevron in PATH so init_prompt is deterministic and
# never touches a real chevrond.
typeset stubdir="$T_SCRATCH/stubbin"
make_stub "$stubdir" chevron "exit 0"

typeset inner="$T_SCRATCH/urlencode_inner.zsh"
cat > "$inner" <<'EOF'
source "$1/.zsh/lib/60-prompt.zsh"
print -r -- "T1=$(_urlencode_path '/tmp/a b')"
print -r -- "T2=$(_urlencode_path '/ok/AZ09._~-/x')"
print -r -- "T3=$(_urlencode_path '/p&q')"
print -r -- "T4=$(_urlencode_path '/p%q')"
print -r -- "T5=$(_urlencode_path '/tmp/café')"
EOF

typeset sb='' out=''
sb="$(make_sandbox_home)"
out=$(HOME="$sb" PATH="$stubdir:$PATH" zsh --no-globalrcs -f "$inner" "$ZSH_CONF" 2>&1)
assert_contains "$out" "T1=/tmp/a%20b"      "space percent-encoded"
assert_contains "$out" "T2=/ok/AZ09._~-/x"  "unreserved chars pass through"
assert_contains "$out" "T3=/p%26q"          "ampersand percent-encoded"
assert_contains "$out" "T4=/p%25q"          "percent itself percent-encoded"
assert_contains "$out" "T5=/tmp/caf%C3%A9"  "multibyte UTF-8 encoded per byte"

# ── notify_shell_status (lib/60-prompt.zsh) ───────────────────────────
# The banner is chevron's. Sandboxed shells set CHEVRON_DISABLE and never
# reach it; here it is unset, and chevron is a stub that only logs.
typeset bannerbin="$T_SCRATCH/bannerbin" nobanner="$T_SCRATCH/nobanner" bannerlog="$T_SCRATCH/banner.log"
make_stub "$bannerbin" chevron 'printf "chevron %s\n" "$*" >> "$BANNER_LOG"'
mkdir -p "$nobanner"
inner="$T_SCRATCH/banner_inner.zsh"
cat > "$inner" <<'EOF'
source "$1/.zsh/lib/60-prompt.zsh" 2>/dev/null
unset CHEVRON_DISABLE
path=("$2")
notify_shell_status
print -r -- "WITH_RC=$?"
path=("$3")
notify_shell_status
print -r -- "WITHOUT_RC=$?"
CHEVRON_DISABLE=1 notify_shell_status
print -r -- "DISABLED_RC=$?"
EOF
: > "$bannerlog"
out=$(BANNER_LOG="$bannerlog" PATH="$stubdir:$PATH" zsh --no-globalrcs -f "$inner" "$ZSH_CONF" "$bannerbin" "$nobanner" 2>&1)
assert_eq "$(<"$bannerlog")" "chevron banner text" "the banner is chevron banner text, drawn once"
assert_contains "$out" "WITH_RC=0" "drawing the banner succeeds"
assert_contains "$out" "Warning: chevron not found; skipping banner." "without chevron, startup says the banner is skipped"
assert_contains "$out" "WITHOUT_RC=1" "without chevron, notify_shell_status fails"
assert_contains "$out" "DISABLED_RC=0" "CHEVRON_DISABLE skips the banner quietly"

# ── st's window title (lib/60-prompt.zsh) ─────────────────────────────
# Outside tmux the shell titles st: the directory at the prompt, the command
# while one runs. Inside tmux, or in another terminal, the hooks stay off.
inner="$T_SCRATCH/st_title_inner.zsh"
cat > "$inner" <<'EOF'
source "$1/.zsh/lib/60-prompt.zsh" 2>/dev/null
mkdir -p "$HOME/src/dotfiles" "$HOME/"$'odd\e]0;x'
cd "$HOME";              print -r -- "HOME=$(_st_title_precmd)"
cd "$HOME/src/dotfiles"; print -r -- "SUB=$(_st_title_precmd)"
cd /;                    print -r -- "ROOT=$(_st_title_precmd)"
cd "$HOME/"$'odd\e]0;x'; print -r -- "ODD=$(_st_title_precmd)"
print -r -- "CMD=$(_st_title_preexec '  nvim config.h')"
hooked() { (( ${precmd_functions[(Ie)_st_title_precmd]} && ${preexec_functions[(Ie)_st_title_preexec]} )) && print yes || print no; }
( TERM=st-256color; unset TMUX; CHEVRON_DISABLE=1 init_prompt; print -r -- "ST=$(hooked)" )
( TERM=st-256color; TMUX=/tmp/tmux-1/default,1,0; CHEVRON_DISABLE=1 init_prompt; print -r -- "INTMUX=$(hooked)" )
( TERM=xterm-ghostty; unset TMUX; CHEVRON_DISABLE=1 init_prompt; print -r -- "GHOSTTY=$(hooked)" )
EOF
sb="$(make_sandbox_home)"
out=$(HOME="$sb" zsh --no-globalrcs -f "$inner" "$ZSH_CONF" 2>&1)
assert_contains "$out" $'HOME=\e]2;~\a'        "st's title at home is ~"
assert_contains "$out" $'SUB=\e]2;dotfiles\a'  "st's title is the directory's name"
assert_contains "$out" $'ROOT=\e]2;/\a'        "st's title at the root is /"
assert_contains "$out" $'ODD=\e]2;odd^[]0;x\a' "control characters in the title are shown, not sent"
assert_contains "$out" $'CMD=\e]2;nvim\a'      "st's title while a command runs is its first word"
assert_contains "$out" "ST=yes"      "the title hooks run in st outside tmux"
assert_contains "$out" "INTMUX=no"   "inside tmux, tmux sets st's title"
assert_contains "$out" "GHOSTTY=no"  "other terminals keep their own titles"

# ── dwm's chips (lib/60-prompt.zsh) ──────────────────────────────────
# Where X is up and dwm-chips is installed, each prompt runs it in the
# background: alone outside tmux, with --tmux and the server's socket
# inside. Without either, the hook stays off.
typeset chipsbin="$T_SCRATCH/chipsbin" chipslog="$T_SCRATCH/chips.log"
make_stub "$chipsbin" dwm-chips 'echo "args=$*" >> "$CHIPS_LOG"'
inner="$T_SCRATCH/chips_inner.zsh"
cat > "$inner" <<'EOF'
source "$1/.zsh/lib/60-prompt.zsh" 2>/dev/null
hooked() { (( ${precmd_functions[(Ie)_dwm_chips_precmd]} )) && print yes || print no; }
( path=("$2" /usr/bin /bin); DISPLAY=:0; unset TMUX; CHEVRON_DISABLE=1 init_prompt; print -r -- "X=$(hooked)"; _dwm_chips_precmd )
( path=("$2" /usr/bin /bin); DISPLAY=:0; TMUX=/tmp/tmux-1/default,1,0; CHEVRON_DISABLE=1 init_prompt; _dwm_chips_precmd )
( path=("$2" /usr/bin /bin); unset DISPLAY; CHEVRON_DISABLE=1 init_prompt; print -r -- "NODISPLAY=$(hooked)" )
( path=(/usr/bin /bin); DISPLAY=:0; CHEVRON_DISABLE=1 init_prompt; print -r -- "NOCMD=$(hooked)" )
EOF
: > "$chipslog"
out=$(CHIPS_LOG="$chipslog" zsh --no-globalrcs -f "$inner" "$ZSH_CONF" "$chipsbin" 2>&1)
# The hook leaves dwm-chips running in the background; wait for both.
for _ in {1..30}; do (( $(wc -l < "$chipslog") >= 2 )) && break; sleep 0.1; done
assert_contains "$out" "X=yes"        "the chips hook runs where X is up and dwm-chips is installed"
assert_contains "$out" "NODISPLAY=no" "without X the chips hook stays off"
assert_contains "$out" "NOCMD=no"     "without dwm-chips the chips hook stays off"
assert_contains $'\n'"$(<"$chipslog")"$'\n' $'\nargs=\n' "outside tmux the hook runs dwm-chips alone"
assert_contains "$(<"$chipslog")" "args=--tmux /tmp/tmux-1/default" "inside tmux it passes dwm-chips the server's socket"

# ── _tmux_emoji_get_command (lib/75-tmux-emoji.zsh) ──────────────────
# Returns via $REPLY (fork-free preexec hot path), not stdout.
inner="$T_SCRATCH/emoji_inner.zsh"
cat > "$inner" <<'EOF'
source "$1/.zsh/lib/75-tmux-emoji.zsh"
_tmux_emoji_get_command 'sudo make install';              print -r -- "C1=$REPLY"
_tmux_emoji_get_command 'time cargo build --release';     print -r -- "C2=$REPLY"
_tmux_emoji_get_command '/usr/local/bin/python3 -m http.server'; print -r -- "C3=$REPLY"
_tmux_emoji_get_command 'nohup ./run.sh arg';             print -r -- "C4=$REPLY"
_tmux_emoji_get_command 'ls';                             print -r -- "C5=$REPLY"
_tmux_emoji_get_command 'time sudo make install';         print -r -- "C6=$REPLY"
_tmux_emoji_get_command 'sudo -E make build';             print -r -- "C7=$REPLY"
_tmux_emoji_get_command 'nice cargo test';                print -r -- "C8=$REPLY"
_tmux_emoji_get_command 'sudo';                           print -r -- "C9=$REPLY"
_tmux_emoji_get_command 'sudo -E time make';              print -r -- "C10=$REPLY"
_tmux_emoji_get_command 'nice -n 5 cargo test';           print -r -- "C11=$REPLY"
_tmux_emoji_get_command 'sudo -u root make';              print -r -- "C12=$REPLY"
_tmux_emoji_get_command 'sudo -n ls -l';                  print -r -- "C13=$REPLY"
_tmux_emoji_get_command 'sudo --user root make';          print -r -- "C14=$REPLY"
_tmux_emoji_get_command 'sudo -T 10 make';                print -r -- "C15=$REPLY"
_tmux_emoji_get_command 'time --output file make';        print -r -- "C16=$REPLY"
_tmux_emoji_get_command 'sudo --user=root make';          print -r -- "C17=$REPLY"
_tmux_emoji_get_command 'sudo -r sysadm_r make';          print -r -- "C18=$REPLY"
# Multi-space separation: the wrapper-stripping loop assumed exactly one
# space between words; with 2+ spaces the remainder started with spaces and
# ${cmd%% *} returned empty, dropping the emoji title for any command typed
# with extra whitespace after a wrapper.
_tmux_emoji_get_command 'sudo  make install';             print -r -- "C19=$REPLY"
_tmux_emoji_get_command 'time  cargo build --release';    print -r -- "C20=$REPLY"
_tmux_emoji_get_command 'nice  -n 5 cargo test';          print -r -- "C21=$REPLY"
_tmux_emoji_get_command 'nice -n  5 cargo';               print -r -- "C22=$REPLY"
EOF
out=$(zsh --no-globalrcs -f "$inner" "$ZSH_CONF" 2>&1)
assert_contains "$out" "C1=make"    "strips sudo prefix"
assert_contains "$out" "C2=cargo"   "strips time prefix"
assert_contains "$out" "C3=python3" "strips path"
assert_contains "$out" "C4=run.sh"  "strips nohup + relative path"
assert_contains "$out" "C5=ls"      "bare command unchanged"
assert_contains "$out" "C6=make"    "strips stacked wrappers (time sudo)"
assert_contains "$out" "C7=make"    "strips wrapper flags (sudo -E)"
assert_contains "$out" "C8=cargo"   "strips nice prefix"
assert_contains "$out" "C9=sudo"    "lone wrapper degrades to itself"
assert_contains "$out" "C10=make"   "wrapper after wrapper flags (sudo -E time)"
assert_contains "$out" "C11=cargo"  "valued wrapper option (nice -n 5)"
assert_contains "$out" "C12=make"   "valued wrapper option (sudo -u root)"
assert_contains "$out" "C13=ls"     "sudo -n is boolean, next word is the command"
assert_contains "$out" "C14=make"   "valued long option (sudo --user root)"
assert_contains "$out" "C15=make"   "valued short option (sudo -T 10)"
assert_contains "$out" "C16=make"   "valued long option (time --output file)"
assert_contains "$out" "C17=make"   "joined long option (sudo --user=root)"
assert_contains "$out" "C18=make"   "valued short option (sudo -r role, SELinux)"
assert_contains "$out" "C19=make"   "multi-space after wrapper (sudo  make)"
assert_contains "$out" "C20=cargo"  "multi-space after wrapper (time  cargo)"
assert_contains "$out" "C21=cargo"  "multi-space after wrapper (nice  -n 5 cargo)"
assert_contains "$out" "C22=cargo"  "multi-space after valued option (nice -n  5 cargo)"

# ── _tmux_emoji_preexec (lib/75-tmux-emoji.zsh) ──────────────────────
# A mapped command sets the pane's custom title and the window name in one
# tmux call. ssh and claude have their own title handling, and a title
# pinned by _tmux_title_push is left alone.
inner="$T_SCRATCH/emoji_preexec_inner.zsh"
cat > "$inner" <<'EOF'
source "$1/.zsh/lib/75-tmux-emoji.zsh"
tmux() { print -r -- "TMUX_CALL $*"; }
TMUX=/tmp/fake,1,0
_tmux_emoji_preexec 'nvim notes.md'
_tmux_emoji_preexec 'ssh somehost'
_tmux_emoji_preexec 'claude --resume'
_TMUX_TITLE_PINNED=1 _tmux_emoji_preexec 'nvim pinned.md'
EOF
out=$(zsh --no-globalrcs -f "$inner" "$ZSH_CONF" 2>&1)
assert_eq "$out" 'TMUX_CALL set-option -p @custom_title 📝 nvim ; if-shell -F #{==:#{@priority_title},} rename-window "#{@custom_title}"' \
    "a mapped command titles the pane and window; ssh, claude and a pinned title are skipped"

# ── _refresh_cache (lib/50-integrations.zsh) ─────────────────────────
# Deterministic mtime ordering via touch -t (no sleeps, no same-second races).
# Rebuild detection: the generator command reads $gen, whose content changes
# between calls — but $gen is never an invalidator, so cache content moves
# ONLY when _refresh_cache actually re-ran the command. The command string
# stays constant across the no-rebuild probes because it is itself part of
# the staleness fingerprint (pinned by CMDCHANGE below).
inner="$T_SCRATCH/refresh_inner.zsh"
cat > "$inner" <<'EOF'
export SHELL_CACHE_DIR="$2"
source "$1/.zsh/lib/50-integrations.zsh" 2>/dev/null
cache="$2/probe.cache" inv="$2/probe.inv" gen="$2/probe.gen"
cmd="cat $gen"
: > "$inv"
print -rn -- run1 > "$gen"
_refresh_cache "$cache" "$cmd" "$inv"
print -r -- "CREATE=$(<$cache)"
print -rn -- run2 > "$gen"
touch -t 200001010000 "$inv"                 # invalidator older than cache
_refresh_cache "$cache" "$cmd" "$inv"
print -r -- "STALE=$(<$cache)"
touch -t 200001010000 "$cache"               # cache older ...
touch -t 200101010000 "$inv"                 # ... than invalidator
_refresh_cache "$cache" "$cmd" "$inv"
print -r -- "FRESH=$(<$cache)"
print -rn -- run3 > "$gen"
_refresh_cache "$cache" "$cmd" "/nonexistent/invalidator"
print -r -- "NOINV=$(<$cache)"
# The command string is fingerprinted (line 1 of the .dep sidecar): an
# edited init line (vivid theme, atuin flags) must rebuild even though
# no invalidator path or mtime moved.
_refresh_cache "$cache" "$cmd # edited" "$inv"
print -r -- "CMDCHANGE=$(<$cache)"
print -rn -- run4 > "$gen"
_refresh_cache "$cache" "$cmd # edited" "$inv"
print -r -- "CMDSTABLE=$(<$cache)"
# Nix rebuilds change only the resolved target path: every store mtime
# is clamped to the epoch, so the -nt check can never fire (regression:
# tool inits froze at whatever version first populated the cache).
mkdir -p "$2/store-a" "$2/store-b"
: > "$2/store-a/bin"; : > "$2/store-b/bin"
touch -t 197001010000 "$2/store-a/bin" "$2/store-b/bin"
ln -s "$2/store-a/bin" "$2/tool"
print -rn -- gen1 > "$gen"
_refresh_cache "$2/nix.cache" "$cmd" "$2/tool"
print -rn -- gen2 > "$gen"
ln -sfn "$2/store-b/bin" "$2/tool"
_refresh_cache "$2/nix.cache" "$cmd" "$2/tool"
print -r -- "NIXSWAP=$(<$2/nix.cache)"
# Failure handling (regression: truncate-then-write left empty caches that
# every later shell sourced forever).
_refresh_cache "$2/fail.cache" 'false' "/nonexistent" 2>/dev/null
print -r -- "FAILRC=$?"
print -r -- "FAILFILES=$(ls "$2" | grep -c fail)"
print -rn -- good > "$2/keep.cache"
touch -t 200001010000 "$2/keep.cache"
: > "$2/keep.inv"
_refresh_cache "$2/keep.cache" 'false' "$2/keep.inv" 2>/dev/null
print -r -- "KEEP=$(<$2/keep.cache)"
EOF
typeset cachedir="$T_SCRATCH/cachework"
mkdir -p "$cachedir"
sb="$(make_sandbox_home)"
out=$(HOME="$sb" zsh --no-globalrcs -f "$inner" "$ZSH_CONF" "$cachedir" 2>&1)
assert_contains "$out" "CREATE=run1"    "creates cache when missing"
assert_contains "$out" "STALE=run1"     "keeps cache when invalidator is older"
assert_contains "$out" "FRESH=run2"     "rebuilds cache when invalidator is newer"
assert_contains "$out" "NOINV=run2"     "missing invalidator leaves cache alone"
assert_contains "$out" "CMDCHANGE=run3" "edited generating command forces a rebuild"
assert_contains "$out" "CMDSTABLE=run3" "unchanged command after a rebuild stays cached"
assert_contains "$out" "NIXSWAP=gen2"   "nix rebuild (epoch mtimes, retargeted symlink) refreshes"
assert_contains "$out" "FAILRC=1"       "failed generator returns nonzero"
assert_contains "$out" "FAILFILES=0"    "failed generator leaves no cache or temp file (regression)"
assert_contains "$out" "KEEP=good"      "failed refresh preserves the old cache (regression)"

# ── _ssh_title_host (lib/80-ssh.zsh) ─────────────────────────────────
# Destination parsing for the tmux window title. Probed via a sandbox
# shell: sourcing 80-ssh.zsh raw would run its agent logic.
typeset sb_ssh=''
sb_ssh="$(make_sandbox_home)"
out=$(run_sandbox_zsh "$sb_ssh" '
_ssh_title_host host1;                                          print -r -- "S1=$REPLY"
_ssh_title_host -p 2222 user@host2;                             print -r -- "S2=$REPLY"
_ssh_title_host host3 uptime -v;                                print -r -- "S3=$REPLY"
_ssh_title_host -i key -L 8080:localhost:80 user@host4 echo hi; print -r -- "S4=$REPLY"
_ssh_title_host ssh://user@host5:2200/;                         print -r -- "S5=$REPLY"
_ssh_title_host -v;                                             print -r -- "S6=$REPLY"
_ssh_title_host -B en0 user@host7;                              print -r -- "S7=$REPLY"
_ssh_title_host -vp 2222 host8;                                 print -r -- "S8=$REPLY"
_ssh_title_host -4p 2222 user@host9;                            print -r -- "S9=$REPLY"
_ssh_title_host -vi key host10;                                 print -r -- "S10=$REPLY"
_ssh_title_host -vvv host11;                                    print -r -- "S11=$REPLY"
_ssh_title_host "ssh://me@[2001:db8::7]:2222/";                 print -r -- "S12=$REPLY"
_ssh_title_host -6 -p 2222 "me@2001:db8::7";                     print -r -- "S13=$REPLY"
' 2>/dev/null)
assert_contains "$out" "S1=host1" "bare destination"
assert_contains "$out" "S2=host2" "flag with value before destination (regression: last-arg parse)"
assert_contains "$out" "S3=host3" "remote command after destination ignored"
assert_contains "$out" "S4=host4" "multiple valued flags skipped"
assert_contains "$out" "S5=host5" "ssh:// URL form stripped"
assert_contains "$out" "S6=ssh"   "no destination falls back to plain ssh"
assert_contains "$out" "S7=host7" "-B bind-interface value skipped (regression: titled the window en0)"
# Clusters: booleans may precede one valued flag whose value is the rest of
# the cluster or the next argument. Bug: -vp 2222 host titled the window 2222.
assert_contains "$out" "S8=host8"   "boolean+valued cluster, value in next arg (-vp 2222)"
assert_contains "$out" "S9=host9"   "boolean+valued cluster with user@ (-4p 2222)"
assert_contains "$out" "S10=host10" "boolean+valued cluster, -i key"
assert_contains "$out" "S11=host11" "all-boolean cluster (-vvv)"
assert_contains "$out" $'S12=2001:db8::7\n' "bracketed IPv6 URL keeps the full address and drops the port"
assert_contains "$out"$'\n' $'S13=2001:db8::7\n' "bare IPv6 destination keeps the full address"

# ── ssh wrapper: TERM translation + mode repair (lib/80-ssh.zsh) ─────
# The wrapper must swap xterm-ghostty for a terminfo entry remotes have,
# pass other TERMs through, preserve ssh's exit code, and never emit the
# mode-reset escapes when stdout is not a tty (pipes would be corrupted).
typeset ssh_stubdir="$T_SCRATCH/sshstub"
make_stub "$ssh_stubdir" ssh $'echo "TERM_SEEN=$TERM"\nexit 42'
out=$(run_sandbox_zsh "$sb_ssh" '
path=("$STUBDIR" $path)
TERM=xterm-ghostty ssh somehost
print -r -- "RC=$?"
TERM=xterm-ghostty ssh mim@wintermute
TERM=tmux-256color ssh somehost
modes="$(_ssh_reset_modes)"
esc="$(printf "\e")"
[[ "$modes" == *"${esc}[?1000l"* && "$modes" == *"${esc}[?1003l"* \
&& "$modes" == *"${esc}[?1004l"* && "$modes" == *"${esc}[?1006l"* \
&& "$modes" == *"${esc}[?25h"* ]] && print -r -- "MODES=ok"
' STUBDIR="$ssh_stubdir" 2>/dev/null)
assert_contains "$out" "TERM_SEEN=xterm-256color" "xterm-ghostty translated to xterm-256color for remotes"
assert_contains "$out" "TERM_SEEN=xterm-ghostty"  "GHOSTTY_TERM_HOSTS host keeps the real TERM"
assert_contains "$out" "TERM_SEEN=tmux-256color"  "other TERM values pass through untouched"
assert_contains "$out" "RC=42"    "ssh exit code survives the wrapper"
assert_contains "$out" "MODES=ok" "reset payload covers mouse, motion, focus, SGR, cursor"
assert_not_contains "$out" $'\e[?1000l' "no escape spill when stdout is not a tty"

# ── add_ssh_keys (lib/80-ssh.zsh) ─────────────────────────────────────
# A freshly started local agent gets every private key in ~/.ssh it does
# not already hold. Public keys are skipped, and so is a key whose
# fingerprint cannot be computed (an empty one would match every loaded
# key and hide the key forever). ssh-keygen and ssh-add are stubs keyed
# on the file name; ssh-add -l reports the RSA key as already loaded.
typeset keybin="$T_SCRATCH/keybin" keylog="$T_SCRATCH/ssh-add.log" sb_keys='' key=''
make_stub "$keybin" ssh-keygen 'case "$2" in
    *id_broken) exit 1 ;;
    *id_rsa) echo "3072 SHA256:loadedRSA user@host (RSA)" ;;
    *) echo "256 SHA256:newED25519 user@host (ED25519)" ;;
esac'
make_stub "$keybin" ssh-add 'if [ "$1" = -l ]; then
    echo "3072 SHA256:loadedRSA user@host (RSA)"
else
    echo "$1" >> "$KEY_LOG"
fi'
sb_keys="$(make_sandbox_home)"
mkdir -p "$sb_keys/.ssh"
for key in id_ed25519 id_ed25519.pub id_rsa id_broken; do
    print -r -- fake > "$sb_keys/.ssh/$key"
done
: > "$keylog"
out=$(run_sandbox_zsh "$sb_keys" '
path=("$KEYBIN" $path)
add_ssh_keys
' KEYBIN="$keybin" KEY_LOG="$keylog" 2>&1)
assert_eq "$(<"$keylog")" "$sb_keys/.ssh/id_ed25519" "only the private key the agent lacks is added"
assert_contains "$out" "Added 1 SSH key(s) to agent" "add_ssh_keys reports how many keys it added"
assert_contains "$out" "Skipping $sb_keys/.ssh/id_broken: cannot compute fingerprint" \
    "a key without a fingerprint is skipped with a message, not silently"

# ── extract (autoloaded function) ────────────────────────────────────
if have tar && have gzip; then
    inner="$T_SCRATCH/extract_inner.zsh"
    cat > "$inner" <<'EOF'
fpath=("$1/.zsh/functions" $fpath)
autoload -Uz extract
cd "$2"
mkdir -p payload out
print hello > payload/file.txt
tar -czf archive.tar.gz payload
cd out
extract ../archive.tar.gz >/dev/null 2>&1
[[ -f payload/file.txt ]] && print -r -- "TARGZ=ok"
cd ..
extract missing.tar.gz >/dev/null 2>&1 || print -r -- "MISSING_RC=$?"
touch odd.xyz
extract odd.xyz >/dev/null 2>&1 || print -r -- "UNKNOWN_RC=$?"
EOF
    typeset workdir="$T_SCRATCH/extractwork"
    mkdir -p "$workdir"
    out=$(zsh --no-globalrcs -f "$inner" "$ZSH_CONF" "$workdir" 2>&1)
    assert_contains "$out" "TARGZ=ok"     "extracts .tar.gz"
    assert_contains "$out" "MISSING_RC=1" "missing archive returns 1"
    assert_contains "$out" "UNKNOWN_RC=1" "unknown extension returns 1"
else
    t_skip "extract" "tar/gzip not available"
fi

# ── mkcd (autoloaded function) ───────────────────────────────────────
inner="$T_SCRATCH/mkcd_inner.zsh"
cat > "$inner" <<'EOF'
fpath=("$1/.zsh/functions" $fpath)
autoload -Uz mkcd
cd "$2"
mkcd a/b/c && print -r -- "PWD_TAIL=${PWD#$2}"
mkcd - && print -r -- "DASH_PWD=${PWD#$2}"
mkcd >/dev/null 2>&1 || print -r -- "NOARG_RC=$?"
mkcd x y >/dev/null 2>&1 || print -r -- "TWOARG_RC=$?"
EOF
typeset mkcdwork="$T_SCRATCH/mkcdwork"
mkdir -p "$mkcdwork"
out=$(zsh --no-globalrcs -f "$inner" "$ZSH_CONF" "$mkcdwork" 2>&1)
assert_contains "$out" "PWD_TAIL=/a/b/c" "mkcd creates nested dir and cds into it"
assert_contains "$out" "DASH_PWD=/a/b/c/-" "mkcd enters a directory literally named -"
assert_contains "$out" "NOARG_RC=1"      "mkcd with no args fails"
assert_contains "$out" "TWOARG_RC=1"     "mkcd with two args fails"

# ── Hostile-input corpus: preexec/prompt hot-path helpers ─────────────
# These run on every keystroke-adjacent event; the property under test is
# not a specific mapping but "never errors, never writes to stderr, always
# terminates" for inputs a user can realistically produce (pasted
# multi-line commands, unicode, flag soup).
inner="$T_SCRATCH/fuzz_emoji_inner.zsh"
cat > "$inner" <<'EOF'
source "$1/.zsh/lib/75-tmux-emoji.zsh"
typeset -a corpus
corpus=(
    ''
    '     '
    $'\t\t'
    $'multi\nline\ncommand'
    'a;b|c&&d'
    '"quoted arg" '"'"'single'"'"''
    'sudo'
    '/path with spaces/tool --flag'
    'привет мир'
    '🚀 launch'
)
corpus+=("${(l:4096::x:):-}")   # 4KB single token
typeset -i failures=0
typeset input=''
for input in "${corpus[@]}"; do
    local REPLY
    if ! _tmux_emoji_get_command "$input" 2>>"$2"; then
        (( failures++ ))
    fi
    (( ${+REPLY} )) || (( failures++ ))
done
print -r -- "EMOJI_FUZZ_FAILURES=$failures"
print -r -- "EMOJI_FUZZ_N=${#corpus}"
EOF
typeset fuzzerr="$T_SCRATCH/fuzz_emoji.err"
: > "$fuzzerr"
out=$(zsh --no-globalrcs -f "$inner" "$ZSH_CONF" "$fuzzerr" 2>&1)
assert_contains "$out" "EMOJI_FUZZ_FAILURES=0" "emoji command parser survives hostile corpus"
assert_contains "$out" "EMOJI_FUZZ_N=11"       "emoji fuzz corpus fully executed"
assert_eq "$(<$fuzzerr)" "" "emoji command parser silent on stderr across corpus"

# ── _urlencode_path: charset + roundtrip properties ───────────────────
# Whatever the input, the output must contain only unreserved chars, /,
# and %XX escapes — and decoding must reproduce the input byte-for-byte
# (OSC 7 consumers hard-require this).
inner="$T_SCRATCH/fuzz_url_inner.zsh"
cat > "$inner" <<'EOF'
source "$1/.zsh/lib/60-prompt.zsh" 2>/dev/null
_t_urldecode() {
    local s="$1" out='' c
    local -i i code
    local LC_ALL=C
    setopt localoptions no_multibyte
    for (( i=1; i<=${#s}; i++ )); do
        c="${s[i]}"
        if [[ "$c" == '%' ]]; then
            code=$(( 16#${s[i+1,i+2]} ))
            c="${(#)code}"
            (( i += 2 ))
        fi
        out+="$c"
    done
    print -rn -- "$out"
}
typeset -a corpus
corpus=(
    '/tmp/a b'
    '/tmp/café/日本語'
    '/p%q'
    $'/new\nline'
    '/already%20encoded'
    '/~user/.hidden dir/x-y_z'
    '/quotes "double" and '"'"'single'"'"''
    '/emoji 🚀/dir'
    ''
)
typeset -i bad_charset=0 bad_roundtrip=0
typeset p='' enc='' dec=''
for p in "${corpus[@]}"; do
    enc="$(_urlencode_path "$p")"
    [[ "$enc" != *[^A-Za-z0-9._~/%-]* ]] || (( bad_charset++ ))
    dec="$(_t_urldecode "$enc")"
    [[ "$dec" == "$p" ]] || { (( bad_roundtrip++ )); print -r -- "RT_FAIL: ${(qq)p} -> ${(qq)enc} -> ${(qq)dec}" }
done
print -r -- "URL_BAD_CHARSET=$bad_charset"
print -r -- "URL_BAD_ROUNDTRIP=$bad_roundtrip"
EOF
out=$(zsh --no-globalrcs -f "$inner" "$ZSH_CONF" 2>&1)
assert_contains "$out" "URL_BAD_CHARSET=0"   "urlencode emits only unreserved chars and %XX escapes"
assert_contains "$out" "URL_BAD_ROUNDTRIP=0" "urlencode/decode roundtrips byte-for-byte"

# ── _ssh_title_host: flag-soup corpus ─────────────────────────────────
# Property: always returns 0 with a non-empty REPLY (the title is used
# unconditionally), plus exact answers where the parse is unambiguous.
typeset sb_soup=''
sb_soup="$(make_sandbox_home)"
out=$(run_sandbox_zsh "$sb_soup" '
typeset -i soup_failures=0
probe() {
    local REPLY
    _ssh_title_host "$@" || (( soup_failures++ ))
    [[ -n "$REPLY" ]] || (( soup_failures++ ))
    print -r -- "$REPLY"
}
print -r -- "P1=$(probe -o StrictHostKeyChecking=no user@target)"
print -r -- "P2=$(probe -- host-after-separator)"
print -r -- "P3=$(probe -v -A -4)"
print -r -- "P4=$(probe -p2222 joined-flag-host)"
print -r -- "P5=$(probe -i ~/.ssh/id -J jump1,jump2 -L 80:x:80 real-host tail cmd)"
print -r -- "P6=$(probe --)"
print -r -- "P7=$(probe "" )"
print -r -- "SOUP_FAILURES=$soup_failures"
' 2>/dev/null)
assert_contains "$out" "P1=target"               "-o valued flag skipped to destination"
assert_contains "$out" "P2=host-after-separator" "-- separator honored"
assert_contains "$out" "P3=ssh"                  "flags-only argv falls back to ssh"
assert_contains "$out" "P4=joined-flag-host"     "joined -p2222 skipped"
assert_contains "$out" "P5=real-host"            "multi-flag soup lands on the destination"
assert_contains "$out" "P6=ssh"                  "bare -- falls back to ssh"
assert_contains "$out" "SOUP_FAILURES=0"         "ssh title parser never errors, never returns empty"

# ── _ls_gnu_to_eza (lib/35-ls.zsh) ───────────────────────────────────
# Pure translator: GNU short-flag clusters -> eza argv in $reply, rc 1 for
# anything unmapped (dispatcher then runs real ls). Sort directions pinned
# against observed GNU ls output: -t/-S list newest/largest FIRST while eza
# sorts ascending, so the reverse bit is (GNU-descending XOR r).
inner="$T_SCRATCH/lsflags_inner.zsh"
cat > "$inner" <<'EOF'
source "$1/.zsh/lib/00-platform.zsh" 2>/dev/null
source "$1/.zsh/lib/35-ls.zsh" 2>/dev/null
probe() {
    local -a reply
    if _ls_gnu_to_eza "$@"; then
        print -r -- "OK ${(j: :)reply}"
    else
        print -r -- "FALLBACK"
    fi
}
print -rn -- "L1=";  probe -altr
print -rn -- "L2=";  probe -alrt
print -rn -- "L3=";  probe -lt
print -rn -- "L4=";  probe -ltr somedir
print -rn -- "L5=";  probe -lS
print -rn -- "L6=";  probe -lSr
print -rn -- "L7=";  probe -lha
print -rn -- "L8=";  probe -lG
print -rn -- "L9=";  probe --git-ignore
print -rn -- "L10="; probe -l -- -t
print -rn -- "L11="; probe
print -rn -- "L12="; probe --sort size somedir
print -rn -- "L13="; probe --time-style long-iso somedir
print -rn -- "L14="; probe --color always somedir
print -rn -- "L15="; probe --icons never somedir
print -rn -- "L16="; probe --icons
print -rn -- "L17="; probe --color --all
print -rn -- "L18="; probe --classify never somedir
print -rn -- "L19="; probe -A1dFRi
print -rn -- "L20="; probe -lU
print -rn -- "L21="; probe -lUr
EOF
out=$(zsh --no-globalrcs -f "$inner" "$ZSH_CONF" 2>&1)
assert_contains "$out" "L1=OK --all --long --sort=modified"           "-altr translates (oldest first)"
assert_contains "$out" "L2=OK --all --long --sort=modified"           "-alrt permutation translates identically"
assert_contains "$out" "L3=OK --long --sort=modified --reverse"       "-lt means newest first (reverse for eza)"
assert_contains "$out" "L4=OK --long --sort=modified -- somedir"      "paths survive behind a -- separator"
assert_contains "$out" "L5=OK --long --sort=size --reverse"           "-lS means largest first"
assert_contains "$out" "L6=OK --long --sort=size"                     "-lSr means smallest first"
assert_contains "$out" "L7=OK --long --all"                           "-h dropped (eza -h means header, sizes already human)"
assert_contains "$out" "L8=FALLBACK"                                  "unmapped letter falls back to real ls"
assert_contains "$out" "L9=OK --git-ignore"                           "long options pass through to eza"
assert_contains "$out" "L10=OK --long -- -t"                          "args after -- are paths, not flags"
assert_contains "$out" "L11=OK"                                       "bare invocation translates to bare eza"
assert_contains "$out" "L12=OK --sort=size -- somedir"                 "separate --sort value stays attached to the option"
assert_contains "$out" "L13=OK --time-style=long-iso -- somedir"       "separate --time-style value stays attached to the option"
assert_contains "$out" "L14=OK --color=always -- somedir"              "separate --color value stays attached to the option"
assert_contains "$out" "L15=OK --icons=never -- somedir"               "separate --icons value stays attached to the option"
assert_contains "$out" "L16=OK --icons"                               "bare --icons passes through (eza value is optional)"
assert_contains "$out" "L17=OK --color --all"                          "bare --color does not swallow a following option"
assert_contains "$out" "L18=OK --classify=never -- somedir"           "separate --classify value stays attached to the option"
assert_contains "$out" "L19=OK --almost-all --oneline --list-dirs --classify --recurse --inode" \
    "-A, -1, -d, -F, -R and -i map to their eza long forms"
assert_contains "$out" "L20=OK --long --sort=none"$'\n'                "-U is directory order, which no reversal applies to"
assert_contains "$out" "L21=OK --long --sort=none --reverse"           "-Ur reverses directory order"

# ── hgrep / recalls: multi-word patterns ─────────────────────────────
# Both functions must pass the full argument list to grep as ONE pattern.
# Pre-fix they splatted "$@", so `recalls git commit` ran `grep -i git
# commit file` — grep treated 'commit' and the remember-file as two
# FILENAMES, errored, and never matched.
#
# hgrep is probed with a stub grep capturing argv (fc needs no real
# history for the pipe to reach the stub); recalls with the real grep
# against a written remember-file. Two separate shells, so the stub
# cannot hijack recalls' grep.
inner="$T_SCRATCH/hgrep_inner.zsh"
cat > "$inner" <<'EOF'
fpath=("$1/.zsh/functions" $fpath)
autoload -Uz hgrep
hgrep git commit
EOF
sb="$(make_sandbox_home)"
typeset grepsurrogatedir="$T_SCRATCH/grepsurrogates"
mkdir -p "$grepsurrogatedir"
cat > "$grepsurrogatedir/grep" <<'STUB'
#!/bin/sh
for a in "$@"; do printf 'ARG[%s]\n' "$a"; done
STUB
chmod +x "$grepsurrogatedir/grep"
out=$(HOME="$sb" PATH="$grepsurrogatedir:$PATH" zsh --no-globalrcs -f "$inner" "$ZSH_CONF" 2>&1)
# Trailing newlines are stripped by $(...) capture, so the negative check
# must not anchor on \n.
assert_contains "$out" 'ARG[git commit]'     "hgrep passes multi-word pattern as one grep argument"
assert_not_contains "$out" 'ARG[commit]'      "hgrep: second pattern word must not become a separate argument"

inner="$T_SCRATCH/recalls_inner.zsh"
cat > "$inner" <<'EOF'
fpath=("$1/.zsh/functions" $fpath)
autoload -Uz recalls
cat > "$HOME/.important_commands" <<'DATA'
git status --short
git commit --amend
DATA
recalls git commit
recalls factorial nonsense >/dev/null 2>&1
print -r -- "NOMATCH_RC=$?"
EOF
sb="$(make_sandbox_home)"
out=$(HOME="$sb" zsh --no-globalrcs -f "$inner" "$ZSH_CONF" 2>&1)
assert_contains "$out" 'git commit --amend'  "recalls matches a multi-word pattern against the remember file"
assert_not_contains "$out" 'git status'       "recalls: non-matching first word alone must not match"
assert_not_contains "$out" 'No such file'     "recalls: pattern words must not be treated as filenames"
assert_contains "$out" "NOMATCH_RC=1"        "recalls returns grep's no-match status for a missing pattern"

# ── gz: empty-file division by zero (functions/gz) ────────────────────
# Bug: $(( gzipsize * 100.0 / origsize )) with origsize=0 produced "inf%"
# instead of guarding the zero-division.
inner="$T_SCRATCH/gz_inner.zsh"
cat > "$inner" <<'EOF'
fpath=("$1/.zsh/functions" $fpath)
autoload -Uz gz
: > "$2/empty"
out=$(gz "$2/empty" 2>&1)
print -r -- "GZ_OUT=$out"
[[ "$out" == *inf* ]] && print -r -- "GZ_INF=yes"
EOF
typeset gzwork="$T_SCRATCH/gzwork"
mkdir -p "$gzwork"
out=$(zsh --no-globalrcs -f "$inner" "$ZSH_CONF" "$gzwork" 2>&1)
assert_contains     "$out" "GZ_OUT="         "gz runs on empty file"
assert_not_contains "$out" "GZ_INF"          "gz does not divide by zero on empty files (regression: inf%)"

t_finish
