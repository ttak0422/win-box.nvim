{
  description = "Isolated win-box.nvim resize demo";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs = { self, nixpkgs }:
    let
      forEachSystem = nixpkgs.lib.genAttrs [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
    in {
      apps = forEachSystem (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          demo = gui: pkgs.writeShellScriptBin "win-box-demo" ''
            # Keep both Neovim and Neovide out of the regular configuration and state.
            scratch="$(mktemp -d "''${TMPDIR:-/tmp}/win-box-demo.XXXXXXXX")"
            trap 'rm -rf -- "$scratch"' EXIT
            export XDG_CONFIG_HOME="$scratch/config"
            export XDG_DATA_HOME="$scratch/data"
            export XDG_STATE_HOME="$scratch/state"
            export XDG_CACHE_HOME="$scratch/cache"
            export XDG_CONFIG_DIRS="$XDG_CONFIG_HOME"
            export XDG_DATA_DIRS="$XDG_DATA_HOME"
            mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME"
            export NVIM_APPNAME=win-box-demo
            export WIN_BOX_DEMO_ROOT=${self}
            unset VIMINIT EXINIT MYVIMRC VIM VIMRUNTIME
            ${if gui
              then "${pkgs.neovide}/bin/neovide --no-fork --neovim-bin ${pkgs.neovim}/bin/nvim --"
              else "${pkgs.neovim}/bin/nvim"} \
              --noplugin -i NONE -u "${self}/sample/init.lua" "$@"
          '';
          app = gui: {
            type = "app";
            program = "${demo gui}/bin/win-box-demo";
          };
        in {
          default = app false;
          neovide = app true;
        });
    };
}
