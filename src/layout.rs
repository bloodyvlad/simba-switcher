//! Fixed PC reference layouts for replaying physical keystrokes without OS services.
//!
//! Input uses printable US keycap notation. For example, US `{` denotes Shift
//! plus the key to the right of P. Each stroke is independent. AltGr/Option, Caps
//! Lock, the extra ISO key beside left Shift, dead-key composition, and IMEs cannot
//! be expressed here. A live adapter needs the user's actual input source and key
//! state for those cases.
//!
//! The tables follow the base and Shift layers of Microsoft's US (00000409),
//! Spanish for Spain (0000040A), German (00000407), Ukrainian Enhanced (00020422),
//! and Russian (00000419) PC layouts.

use std::{fmt, str::FromStr};

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum Layout {
    En,
    Es,
    De,
    Uk,
    Ru,
}

impl FromStr for Layout {
    type Err = &'static str;

    fn from_str(code: &str) -> Result<Self, Self::Err> {
        match code {
            "en" => Ok(Self::En),
            "es" => Ok(Self::Es),
            "de" => Ok(Self::De),
            "uk" => Ok(Self::Uk),
            "ru" => Ok(Self::Ru),
            _ => Err("expected one of en, es, de, uk, ru"),
        }
    }
}

impl fmt::Display for Layout {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::En => "en",
            Self::Es => "es",
            Self::De => "de",
            Self::Uk => "uk",
            Self::Ru => "ru",
        })
    }
}

impl Layout {
    /// Renders a token only when every key has a known, single-character output.
    pub fn render(&self, physical: &str) -> Option<String> {
        physical.chars().map(|key| self.render_key(key)).collect()
    }

    /// Looks up one base or shifted stroke without allocating.
    pub fn render_key(self, ch: char) -> Option<char> {
        if !(' '..='~').contains(&ch) {
            return None;
        }
        let table = match self {
            Self::En => return Some(ch),
            Self::Es => &SPANISH,
            Self::De => &GERMAN,
            Self::Uk => &UKRAINIAN,
            Self::Ru => &RUSSIAN,
        };
        let output = table[ch as usize];
        (output != DEAD).then_some(output)
    }
}

const DEAD: char = '\0';

// Both lists traverse the same 47 physical keys, left to right in each row.
// The ISO key beside Enter occupies the US backslash position in this notation.
const BASE: &[u8; 47] = b"`1234567890-=qwertyuiop[]\\asdfghjkl;'zxcvbnm,./";
const SHIFT: &[u8; 47] = b"~!@#$%^&*()_+QWERTYUIOP{}|ASDFGHJKL:\"ZXCVBNM<>?";

const fn pc_table(base: [char; 47], shift: [char; 47]) -> [char; 128] {
    let mut table = [DEAD; 128];
    table[b' ' as usize] = ' ';
    let mut key = 0;
    while key < BASE.len() {
        table[BASE[key] as usize] = base[key];
        table[SHIFT[key] as usize] = shift[key];
        key += 1;
    }
    table
}

// The line breaks align the four rows with BASE and SHIFT for review.
#[rustfmt::skip]
const SPANISH: [char; 128] = pc_table([
    'º', '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', '\'', '¡',
    'q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p', DEAD, '+', 'ç',
    'a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l', 'ñ', DEAD,
    'z', 'x', 'c', 'v', 'b', 'n', 'm', ',', '.', '-',
], [
    'ª', '!', '"', '·', '$', '%', '&', '/', '(', ')', '=', '?', '¿',
    'Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P', DEAD, '*', 'Ç',
    'A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L', 'Ñ', DEAD,
    'Z', 'X', 'C', 'V', 'B', 'N', 'M', ';', ':', '_',
]);

#[rustfmt::skip]
const GERMAN: [char; 128] = pc_table([
    DEAD, '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', 'ß', DEAD,
    'q', 'w', 'e', 'r', 't', 'z', 'u', 'i', 'o', 'p', 'ü', '+', '#',
    'a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l', 'ö', 'ä',
    'y', 'x', 'c', 'v', 'b', 'n', 'm', ',', '.', '-',
], [
    '°', '!', '"', '§', '$', '%', '&', '/', '(', ')', '=', '?', DEAD,
    'Q', 'W', 'E', 'R', 'T', 'Z', 'U', 'I', 'O', 'P', 'Ü', '*', '\'',
    'A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L', 'Ö', 'Ä',
    'Y', 'X', 'C', 'V', 'B', 'N', 'M', ';', ':', '_',
]);

#[rustfmt::skip]
const UKRAINIAN: [char; 128] = pc_table([
    '\'', '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', '-', '=',
    'й', 'ц', 'у', 'к', 'е', 'н', 'г', 'ш', 'щ', 'з', 'х', 'ї', '\\',
    'ф', 'і', 'в', 'а', 'п', 'р', 'о', 'л', 'д', 'ж', 'є',
    'я', 'ч', 'с', 'м', 'и', 'т', 'ь', 'б', 'ю', '.',
], [
    '₴', '!', '"', '№', ';', '%', ':', '?', '*', '(', ')', '_', '+',
    'Й', 'Ц', 'У', 'К', 'Е', 'Н', 'Г', 'Ш', 'Щ', 'З', 'Х', 'Ї', '/',
    'Ф', 'І', 'В', 'А', 'П', 'Р', 'О', 'Л', 'Д', 'Ж', 'Є',
    'Я', 'Ч', 'С', 'М', 'И', 'Т', 'Ь', 'Б', 'Ю', ',',
]);

#[rustfmt::skip]
const RUSSIAN: [char; 128] = pc_table([
    'ё', '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', '-', '=',
    'й', 'ц', 'у', 'к', 'е', 'н', 'г', 'ш', 'щ', 'з', 'х', 'ъ', '\\',
    'ф', 'ы', 'в', 'а', 'п', 'р', 'о', 'л', 'д', 'ж', 'э',
    'я', 'ч', 'с', 'м', 'и', 'т', 'ь', 'б', 'ю', '.',
], [
    'Ё', '!', '"', '№', ';', '%', ':', '?', '*', '(', ')', '_', '+',
    'Й', 'Ц', 'У', 'К', 'Е', 'Н', 'Г', 'Ш', 'Щ', 'З', 'Х', 'Ъ', '/',
    'Ф', 'Ы', 'В', 'А', 'П', 'Р', 'О', 'Л', 'Д', 'Ж', 'Э',
    'Я', 'Ч', 'С', 'М', 'И', 'Т', 'Ь', 'Б', 'Ю', ',',
]);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_keys_render_using_the_selected_layout_and_shift() {
        for (layout, input, expected) in [
            (Layout::En, "ghcr", "ghcr"),
            (Layout::Ru, "ghcr", "прск"),
            (Layout::Ru, "Ghbdtn", "Привет"),
            (Layout::Uk, "Ghbdsn", "Привіт"),
            (Layout::Uk, "s]'", "іїє"),
            (Layout::Es, "ma;ana MA:ANA", "mañana MAÑANA"),
            (Layout::De, "sch;n y[ge", "schön züge"),
            (Layout::De, "FU- STRA-E", "FUß STRAßE"),
            (Layout::Es, r#"\| #_^"#, "çÇ ·?&"),
            (Layout::De, r#"\| #_^"#, "#' §?&"),
            (Layout::Ru, "`~ #$^?", "ёЁ №;:,"),
            (Layout::Uk, "`~ #$^?", "'₴ №;:,"),
        ] {
            assert_eq!(
                layout.render(input).as_deref(),
                Some(expected),
                "{layout} {input:?}"
            );
        }
    }

    #[test]
    fn dead_keys_reject_the_entire_candidate() {
        for (layout, physical) in [
            (Layout::Es, "caf'e"),
            (Layout::Es, "[a"),
            (Layout::Es, "{o"),
            (Layout::Es, "\"u"),
            (Layout::De, "caf=e"),
            (Layout::De, "`a"),
            (Layout::De, "+o"),
        ] {
            assert_eq!(layout.render(physical), None);
        }
    }

    #[test]
    fn codes_round_trip_and_only_printable_us_input_is_accepted() {
        for (layout, code) in [
            (Layout::En, "en"),
            (Layout::Es, "es"),
            (Layout::De, "de"),
            (Layout::Uk, "uk"),
            (Layout::Ru, "ru"),
        ] {
            assert_eq!(code.parse(), Ok(layout));
            assert_eq!(layout.to_string(), code);
            for invalid in ['\0', '\t', '\n', '\u{7f}', 'ñ', 'ж'] {
                assert_eq!(layout.render_key(invalid), None);
            }
        }
        for code in ["", "ua", "EN", "fr"] {
            assert!(code.parse::<Layout>().is_err());
        }
        for byte in b' '..=b'~' {
            assert_eq!(
                Layout::En.render_key(char::from(byte)),
                Some(char::from(byte))
            );
        }
    }
}
