# Dotfiles management via Nix

# Apply system configuration (detects host via `hostname -s` on Darwin/NixOS).
# -H on the GC/optimise steps sets HOME=/var/root so Nix (running as root under
# sudo) stops warning that $HOME (/Users/you) is not root-owned; both only touch
# /nix/store, so HOME is irrelevant there. Deliberately NOT on darwin-rebuild:
# activation runs home-manager, where HOME must stay the invoking user's.
# The trailing zsh -i absorbs the first-shell init-cache/compdump regen a
# switch triggers, so the next real shell opens fast. It runs $SHELL, the
# zsh terminals start: the dump's fingerprint covers the binary's own fpath,
# and warming nix's zsh from PATH (where the login shell is /bin/zsh) left
# every terminal on a stale dump. rc-drift runs after a successful switch.
# With DOTFILES_FLAKE set, the configuration comes from that flake, with this
# checkout as its dotfiles input. It builds as you, since root's keys may not
# fetch that flake's inputs; only activation runs as root, and on macOS those
# are darwin-rebuild switch's own steps (untested there).
switch: && rc-drift
    @if [ "$(uname)" = "Darwin" ]; then \
        if [ -n "${DOTFILES_FLAKE:-}" ]; then \
            sys=$(nix build --no-link --print-out-paths --override-input dotfiles "$PWD" \
                "$DOTFILES_FLAKE#darwinConfigurations.$(hostname -s).system") \
            && sudo -H env NIX_REMOTE=daemon "$(command -v nix-env)" \
                -p /nix/var/nix/profiles/system --set "$sys" \
            && sudo "$sys/activate"; \
        else \
            sudo "$(command -v darwin-rebuild)" switch --flake ".#$(hostname -s)"; \
        fi \
            && sudo -H "$(command -v nix-collect-garbage)" --delete-older-than 3d \
            && sudo -H "$(command -v nix-store)" --optimise; \
    elif [ -f /etc/NIXOS ] && [ -d "hosts/$(hostname -s)" ]; then \
        if [ -n "${DOTFILES_FLAKE:-}" ]; then \
            nixos-rebuild switch --sudo --override-input dotfiles "$PWD" \
                --flake "$DOTFILES_FLAKE#$(hostname -s)"; \
        else \
            sudo "$(command -v nixos-rebuild)" switch --flake ".#$(hostname -s)"; \
        fi; \
    elif [ -n "${DOTFILES_FLAKE:-}" ]; then \
        home-manager switch --override-input dotfiles "$PWD" --flake "$DOTFILES_FLAKE#mim@linux"; \
    else \
        home-manager switch --flake .#mim@linux; \
    fi
    @echo "warming shell caches..."
    @case "$SHELL" in */zsh) z="$SHELL" ;; *) z=zsh ;; esac; \
        ZSH_CACHE_REVALIDATE=1 "$z" -i -c exit >/dev/null 2>&1 || true

# Warn when the shell rc files differ from HEAD. ~/.zshrc, ~/.zprofile and
# ~/.zshenv are symlinks into this repo, so an installer that appends to one
# (Docker Desktop did) edits the working tree, and a switch is a natural
# moment to notice. Warning only, never a failure: your own uncommitted edits
# trip it too, and a switch should not fail over those. What fails, at commit
# time, is the installer-block check in tests/test_lint.zsh.
rc-drift:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{justfile_directory()}}
    if ! git rev-parse --show-toplevel >/dev/null 2>&1; then exit 0; fi
    rc=(configs/zsh/.zshrc configs/zsh/.zprofile configs/zsh/.zshenv)
    if ! git diff --quiet HEAD -- "${rc[@]}"; then
        echo "warning: shell rc files differ from HEAD; if you did not make these edits, an installer did:"
        git diff --stat HEAD -- "${rc[@]}"
        echo "review them with: git diff HEAD -- configs/zsh"
    fi

# Install git hooks. The repo sets core.hooksPath globally (configs/git/
# .gitconfig), so git ignores .git/hooks and nothing wires lefthook in per
# clone. Run once per machine; also done automatically on `just switch` via a
# home-manager activation. --force: lefthook won't touch a global hooksPath.
hooks:
    lefthook install --force

# Update all flake inputs, show input + package diffs
update: && dry-run
    @cp flake.lock /tmp/flake.lock.before
    nix flake update
    @echo ""
    @echo "=== Updated inputs ==="
    @diff \
        <(jq -r '.nodes | to_entries[] | select(.value.locked.rev != null) | "\(.key) \(.value.locked.rev[0:7])"' /tmp/flake.lock.before | sort) \
        <(jq -r '.nodes | to_entries[] | select(.value.locked.rev != null) | "\(.key) \(.value.locked.rev[0:7])"' flake.lock | sort) \
        | grep '^[<>]' || echo "No inputs changed."
    @rm -f /tmp/flake.lock.before
    @echo ""
    @echo "=== Package diff ==="

# Check flake validity (builds checks.<current-system>, e.g. the zsh test
# suite). No --all-systems: nix would try to BUILD foreign-system checks and
# fail; host configs (darwin/nixos) are evaluated either way.
check:
    nix flake check

# Run the config test suite (also wired into lefthook, CI, and flake checks).
# --no-globalrcs keeps global zprofile/zshrc out of the runner; the global
# zshenv always runs regardless, but its set-environment PATH rewrite is
# already disarmed in interactive descendants (__NIX_DARWIN_SET_ENVIRONMENT_DONE).
test:
    zsh --no-globalrcs tests/run.zsh

# Line coverage of the zsh config under that suite. Every zsh the suite
# starts reports the lines it runs (tests/coverage.zsh explains how), so this
# takes about a minute and a half. `just coverage --uncovered ssh` also lists
# the lines that never ran in files whose path contains "ssh".
coverage *args:
    zsh tests/coverage.zsh {{args}}

# Show what would change
dry-run:
    @if [ "$(uname)" = "Darwin" ]; then \
        darwin-rebuild build --flake ".#$(hostname -s)" && nvd diff /run/current-system result; \
    elif [ -f /etc/NIXOS ] && [ -d "hosts/$(hostname -s)" ]; then \
        nixos-rebuild dry-activate --flake ".#$(hostname -s)"; \
    else \
        home-manager build --flake .#mim@linux; \
    fi

# Format all nix and lua files
fmt:
    nix fmt
    nix run nixpkgs#stylua -- configs/nvim

# Build sckrec (screen + system-audio recorder) into ~/.local/bin with the
# system toolchain. Deliberately not a nix package: nixpkgs swift tops out at
# 5.10 on darwin and its buildPhase hangs against apple-sdk_26 (a caffeinated
# build sat the full 30-minute cap without a diagnostic), while system swiftc
# compiles it in seconds. The -sectcreate flags embed Info.plist so macOS
# privacy indicators attribute captures to "sckrec" instead of "unknown".
sckrec:
    cd bin/sckrec && swiftc -O -o ~/.local/bin/sckrec sckrec.swift \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist

# Build NixOS VM configuration (from macOS host)
vm-build:
    nix build .#nixosConfigurations.vm-aarch64.config.system.build.toplevel

# Stage only Git-tracked files, including submodule contents. /nix-config is
# synced without .git, so Nix copies its whole tree into the readable store.
# Copy local config to VM and apply NixOS rebuild (requires VM to be running).
vm-switch:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{justfile_directory()}}
    stage=$(mktemp -d)
    trap 'rm -rf "$stage"' EXIT
    git ls-files --cached --recurse-submodules -z \
        | rsync -a -0 --files-from=- ./ "$stage/"
    rsync -av --delete --rsync-path="sudo rsync" "$stage/" vm:/nix-config/
    ssh vm "sudo chown -R mim /nix-config && sudo nixos-rebuild switch --flake /nix-config#vm-aarch64"

# Write the VM desktop's colours (hosts/vm-aarch64/palette.nix) into the configs
# linked live from configs/: rofi's, eww's and dunst's. dwm, slstatus and tabbed
# take them at build time. The flake's palette check fails when these files
# and palette.nix disagree, so run this after editing palette.nix.
palette:
    nix eval --raw --file hosts/vm-aarch64/palette.nix rasi > configs/rofi/palette.rasi
    nix eval --raw --file hosts/vm-aarch64/palette.nix scss > configs/eww/_palette.scss
    mkdir -p configs/dunst/dunstrc.d
    nix eval --raw --file hosts/vm-aarch64/palette.nix dunst > configs/dunst/dunstrc.d/50-palette.conf

# Backup the sops age key, SSH keys, GPG keyring, and GAM runtime state to
# backup.tar.gz. The age key is the ROOT OF TRUST — without it the sops
# secrets (atuin, zshrc-local*) are undecryptable on a rebuild, so it leads.
# GAM's client_secrets.json + oauth2service.json are excluded: they come from
# 1Password (the gam wrapper re-pulls them). oauth2.txt (mutable token cache)
# and gam.cfg are machine-local state worth carrying; gamcache is regenerable.
# Store backup.tar.gz somewhere encrypted/offline — it holds private keys.
#
# The archive is never written in place. tar creates its output file before it
# discovers a member is missing, so on a fresh or half-bootstrapped machine a
# single absent member left a truncated archive where the only good backup had
# been. Members are preflighted, the new archive is built as backup.tar.gz.tmp
# and verified, and only then does the old copy rotate to backup.tar.gz.prev.
secrets-backup:
    #!/usr/bin/env bash
    set -euo pipefail
    umask 077
    cd {{justfile_directory()}}
    out=backup.tar.gz
    tmp="$out.tmp"
    trap 'rm -f "$tmp"' EXIT
    for archive in "$out" "$out.prev"; do
        if [ -f "$archive" ]; then chmod 600 "$archive"; fi
    done

    # The age key leads: it is the ROOT OF TRUST. .gam is the one optional
    # member — the directory only exists once gam has run on this machine.
    required=(.config/sops/age/keys.txt .ssh .gnupg)
    members=()
    missing=()
    for m in "${required[@]}"; do
        if [ -e "$HOME/$m" ]; then members+=("$m"); else missing+=("$m"); fi
    done
    if [ ${#missing[@]} -gt 0 ]; then
        echo "secrets-backup: required member(s) missing under $HOME:"
        for m in "${missing[@]}"; do echo "    $m"; done
        echo "secrets-backup: nothing written; any existing $out is untouched"
        exit 1
    fi
    if [ -e "$HOME/.gam" ]; then
        members+=(.gam)
    else
        echo "secrets-backup: no ~/.gam on this machine, skipping that member"
    fi

    # 2>&1: the -v listing goes to stdout under GNU tar but to stderr under
    # bsdtar (/usr/bin/tar), along with its warnings, and this terminal does
    # not surface stderr.
    if ! tar -czvf "$tmp" \
        -C "$HOME" \
        --exclude='.gnupg/.#*' \
        --exclude='.gnupg/S.*' \
        --exclude='.gnupg/*.conf' \
        --exclude='.ssh/environment' \
        --exclude='.gam/gamcache' \
        --exclude='.gam/client_secrets.json' \
        --exclude='.gam/oauth2service.json' \
        --exclude='.gam/*.lock' \
        "${members[@]}" 2>&1; then
        echo "secrets-backup: tar failed, discarding $tmp; $out is untouched"
        exit 1
    fi

    # A tar killed partway still leaves a readable archive, so the temp only
    # becomes THE backup once it lists every member it was asked for.
    if ! listing=$(tar -tzf "$tmp" 2>&1); then
        echo "secrets-backup: $tmp does not read back as an archive:"
        echo "$listing"
        echo "secrets-backup: discarding it; $out is untouched"
        exit 1
    fi
    for m in "${members[@]}"; do
        if [[ "$listing" != *"$m"* ]]; then
            echo "secrets-backup: $m absent from the new archive, discarding it; $out is untouched"
            exit 1
        fi
    done

    if [ -f "$out" ]; then mv -f "$out" "$out.prev"; fi
    mv -f "$tmp" "$out"
    echo "secrets-backup: wrote $out ($(du -h "$out" | awk '{print $1}'), ${#members[@]} members)"

# Restore age key, SSH keys, GPG keyring, and GAM state from backup.tar.gz.
# Extraction is destructive and unversioned — a stale archive silently replaces
# newer keys — so it confirms first and refuses to run unattended.
secrets-restore:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{justfile_directory()}}

    # The age key comes from 1Password first: bin/bin/sops-age-key pull fetches
    # this host's Document "<host> sops-nix age key (DO NOT DELETE)" from the
    # Private vault. Before the first switch there is no op on PATH, so it runs
    # through nix from this repo's lock; the 1Password app must be installed
    # and signed in either way. The tarball is then only
    # needed for .ssh/.gnupg/.gam, and stays the fallback for the key.
    if command -v op >/dev/null 2>&1; then
        bin/bin/sops-age-key pull \
            || echo "secrets-restore: 1Password pull failed; the tarball (if any) supplies the age key"
    else
        nix shell --inputs-from . nixpkgs#_1password-cli -c bin/bin/sops-age-key pull \
            || echo "secrets-restore: 1Password pull failed; the tarball (if any) supplies the age key"
    fi
    if [ ! -f backup.tar.gz ]; then
        if [ -f "$HOME/.config/sops/age/keys.txt" ]; then
            echo "secrets-restore: no backup.tar.gz; age key in place, .ssh/.gnupg/.gam left as they are"
            exit 0
        fi
        echo "secrets-restore: backup.tar.gz not found and no age key restored"
        exit 1
    fi

    echo "secrets-restore: backup.tar.gz — $(date -r backup.tar.gz '+%Y-%m-%d %H:%M'), $(du -h backup.tar.gz | awk '{print $1}')"
    echo "secrets-restore: extracting into $HOME will overwrite:"
    tar -tzf backup.tar.gz | sed -e 's#/.*##' | sort -u | sed -e 's#^#    #'
    if [ ! -t 0 ]; then
        echo "secrets-restore: stdin is not a terminal, refusing to overwrite keys unattended"
        exit 1
    fi
    read -rp "Overwrite the paths above from this archive? [y/N] " yn
    if [[ ! "$yn" =~ ^[Yy]$ ]]; then
        echo "secrets-restore: aborted, nothing extracted"
        exit 1
    fi

    # A key already in place (from 1Password above) is the source of truth; an
    # older tarball must not roll it back. ${var:+...} rather than an array:
    # /bin/bash 3.2 on a fresh Mac faults on an empty array under set -u.
    keep_key=''
    if [ -f "$HOME/.config/sops/age/keys.txt" ]; then keep_key='--exclude=.config/sops/age/keys.txt'; fi
    tar -xzvf backup.tar.gz -C "$HOME" ${keep_key:+"$keep_key"} 2>&1

    # tar restores the archived modes; these re-assert them for members that
    # came from a umask-mangled archive. Directories need their x bit, so the
    # file and directory passes are separate — a blanket chmod 600 over
    # ~/.ssh/* used to strip x from subdirectories, with || true hiding it.
    for d in "$HOME/.ssh" "$HOME/.gnupg"; do
        if [ -d "$d" ]; then
            find "$d" -type d -exec chmod 700 {} +
        else
            echo "secrets-restore: $d absent after extract"
        fi
    done
    if [ -d "$HOME/.ssh" ]; then find "$HOME/.ssh" -type f -exec chmod 600 {} +; fi
    if [ -f "$HOME/.config/sops/age/keys.txt" ]; then
        chmod 700 "$HOME/.config/sops/age"
        chmod 600 "$HOME/.config/sops/age/keys.txt"
    else
        echo "secrets-restore: no age key restored, sops secrets will not decrypt"
    fi
    if [ -d "$HOME/.gam" ]; then
        chmod 700 "$HOME/.gam"
        if [ -f "$HOME/.gam/oauth2.txt" ]; then chmod 600 "$HOME/.gam/oauth2.txt"; fi
    fi
    echo "secrets-restore: done"

# Upload the local sops age key to 1Password as this host's Document, "<host>
# sops-nix age key (DO NOT DELETE)" in the Private vault. A no-op when the item
# already holds it; a hard stop when it holds a different key.
secrets-store-1password:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{justfile_directory()}}
    bin/bin/sops-age-key push

# Open nix repl with all flake outputs pre-loaded (configs, formatter, etc.)
repl:
    cd {{justfile_directory()}} && nix repl .

# Garbage collect old generations
gc:
    nix-collect-garbage -d

# Measure interactive zsh startup time. Runs N timed shells after a warmup,
# reports min/median/max, fails if median exceeds the budget (default 100ms;
# warm startup measures ~50ms, ~40ms once the /etc/zshrc promptinit +
# bashcompinit removal is switched in). Use `just profile 300` to override
# the budget, or `just profile-deep` for a zprof breakdown of where the
# time is spent.
profile budget_ms="100" runs="10":
    #!/usr/bin/env bash
    set -euo pipefail
    echo "Profiling zsh startup ({{runs}} runs after 1 warmup, budget {{budget_ms}}ms)..."
    zsh -ic exit >/dev/null 2>&1  # warmup: pre-populate fs cache, compinit dump, etc.
    samples=$(for _ in $(seq 1 {{runs}}); do
        /usr/bin/time -p zsh -ic exit 2>&1 | awk '/^real/ {printf "%d\n", $2 * 1000}'
    done | sort -n)
    min=$(echo "$samples" | head -1)
    median=$(echo "$samples" | sed -n "$(( {{runs}} / 2 + 1 ))p")
    max=$(echo "$samples" | tail -1)
    printf "  min:    %4d ms\n  median: %4d ms\n  max:    %4d ms\n  budget: %4d ms\n" \
        "$min" "$median" "$max" "{{budget_ms}}"
    if (( median > {{budget_ms}} )); then
        echo "FAIL: median exceeds budget — run \`just profile-deep\` to investigate"
        exit 1
    fi
    echo "OK"

# Show zprof breakdown of zsh startup (which functions are slow). Uses the
# PROFILE_STARTUP hook in .zshrc which loads zsh/zprof and dumps a report.
profile-deep:
    @PROFILE_STARTUP=1 zsh -ic exit 2>&1 | head -40

# Measure COLD vs warm startup in a hermetic sandbox of the repo config
# (fresh HOME per cold run, so compinit + tool-init caches pay full price).
# Wall-clock stays local on purpose; the structural invariants behind these
# numbers are gated machine-independently in tests/test_performance.zsh.
profile-cold budget_ms="1000" runs="5":
    zsh tests/profile-cold.zsh {{budget_ms}} {{runs}}

# Refresh vendored Claude Code agents from davila7/claude-code-templates upstream
claude-update:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{justfile_directory()}}
    AGENTS=(
        "development-tools/code-reviewer.md"
        "development-tools/refactoring-specialist.md"
    )
    for agent in "${AGENTS[@]}"; do
        local="configs/claude/agents/${agent}"
        tmp=$(mktemp)
        gh api "repos/davila7/claude-code-templates/contents/cli-tool/components/agents/${agent}" --jq .content \
            | base64 -d > "$tmp"
        if cmp -s "$local" "$tmp"; then
            echo "up-to-date: ${agent}"
            rm -f "$tmp"
            continue
        fi
        echo
        echo "=== ${agent} ==="
        diff -u "$local" "$tmp" || true
        read -rp "Overwrite? [y/N] " yn
        if [[ "$yn" =~ ^[Yy]$ ]]; then
            mv "$tmp" "$local"
            echo "updated: ${agent}"
        else
            rm -f "$tmp"
            echo "skipped: ${agent}"
        fi
    done
