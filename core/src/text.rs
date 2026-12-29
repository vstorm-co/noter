use unicode_normalization::{UnicodeNormalization, char::is_combining_mark};

/// Key for comparing names and searching: no case, no diacritics.
/// `ł`, `ø` and `ß` have no Unicode decomposition, so they are mapped by hand.
pub fn fold(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for c in input.nfkd().filter(|c| !is_combining_mark(*c)).flat_map(char::to_lowercase) {
        match c {
            'ł' => out.push('l'),
            'ø' => out.push('o'),
            'đ' => out.push('d'),
            'ß' => out.push_str("ss"),
            other => out.push(other),
        }
    }
    out
}

pub fn hash(text: &str) -> String {
    blake3::hash(text.as_bytes()).to_hex().to_string()
}

pub fn now_ms() -> i64 {
    jiff::Timestamp::now().as_millisecond()
}
