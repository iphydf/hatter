# `nix-shell --run 'cabal test'` builds and tests the terminal backend.
let
  pkgs = import ../nix/pkgs.nix { };
  hpkgs = import ../nix/hpkgs.nix { inherit pkgs; };
in
hpkgs.shellFor {
  packages = ps: [ ps.hatter-terminal ];
  nativeBuildInputs = [ pkgs.cabal-install ];
}
