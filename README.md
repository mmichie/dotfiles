# dotfiles

[![Check](https://github.com/mmichie/dotfiles/actions/workflows/check.yml/badge.svg)](https://github.com/mmichie/dotfiles/actions/workflows/check.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

Personal dotfiles managed by [Nix](https://nixos.org/) — nix-darwin on macOS, full NixOS in a VM, standalone home-manager on Linux. Config files live in `configs/` and are symlinked into `$HOME` via `mkOutOfStoreSymlink` (mutable — edits take effect immediately, no rebuild needed).

## Quick Start

```bash
# 1. Install Nix. This installer installs Determinate Nix, a Nix fork that
#    resolves bare flake references (nixpkgs, home-manager) through FlakeHub
#    rather than the upstream registry. Everything below is written to work
#    under it.
curl -sSf -L https://install.determinate.systems/nix | sh -s -- install

# 2. Platform prerequisites.

# macOS. nix-darwin declares the Homebrew casks but never installs Homebrew
#    itself, and activation just prints "Homebrew is not installed,
#    skipping..." to stderr, so skip this and you get zero GUI apps with no
#    visible error.
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

# Linux. home-manager manages user config, not system packages, so the shell
#    it configures and the ssh-agent it drives have to come from the distro.
#    Without them there is no zsh to log into, and every interactive shell
#    prints "command not found: ssh-agent" from .zsh/lib/80-ssh.zsh.
sudo apt-get update && sudo apt-get install -y zsh openssh-client

# 3. Clone. On the NixOS VM, use /nix-config so ~/src can link to
#    the Mac's shared directory. See the VM setup section below.
# macOS/Linux:
git clone --recurse-submodules https://github.com/mmichie/dotfiles ~/src/dotfiles
cd ~/src/dotfiles

# 4. Restore secrets, BEFORE the first switch and before opening a new shell.
#    Copy backup.tar.gz here from `just secrets-backup` on the old machine
#    first. The sops age key it carries is the root of trust and nothing
#    regenerates it (secrets.nix sets generateKey = false), and atuin must find
#    the real key on its first shell, or it writes its own and sync wedges on
#    the mismatch later. just only arrives with the first switch, so run it
#    from the repo's own lock: --inputs-from . resolves nixpkgs out of
#    flake.lock, where a bare nixpkgs#just resolves through FlakeHub to a
#    weekly channel this repo does not pin.
nix run --inputs-from . nixpkgs#just -- secrets-restore

# 5. Apply. sudo is required: nix-darwin runs system activation as root.
# macOS
sudo nix run nix-darwin -- switch --flake .#mims-mbp

# Linux
nix run home-manager -- switch --flake .#mim@linux

# NixOS VM: follow the separate clone and apply steps below.
```

After the initial bootstrap, apply changes with:

```bash
just switch          # auto-detects macOS vs Linux vs NixOS
just update          # update flake inputs and show what changed
just dry-run         # preview what would change without applying
just check           # validate flake (builds checks for the current system only)
just fmt             # format all nix files
just gc              # garbage collect old generations
just vm-switch       # rsync config to VM and apply nixos-rebuild
just secrets-backup  # tar the sops age key + .ssh + .gnupg + .gam to backup.tar.gz
just secrets-restore # restore from backup.tar.gz
```

## What's Managed

**~80 CLI tools** via nixpkgs (`modules/home/packages-core.nix`):
ripgrep, fd, fzf, bat, eza, zoxide, atuin, delta, difftastic, neovim, tmux, nvd, statix, rclone, restic, hexyl, tealdeer, transcrypt, and more.

**Dev toolchains** via nixpkgs (`modules/home/packages-dev.nix`):
Go, Rust, Python, Node.js, Java, kubectl, helm, ansible, awscli, opentofu, ffmpeg, pandoc, and nerd fonts.

**~35 macOS GUI apps** via Homebrew casks (`modules/darwin/homebrew.nix`):
Ghostty, AeroSpace, 1Password, Chrome, Obsidian, Zed, Slack, Discord, Spotify, etc.

**macOS defaults** (`modules/darwin/defaults.nix`):
Dock, Finder, keyboard, screenshots, spaces, firewall — applied on every `darwin-rebuild switch`.

**Shell** (`configs/zsh/`):
zsh with a modular library system, [`chevron`](https://github.com/shiprock/chevron) prompt (powerline segments in Rust), atuin history with fzf integration, vivid ls colors, tmux emoji window titles.

Put startup settings in `~/.zshrc.early.local`, which runs before profiling
and all library modules. For example, `CHEVRON_DISABLE=1` disables the prompt
renderer and its banner. Modules still apply their own defaults; this file
is intended for settings they consult at initialization. Keep final function
and alias overrides in `~/.zshrc.local` or `~/.zshrc-work-local`, which run last.
Reload normal configuration with `source ~/.zshrc`.

For troubleshooting, start a fresh minimal shell:

```sh
ZSH_MINIMAL=1 zsh --no-globalrcs -i
```

This uses a plain prompt and skips both early and late local files, all library
modules, completion caches, third-party integrations, banners, and SSH agent
initialization. `.zshenv` still sets PATH; zsh always reads the system zshenv.
Use `exit` to return to the previous shell. To start another normal shell from
inside minimal mode, use `env -u ZSH_MINIMAL zsh -i`. Setting `ZSH_MINIMAL=1`
in the early file also selects minimal mode, but changing it in an already
initialized shell does not remove existing hooks or integrations.

Completion and tool-init caches use per-cache process locks, so simultaneous
tabs share one rebuild. Locks cover reading the cache and updating its source,
compiled form, and dependency metadata. A wait is capped at five seconds per
cache: completion falls back to initialization without a dump, and a tool whose
cache cannot be locked is skipped for that shell. Locks release automatically
when their owner exits; the hidden `.cache-lock-*` files stay in place and
should not be deleted while shells are starting.

Run `shell-doctor` in the shell you want to inspect. It reports integration
binaries and initialization results, PATH precedence, stale/missing cache
metadata, and completion permission findings, with suggested next steps.
Missing optional tools are informational. Exit status is 0 for no findings,
1 when attention or a retry is needed, and 2 for invalid arguments.
It does not execute integrations or cached code, repair files, or alter the
calling shell. Cache checks compare dependency metadata, not content integrity;
an init reported as loaded is not a daemon health check. Busy caches are
reported without waiting for their writer.

After updating the configuration, use `source ~/.zshrc` to register the command
and record initialization results. In minimal mode, load just the diagnostic:

```sh
source ~/.zsh/functions/shell-doctor
shell-doctor
```

## Repo Layout

```
flake.nix                     # Entry point — darwinConfigurations + homeConfigurations
flake.lock                    # Pinned input versions
justfile                      # Task runner (switch, update, vm-switch, secrets, etc.)
lefthook.yml                  # Pre-commit hooks (nix-fmt, statix, shellcheck, conventional commits)
lib/
  mkHost.nix                  # Host constructors — mkDarwinHost, mkNixosHost, mkHomeConfig
hosts/
  mims-mbp/                   # personal nix-darwin (imports workstation-base, sets hostname)
  mim-moab/                   # work nix-darwin (my.isWork = true)
  tensor9-mbp/                # work nix-darwin (my.isWork = true)
  vm-aarch64/                 # NixOS VM (DWM + UTM on Apple Silicon)
hostclass/
  darwin-workstation.nix      # macOS-specific home config (aerospace, karabiner)
  linux-workstation.nix       # Linux-specific home config (clipboard tools, git signing)
home/
  shared.nix                  # Cross-platform home-manager base
modules/
  darwin/
    workstation-base.nix      # Shared macOS base (Touch ID sudo, launchd GC, Spotlight app copy)
    homebrew.nix              # ~30 GUI casks, auto-removes unlisted apps on activation
    defaults.nix              # macOS system preferences
  home/
    options.nix               # Custom Nix options (my.user.*, my.dotfilesPath, my.sops.keyFile)
    lib.nix                   # mkLink helper for symlink declarations
    packages-core.nix         # ~80 CLI tools (all platforms)
    packages-dev.nix          # Dev toolchains + fonts (workstations only)
    shell.nix                 # zsh symlinks + home-manager-managed direnv
    git.nix                   # .gitconfig + .gitignore_global symlinks
    editor.nix                # Neovim config symlink
    terminal.nix              # Ghostty, WezTerm, tmux, SSH config + authorized keys
    secrets.nix               # sops-nix config + secret declarations
    secrets-darwin.nix        # macOS-only launchd reload activation
configs/
  aerospace/                  # Tiling window manager (macOS)
  claude/                     # Claude Code settings + bundled agents
  ghostty/                    # Terminal emulator
  git/                        # .gitconfig, .gitignore_global
  karabiner/                  # Keyboard remapping (macOS)
  nvim/                       # Neovim config (lazy.nvim)
  ssh/                        # SSH client config
  system/                     # .inputrc, .actrc, .ideavimrc, tmux-cht lists
  tmux/                       # tmux.conf + plugins (git submodules)
  wezterm/                    # Backup terminal emulator
  zsh/                        # .zshrc + modular zsh libraries
bin/                          # Personal scripts + platform binaries
.github/workflows/
  check.yml                   # CI: nix flake check + fmt on push
```

## Design Decisions

- **Mutable symlinks**: `mkOutOfStoreSymlink` points symlinks at the git working tree, not the Nix store. Edit a config, see the change immediately. Same workflow as GNU Stow.
- **CLI from Nix, GUI from Homebrew**: Nix handles all command-line tools cross-platform. macOS GUI apps stay as Homebrew casks because `.app` bundles don't work well from the Nix store.
- **Host classes**: `lib/mkHost.nix` defines `darwin-workstation` and `linux-workstation` classes that compose module sets. Adding a new host is one `mkDarwinHost` or `mkNixosHost` call plus a thin hardware config.
- **Flake inputs for custom tools**: [`chevron`](https://github.com/shiprock/chevron) (powerline segments) lives in its own repo and is consumed as a flake input, built via Crane.
- **Declarative Homebrew cleanup**: `cleanup = "uninstall"` removes any cask not listed in the config. (`"zap"` is avoided — it breaks Docker Desktop receipts.)
- **Pre-commit hooks**: lefthook enforces nix-fmt formatting, statix linting, shellcheck, and conventional commit messages on every commit.

## NixOS VM (UTM on Apple Silicon)

A full NixOS dev environment running DWM, inside [UTM](https://mac.getutm.app) on your M-series Mac. It runs on UTM's Apple Virtualization backend, not QEMU.

### Setup

1. Download the NixOS aarch64 minimal ISO from [nixos.org](https://nixos.org/download)
2. Create a new VM in UTM: **Virtualize**, **Linux**, tick **Use Apple Virtualization**, boot from the ISO (4GB+ RAM, 50GB+ disk recommended), and pick `~/src` as the shared directory
3. In the VM's settings, under **Virtualization**, make sure **Enable Clipboard Sharing** is ticked
4. Boot the ISO and install a minimal NixOS (partition disk, `nixos-install`, reboot)
5. Clone and apply:

```bash
sudo install -d -o "$USER" -g "$(id -gn)" /nix-config
git clone --recurse-submodules https://github.com/mmichie/dotfiles /nix-config
cd /nix-config
sudo nixos-rebuild switch --flake .#vm-aarch64
sudo chown -R mim /nix-config
# Reboot — DWM + full dev environment ready
```

### Daily use

Run `just switch` from `/nix-config` for changes made in the VM. To apply changes from your Mac without SSHing in manually:

```bash
just vm-switch   # syncs tracked files to /nix-config on the VM and rebuilds
```

The VM announces itself as `vm-aarch64.local`, which is what the `vm` SSH alias points at. A newly installed VM has new host keys, and `ssh vm` refuses it until they are pinned: replace the `vm-aarch64.local` lines in `configs/ssh/known_hosts.pinned` with the output of `ssh-keyscan -t ed25519,rsa vm-aarch64.local`.

What UTM provides to the guest:

- **Shared directory**: every directory shared with the VM appears under `/mnt/utm`. `~/src` links to `/mnt/utm/src`; the VM configuration lives separately at `/nix-config`.
- **Clipboard**: shared with macOS in both directions.
- **Display**: the guest follows the size of the UTM window, full screen included (**Dynamic Resolution**, on by default).
- **Keyboard**: Command is DWM's `Mod`. AeroSpace binds the same `cmd-*` chords and would take them first, so its config drops to an empty binding mode while a VM window has focus. Shortcuts macOS itself owns (Command+Tab, Command+H and the like) are separate: UTM's **Capture input automatically when entering full screen** setting is the switch for sending those to the guest.

### DWM keybindings

| Key | Action |
|-----|--------|
| `Mod+Shift+Enter` | Open terminal (st) |
| `Mod+p` | dmenu launcher |
| `Mod+j/k` | Focus next/prev window |
| `Mod+Shift+c` | Close window |
| `Mod+Shift+q` | Quit DWM |
| `Mod+Ctrl+Shift+q` | Restart DWM in place, keeping the windows (also `kill -HUP`) |
| `Mod+1-9` | Switch tag |
| `Mod+t/f/m` | Tiled/floating/monocle layout |

`Mod` is `Super` (the Command key on a Mac keyboard, which UTM passes through as Super).

## See Also

[mitchellh/nixos-config](https://github.com/mitchellh/nixos-config) was the original inspiration for this Nix rewrite. [patsoffice/dotfiles](https://github.com/patsoffice/dotfiles) grew out of this repo and has been a mutual source of ideas — both configs have evolved together.

Other dotfiles worth reading:

- https://github.com/ThePrimeagen/.dotfiles
- https://github.com/xero/dotfiles
- https://github.com/r00k
- https://github.com/tpope/tpope
- https://github.com/benbernard/HomeDir
- https://github.com/ninrod/dotfiles
- https://github.com/aaronbieber/dotfiles
- https://github.com/sectioneight/dotfiles
