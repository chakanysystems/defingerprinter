use defingerprinter::engine::Redactor;
use std::env;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let model = env::var("DEFINGERPRINTER_MODEL_DIR")?;
    let mut redactor = Redactor::new(model.into());

    let text = redactor.redact("en", "Contact alice@example.com")?;
    println!("{text}");
    Ok(())
}
