//! The few texts that the system shows for the app. The table is the one of the pages.

use std::{collections::HashMap, sync::LazyLock};

use crate::settings::Language;

static POLISH: LazyLock<HashMap<&str, &str>> =
    LazyLock::new(|| serde_json::from_str(include_str!("../../src/pl.json")).unwrap_or_default());

pub fn tr(text: &'static str, language: Language) -> &'static str {
    match language {
        Language::En => text,
        Language::Pl => POLISH.get(text).copied().unwrap_or(text),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_text_of_the_system_has_a_translation() {
        for text in crate::windows::TEXTS.iter().chain(crate::picker::TEXTS) {
            assert!(POLISH.contains_key(text), "{text}");
        }
    }
}
