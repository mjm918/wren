//! The thing that turns text into meaning numbers.
//!
//! The index does not care which model makes the numbers. It only needs an
//! [`Embedder`]. The real one is [`LocalModel`](crate::LocalModel) (feature
//! `model`). [`FakeEmbedder`] is for tests.

use std::collections::HashMap;

use sha2::{Digest, Sha256};
use unicode_segmentation::UnicodeSegmentation;

use crate::error::Result;

/// What a text is, for models that treat the two differently.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EmbedFor {
    /// A stored piece.
    Passage,
    /// What the user typed into search.
    Query,
}

/// Turns texts into vectors of numbers. Texts that mean the same get
/// vectors that point the same way.
///
/// Must be safe to call from several threads at once: the background work
/// and a search may both call it.
pub trait Embedder: Send + Sync {
    /// A name that changes whenever the numbers would change: the model's
    /// name plus its exact revision. The index stores it. When it differs
    /// from the stored one, all meaning numbers are made again.
    fn id(&self) -> String;

    /// How many numbers one vector has.
    fn dims(&self) -> usize;

    /// One vector for every text, in the same order. Every vector must
    /// have [`dims`](Embedder::dims) numbers.
    fn embed(&self, texts: &[String], what: EmbedFor) -> Result<Vec<Vec<f32>>>;

    /// False while the next [`embed`](Embedder::embed) would first have to
    /// load the model into memory, which takes a second or two.
    /// [`Index::search`](crate::Index::search) then answers by words at
    /// once and lets the model load in the background. An embedder that
    /// needs no loading keeps this as it is.
    fn is_ready(&self) -> bool {
        true
    }
}

/// An embedder for tests. It knows nothing about meaning: two texts are
/// close when they share words. Fast, needs no files, always gives the same
/// numbers.
///
/// To test "found by meaning", teach it that two words mean the same with
/// [`same_meaning`](FakeEmbedder::same_meaning).
#[derive(Clone, Debug)]
pub struct FakeEmbedder {
    dims: usize,
    same: HashMap<String, String>,
}

impl Default for FakeEmbedder {
    fn default() -> Self {
        FakeEmbedder::new(64)
    }
}

impl FakeEmbedder {
    /// A fake with vectors of `dims` numbers (at least 8).
    pub fn new(dims: usize) -> FakeEmbedder {
        FakeEmbedder {
            dims: dims.max(8),
            same: HashMap::new(),
        }
    }

    /// From now on `word` counts as `means`. Case does not matter.
    pub fn same_meaning(mut self, word: &str, means: &str) -> FakeEmbedder {
        self.same.insert(word.to_lowercase(), means.to_lowercase());
        self
    }

    fn one(&self, text: &str) -> Vec<f32> {
        let mut v = vec![0f32; self.dims];
        for segment in text.split_word_bounds() {
            if !segment.chars().any(char::is_alphanumeric) {
                continue;
            }
            let word = segment.to_lowercase();
            let word = self.same.get(&word).unwrap_or(&word);
            let hash = Sha256::digest(word.as_bytes());
            let slot = u64::from_le_bytes(hash[..8].try_into().unwrap_or([0; 8]));
            v[(slot % self.dims as u64) as usize] += 1.0;
        }
        let len = v.iter().map(|x| x * x).sum::<f32>().sqrt();
        if len > 0.0 {
            v.iter_mut().for_each(|x| *x /= len);
        }
        v
    }
}

impl Embedder for FakeEmbedder {
    fn id(&self) -> String {
        format!("fake-{}", self.dims)
    }

    fn dims(&self) -> usize {
        self.dims
    }

    fn embed(&self, texts: &[String], _what: EmbedFor) -> Result<Vec<Vec<f32>>> {
        Ok(texts.iter().map(|t| self.one(t)).collect())
    }
}

/// Packs a vector into one byte per number, the way it is stored.
///
/// The biggest number becomes 127 and the rest scale with it. Only the
/// direction of a vector matters for "how close", and scaling keeps the
/// direction. Gives `None` for a vector of zeros or with a broken number:
/// it points nowhere.
pub(crate) fn pack(vector: &[f32]) -> Option<Vec<u8>> {
    let mut biggest = 0f32;
    for x in vector {
        if !x.is_finite() {
            return None;
        }
        biggest = biggest.max(x.abs());
    }
    if biggest == 0.0 {
        return None;
    }
    let scale = 127.0 / biggest;
    Some(
        vector
            .iter()
            .map(|x| (x * scale).round().clamp(-127.0, 127.0) as i8 as u8)
            .collect(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cosine(a: &[f32], b: &[f32]) -> f32 {
        a.iter().zip(b).map(|(x, y)| x * y).sum()
    }

    #[test]
    fn fake_puts_shared_words_close() {
        let fake = FakeEmbedder::new(128);
        let v = fake
            .embed(
                &[
                    "the launch is on friday".to_string(),
                    "launch day is friday".to_string(),
                    "lunch was nasi lemak".to_string(),
                ],
                EmbedFor::Passage,
            )
            .unwrap();
        assert!(cosine(&v[0], &v[1]) > cosine(&v[0], &v[2]));
        assert_eq!(v[0].len(), 128);
    }

    #[test]
    fn fake_can_be_taught_that_words_mean_the_same() {
        let fake = FakeEmbedder::new(128).same_meaning("holiday", "leave");
        let v = fake
            .embed(
                &["holiday".to_string(), "Leave".to_string()],
                EmbedFor::Query,
            )
            .unwrap();
        assert!(cosine(&v[0], &v[1]) > 0.99);
    }

    #[test]
    fn packing_keeps_the_direction() {
        let packed = pack(&[0.5, -0.25, 0.0, 0.125]).unwrap();
        let back: Vec<i8> = packed.iter().map(|b| *b as i8).collect();
        assert_eq!(back, vec![127, -64, 0, 32]);
    }

    #[test]
    fn a_vector_that_points_nowhere_is_not_packed() {
        assert!(pack(&[0.0, 0.0]).is_none());
        assert!(pack(&[1.0, f32::NAN]).is_none());
        assert!(pack(&[]).is_none());
    }
}
