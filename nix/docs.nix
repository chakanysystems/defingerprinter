{ ... }:
{
  perSystem =
    {
      pkgs,
      rustToolchain,
      cargoVendorDir,
      ...
    }:
    let
      inherit (pkgs)
        lib
        stdenv
        mdbook
        runCommand
        ;
      cargoToml = lib.importTOML ../Cargo.toml;

      docRustSrc = lib.fileset.toSource {
        root = ../.;
        fileset = lib.fileset.unions [
          ../Cargo.toml
          ../Cargo.lock
          ../src
          ../LICENSE
          ../ATTRIBUTION.md
          ../licenses
        ];
      };

      rustdoc = stdenv.mkDerivation {
        pname = "defingerprinter-rustdoc";
        version = cargoToml.package.version;
        src = docRustSrc;
        strictDeps = true;
        cargoDeps = cargoVendorDir;
        nativeBuildInputs = [
          rustToolchain
          pkgs.rustPlatform.cargoSetupHook
        ];
        RUSTDOCFLAGS = "-D warnings";
        dontConfigure = true;

        buildPhase = ''
          runHook preBuild
          HOME="$TMPDIR" cargo doc --offline --locked --no-deps --lib
          runHook postBuild
        '';

        doCheck = true;
        checkPhase = ''
          runHook preCheck
          HOME="$TMPDIR" cargo test --offline --locked --doc
          runHook postCheck
        '';

        installPhase = ''
          runHook preInstall
          mkdir -p "$out"
          cp -R target/doc/. "$out/"
          cp LICENSE ATTRIBUTION.md "$out/"
          cp -R licenses "$out/"
          runHook postInstall
        '';

        meta = {
          description = "Rust API documentation and checked doctests for Defingerprinter";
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

      mkBook =
        siteUrl:
        let
          source = lib.fileset.toSource {
            root = ../.;
            fileset = lib.fileset.unions [
              ../book.toml
              ../docs/book
              ../examples
            ];
          };
        in
        runCommand "defingerprinter-handbook"
          (
            {
              nativeBuildInputs = [ mdbook ];
              src = source;
            }
            // lib.optionalAttrs (siteUrl != null) {
              MDBOOK_OUTPUT__HTML__SITE_URL = siteUrl;
            }
          )
          ''
            cp -R "$src" source
            chmod -R u+w source
            cd source
            mdbook build --dest-dir "$out"
          '';

      book = mkBook null;
      projectBook = mkBook "/defingerprinter/";

      site = runCommand "defingerprinter-site" { } ''
        mkdir -p "$out/api"
        cp -R ${projectBook}/. "$out/"
        # Replace the handbook's API navigation page with generated rustdoc.
        chmod -R u+w "$out/api"
        cp -R ${rustdoc}/. "$out/api/"
        cp ${../docs/api-index.html} "$out/api/index.html"
        touch "$out/.nojekyll"
        test -f "$out/index.html"
        test -f "$out/api/defingerprinter/index.html"
      '';
    in
    {
      packages = {
        inherit
          book
          rustdoc
          site
          ;
      };

      checks = {
        inherit
          book
          site
          ;
      };

      devShells.docs = pkgs.mkShell {
        packages = [
          rustToolchain
          mdbook
          stdenv.cc
        ];
      };
    };
}
