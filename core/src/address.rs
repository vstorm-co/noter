//! Addresses that open a note from another app, such as `noter://note/Work/Plan.md`.

use crate::parse::percent_decode;
use crate::vault::file_name;

const START: &str = "noter://note/";

pub fn of(path: &str) -> String {
    let mut out = START.to_owned();
    for byte in path.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~/".contains(&byte) {
            out.push(char::from(byte));
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

/// The note that an address means. A note that was moved is found by its name, unless several have it.
pub fn find<'a>(address: &str, notes: impl Iterator<Item = &'a str> + Clone) -> Option<&'a str> {
    let wanted = percent_decode(
        address.get(..START.len()).filter(|s| s.eq_ignore_ascii_case(START)).map(|s| &address[s.len()..])?,
    );
    if let Some(same) = notes.clone().find(|path| *path == wanted) {
        return Some(same);
    }
    let mut named = notes.filter(|path| file_name(path) == file_name(&wanted));
    named.next().filter(|_| named.next().is_none())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_address_leads_back_to_its_note() {
        for path in ["Plan.md", "Praca/Spotkanie ze Żabą (2).md", "50% i więcej?.md", "a#b&c.md"] {
            let address = of(path);
            assert!(address.is_ascii() && !address.contains([' ', '#', '?', '&']), "{address}");
            assert_eq!(find(&address, [path, "Inna.md"].into_iter()), Some(path));
        }
    }

    #[test]
    fn a_moved_note_is_found_by_its_name_when_it_is_the_only_one() {
        let address = of("Praca/Plan.md");
        assert_eq!(find(&address, ["Dom/Plan.md", "Inna.md"].into_iter()), Some("Dom/Plan.md"));
        assert_eq!(find(&address, ["Dom/Plan.md", "Plan.md"].into_iter()), None);
        assert_eq!(find(&address, ["Plan.md", "Praca/Plan.md"].into_iter()), Some("Praca/Plan.md"));
    }

    #[test]
    fn other_addresses_mean_nothing() {
        for address in ["noter://today", "noter://note/", "https://a.b/Plan.md", "noter://delete/Plan.md", "żółw"] {
            assert_eq!(find(address, ["Plan.md"].into_iter()), None, "{address}");
        }
    }
}
