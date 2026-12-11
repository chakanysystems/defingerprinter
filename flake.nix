{
  description = "Chakany Systems defingerprinter: offline Rampart C ABI redaction";

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.xz";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    cargo2nix = {
      url = "github:cargo2nix/cargo2nix/release-0.12";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.follows = "rust-overlay";
    };
  };

  nixConfig = {
    extra-substituters = [
      "https://chakanysystems.cachix.org"
      "https://ci.chakany.systems/projects/defingerprinter/nix-cache/"
    ];
    extra-trusted-public-keys = [
      "chakanysystems.cachix.org-1:CrOLPTDUiqSl0smxWe7ppgK8S4d4VGg47mVzEkrclko="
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
            overlays = [
              inputs.rust-overlay.overlays.default
              inputs.cargo2nix.overlays.default
            ];
          };
          rustVersion = "1.100.1";
          rustToolchain = pkgs.rust-bin.stable.${rustVersion}.default.override {
            extensions = [
              "clippy"
              "rustfmt"
              "rust-src"
            ];
          };
            rustSrc = ./.;
            rustPkgs = pkgs.rustBuilder.makePackageSet {
              inherit rustToolchain;
              packageFun = import ./Cargo.nix;
              # Cargo.nix hashes Cargo.lock during evaluation. Use the flake source path directly.
              workspaceSrc = rustSrc;
            };
          cargoVendorDir = pkgs.rustPlatform.importCargoLock {
            lockFile = ./Cargo.lock;
          };
        in
        {
          _module.args = {
            inherit
              pkgs
              rustVersion
              rustToolchain
                rustSrc
              rustPkgs
              cargoVendorDir
              ;
          };
          formatter = pkgs.nixfmt;
        };
    };
}
