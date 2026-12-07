{
  description = "流光 Liuguang — Zero-copy Wayland live wallpaper daemon & ZUI/Vulkan control panel";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    zui = {
      url = "path:../zui";
      flake = false;
    };
  };

  outputs =
    { self, nixpkgs, zui }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
      version = "0.4.0";
    in
    {
      overlays.default = final: _prev: {
        liuguang = final.callPackage ./nix/liuguang.nix { inherit version; };
        liuguang-gui = final.callPackage ./nix/liuguang-gui.nix {
          inherit version;
          zuiSrc = zui;
        };
      };

      packages = forAllSystems (
        pkgs:
        let
          p = self.overlays.default pkgs pkgs;
        in
        {
          inherit (p) liuguang liuguang-gui;
          default = p.liuguang;
        }
      );

      nixosModules.default = import ./nix/module.nix self;

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          inputsFrom = [
            self.packages.${pkgs.stdenv.hostPlatform.system}.liuguang
            self.packages.${pkgs.stdenv.hostPlatform.system}.liuguang-gui
          ];
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
