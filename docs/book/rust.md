# Rust

```rust,ignore
{{#include ../../examples/rust.rs}}
```

Output: `Contact [EMAIL_1]`. Reuse the redactor for further calls; its session is released when dropped.

See the [Rust API reference](api/defingerprinter/index.html) and [`Redactor` methods](https://chakanysystems.github.io/defingerprinter/api/defingerprinter/engine/struct.Redactor.html).

## Setup

Add the checkout to your application's `Cargo.toml`:

```toml
[dependencies]
defingerprinter = { path = "/path/to/defingerprinter" }
```

The example reads the model directory from the environment. From this checkout, Nix supplies `DEFINGERPRINTER_MODEL_DIR`:

```sh
nix develop -c cargo run --locked --example rust
```
