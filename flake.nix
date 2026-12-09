{
  description = "porch-pages: publish static sites to a homelab over SSH";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = {
    self,
    nixpkgs,
  }: let
    inherit (nixpkgs) lib;
    systems = ["x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin"];
    forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    version = (lib.importTOML ./Cargo.toml).package.version;

    mkPagesServer = pkgs: {
      people,
      names,
      protected,
      previews,
      domain,
      sites,
      internalPreviews,
      internalDomain,
      reserved,
    }:
      pkgs.writeShellApplication {
        name = "pages-server";
        runtimeInputs = with pkgs; [coreutils findutils gnugrep util-linux];
        text =
          ''
            people=${lib.escapeShellArg people}
            names=${lib.escapeShellArg names}
            protected=${lib.escapeShellArg protected}
            previews=${lib.escapeShellArg previews}
            pages_files=${pkgs.writers.writePython3 "pages-files" {flakeIgnore = ["E501"];} (builtins.readFile ./server/pages-files.py)}
            domain=${lib.escapeShellArg domain}
            sites=${lib.escapeShellArg sites}
            internal_previews=${lib.escapeShellArg internalPreviews}
            internal_domain=${lib.escapeShellArg internalDomain}
            reserved=${lib.escapeShellArg reserved}
          ''
          + builtins.readFile ./server/pages-server.sh;
      };

    mkPagesWeb = pkgs: let
      script = pkgs.writers.writePython3 "pages-web.py" {flakeIgnore = ["E501"];} (builtins.readFile ./server/pages-web.py);
    in
      pkgs.writeShellApplication {
        name = "pages-web";
        text = ''
          export PAGES_LOCALES=${./server/locales}
          exec ${script} "$@"
        '';
      };

    mkPagesSite = pkgs: settings:
      pkgs.runCommand "pages-site" {} ''
        ${mkPagesWeb pkgs}/bin/pages-web site ${./server/site.html} ${pkgs.writeText "pages-site.json" (builtins.toJSON ({inherit version;} // settings))} $out
      '';

    keyPattern = lib.removeSuffix "\n" (builtins.readFile ./server/key.regex);

    mkPagesSetup = pkgs: {
      zfs,
      dir,
      people,
      dataset,
      names,
      protected,
      previews,
      users,
      taken,
      defaultQuota,
      adopt,
      adoptTo,
    }:
      pkgs.writeShellApplication {
        name = "pages-setup";
        excludeShellChecks = ["SC2016"];
        runtimeInputs = [zfs pkgs.coreutils pkgs.getent pkgs.jq pkgs.shadow];
        text =
          ''
            dir=${lib.escapeShellArg dir}
            people=${lib.escapeShellArg people}
            dataset=${lib.escapeShellArg dataset}
            names=${lib.escapeShellArg names}
            protected=${lib.escapeShellArg protected}
            previews=${lib.escapeShellArg previews}
            users=${lib.escapeShellArg users}
            taken=${lib.escapeShellArg taken}
            default_quota=${toString defaultQuota}
            shell=${pkgs.bash}/bin/bash
            adopt=(${lib.escapeShellArgs adopt})
            adopt_to=${lib.escapeShellArg adoptTo}
          ''
          + builtins.readFile ./server/pages-setup.sh;
      };

    mkPagesAdmin = pkgs: {
      users,
      requests,
    }:
      pkgs.writeShellApplication {
        name = "pages-admin";
        excludeShellChecks = ["SC2016"];
        runtimeInputs = with pkgs; [coreutils jq util-linux];
        text =
          ''
            users=${lib.escapeShellArg users}
            requests=${lib.escapeShellArg requests}
            key_regex=${lib.escapeShellArg keyPattern}
          ''
          + builtins.readFile ./server/pages-admin.sh;
      };

    mkPagesKeys = pkgs: {
      users,
      server,
      defaultQuota,
      defaultMaxFile,
      internalFrom,
    }:
      pkgs.writeShellApplication {
        name = "pages-keys";
        excludeShellChecks = ["SC2016"];
        runtimeInputs = [pkgs.jq];
        text =
          ''
            users=${lib.escapeShellArg users}
            server=${lib.escapeShellArg server}
            key_regex=${lib.escapeShellArg keyPattern}
            default_quota=${toString defaultQuota}
            default_max_file=${toString defaultMaxFile}
            internal_from=${lib.escapeShellArg internalFrom}
          ''
          + builtins.readFile ./server/pages-keys.sh;
      };

    testInputs = pkgs:
      with pkgs; [
        (bats.withLibraries (p: [p.bats-assert p.bats-support]))
        coreutils
        findutils
        gawk
        gnugrep
        gnutar
        jq
        python3
        curl
        util-linux
      ];
  in {
    lib = {
      inherit mkPagesServer mkPagesWeb mkPagesSite mkPagesSetup mkPagesAdmin mkPagesKeys keyPattern;
    };

    packages = forAllSystems (pkgs: {
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.pages;
      pages = pkgs.rustPlatform.buildRustPackage {
        pname = "pages";
        inherit version;
        src = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [./Cargo.toml ./Cargo.lock ./src ./completions];
        };
        cargoLock.lockFile = ./Cargo.lock;
        nativeBuildInputs = [pkgs.makeWrapper];
        postInstall = ''
          install -Dm644 completions/pages.fish $out/share/fish/vendor_completions.d/pages.fish
          wrapProgram $out/bin/pages --suffix PATH : ${lib.makeBinPath [pkgs.openssh]}
        '';
        meta = {
          description = "Publish static sites to a homelab over SSH";
          license = lib.licenses.mit;
          mainProgram = "pages";
        };
      };
    });

    formatter = forAllSystems (pkgs:
      pkgs.writeShellApplication {
        name = "fmt";
        runtimeInputs = with pkgs; [alejandra rustfmt shfmt];
        text = ''
          alejandra --quiet .
          shfmt --write .
          rustfmt --edition 2024 src/*.rs
        '';
      });

    checks = forAllSystems (pkgs:
      {
        lint =
          pkgs.runCommand "pages-lint" {
            nativeBuildInputs = with pkgs; [alejandra rustfmt shellcheck shfmt];
          } ''
            cd ${self}
            alejandra --check --quiet .
            shfmt --diff .
            mapfile -t scripts < <(shfmt --find .)
            shellcheck "''${scripts[@]}"
            rustfmt --check --edition 2024 src/*.rs
            touch $out
          '';

        package = pkgs.runCommand "pages-package" {} ''
          ${self.packages.${pkgs.stdenv.hostPlatform.system}.pages}/bin/pages --version | grep -qx "pages ${version}"
          test -f ${self.packages.${pkgs.stdenv.hostPlatform.system}.pages}/share/fish/vendor_completions.d/pages.fish
          touch $out
        '';
      }
      // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        server = mkPagesServer pkgs {
          people = "/srv/pages/people";
          names = "/srv/pages/names";
          protected = "/srv/pages/protected";
          previews = "/srv/previews/public";
          domain = "pages.example.com";
          sites = "/srv/sites";
          internalPreviews = "/srv/previews/internal";
          internalDomain = "home.example.com";
          reserved = "/etc/homelab/reserved-sites";
        };

        admin = mkPagesAdmin pkgs {
          users = "/var/lib/pages/users.json";
          requests = "/var/lib/pages-requests";
        };

        keys = mkPagesKeys pkgs {
          users = "/var/lib/pages/users.json";
          server = "/run/current-system/sw/bin/pages-server";
          defaultQuota = 100;
          defaultMaxFile = 20;
          internalFrom = "192.168.0.0/16";
        };

        setup = mkPagesSetup pkgs {
          inherit (pkgs) zfs;
          dir = "/srv/pages";
          people = "/srv/pages/people";
          dataset = "tank/pages";
          names = "/srv/pages/names";
          protected = "/srv/pages/protected";
          previews = "/srv/previews/public";
          users = "/var/lib/pages/users.json";
          taken = "/var/lib/pages/taken";
          defaultQuota = 100;
          adopt = [];
          adoptTo = "";
        };

        site = mkPagesSite pkgs {
          domain = "pages.example.com";
          port = 2222;
          fingerprint = "SHA256:test";
          quota = 100;
          maxFile = 20;
          language = "de";
        };

        tests = pkgs.runCommand "pages-tests" {nativeBuildInputs = testInputs pkgs;} ''
          PAGES_CLIENT=${self.packages.${pkgs.stdenv.hostPlatform.system}.pages}/bin/pages bats ${self}/tests
          touch $out
        '';
      });

    devShells = forAllSystems (pkgs: {
      default = pkgs.mkShell {
        packages = testInputs pkgs ++ (with pkgs; [alejandra cargo clippy rustc rustfmt shellcheck shfmt]);
      };
    });
  };
}
