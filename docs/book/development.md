# Development and documentation

## Nix builds

The flake uses flake-parts modules, Crane for Rust builds, and the Rust toolchain from locked nixpkgs:

- `nix/model.nix` fetches and verifies the pinned Rampart model (`packages.model`).
- `nix/rust.nix` builds the Rust crate with Crane and shared Cargo artifacts, assembles the multi-output package, defines checks (`cargo-test`, `notices`, `clippy`, `rustfmt`, `c-abi`, `cffi`), and provides the default development shell.
- `nix/docs.nix` builds the mdBook handbook, strict rustdoc with doctests, combined `site`, and documentation shell independently of the model derivation.

`Cargo.toml` and `Cargo.lock` are the Cargo inputs. The release profile uses fat LTO.

The flake targets macOS ARM64 (`aarch64-darwin`), Linux ARM64 (`aarch64-linux`), and Linux x86-64 (`x86_64-linux`), with Rust formatting, Clippy, C ABI, and Common Lisp checks.

## Combined site

```sh
nix build .#site --out-link result-site
```

Open `result-site/index.html` for the handbook and the [Rust API reference](api/defingerprinter/index.html) for Rust documentation. The flake builds both in the sandbox with pinned tools and vendored Cargo dependencies, treats rustdoc warnings as errors, and checks doctests. Documentation builds need no model artifacts.

The site output is configured for `/defingerprinter/` (`https://chakanysystems.github.io/defingerprinter/`), including 404 assets under that subdirectory. The `.github/workflows/pages.yml` workflow deploys `.#site` to GitHub Pages when Circus reports a passing status on `trunk` (or on a manual `workflow_dispatch`), pulling the prebuilt output from the Circus binary cache.

## Separate documentation outputs

```sh
nix build .#book --out-link result-book
nix build .#rustdoc --out-link result-rustdoc
```

Open `result-book/index.html` or `result-rustdoc/defingerprinter/index.html`. The standalone handbook uses relative asset paths.

Source lives in `docs/book/` and `book.toml`. Language chapters include checked-in files from `examples/`; edit the runnable source rather than duplicating it in Markdown. Missing chapters fail the build.

For a local editing server:

```sh
nix develop .#docs -c mdbook serve --hostname 127.0.0.1 --port 3000
```

The [Rust API reference](api/defingerprinter/index.html) covers public APIs and compiles its examples. Inference examples use `no_run` because execution requires model artifacts.

## Documentation checks

```sh
nix develop -c sh scripts/check-docs.sh
```

The script builds mdBook and strict rustdoc, compiles rustdoc examples, checks Cargo examples, and syntax-checks C/C++ sources. It checks Node.js, Python, and Go examples when those toolchains are installed. These are build/syntax checks, not a substitute for actual-model integration runs.

## Library checks

```sh
cargo test --locked
cargo clippy --locked --all-targets -- -D warnings
nix flake check
```

Actual-model Cargo tests are explicitly ignored in ordinary runs and require `RAMPART_MODEL_DIR`. C ABI and Common Lisp Nix checks use the compiled model for real inference. See the repository README for reference-parity testing.

Documentation configuration follows the [official mdBook configuration reference](https://rust-lang.github.io/mdBook/format/configuration/index.html).
