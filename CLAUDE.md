# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

Personal dotfiles managed by **Nix** — nix-darwin on macOS, full NixOS in a VM, standalone home-manager on Linux. Config files live in `configs/` and are symlinked into `$HOME` via `mkOutOfStoreSymlink` (mutable — edits take effect immediately without rebuilding).

- **~80 CLI tools** declared in `modules/home/packages-core.nix`
- **Dev toolchains** in `modules/home/packages-dev.nix`
- **~35 macOS GUI apps** as Homebrew casks in `modules/darwin/homebrew.nix`
- **macOS defaults** in `modules/darwin/defaults.nix`
- **Custom Rust binary** [`chevron`](https://github.com/shiprock/chevron) consumed as a flake input

## Common Commands

### Apply Configuration
```bash
# Apply everything (auto-detects macOS vs Linux vs NixOS)
just switch

# macOS explicitly (sudo required: nix-darwin runs system activation as root)
sudo darwin-rebuild switch --flake .#mims-mbp

# NixOS VM explicitly
sudo nixos-rebuild switch --flake .#vm-aarch64

# Linux explicitly
home-manager switch --flake .#mim@linux

# Copy config to VM and apply nixos-rebuild over SSH
just vm-switch

# Build NixOS VM config from macOS host (without applying)
just vm-build

# Rewrite rofi's, eww's and dunst's colour files from the VM desktop's
# palette (hosts/vm-aarch64/palette.nix), after editing it
just palette

# Update flake inputs
just update

# Validate flake (includes checks.<system>.zsh-config — the zsh test suite)
just check

# Run the zsh config test suite (tests/run.zsh; also runs via lefthook + CI)
just test

# Line coverage of the zsh config under that suite (about 90 seconds);
# `just coverage --uncovered [name]` also lists the lines that never ran
just coverage

# Preview changes without applying
just dry-run

# Format all nix files
just fmt

# Garbage collect old generations
just gc

# Backup/restore .ssh + .gnupg + .gam for machine migration, and the sops age
# key, which leads: without it the sops secrets are undecryptable on a rebuild.
# Each host's key lives in 1Password as a Document, "<host> sops-nix age key
# (DO NOT DELETE)" in the Private vault; secrets-restore pulls it from there
# first and uses the tarball for the rest.
just secrets-backup
just secrets-restore
just secrets-store-1password   # put the local age key into 1Password
```

### Fresh Machine Bootstrap
```bash
# 1. Install Nix (Determinate Systems installer). It installs Determinate Nix,
#    a Nix fork that resolves bare flake references (nixpkgs, home-manager)
#    through FlakeHub rather than the upstream registry. Every command below is
#    written to work under it.
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix | sh -s -- install

# 2. Platform prerequisites.

# macOS. nix-darwin declares the Homebrew casks but never installs Homebrew
#    itself; activation only prints "Homebrew is not installed, skipping..."
#    to stderr and succeeds, so skipping this step silently yields zero GUI
#    apps.
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

# Linux. home-manager manages user config, not system packages, so the shell
#    it configures and the ssh-agent it drives have to come from the distro.
#    packages-core.nix ships zsh-completions but not zsh, and standalone
#    home-manager cannot set a login shell either. Without these there is no
#    zsh to log into, and every interactive shell prints "command not found:
#    ssh-agent" from .zsh/lib/80-ssh.zsh.
sudo apt-get update && sudo apt-get install -y zsh openssh-client

# 3. Clone (macOS/Linux; the NixOS VM uses /nix-config, as described in README)
# --recurse-submodules matters: flake.nix sets `inputs.self.submodules = true`,
#    so the vendored tmux plugins have to be present or the flake will not
#    evaluate. bootstrap.sh initializes them too, if you forget.
git clone --recurse-submodules https://github.com/mmichie/dotfiles ~/src/dotfiles
cd ~/src/dotfiles

# 4. Restore secrets, BEFORE the first switch and before opening a new shell.
#    The sops age key is the root of trust and nothing regenerates it
#    (secrets.nix sets generateKey = false). It comes from 1Password: install
#    the 1Password app, sign in, and secrets-restore pulls this host's Document
#    "<host> sops-nix age key (DO NOT DELETE)" (through nix, since op is not on
#    PATH yet). backup.tar.gz from `just secrets-backup` on the old machine is the
#    fallback for the key and the only source for .ssh/.gnupg/.gam. atuin must find
#    the real key on its first shell, or it writes its own and sync wedges on
#    the mismatch later. `just` only arrives with the first switch, so run it
#    from the repo's own lock: `--inputs-from .` resolves nixpkgs out of
#    flake.lock, where a bare `nixpkgs#just` resolves through FlakeHub to a
#    weekly channel this repo does not pin. The registry pin in lib/mkHost.nix
#    only lands with the first switch, so it cannot help here.
nix run --inputs-from . nixpkgs#just -- secrets-restore

# 5. Apply
# macOS (sudo required: nix-darwin runs system activation as root):
sudo nix run nix-darwin -- switch --flake .#mims-mbp

# Linux:
nix run home-manager -- switch --flake .#mim@linux

# NixOS VM: follow the separate /nix-config setup in README.md.
```

### Development Commands
```bash
# Reload zsh configuration
source ~/.zshrc

# Dry-run to see what would change
just dry-run
```

## Architecture

### Directory Structure
```
flake.nix                     # Entry point — darwinConfigurations + homeConfigurations
flake.lock                    # Pinned input versions
justfile                      # Task runner (switch, update, vm-switch, secrets, etc.)
lefthook.yml                  # Pre-commit hooks (nix-fmt, statix, shellcheck, conventional commits)
lib/
  mkHost.nix                  # Host constructors — mkDarwinHost, mkNixosHost, mkHomeConfig
  desktops.nix                # Desktops + which app opens on which, shared by AeroSpace and dwm (both generated from it)
hosts/                        # Per-host configuration.nix (thin: import a base, set the hostname)
  mims-mbp/                   # personal nix-darwin (imports workstation-base, sets hostname)
  mim-moab/                   # work nix-darwin (my.isWork = true), plus a host home.nix
  tensor9-mbp/                # work nix-darwin (my.isWork = true)
  vm-aarch64/                 # NixOS VM config (DWM, UTM, aarch64-linux)
    dwm/                      # dwm's config.h (whole config, replaces config.def.h), dwm.c patches, desktops.h generator
    st/                       # st's colour patches (Ghostty's palette, bold text not brightened)
    slstatus/                 # slstatus's config.h: the status text in dwm's bar
    dmenu/                    # dmenu's line-height patch (-h), so it matches dwm's bar
    tabbed/                   # tabbed's config.h: st's font, the desktop's colours
    palette.nix               # the desktop's colours, for dwm, slstatus, tabbed, rofi, dunst and eww
    home.nix                  # the VM's own home config: links configs/{dunst,rofi,eww}, dwm-chips, terminal toys
hostclass/
  darwin-workstation.nix      # macOS-specific home config (karabiner)
  linux-workstation.nix       # Linux-specific home config (clipboard tools, git signing, Linux-only counterparts of casks)
home/                         # shared.nix (cross-platform)
modules/darwin/               # workstation-base.nix (shared macOS base), homebrew.nix (casks), defaults.nix (macOS prefs)
modules/home/                 # options, lib, packages-core/dev, shell, git, editor, terminal, secrets, secrets-darwin, aerospace (generated config)
configs/                      # Raw config files (symlinked by home-manager)
  claude/ ghostty/ git/ karabiner/ nvim/ ssh/ system/ tmux/ wezterm/ zsh/
  dunst/ rofi/ eww/           # the VM's X desktop (linked by hosts/vm-aarch64/home.nix)
  aerospace/                  # superseded by modules/home/aerospace.nix; still the live config until each Mac switches
bin/                          # Personal scripts
.github/workflows/            # CI: flake check + fmt + lint + zsh tests (push), weekly linux bootstrap rehearsal
```

### Key Design Decisions
- **`mkOutOfStoreSymlink`**: Config files are symlinked from the repo, not copied into the Nix store. Edits take effect immediately without rebuilding.
- **Host classes**: `lib/mkHost.nix` defines `darwin-workstation` and `linux-workstation` classes. Adding a new host is one constructor call plus a thin hardware config.
- **CLI tools via nixpkgs**: Core tools in `modules/home/packages-core.nix`, dev toolchains in `packages-dev.nix`.
- **GUI apps via Homebrew casks**: macOS GUI apps stay in `modules/darwin/homebrew.nix` (nix can't manage .app bundles well).
- **Flake inputs for custom tools**: [`chevron`](https://github.com/shiprock/chevron) (powerline segments) is consumed as a flake input, built via Crane in its own repo.
- **Pre-commit hooks**: lefthook enforces nix-fmt, statix linting, shellcheck, and conventional commit messages.

### Key Components

#### Environment & PATH
`configs/zsh/.zshenv` builds PATH via `typeset -U path` (zsh native dedup) for every zsh invocation:
- User paths: `$HOME/bin`, `$HOME/.local/bin`
- Nix profile paths: `~/.nix-profile/bin`, `/etc/profiles/per-user/$USER/bin`, system profiles
- Language paths (Go), Homebrew, system paths
- `configs/zsh/.zprofile` re-runs `setup_path` on macOS login shells after path_helper reordering

#### Shell Configuration
`configs/zsh/.zshrc` sources numbered modules from `.zsh/lib/` (`00-platform.zsh` ... `90-banner.zsh`); the filename prefix encodes load order, no orchestrator needed:
- Tool integrations (fzf, atuin, direnv, vivid, zoxide, chevron) initialize from mtime-invalidated caches (`_refresh_cache`, zcompiled) instead of `eval $(tool init)` per shell
- compinit runs in `25-completion.zsh` against a fingerprinted dump in `~/.cache/zsh` (`-C` fast path unless fpath changed)
- `source ~/.zshrc` reloads cleanly — modules are written to be idempotent
- Test suite: `tests/run.zsh` (`just test`); line coverage: `just coverage`; startup timing: `just profile` (real env) and `just profile-cold` (hermetic sandbox)

## Platform Targets

| Target | System | Entry point | Command |
|--------|--------|-------------|---------|
| macOS (mims-mbp, mim-moab, tensor9-mbp) | aarch64-darwin | `darwinConfigurations."<host>"` | `sudo darwin-rebuild switch --flake .#<host>` |
| NixOS VM (vm-aarch64) | aarch64-linux | `nixosConfigurations."vm-aarch64"` | `sudo nixos-rebuild switch --flake .#vm-aarch64` |
| Linux | x86_64-linux | `homeConfigurations."mim@linux"` | `home-manager switch --flake .#mim@linux` |

## Dependencies
- **Nix**: Package manager (Determinate Nix, via the Determinate Systems installer)
- **nix-darwin** (macOS): System-level config + Homebrew cask management
- **home-manager**: User-level config, packages, and symlinks
- **Homebrew** (macOS only): GUI app casks — CLI tools come from nixpkgs
- **Crane**: Used by the [`chevron`](https://github.com/shiprock/chevron) flake input for Rust builds
