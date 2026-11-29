{
  description = "mim's dotfiles — nix-darwin + home-manager";

  # Include vendored submodules (tmux plugins) in the flake source so
  # checks.* can exercise the real tmux config, tpm included.
  inputs.self.submodules = true;

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    nix-darwin = {
      url = "github:LnL7/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    chevron = {
      # Track master: chevron's single trunk since September 2026, when
      # unstable was reconciled into it and retired. Pin to a tag
      # (github:shiprock/chevron/v0.6.0) on machines that need a known
      # quiet build.
      url = "github:shiprock/chevron/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nix-darwin,
      home-manager,
      chevron,
      sops-nix,
      ...
    }:
    let
      mkHost = import ./lib/mkHost.nix {
        inherit
          nixpkgs
          nix-darwin
          home-manager
          chevron
          sops-nix
          ;
      };
      inherit (mkHost) mkDarwinHost mkNixosHost mkHomeConfig;

      systems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      # Apply the custom-packages overlay here too, so a fixup added there
      # reaches every flake output (devShells, packages, checks), not just the
      # hosts.
      forAllSystems =
        f:
        nixpkgs.lib.genAttrs systems (
          system:
          f (
            import nixpkgs {
              inherit system;
              overlays = [ (import ./overlays) ];
            }
          )
        );
    in
    {
      # ── macOS (nix-darwin with embedded home-manager) ──────────────
      darwinConfigurations = {
        "mims-mbp" = mkDarwinHost { hostname = "mims-mbp"; };

        "mim-moab" = mkDarwinHost {
          hostname = "mim-moab";
          extraHomeModules = [
            { my.isWork = true; }
            ./hosts/mim-moab/home.nix
          ];
        };

        "tensor9-mbp" = mkDarwinHost {
          hostname = "tensor9-mbp";
          extraHomeModules = [ { my.isWork = true; } ];
        };
      };

      # ── NixOS VM (UTM on Apple Silicon) ───────────────────────────
      nixosConfigurations."vm-aarch64" = mkNixosHost {
        hostname = "vm-aarch64";
        system = "aarch64-linux";
        extraHomeModules = [
          { my.dotfilesRoot = "/nix-config"; }
          ./hosts/vm-aarch64/home.nix
        ];
      };

      # ── Linux (standalone home-manager) ───────────────────────────
      homeConfigurations."mim@linux" = mkHomeConfig {
        system = "x86_64-linux";
      };

      # ── Packages ──────────────────────────────────────────────────
      # Surface the repo's custom packages as first-class flake outputs
      # (`nix build .#recs`, `nix run .#obliviate`). They are also injected
      # into every host via the custom-packages overlay below; these are the
      # same derivations, just reachable directly.
      packages = forAllSystems (pkgs: {
        recs = pkgs.callPackage ./pkgs/recs { };
        obliviate = pkgs.callPackage ./pkgs/obliviate { };
        # statix, surfaced so lefthook's pre-commit hook can run
        # `nix run .#statix` — pinning the linter to the repo's nixpkgs instead
        # of the floating registry that `nixpkgs#statix` would resolve.
        inherit (pkgs) statix;
      });

      # ── Overlays ──────────────────────────────────────────────────
      # The custom-packages overlay (recs, obliviate, gremlins, nordwand-mono
      # and the Linux codeql fix) that every host applies, re-exported so other
      # flakes can pull it in via `inputs.dotfiles.overlays.default`.
      overlays.default = import ./overlays;

      # ── Formatter ─────────────────────────────────────────────────
      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);

      # ── Checks ────────────────────────────────────────────────────
      # Hermetic config test suite (tests/run.zsh) — zsh modules + tmux
      # config on isolated server sockets. Same suite as `just test`, the
      # lefthook pre-commit hook, and the CI job.
      checks = forAllSystems (pkgs: {
        zsh-config =
          pkgs.runCommand "zsh-config-tests"
            {
              nativeBuildInputs = [
                pkgs.zsh
                pkgs.tmux
                # Tiers of the suite gate themselves on a tool being present
                # and skip otherwise, so anything missing here is a test that
                # only ever runs on a workstation: python3 drives the sops
                # envelope/recipient/nonce pass, and the rest feed real
                # `tool init zsh` output through the cache layer (atuin's
                # format-parity tripwire, the gum banner probes, the eza
                # flag-translation dispatch). Present here, `nix flake check`
                # after `just update` is a gate on the new inputs.
                pkgs.python3
                pkgs.atuin
                pkgs.fzf
                pkgs.zoxide
                pkgs.direnv
                pkgs.vivid
                pkgs.gum
                pkgs.eza
                # bat arms the `cat` alias in 30-aliases.zsh, which the
                # clipboard alias-expansion regression exists to exercise.
                pkgs.bat
                # git and ssh-keygen drive test_git.zsh: the config must parse
                # under the deployed git, no alias may shadow a builtin, and ssh
                # signing must round-trip. git also un-skips the sops gate test.
                pkgs.git
                pkgs.openssh
              ];
            }
            ''
              cd ${self}
              # nixpkgs zsh compiles its global rc dir into the store, and
              # that zshenv is ALWAYS sourced (--no-globalrcs only skips
              # zprofile/zshrc/zlogin). On non-NixOS it chains to the HOST's
              # /etc/zshenv — visible in the relaxed darwin sandbox — whose
              # set-environment replaces PATH with the system profile
              # template, silently swapping pinned store inputs for host
              # tools. Both set-environment scripts honor a guard:
              export __NIX_DARWIN_SET_ENVIRONMENT_DONE=1
              export __NIXOS_SET_ENVIRONMENT_DONE=1
              zsh --no-globalrcs tests/run.zsh
              touch $out
            '';

        # The colours `just palette` writes into rofi's, eww's and dunst's
        # configs have to match their source, hosts/vm-aarch64/palette.nix.
        palette =
          let
            palette = import ./hosts/vm-aarch64/palette.nix;
            same =
              name: text: committed:
              "diff -u ${committed} ${pkgs.writeText name text}";
          in
          pkgs.runCommand "palette-files" { } ''
            ${same "palette.rasi" palette.rasi ./configs/rofi/palette.rasi}
            ${same "_palette.scss" palette.scss ./configs/eww/_palette.scss}
            ${same "50-palette.conf" palette.dunst ./configs/dunst/dunstrc.d/50-palette.conf}
            touch $out
          '';
      });

      # ── Dev shell ─────────────────────────────────────────────────
      # Matches the tools invoked by lefthook.yml so `nix develop` gives
      # contributors (and CI) the same environment the pre-commit hooks use.
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShellNoCC {
          packages = [
            pkgs.nixfmt-tree
            pkgs.statix
            pkgs.shellcheck
            pkgs.shfmt
            pkgs.gitleaks
            pkgs.lefthook
            pkgs.just
            pkgs.gh
            pkgs.zsh
            pkgs.tmux
            pkgs.neovim # tests/test_nvim.zsh parse tier in CI
            # Tool-gated test tiers (integrations cache, banner, secrets):
            # without these, the non-sandbox CI job silently skips them.
            pkgs.python3
            pkgs.atuin
            pkgs.fzf
            pkgs.zoxide
            pkgs.direnv
            pkgs.vivid
            pkgs.gum
            pkgs.eza
            pkgs.bat # arms the cat alias for the clipboard regression
          ];
        };
      });
    };
}
