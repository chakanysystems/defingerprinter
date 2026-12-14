//! Verified local artifacts and single-threaded CPU token classification.
use crate::{
    RedactionError,
    policy::{self, Span},
    tokenizer::{Token, Tokenizer},
};
use sha2::{Digest, Sha256};
use std::{fs, io::Read, path::Path};
use tract_onnx::prelude::{
    Framework, InferenceModelExt, IntoRunnable, Tensor, TypedSimpleState, tvec,
};

pub const ARTIFACTS: [(&str, &str); 4] = [
    (
        "config.json",
        "003b84bbcd489f5e782fe5cad8f3249c3653ec880089abb1ccc398a0d895e3e6",
    ),
    (
        "tokenizer.json",
        "98ade711428b42a1b5343c403a73344535e92de8e19359cdb567ef34da210259",
    ),
    (
        "tokenizer_config.json",
        "0088a6f8bcdd4014184fb068b83ebb12896a9db2bb269a71f73de83fef24bceb",
    ),
    (
        "onnx/model_q4.onnx",
        "9f27d24949b0581701071ea5ef522d77ccd3f50c525cc91eac4d265b0fc2afe5",
    ),
];
pub struct Model {
    session: Box<TypedSimpleState>,
    pub tokenizer: Tokenizer,
    labels: Vec<String>,
}
impl Model {
    /// Load the pinned graph with packed Q4 weights on the Tract CPU backend.
    pub fn load(directory: &Path) -> Result<Self, RedactionError> {
        Self::load_weights(directory, false)
    }
    /// Load the pinned graph with Q4 weights expanded to float32 once at load time.
    /// This permits faster matrix kernels but uses more memory. Model files and
    /// represented weight values are unchanged.
    pub fn load_expanded(directory: &Path) -> Result<Self, RedactionError> {
        Self::load_weights(directory, true)
    }
    fn load_weights(directory: &Path, expanded: bool) -> Result<Self, RedactionError> {
        let VerifiedArtifacts {
            bytes,
            tokenizer,
            labels,
        } = VerifiedArtifacts::load(directory)?;
        let session = tract_onnx::onnx()
            .model_for_read(&mut std::io::Cursor::new(&bytes[3]))
            .and_then(|model| model.into_typed())
            .and_then(|mut model| {
                if expanded {
                    crate::tract_weights::expand_weights(&mut model)?;
                }
                model.into_optimized()
            })
            .and_then(|model| model.into_runnable())
            .and_then(|plan| plan.spawn())
            .map_err(|_| RedactionError::Runtime)?;
        Ok(Self {
            session: Box::new(session),
            tokenizer,
            labels,
        })
    }
    pub fn redact(&mut self, raw: &str) -> Result<String, RedactionError> {
        let raw = policy::pre_redact(raw);
        let deterministic = policy::deterministic(&raw);
        let masked = policy::premask_mapped(&raw, &deterministic);
        let mut spans = deterministic;
        for span in self.detect(&masked.text)? {
            if let Some(span) = policy::project_masked_span(&masked, &span) {
                spans.push(span);
            }
        }
        let spans = policy::merge_spans(&raw, spans);
        Ok(policy::pre_redact(&policy::replace(&raw, &spans)))
    }
    pub fn detect(&mut self, raw: &str) -> Result<Vec<Span>, RedactionError> {
        // ASCII hyphens and spaces have the same byte width.
        let text = raw.replace('-', " ");
        let tokens = self.tokenizer.tokenize(&text);
        let mut spans = Vec::new();
        for window in plan_windows(&text, &tokens) {
            let candidates = self.classify(&text, &tokens[window])?;
            spans.extend(policy::repair_ner(&text, candidates, 0.4));
        }
        Ok(policy::merge_spans(raw, spans))
    }
    fn classify(&mut self, text: &str, tokens: &[Token]) -> Result<Vec<Span>, RedactionError> {
        let mut ids = vec![2];
        ids.extend(tokens.iter().map(|t| t.id));
        ids.push(3);
        let logits = self.logits(ids)?;
        Self::decode(text, tokens, &logits, &self.labels)
    }
    fn decode(
        text: &str,
        tokens: &[Token],
        logits: &[f32],
        labels: &[String],
    ) -> Result<Vec<Span>, RedactionError> {
        let mut continuing = false;
        let mut groups: Vec<(Span, usize)> = Vec::new();
        for (index, token) in tokens.iter().enumerate() {
            // Generated unknowns have real source text, unlike literal special tokens.
            if token.id <= 4 && text[token.start..token.end] == token.text {
                continuing = false;
                continue;
            }
            let row = &logits[(index + 1) * 35..(index + 2) * 35];
            let (label, max) = row
                .iter()
                .enumerate()
                .max_by(|a, b| a.1.total_cmp(b.1))
                .unwrap();
            let score = 1.0 / row.iter().map(|v| (v - max).exp()).sum::<f32>();
            let label = &labels[label];
            if label == "O" {
                continuing = false;
                continue;
            }
            let (prefix, kind) = label.split_once('-').ok_or(RedactionError::Artifact)?;
            if let Some((span, count)) = groups.last_mut()
                && continuing
                && span.label == kind
                && prefix != "B"
            {
                span.end = token.end;
                span.score += score;
                *count += 1;
                continue;
            }
            continuing = true;
            groups.push((
                Span {
                    start: token.start,
                    end: token.end,
                    label: kind.into(),
                    score,
                },
                1,
            ));
        }
        // Only policy::repair_ner may join separate entities across a gap.
        Ok(groups
            .into_iter()
            .filter_map(|(mut span, count)| {
                span.score /= count as f32;
                (span.score >= 0.15).then_some(span)
            })
            .collect())
    }
    fn logits(&mut self, ids: Vec<i64>) -> Result<Vec<f32>, RedactionError> {
        let length = ids.len();
        let tensor = |data: &[i64]| {
            Tensor::from_shape(&[1, length], data).map_err(|_| RedactionError::Inference)
        };
        let output = self
            .session
            .run(tvec![
                tensor(&ids)?.into(),
                tensor(&vec![1; length])?.into(),
                tensor(&vec![0; length])?.into()
            ])
            .map_err(|_| RedactionError::Inference)?;
        let value = output.first().ok_or(RedactionError::Inference)?;
        if output.len() != 1 || value.shape() != [1, length, 35] {
            return Err(RedactionError::Inference);
        }
        let logits = value
            .try_as_plain_ram()
            .and_then(|view| Ok(view.as_slice::<f32>()?.to_vec()))
            .map_err(|_| RedactionError::Inference)?;
        if logits.iter().any(|v| !v.is_finite()) {
            return Err(RedactionError::Inference);
        }
        Ok(logits)
    }
}

struct VerifiedArtifacts {
    bytes: Vec<Vec<u8>>,
    tokenizer: Tokenizer,
    labels: Vec<String>,
}
impl VerifiedArtifacts {
    fn load(directory: &Path) -> Result<Self, RedactionError> {
        let mut bytes = Vec::new();
        for (name, hash) in ARTIFACTS {
            let path = directory.join(name);
            const LIMIT: u64 = 20_000_000;
            let file = fs::File::open(path).map_err(|_| RedactionError::Artifact)?;
            let mut data = Vec::new();
            file.take(LIMIT + 1)
                .read_to_end(&mut data)
                .map_err(|_| RedactionError::Artifact)?;
            if data.len() as u64 > LIMIT {
                return Err(RedactionError::Artifact);
            }
            if format!("{:x}", Sha256::digest(&data)) != hash {
                return Err(RedactionError::Artifact);
            }
            bytes.push(data);
        }
        let config: serde_json::Value =
            serde_json::from_slice(&bytes[0]).map_err(|_| RedactionError::Artifact)?;
        let labels = (0..35)
            .map(|i| {
                config["id2label"][i.to_string()]
                    .as_str()
                    .map(String::from)
                    .ok_or(RedactionError::Artifact)
            })
            .collect::<Result<Vec<_>, _>>()?;
        let tokenizer = Tokenizer::from_json(&bytes[1])?;
        Ok(Self {
            bytes,
            tokenizer,
            labels,
        })
    }
}

// Prefer whitespace boundaries. Split long runs at token boundaries when needed
// to keep the 500-token budget, 64-token overlap and forward progress.
fn plan_windows(text: &str, tokens: &[Token]) -> Vec<std::ops::Range<usize>> {
    const BUDGET: usize = 500;
    const OVERLAP: usize = 64;
    let boundary =
        |&i: &usize| text[tokens[i - 1].end..tokens[i].start].contains(char::is_whitespace);
    let mut windows = Vec::new();
    let mut start = 0;
    while start + BUDGET < tokens.len() {
        let limit = start + BUDGET;
        let end = (start + BUDGET / 2..=limit)
            .rfind(boundary)
            .unwrap_or(limit);
        windows.push(start..end);
        let latest = end - OVERLAP;
        start = (start + 1..=latest).rfind(boundary).unwrap_or(latest);
    }
    if start < tokens.len() {
        windows.push(start..tokens.len());
    }
    windows
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn long_run_retains_context() {
        let text = ".".repeat(501);
        let tokens: Vec<_> = (0..501)
            .map(|start| Token {
                id: 5,
                text: ".".into(),
                start,
                end: start + 1,
            })
            .collect();
        assert_eq!(plan_windows(&text, &tokens), [0..500, 436..501]);
    }

    #[test]
    fn decode_unknowns_and_entity_boundaries() {
        let text = "Ada met Bob [UNK]";
        let tokens: Vec<_> = [(1, 0, 3), (6, 4, 7), (7, 8, 11), (1, 12, 17)]
            .into_iter()
            .map(|(id, start, end)| Token {
                id,
                start,
                end,
                text: if id == 1 { "[UNK]" } else { &text[start..end] }.into(),
            })
            .collect();
        let labels = ["O".into(), "B-GIVEN_NAME".into(), "I-GIVEN_NAME".into()];
        let mut logits = vec![0.0; 35 * 6];
        for (i, label) in [1, 0, 2, 1].into_iter().enumerate() {
            logits[(i + 1) * 35 + label] = 20.0;
        }
        let spans = Model::decode(text, &tokens, &logits, &labels).unwrap();
        assert_eq!(
            spans
                .iter()
                .map(|s| &text[s.start..s.end])
                .collect::<Vec<_>>(),
            ["Ada", "Bob"]
        );
    }
}
