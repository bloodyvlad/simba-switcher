use std::collections::{HashMap, HashSet};

use crate::layout::Layout;

/// A positive word check for each selected layout. Each decision is independent
/// of previous words, so rejecting a candidate cannot change the next layout.
pub struct Detector {
    layouts: Vec<Layout>,
    words: HashMap<Layout, HashSet<String>>,
    protected: HashSet<String>,
}

impl Detector {
    pub fn new(layouts: Vec<Layout>) -> Result<Self, String> {
        if !(2..=5).contains(&layouts.len()) {
            return Err("select between two and five layouts".into());
        }
        let mut words = HashMap::with_capacity(layouts.len());
        for &layout in &layouts {
            let mut vocabulary: HashSet<_> = seed_words(layout)
                .split_whitespace()
                .map(str::to_owned)
                .collect();
            // The same technical spelling may be valid in both languages.
            // Index it for each so either layout works even without downloads.
            if matches!(layout, Layout::Ru | Layout::Uk) {
                vocabulary.extend(
                    include_str!("../dictionaries/ru-uk.tech.txt")
                        .split_whitespace()
                        .map(str::to_owned),
                );
                // Only reviewed families can authorize a replacement. The much
                // broader Wiktionary tables are source protection in the app.
                let generated = if layout == Layout::Ru {
                    include_str!("../dictionaries/forms/ru.txt")
                } else {
                    include_str!("../dictionaries/forms/uk.txt")
                };
                vocabulary.extend(generated.split_whitespace().map(str::to_owned));
            }
            if layout == Layout::Ru {
                vocabulary.extend(
                    include_str!("../dictionaries/ru.tech.txt")
                        .split_whitespace()
                        .map(str::to_owned),
                );
            }
            if words.insert(layout, vocabulary).is_some() {
                return Err(format!("layout {layout:?} was selected twice"));
            }
        }
        let protected = include_str!("../dictionaries/specialty.protect.txt")
            .lines()
            .filter(|line| !line.is_empty() && !line.starts_with('#'))
            .map(str::to_owned)
            .collect();
        Ok(Self {
            layouts,
            words,
            protected,
        })
    }

    pub fn layouts(&self) -> &[Layout] {
        &self.layouts
    }

    /// Normalize an attested word. Valid entries for unselected layouts are
    /// skipped so the same dictionary file can be used with different selections.
    pub fn add_word(&mut self, layout: Layout, word: &str) -> Result<(), &'static str> {
        let word = word.trim();
        if !is_word_spelling(word) {
            return Err("expected a word with letters and optional interior apostrophes");
        }
        if let Some(words) = self.words.get_mut(&layout) {
            words.insert(word.to_lowercase());
        }
        Ok(())
    }

    /// Preserve this spelling under every layout without treating it as evidence
    /// for a replacement. Identifiers and domains may contain punctuation.
    pub fn protect(&mut self, token: &str) -> Result<(), &'static str> {
        let token = token.trim();
        if token.is_empty() || token.chars().any(|c| c.is_whitespace() || c.is_control()) {
            return Err("expected a single nonempty token without spaces or control characters");
        }
        self.protected.insert(token.to_lowercase());
        Ok(())
    }

    /// Interpret the same US-labeled physical keys under every selected layout.
    /// None means leave both the word and the active layout alone.
    pub fn decide(&self, source: Layout, physical: &str) -> Option<(Layout, String)> {
        self.decide_with_recent(source, physical, &[])
    }

    /// Recent layouts are ordered most recently used first. Without a history,
    /// ties use the nearest layout in the configured input order.
    pub(crate) fn decide_with_recent(
        &self,
        source: Layout,
        physical: &str,
        recent: &[Layout],
    ) -> Option<(Layout, String)> {
        if !(1..=96).contains(&physical.len()) {
            return None;
        }
        let source_index = self.layouts.iter().position(|&layout| layout == source)?;
        let original = source.render(physical)?;
        let original_key = original.to_lowercase();
        let capitals = self.can_test_initialism(&original, &original_key);
        if (!capitals && self.preserves_source(&original, &original_key))
            || self.attests(source, &original, &original_key)
            || shared_initialism(&original)
            || shared_product(&original_key)
        {
            return None;
        }
        // Shared terms can be entered on any compatible keyboard. Prefer
        // English when enabled, then let the ordinary layout ranking break ties.
        if self.layouts.contains(&Layout::En)
            && physical != original
            && ((capitals && shared_initialism(physical))
                || (is_candidate_word(physical) && shared_product(&physical.to_lowercase())))
        {
            return Some((Layout::En, physical.to_owned()));
        }

        let mut winner = None;
        let mut best_rank = (u8::MAX, usize::MAX, usize::MAX);
        let short = original.chars().count() <= 2;
        let visible_is_word = is_candidate_word(&original);
        for (index, &layout) in self.layouts.iter().enumerate() {
            if layout == source {
                continue;
            }
            let visible_match = visible_is_word && self.attests(layout, &original, &original_key);
            let (priority, text) = if visible_match {
                (u8::from(short), original.clone())
            } else {
                let Some(text) = layout.render(physical) else {
                    continue;
                };
                let lower = text.to_lowercase();
                let verified = if capitals {
                    shared_initialism(&text)
                } else {
                    is_candidate_word(&text)
                        && (self.attests(layout, &text, &lower) || shared_product(&lower))
                };
                if text == original || !verified {
                    continue;
                }
                // Retain attested one- and two-key shortcuts. For longer words,
                // an already-correct spelling takes priority over a rewrite.
                (u8::from(!short), text)
            };
            let rank = (
                priority,
                recent
                    .iter()
                    .position(|&used| used == layout)
                    .unwrap_or(usize::MAX),
                index.abs_diff(source_index),
            );
            // When two unseen layouts are equally close, prefer the one after the source.
            if rank <= best_rank {
                best_rank = rank;
                winner = Some((layout, text));
            }
        }
        winner
    }

    // Keep the normal identifier veto. Only allow an independent check
    // against the exact, case-sensitive vocabulary of initialisms.
    fn can_test_initialism(&self, text: &str, lower: &str) -> bool {
        text.starts_with(char::is_uppercase)
            && (2..=8).contains(&text.chars().count())
            && text.chars().all(|c| c.is_uppercase() && c.is_alphabetic())
            && !self.protected.contains(lower)
            && !is_protected(lower)
    }

    fn preserves_source(&self, text: &str, lowercase: &str) -> bool {
        is_protected(text) || self.protected.contains(lowercase)
    }

    fn attests(&self, layout: Layout, text: &str, lowercase: &str) -> bool {
        // The pronoun I and the vocative O retain their capitals even mid-sentence.
        !(layout == Layout::En && matches!(text, "i" | "o"))
            && self.words[&layout].contains(lowercase)
    }

    #[cfg(feature = "native")]
    pub(crate) fn lexical_evidence(&self, text: &str) -> u32 {
        let lower = text.to_lowercase();
        let mut flags = 0;
        for (bit, lang) in [Layout::En, Layout::Es, Layout::De, Layout::Uk, Layout::Ru]
            .into_iter()
            .enumerate()
        {
            if self.attests(lang, text, &lower) {
                flags |= 1 << bit;
            }
        }
        // These additional native layouts use the keyboard tables supplied by macOS.
        static NATIVE_WORDS: std::sync::OnceLock<HashMap<&'static str, u32>> =
            std::sync::OnceLock::new();
        let native_words = NATIVE_WORDS.get_or_init(|| {
            let mut words = HashMap::new();
            for (vocabulary, bit) in [(POLISH_WORDS, 5), (FRENCH_WORDS, 6), (PORTUGUESE_WORDS, 7)] {
                for word in vocabulary.split_whitespace() {
                    *words.entry(word).or_default() |= 1 << bit;
                }
            }
            words
        });
        flags |= native_words.get(lower.as_str()).copied().unwrap_or(0);
        if self.preserves_source(text, &lower) {
            flags |= 1 << 8;
            // Native AZERTY can print accented letters on the number row.
            // Explicitly protected terms must keep their original spelling.
            if !self.protected.contains(&lower)
                && text.chars().any(|c| c.is_ascii_digit())
                && text
                    .chars()
                    .all(|c| c.is_alphabetic() || c.is_ascii_digit())
            {
                flags |= 1 << 10;
            }
        }
        if self.can_test_initialism(text, &lower) {
            flags |= 1 << 11;
        }
        if shared_initialism(text) {
            flags |= 1 << 12;
        }
        if shared_product(&lower) {
            flags |= 1 << 13;
        }
        if is_native_spelling(text) {
            flags |= 1 << 9;
        }
        flags
    }
}

fn shared_product(lower: &str) -> bool {
    if lower.len() < 4 || !lower.is_ascii() {
        return false;
    }
    static TERMS: std::sync::OnceLock<HashSet<&'static str>> = std::sync::OnceLock::new();
    TERMS
        .get_or_init(|| {
            include_str!("../dictionaries/shared.products.txt")
                .split_whitespace()
                .collect()
        })
        .contains(lower)
}

fn shared_initialism(text: &str) -> bool {
    if text.len() < 2 || !text.as_bytes()[0].is_ascii_uppercase() {
        return false;
    }
    static TERMS: std::sync::OnceLock<HashSet<&'static str>> = std::sync::OnceLock::new();
    TERMS
        .get_or_init(|| {
            include_str!("../dictionaries/shared.initialisms.txt")
                .split_whitespace()
                .collect()
        })
        .contains(text)
}

// A keyboard word may include combining vowel signs or an internal joiner.
// Keep the identifier guard and require a real letter at each word boundary.
#[cfg(feature = "native")]
fn is_native_spelling(word: &str) -> bool {
    use unicode_normalization::char::is_combining_mark;
    let mut needs_letter = true;
    for (i, c) in word.chars().enumerate() {
        if matches!(c, '\'' | '’' | 'ʼ' | '‘' | '-' | '\u{200c}' | '\u{200d}') {
            if needs_letter {
                return false;
            }
            needs_letter = true;
        } else if is_combining_mark(c) {
            if needs_letter {
                return false;
            }
        } else if c.is_alphabetic() && (i == 0 || !c.is_uppercase()) {
            needs_letter = false;
        } else {
            return false;
        }
    }
    !needs_letter
}

fn is_candidate_word(word: &str) -> bool {
    is_word_spelling(word) && !word.chars().skip(1).any(char::is_uppercase)
}

fn is_word_spelling(word: &str) -> bool {
    word.split(['\'', '’'])
        .all(|part| !part.is_empty() && part.chars().all(char::is_alphabetic))
}

fn is_protected(text: &str) -> bool {
    if !text.starts_with(char::is_alphabetic) && text.chars().nth(1).is_none() {
        return true;
    }
    // A lone interior punctuation key can be a perfectly ordinary letter in
    // another layout (ma;ana -> mañana, stra-e -> straße on German QWERTZ).
    if text.chars().skip(1).any(char::is_uppercase)
        || text.chars().any(|c| {
            c.is_numeric() || c.is_whitespace() || matches!(c, '_' | '@' | '/' | '\\' | '=' | '#')
        })
        || text.starts_with("--")
        || text.contains("::")
    {
        return true;
    }
    let lower = text.to_ascii_lowercase();
    let head = lower.split('.').next().unwrap_or_default();
    matches!(
        head,
        "api"
            | "bash"
            | "cli"
            | "cmd"
            | "css"
            | "curl"
            | "dns"
            | "gh"
            | "ghcr"
            | "git"
            | "gpg"
            | "html"
            | "http"
            | "https"
            | "ip"
            | "jq"
            | "js"
            | "json"
            | "npm"
            | "pip"
            | "sdk"
            | "sql"
            | "ssh"
            | "tls"
            | "url"
            | "uuid"
            | "xml"
            | "yaml"
    ) || lower.rsplit_once('.').is_some_and(|(stem, suffix)| {
        !stem.is_empty()
            && matches!(
                suffix,
                "app"
                    | "com"
                    | "dev"
                    | "edu"
                    | "es"
                    | "de"
                    | "io"
                    | "net"
                    | "org"
                    | "pl"
                    | "ru"
                    | "uk"
            )
    })
}

// Small, hand-curated vocabularies for exercising the correction policy.
// Keep genuine overlaps: they are evidence that the layout can be ambiguous.
#[cfg(feature = "native")]
const POLISH_WORDS: &str =
    "a i o u w z aby ale bez bo być by co czy dla do gdy gdzie ich jak jest już kto
    dzień dni dobry dobrego dobranoc rano wieczór dziś dzisiaj wczoraj jutro cześć witaj witam
    dziękuję dzięki proszę przepraszam tak nie na od oj po ma my mi mnie go on ona ono one są się to
    tu ty wy za ze że dość dobrze bardzo teraz później zawsze nigdy razem znów słowo słowa język
    polski klawiatura klawisz komputer ekran wiadomość dom rodzina przyjaciel praca szkoła
    robić robię robisz robi robimy robicie robią
    książka księżyc świat światło słońce ulica miasto pociąg okno woda kawa chleb mleko
    łąka żaba żółw łódź źródło ręka wąż błąd zdrowie pomoc wczesny zwykły czerwony zielony";

#[cfg(feature = "native")]
const FRENCH_WORDS: &str =
    "à a au aux de des du ce ces en et il ils je la le les ma me mes ni on ou où par
    pas peu que qui sa se si son ta te tes tu un une va y bon bonne bonjour bonsoir
    merci salut adieu oui non nous vous elle elles avec ici là dans pour sur sous
    comment demain hier matin soir nuit soleil monde maison livre école français
    française garçon fille fenêtre clavier langue mot mots écrire lire année été
    très ça déjà être avoir faire cœur sœur eau pain café chat chien";

#[cfg(feature = "native")]
const PORTUGUESE_WORDS: &str =
    "a à as às ao aos o os é e eu de da das do dos em se me te tu um uma ou no nos
    na nas há já lá cá só sóis por que sim não nós vocês ele ela eles elas meu minha
    com sem mas bom boa dia tarde noite olá tchau obrigado obrigada por favor
    amanhã hoje ontem manhã mundo casa livro escola trabalho computador teclado
    palavra palavras português portuguesa língua escrever ler você avó avô café
    água pão queijo maçã coração ação saúde ônibus criança menino menina também
    muito pouco feliz agora depois sempre nunca brasileiro brasileira";

fn seed_words(layout: Layout) -> &'static str {
    match layout {
        Layout::En => "a i o an and are as at be by do for from go he her hi his how if in is it lo me my of on or
            our she so the to up us we who why yes you your hello morning evening world today tomorrow
            yesterday please thanks thank goodbye friend friends family home house hotel radio taxi
            bank park team test text word words language layout keyboard write book books green blue
            yellow red black white water bread coffee tea work school music time month year window
            street train station paper winter summer spring after before again never clear good great
            small quick slow simple done ready right wrong open close meet read send save message
            system project example welcome computer english german spanish ukrainian russian",
        Layout::Es => "a e o u y al con de del el en es la las lo los mi no para por que se si sí su te tu tú un una
            hola mañana mañanas año años niño niña niños niñas señor señora español española españa
            también café está aquí canción teléfono fácil rápido difícil acción información buenos
            buenas días noches tarde hoy ayer gracias adiós amigo amigos familia casa hotel radio taxi
            banco parque equipo prueba texto palabra palabras idioma teclado escribir libro libros verde
            azul rojo negro blanco agua pan trabajo escuela música tiempo mes ventana calle tren estación
            papel invierno verano siempre nunca bien bueno grande pequeño listo abrir cerrar enviar mensaje",
        Layout::De => "o am an auf aus bei da das dem den der des die ein eine für ich im in ist ja mit nein
            oder sie und wir zu hallo morgen früh guten abend heute gestern danke bitte tschüss schön
            schöne schöner straße straßen grüße grüßen grün fünf über hören käse bäume tür müde groß
            zwei zeit zehn zusammen zuerst jetzt zimmer zukunft ziel gelb rot blau weiß schwarz
            freund freunde familie haus hotel radio taxi bank park team test text wort wörter sprache
            tastatur schreiben buch bücher wasser brot kaffee tee arbeit schule musik monat jahr
            fenster zug bahnhof papier winter sommer schnell langsam klein gut fertig richtig falsch",
        // Informal Ukrainian testing verbs are attested as infinitives in VESUM's slang list:
        // https://github.com/brown-uk/dict_uk/blob/1140395379c34dcc5992df5b6006ed1842355fc7/data/dict/slang.lst#L2797
        // Ukrainian computer slang uses проц for процесор:
        // https://eprints.oa.edu.ua/id/eprint/1364/1/Fedorovych_220512.pdf
        Layout::Uk => "а б ж і о але без був була в ви від він вона все де для до є за з із й їй їх коли мене ми мій на
            над не ні один по про та так те ти тому у це чи що як я ой привіт вітаю привітання добрий ранок
            вечір сьогодні завтра вчора дякую будь ласка друже друзі сім'я родина оселя будинок готель
            радіо таксі банк парк тест тестити затестити потестити протестити текст слово слова мова клавіатура писати книга книжки зелений
            синій жовтий червоний білий чорний вода хліб кава чай робота школа музика час місяць рік
            вікно вулиця потяг станція зима літо швидко повільно добре гарно київ місто міст
            повідомлення українська мама мир тут там урок ніч день світ кіт кішка любов люблю проц
            буду будеш буде будемо будете будуть робити цю локація локації локацію локаціє
            локацією локацій локаціям локаціями локаціях",
        // Russian computer slang uses the same spelling for процессор:
        // https://dialogue-conf.org/digest1/2001/articles/ermakova.pdf
        Layout::Ru => "а б в ж и к о с у я без был была вы где да для до за из или как ко кто мы мой на над не нет ни об
            он она они от по под при про со так там те то тому ты что это ой привет здравствуй
            здравствуйте добрый утро вечер сегодня завтра вчера спасибо пожалуйста друг друзья семья
            дом гостиница радио такси банк парк тест текст слово слова язык клавиатура писать книга
            книги зелёный синий жёлтый красный белый чёрный вода хлеб кофе чай работа школа музыка
            время месяц год окно улица поезд станция зима лето быстро медленно хорошо город сообщение
            русский мама мир тут урок ночь день свет кот кошка любовь люблю пример ответ проц",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Layout::{De, En, Es, Ru, Uk};

    #[test]
    fn shared_products_and_initialisms_follow_compatible_layouts() {
        let detector = Detector::new(vec![De, Ru]).unwrap();
        for keys in ["UI", "UX", "doola", "Docker", "kubernetes"] {
            assert_eq!(detector.decide(Ru, keys), Some((De, keys.into())));
            assert_eq!(detector.decide(De, keys), None);
        }
        let detector = Detector::new(vec![De, Ru, En]).unwrap();
        assert_eq!(detector.decide(Ru, "doola"), Some((En, "doola".into())));
        assert_eq!(detector.decide(Ru, "doolax"), None);
    }

    #[test]
    fn initialisms_require_exact_caps_an_unknown_source_and_a_compatible_layout() {
        let mut detector = Detector::new(vec![En, Ru, Uk]).unwrap();
        for keys in ["UI", "UX", "API", "HTTP"] {
            assert_eq!(detector.decide(Ru, keys), Some((En, keys.into())));
            assert_eq!(detector.decide(En, keys), None);
        }
        for keys in ["Ui", "ui", "uX", "ZZZ", "HELLO", "UI2", "myAPI"] {
            assert_eq!(detector.decide(Ru, keys), None);
        }
        detector.add_word(Ru, "гш").unwrap();
        detector.protect("ГЧ").unwrap();
        assert_eq!(detector.decide(Ru, "UI"), None);
        assert_eq!(detector.decide(Ru, "UX"), None);
        assert_eq!(Detector::new(vec![Ru, Uk]).unwrap().decide(Ru, "UI"), None);
    }

    #[test]
    fn generated_families_follow_their_own_keyboard() {
        let detector = Detector::new(vec![En, Ru, Uk]).unwrap();
        for (language, other, keys, expected) in [
            (Ru, Uk, "nbrtnf[", "тикетах"),
            (Uk, Ru, "nsrtnf[", "тікетах"),
            (Ru, Uk, "rjvvbnfvb", "коммитами"),
            (Uk, Ru, "rjvsnfvb", "комітами"),
        ] {
            assert_eq!(detector.decide_with_recent(language, keys, &[other]), None);
            assert_eq!(
                detector.decide_with_recent(En, keys, &[language]),
                Some((language, expected.into()))
            );
        }
        assert_eq!(detector.decide(En, "nbrtns["), None);
    }

    #[test]
    fn shared_processor_slang_keeps_either_cyrillic_layout() {
        let detector = Detector::new(vec![En, Ru, Uk]).unwrap();
        // The same four keys spell проц on both layouts. Either is a valid
        // source, even when the other one is the most recently used layout.
        for (source, other) in [(Ru, Uk), (Uk, Ru)] {
            assert_eq!(detector.decide_with_recent(source, "ghjw", &[other]), None);
            assert_eq!(
                detector.decide_with_recent(En, "ghjw", &[source]),
                Some((source, "проц".into()))
            );
        }
    }

    #[test]
    fn each_language_can_be_a_unique_target() {
        let detector = Detector::new(vec![En, Es, De, Uk, Ru]).unwrap();
        for (source, keys, target, expected) in [
            (Ru, "hello", En, "hello"),
            (En, "ma;ana", Es, "mañana"),
            (En, "sch;n", De, "schön"),
            (En, "ywei", De, "zwei"),
            (En, "ghbdsn", Uk, "привіт"),
            (En, "csv`z", Uk, "сім'я"),
            (En, "Ghbdtn", Ru, "Привет"),
        ] {
            assert_eq!(
                detector.decide(source, keys),
                Some((target, expected.to_owned()))
            );
        }
    }

    #[test]
    fn protects_valid_and_unknown_words_and_ranks_competing_targets() {
        let mut detector = Detector::new(vec![En, Es, De, Uk, Ru]).unwrap();
        for token in ["ghcr", "jq", "hotel", "qzxv", "GhbDtn", "GHBDTN"] {
            assert_eq!(detector.decide(En, token), None, "{token}");
        }
        detector.add_word(De, "maöana").unwrap();
        assert_eq!(detector.decide(En, "ma;ana"), Some((Es, "mañana".into())));
        assert_eq!(
            detector.decide_with_recent(En, "ma;ana", &[De]),
            Some((De, "maöana".into()))
        );
        assert_eq!(detector.decide(En, "nfr"), Some((Uk, "так".into())));
        detector.add_word(Ru, "прск").unwrap();
        assert_eq!(detector.decide(En, "ghcr"), None);
    }

    #[test]
    fn two_letter_words_need_a_verified_target_and_an_unknown_source() {
        let detector = Detector::new(vec![En, Ru]).unwrap();
        assert_eq!(detector.decide(Ru, "lo"), Some((En, "lo".into())));
        assert_eq!(detector.decide(En, "ns"), Some((Ru, "ты".into())));
        assert_eq!(detector.decide(En, "lo"), None);
        assert_eq!(detector.decide(En, "jq"), None);
        assert_eq!(
            Detector::new(vec![En, Es, Ru]).unwrap().decide(Ru, "lo"),
            Some((Es, "lo".into()))
        );
    }

    #[test]
    fn one_letter_words_preserve_case_and_source_evidence() {
        let mut detector = Detector::new(vec![En, Ru]).unwrap();
        assert_eq!(detector.decide(En, "z"), Some((Ru, "я".into())));
        assert_eq!(detector.decide(Ru, "I"), Some((En, "I".into())));
        assert_eq!(detector.decide(Ru, "i"), None);
        assert_eq!(detector.decide(En, "I"), None);
        assert_eq!(detector.decide(Ru, "z"), None);
        assert_eq!(detector.decide(En, ";"), None); // Would produce the particle ж.
        assert_eq!(detector.decide(En, "1"), None);
        detector.protect("Z").unwrap();
        assert_eq!(detector.decide(En, "z"), None);
    }

    #[test]
    fn verified_targets_follow_recency_then_layout_order() {
        for (order, expected) in [
            (vec![En, Ru, Uk], Ru),
            (vec![Ru, Uk, En], Uk),
            (vec![Uk, En, Ru], Ru),
            (vec![Ru, En, Uk], Uk),
        ] {
            let detector = Detector::new(order).unwrap();
            assert_eq!(detector.decide(En, "Z"), Some((expected, "Я".into())));
        }
        let mut detector = Detector::new(vec![En, Ru, Uk, De]).unwrap();
        detector.add_word(De, "y").unwrap(); // German renders the same key as y.
        assert_eq!(detector.decide(En, "z"), Some((Ru, "я".into())));
        assert_eq!(
            detector.decide_with_recent(En, "z", &[De, En]),
            Some((De, "y".into()))
        );
        // The last-used layout only wins if its own rendering is a verified word.
        detector.add_word(Uk, "ті").unwrap();
        assert_eq!(
            detector.decide_with_recent(En, "ns", &[De, Uk, Ru]),
            Some((Uk, "ті".into()))
        );
        assert_eq!(
            detector.decide_with_recent(En, "ns", &[Ru, Uk]),
            Some((Ru, "ты".into()))
        );
        for (keys, word) in [("ntcn", "тест"), ("njve", "тому")] {
            assert_eq!(
                detector.decide_with_recent(En, keys, &[Uk, Ru]),
                Some((Uk, word.into()))
            );
            assert_eq!(
                detector.decide_with_recent(En, keys, &[Ru, Uk]),
                Some((Ru, word.into()))
            );
        }
    }

    #[test]
    fn words_use_the_active_language_for_source_evidence() {
        let mut detector = Detector::new(vec![En, Es, Ru]).unwrap();
        // Spanish e is a word; English e can be the Russian preposition у.
        assert_eq!(detector.decide(En, "e"), Some((Ru, "у".into())));
        assert_eq!(detector.decide(Es, "e"), None);
        detector.protect("E").unwrap();
        assert_eq!(detector.decide(En, "e"), None);

        assert_eq!(detector.decide(En, "ns"), Some((Ru, "ты".into())));
        detector.add_word(Es, "ns").unwrap();
        assert_eq!(detector.decide(En, "ns"), Some((Ru, "ты".into())));
        assert_eq!(detector.decide(Es, "ns"), None);
        detector.add_word(Es, "njve").unwrap();
        assert_eq!(detector.decide(En, "njve"), Some((Es, "njve".into())));
        assert_eq!(detector.decide(Es, "njve"), None);
    }

    #[test]
    fn existing_words_and_identifiers_survive_even_a_matching_alternative() {
        let mut detector = Detector::new(vec![En, Ru]).unwrap();
        detector.add_word(Ru, "руддщ").unwrap();
        assert_eq!(detector.decide(En, "hello"), None);
        detector.add_word(Ru, "пше").unwrap();
        assert_eq!(detector.decide(En, "git"), None);
        for text in [
            "ghcr.io",
            "repo_name",
            "v2",
            "a/b",
            "user@example",
            "getURL",
        ] {
            assert!(is_protected(text), "{text}");
        }
    }

    #[test]
    fn bundled_specialty_terms_veto_otherwise_eligible_replacements() {
        let mut detector = Detector::new(vec![En, Ru]).unwrap();
        for term in ["kubectl", "mitochondrion", "skibidi"] {
            let alternative = Ru.render(term).unwrap();
            detector.add_word(Ru, &alternative).unwrap();
            assert!(detector.words[&Ru].contains(&alternative));
            assert!(detector.protected.contains(term));
            assert_eq!(detector.decide(En, term), None);
        }
    }

    #[test]
    fn keep_list_vetoes_real_corrections_from_every_source() {
        let mut detector = Detector::new(vec![En, Es, Ru]).unwrap();
        for source in [En, Es] {
            assert_eq!(
                detector.decide(source, "ghbdtn"),
                Some((Ru, "привет".into()))
            );
        }
        detector.protect("Ghbdtn").unwrap();
        for source in [En, Es] {
            assert_eq!(detector.decide(source, "ghbdtn"), None);
        }
        // Look up the text in its *current* layout, even when the keys are Latin.
        assert_eq!(detector.decide(Ru, "hello"), Some((En, "hello".into())));
        detector.protect("РУДДЩ").unwrap();
        assert_eq!(detector.decide(Ru, "hello"), None);
    }

    #[test]
    fn keep_list_accepts_domains_but_never_supplies_target_evidence() {
        let mut detector = Detector::new(vec![En, Ru]).unwrap();
        let keys = "lab.mesh";
        let cyrillic = Ru.render(keys).unwrap();
        detector.add_word(Ru, &cyrillic).unwrap();
        assert_eq!(detector.decide(En, keys), Some((Ru, cyrillic)));
        detector.protect("Lab.Mesh").unwrap();
        assert_eq!(detector.decide(En, keys), None);

        detector.protect("Amplicon").unwrap();
        assert_eq!(detector.decide(Ru, "amplicon"), None);
        detector.add_word(En, "amplicon").unwrap();
        assert_eq!(
            detector.decide(Ru, "amplicon"),
            Some((En, "amplicon".into()))
        );
        for invalid in ["", "  ", "two words", "one\ntwo", "nul\0byte"] {
            assert!(detector.protect(invalid).is_err());
        }
    }

    #[test]
    fn selection_and_custom_dictionaries_are_respected() {
        assert!(Detector::new(vec![En]).is_err());
        assert!(Detector::new(vec![En, En]).is_err());
        let mut detector = Detector::new(vec![En, De]).unwrap();
        assert_eq!(detector.layouts(), &[En, De]);
        assert_eq!(detector.decide(En, "ma;ana"), None);
        assert_eq!(detector.decide(Es, "ywei"), None);
        assert_eq!(detector.decide(En, "yelthaus"), None);
        detector.add_word(De, " Zelthaus ").unwrap();
        assert_eq!(
            detector.decide(En, "yelthaus"),
            Some((De, "zelthaus".into()))
        );
        detector.add_word(En, "yelthaus").unwrap();
        assert_eq!(detector.decide(En, "yelthaus"), None);
    }
}
