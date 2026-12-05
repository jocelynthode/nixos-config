{ pkgs, ... }:
{
  # hadolint's dependencies reject the GHC 9.12 boot libraries they build against:
  # spdx 1.1.0.1 excludes Cabal-syntax 3.14, language-docker 16.0.0 excludes time 1.14.
  # nixpkgs jailbreaks both since 95dedeaeb1/5e68fa497a (2026-12-01); drop this overlay
  # once the nixpkgs input moves past that.
  # https://github.com/phadej/spdx/issues/64
  # https://github.com/hadolint/language-docker/issues/121
  nixpkgs.overlays = [
    (_final: prev: {
      haskellPackages = prev.haskellPackages.extend (
        _: hsuper: {
          spdx = prev.haskell.lib.doJailbreak hsuper.spdx;
          language-docker = prev.haskell.lib.doJailbreak hsuper.language-docker;
        }
      );
    })
  ];
  programs.nixvim.extraPackages = with pkgs; [
    gitlint
    hadolint
  ];

  programs.nixvim.plugins.lint = {
    enable = true;
    autoCmd = {
      event = [
        "BufWritePost"
        "BufReadPost"
        "InsertLeave"
      ];
      callback.__raw = ''
        function()
          require("lint").try_lint()
        end
      '';
    };
    lintersByFt = {
      dockerfile = [ "hadolint" ];
      gitcommit = [ "gitlint" ];
    };
  };
}
