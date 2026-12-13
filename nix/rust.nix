{ ... }:
{
  perSystem =
    {
      config,
      pkgs,
      rustToolchain,
      rustSrc,
      craneLib,
      cargoArtifacts,
      cargoCommonArgs,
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
      sharedExt = stdenv.hostPlatform.extensions.sharedLibrary;

      packageSrc = lib.fileset.toSource {
        root = ../.;
        fileset = lib.fileset.unions [
          ../Cargo.toml
          ../Cargo.lock
          ../src
          ../tests
          ../examples
          ../include
          ../defingerprinter.asd
          ../lisp
          ../LICENSE
          ../ATTRIBUTION.md
          ../licenses
          ../scripts/collect-rust-licenses.sh
        ];
      };

      defingerprinterArgs = cargoCommonArgs // {
        inherit cargoArtifacts;
        src = packageSrc;
        nativeBuildInputs = [ jq ];

        # Compile-time trusted default, not a process-environment override.
        DEFINGERPRINTER_MODEL_DIR = "${model}";

        outputs = [
          "out"
          "bin"
          "lib"
          "dev"
        ];
        doCheck = true;
        postCheck = "sh tests/notices.sh";
        postInstall = ''
          mkdir -p "$out/include" "$out/share/licenses/defingerprinter"
          cp -R include/. "$out/include/"
          cp ATTRIBUTION.md "$out/share/licenses/defingerprinter/"
          cp LICENSE "$out/share/licenses/defingerprinter/"
          cp -R licenses/. "$out/share/licenses/defingerprinter/"
          sh scripts/collect-rust-licenses.sh "$out/share/licenses/defingerprinter"

          bindingDir="$out/share/common-lisp/source/defingerprinter"
          mkdir -p "$bindingDir/tests"
          cp defingerprinter.asd "$bindingDir/"
          cp LICENSE "$bindingDir/"
          cp -R lisp "$bindingDir/"
          cp tests/cffi.lisp "$bindingDir/tests/"

          test -f "$out/lib/libdefingerprinter${sharedExt}"
        ''
        + lib.optionalString stdenv.hostPlatform.isDarwin ''
          install_name_tool -id "$lib/lib/libdefingerprinter.dylib" "$out/lib/libdefingerprinter.dylib"
        ''
        + ''
          moveToOutput "bin" "$bin"
          moveToOutput "lib" "$lib"
          moveToOutput "include" "$dev"
          moveToOutput "share/common-lisp" "$dev"
        '';

        passthru = { inherit model; };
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

      defingerprinter = craneLib.buildPackage defingerprinterArgs;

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
        cargo-test = defingerprinter.overrideAttrs (_: {
          name = "defingerprinter-test-${version}";
          outputs = [ "out" ];
          postInstall = "";
          installPhase = ''
            runHook preInstall
            touch "$out"
            runHook postInstall
          '';
        });
        notices = runCommand "defingerprinter-notices-check" { nativeBuildInputs = [ jq ]; } ''
          cp -R ${../scripts} scripts
          cp -R ${../tests} tests
          sh tests/notices.sh
          touch "$out"
        '';
        clippy = craneLib.cargoClippy (
          cargoCommonArgs
          // {
            inherit cargoArtifacts;
            cargoClippyExtraArgs = "--all-targets -- -D warnings";
          }
        );
        rustfmt = craneLib.cargoFmt { src = cargoCommonArgs.src; };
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

      devShells.default = pkgs.mkShell {
        packages = [
          rustToolchain
          pkgs.stdenv.cc
          pkgs.mdbook
          jq
        ];
        env = {
          DEFINGERPRINTER_MODEL_DIR = "${model}";
        };
      };
    };
}
