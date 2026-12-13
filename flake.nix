{
  description = "Chakany Systems defingerprinter: offline Rampart C ABI redaction";

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.xz";
    crane.url = "github:ipetkov/crane";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
  };

  nixConfig = {
    extra-substituters = [
      "https://ci.chakany.systems/projects/defingerprinter/nix-cache/"
    ];
    extra-trusted-public-keys = [
      "ci.chakany.systems-1:ddcAi38+Jg66LGr9n74yz4Qb5iBTRdBxMWk6exKKJyc="
    ];
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];

      imports = [
        ./nix/model.nix
        ./nix/rust.nix
        ./nix/docs.nix
      ];

      flake.githubActions.matrix = import ./nix/ci-matrix.nix {
        lib = inputs.nixpkgs.lib;
        outputs = inputs.self;
      };

      perSystem =
        { system, ... }:
        let
          pkgs = import inputs.nixpkgs {
            inherit system;
          };
          inherit (pkgs) lib;
          rustVersion = pkgs.rustc.version;
          rustLibSrc = pkgs.runCommand "rust-src-${rustVersion}" { } ''
            mkdir -p "$out/lib/rustlib/src/rust"
            ln -s "${pkgs.rustPlatform.rustLibSrc}" "$out/lib/rustlib/src/rust/library"
          '';
          rustToolchain = pkgs.symlinkJoin {
            name = "rust-toolchain-${rustVersion}";
            version = rustVersion;
            paths = [
              pkgs.rustc
              pkgs.cargo
              pkgs.clippy
              pkgs.rustfmt
              rustLibSrc
            ];
          };
          rustSrc = ./.;
          craneLib = inputs.crane.mkLib pkgs;
          cargoFiles = lib.fileset.unions [
            ./Cargo.toml
            ./Cargo.lock
            ./src
            ./tests
            ./examples
            ./LICENSE
            ./ATTRIBUTION.md
            ./licenses
          ];
          cargoSrc = lib.fileset.toSource {
            root = ./.;
            fileset = cargoFiles;
          };
          cargoCommonArgs = {
            src = cargoSrc;
            strictDeps = true;
            cargoExtraArgs = "--locked --offline";
            cargoVendorDir = craneLib.vendorCargoDeps { src = cargoSrc; };
          };
          cargoArtifacts = craneLib.buildDepsOnly cargoCommonArgs;
        in
        {
          _module.args = {
            inherit
              pkgs
              rustVersion
              rustToolchain
              rustSrc
              craneLib
              cargoArtifacts
              cargoCommonArgs
              ;
          };
          formatter = pkgs.nixfmt;
        };
    };
}
