{
  lib,
  pkgs,
  config,
  mkLink,
  ...
}:
{
  xdg.configFile = {
    "ghostty".source = mkLink "ghostty";
    "tmux".source = mkLink "tmux";
  };

  home = {
    file = {
      ".wezterm.lua".source = mkLink "wezterm/.wezterm.lua";
    };

    activation = {
      # The tmux config sources vendored plugins (dwm.tmux, tpm, tmux-resurrect,
      # tmux-yank, tmux-thumbs) from configs/tmux/plugins/, which are git
      # submodules. A plain `git clone` of this repo leaves them uninitialized,
      # so tmux's source-file silently fails: the dwm master/stack bindings and
      # pane-exited hook never load (and the tmux suite's dwm assertions fail on
      # a freshly cloned host). Initialize them on every switch — idempotent, a
      # no-op once present and fetching only when a submodule is missing — so a
      # fresh machine gets a working tmux without anyone having to remember
      # `git clone --recurse-submodules`.
      tmuxPluginSubmodules = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        root="${config.my.dotfilesRoot}"
        if ${pkgs.git}/bin/git -C "$root" rev-parse --git-dir > /dev/null 2>&1; then
          ${pkgs.git}/bin/git -C "$root" submodule update --init \
            || echo "warning: could not initialize tmux plugin submodules in $root (offline?)" >&2
        fi
      '';
    };
  };
}
