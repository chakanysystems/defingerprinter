{ ... }:
{
  perSystem =
    {
      config,
      pkgs,
      rustVersion,
      rustToolchain,
      cargoVendorDir,
      ...
    }:
    let
      inherit (pkgs)
        lib
        stdenv
        jq
        runCommand
        ;
      model = config.packages.model;
      cargoToml = lib.importTOML ../Cargo.toml;
      version = cargoToml.package.version;

      rustSrc = lib.fileset.toSource {
        root = ../.;
        fileset = lib.fileset.unions [
          ../Cargo.toml
          ../Cargo.lock
          ../src
          ../tests
          ../examples
        ];
      };

      packageSrc = lib.fileset.toSource {
        root = ../.;
        fileset = lib.fileset.unions [
          ../Cargo.toml
          ../Cargo.lock
          ../src
          ../include
          ../defingerprinter.asd
          ../lisp
          ../tests/cffi.lisp
          ../LICENSE
          ../ATTRIBUTION.md
          ../licenses
          ../scripts/collect-rust-licenses.sh
        ];
      };

      rustPkgs = pkgs.rustBuilder.makePackageSet {
        inherit rustVersion;
        rustChannel = "stable";
        extraRustComponents = [
          "clippy"
          "rustfmt"
        ];
        packageFun = import ../Cargo.nix;
        workspaceSrc = rustSrc;
        packageOverrides =
          pkgs:
          pkgs.rustBuilder.overrides.all
          ++ [
            (pkgs.rustBuilder.rustLib.makeOverride {
              name = "defingerprinter";
              overrideAttrs = drv: {
                # Compile-time trusted default, not a process-environment override.
                DEFINGERPRINTER_MODEL_DIR = "${model}";
              };
            })
          ];
      };

      crate = rustPkgs.workspace.defingerprinter { };
      sharedExt = stdenv.hostPlatform.extensions.sharedLibrary;

      defingerprinter = stdenv.mkDerivation {
        pname = "defingerprinter";
        inherit version;
        src = packageSrc;
        strictDeps = true;
        cargoDeps = cargoVendorDir;
        nativeBuildInputs = [
          rustToolchain
          pkgs.rustPlatform.cargoSetupHook
          jq
        ];
        outputs = [
          "out"
          "bin"
          "lib"
          "dev"
        ];
        dontConfigure = true;
        dontBuild = true;

        installPhase = ''
          runHook preInstall

          install -Dm755 "${crate.bin}/bin/defingerprinter" "$bin/bin/defingerprinter"

          shared="libdefingerprinter${sharedExt}"
          if [ -f "${crate.out}/lib/$shared" ]; then
            install -Dm755 "${crate.out}/lib/$shared" "$lib/lib/$shared"
          elif [ -f "${crate.bin}/lib/$shared" ]; then
            install -Dm755 "${crate.bin}/lib/$shared" "$lib/lib/$shared"
          else
            echo "missing $shared in cargo2nix crate outputs" >&2
            exit 1
          fi
        ''
        + lib.optionalString stdenv.hostPlatform.isDarwin ''
          install_name_tool -id "$lib/lib/libdefingerprinter.dylib" "$lib/lib/libdefingerprinter.dylib"
        ''
        + ''
          mkdir -p "$dev/include" "$out/share/licenses/defingerprinter"
          cp -R include/. "$dev/include/"
          cp ATTRIBUTION.md "$out/share/licenses/defingerprinter/"
          cp LICENSE "$out/share/licenses/defingerprinter/"
          cp -R licenses/. "$out/share/licenses/defingerprinter/"
          HOME="$TMPDIR" sh scripts/collect-rust-licenses.sh "$out/share/licenses/defingerprinter"

          bindingDir="$dev/share/common-lisp/source/defingerprinter"
          mkdir -p "$bindingDir/tests"
          cp defingerprinter.asd "$bindingDir/"
          cp LICENSE "$bindingDir/"
          cp -R lisp "$bindingDir/"
          cp tests/cffi.lisp "$bindingDir/tests/"

          runHook postInstall
        '';

        passthru = { inherit model crate; };
        meta = {
          description = "Offline Rampart redaction library with a versioned C ABI";
          mainProgram = "defingerprinter";
          license = [
            lib.licenses.mit
            lib.licenses.cc-by-40
          ];
          platforms = [
            "aarch64-darwin"
            "aarch64-linux"
            "x86_64-linux"
          ];
        };
      };

      sbcl = pkgs.sbcl.withPackages (p: [
        p.cffi
        p.babel
        p.bordeaux-threads
      ]);
    in
    {
      packages = {
        inherit defingerprinter;
        default = defingerprinter;
      };

      checks = {
        cargo-test = stdenv.mkDerivation {
          pname = "defingerprinter-test";
          inherit version;
          src = rustSrc;
          strictDeps = true;
          cargoDeps = cargoVendorDir;
          nativeBuildInputs = [
            rustToolchain
            pkgs.rustPlatform.cargoSetupHook
          ];
          dontConfigure = true;
          buildPhase = ''
            runHook preBuild
            HOME="$TMPDIR" cargo test --locked --offline
            runHook postBuild
          '';
          installPhase = ''
            touch "$out"
          '';
        };
        notices = runCommand "defingerprinter-notices-check" { nativeBuildInputs = [ jq ]; } ''
          cp -R ${../scripts} scripts
          cp -R ${../tests} tests
          sh tests/notices.sh
          touch "$out"
        '';
        clippy = stdenv.mkDerivation {
          pname = "defingerprinter-clippy";
          inherit version;
          src = rustSrc;
          strictDeps = true;
          cargoDeps = cargoVendorDir;
          nativeBuildInputs = [
            rustToolchain
            pkgs.rustPlatform.cargoSetupHook
          ];
          dontConfigure = true;
          buildPhase = ''
            runHook preBuild
            HOME="$TMPDIR" cargo clippy --locked --offline --all-targets -- -D warnings
            runHook postBuild
          '';
          installPhase = ''
            touch "$out"
          '';
        };
        rustfmt = runCommand "defingerprinter-rustfmt" { nativeBuildInputs = [ rustToolchain ]; } ''
          cd ${rustSrc}
          cargo fmt -- --check
          touch "$out"
        '';
        c-abi =
          runCommand "defingerprinter-c-abi-check"
            {
              nativeBuildInputs = [ stdenv.cc ];
            }
            ''
              $CC -std=c11 -Wall -Wextra -Werror ${../tests/c_abi.c} \
                -I${defingerprinter.dev}/include -L${defingerprinter.lib}/lib \
                -Wl,-rpath,${defingerprinter.lib}/lib -ldefingerprinter -pthread -o smoke
              ./smoke
              touch "$out"
            '';
        cffi =
          runCommand "defingerprinter-cffi-check"
            {
              nativeBuildInputs = [ sbcl ];
              DEFINGERPRINTER_LIBRARY = "${defingerprinter.lib}/lib/libdefingerprinter${sharedExt}";
            }
            ''
              export HOME="$TMPDIR/home" XDG_CACHE_HOME="$TMPDIR/cache"
              # nixpkgs lisp packages ship fasls built with an older SBCL.
              export ASDF_OUTPUT_TRANSLATIONS="/:$TMPDIR/cache/asdf"
              mkdir -p "$HOME" "$XDG_CACHE_HOME" "$TMPDIR/cache/asdf"
              sbcl --non-interactive --eval '(require :asdf)' \
                --eval '(asdf:load-asd #P"${defingerprinter.dev}/share/common-lisp/source/defingerprinter/defingerprinter.asd")' \
                --eval '(asdf:test-system "defingerprinter")' --quit
              touch "$out"
            '';
      };

      devShells.default = rustPkgs.workspaceShell {
        packages = [
          pkgs.mdbook
          jq
        ];
        env = {
          DEFINGERPRINTER_MODEL_DIR = "${model}";
        };
      };
    };
}
