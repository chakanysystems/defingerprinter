{ ... }:
{
  perSystem =
    {
      system,
      pkgs,
      rustToolchain,
      rustPkgs,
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
      version = cargoToml.package.version;
      rustHostTriple = pkgs.rustBuilder.rustLib.rustTriple stdenv.hostPlatform;

      # Reuses cargo2nix's pre-built dependency crates without depending on packages.model.
      rustdoc = (rustPkgs.workspace.defingerprinter { }).overrideAttrs (_: {
        name = "defingerprinter-rustdoc-${version}";
        outputs = [ "out" ];
        RUSTDOCFLAGS = "-D warnings";
        manifestPatch = builtins.toJSON {
          features = {
            default = [ ];
            tract-expanded = [ ];
          };
          profile.release = {
            opt-level = 0;
            lto = false;
          };
        };
        runCargo = ''
          (
            set -euo pipefail
            export HOME="$TMPDIR"
            export NIX_RUST_LINK_FLAGS="$(echo "$NIX_RUST_LINK_FLAGS" | sed 's/ -l [^ ]*//g')"
            ${rustToolchain}/bin/cargo doc --release --target ${rustHostTriple} --no-deps --lib
            ${rustToolchain}/bin/cargo test --release --target ${rustHostTriple} --doc
          )
        '';
        installPhase = ''
          runHook preInstall
          mkdir -p "$out"
          cp -R target/${rustHostTriple}/doc/. "$out/"
          cp ${../LICENSE} ${../ATTRIBUTION.md} "$out/"
          cp -R ${../licenses} "$out/"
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
      });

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
    if system == "x86_64-linux" then
      {
        packages = {
          inherit book rustdoc site;
        };

        devShells.docs = pkgs.mkShell {
          RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
          packages = [
            rustToolchain
            mdbook
            stdenv.cc
          ];
        };
      }
    else
      { };
}
