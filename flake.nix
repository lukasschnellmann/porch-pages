{
  description = "porch-pages: publish static sites to a homelab over SSH";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = {
    self,
    nixpkgs,
  }: let
    systems = ["x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin"];
    forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
  in {
    formatter = forAllSystems (pkgs:
      pkgs.writeShellApplication {
        name = "fmt";
        runtimeInputs = with pkgs; [alejandra shfmt];
        text = ''
          alejandra --quiet .
          shfmt --write .
        '';
      });

    checks = forAllSystems (pkgs: {
      lint =
        pkgs.runCommand "pages-lint" {
          nativeBuildInputs = with pkgs; [alejandra shellcheck shfmt];
        } ''
          cd ${self}
          alejandra --check --quiet .
          shfmt --diff .
          mapfile -t scripts < <(shfmt --find .)
          if ((''${#scripts[@]})); then
            shellcheck "''${scripts[@]}"
          fi
          touch $out
        '';

      tests =
        pkgs.runCommand "pages-tests" {
          nativeBuildInputs = with pkgs; [
            (bats.withLibraries (p: [p.bats-assert p.bats-support]))
            coreutils
            findutils
            gnugrep
            jq
            rrsync
            python3
            gnutar
            rsync
            util-linux
          ];
        } ''
          bats ${self}/tests
          touch $out
        '';
    });

    devShells = forAllSystems (pkgs: {
      default = pkgs.mkShell {
        packages = with pkgs; [
          (bats.withLibraries (p: [p.bats-assert p.bats-support]))
          alejandra
          jq
          python3
          gnutar
          rrsync
          rsync
          shellcheck
          shfmt
        ];
      };
    });
  };
}
