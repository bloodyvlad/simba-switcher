import Foundation

@main
struct LayoutTests {
    static func main() throws {
        // Include installed-but-disabled Apple tables for passive reads only.
        // No test selects, enables or disables a system input source.
        let suite = "otc-switcher.layout-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // Keep the assertions independent of network access and the user's dictionaries.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixtures = [
            "en": "NASA database cat George psst sh co",
            "de": "ZDF Schmetterling Psst",
            "es": "DNI zanahoria",
            "fr": "TGV bibliothèque",
            "pt": "CPF liquidificador",
            "pl": "ZUS robisz matka hello world hi",
            "uk": "світчер ГШ ЗСУ апдейт апдейтнуть апдейтнути апдейтнули чекнуть лайкнуть гуглить будемо робити цю било он купувати пішла м'ясо реліз сир тікетах",
            "ru": "ООН ОЙ сзг клуб ну давай било пошла мясом их релиз сыр"
        ]
        let store = DictionaryStore(catalog: fixtures.keys.map(DictionaryEntry.local), directory: directory)
        for (id, words) in fixtures {
            let source = directory.appendingPathComponent(id + ".txt")
            try words.replacingOccurrences(of: " ", with: "\n").write(to: source, atomically: true, encoding: .utf8)
            store.importFile(source, for: .local(id))
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && !fixtures.keys.allSatisfy(store.isReady) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(fixtures.keys.allSatisfy(store.isReady))
        var order: [String] = []
        let layouts = NativeLayouts(includeDisabledForTesting: true, defaults: defaults, dictionaries: store,
                                    formsDirectory: URL(fileURLWithPath: "dictionaries/forms"), readOrder: { _ in order })
        func apple(_ name: String) -> InputLayout {
            guard let value = layouts.installed.first(where: { $0.id == "com.apple.keylayout." + name })
            else { fatalError("Missing standard macOS layout: \(name)") }
            return value
        }
        let us = apple("US"), es = apple("Spanish-ISO"), de = apple("German")
        let uk = apple("Ukrainian"), ru = apple("Russian")
        let pl = apple("PolishPro"), plQwertz = apple("Polish"), ruPC = apple("RussianWin")
        let four: Set<String> = [us.id, ruPC.id, uk.id, pl.id]
        order = [us.id, pl.id, uk.id, ruPC.id]
        layouts.refreshOrder()
        precondition(Array(layouts.inSystemOrder.prefix(4)).map(\.id) == order)
        precondition(layouts.manualCycle(from: uk, selected: four) == [uk, ruPC, us, pl])
        let three: Set<String> = [us.id, uk.id, ru.id]
        let five: Set<String> = [us.id, es.id, de.id, uk.id, ru.id]

        func expect(_ word: String, _ source: InputLayout, _ selected: Set<String>,
                    _ target: InputLayout?, _ text: String? = nil, _ manual: Bool = false) {
            let answer = layouts.decide(word: word, source: source, selected: selected, manual: manual)
            precondition(answer?.layout.id == target?.id && answer?.text == text,
                "\(word): expected \(target?.name ?? "-") \(text ?? "keep"), got \(answer?.layout.name ?? "-") \(answer?.text ?? "keep")")
        }
        expect("вщщдф", ruPC, four, us, "doola")
        expect("вщщдф!", ruPC, [ruPC.id, pl.id], pl, "doola!")
        expect("вщщдфы", ruPC, four, nil)
        expect("doola", pl, four, nil)
        expect("ЛгиуктунуЫ", ruPC, four, nil) // mixed case is still protected
        expect("Лгиуктуеуы", ruPC, four, us, "Kubernetes")
        expect("ГШ", uk, three, nil)
        let ambiguous = layouts.abbreviationCandidate(word: "ГШ", source: uk, selected: three)
        precondition(ambiguous?.ambiguous == true && ambiguous?.text == "UI" && ambiguous?.layout == us)
        expect("ЗСУ", uk, three, nil)
        expect("ГШ", ruPC, [ruPC.id, pl.id], pl, "UI")
        expect("ГШ", ruPC, four, us, "UI")
        expect("ГЧ", ruPC, four, us, "UX")
        expect("ГШ!", ru, three, us, "UI!")
        expect("ГЧ", uk, three, us, "UX")
        expect("ФЗШ", ruPC, four, us, "API")
        expect("СЗГ", ruPC, four, nil) // CPU keys already attested by the fixture
        expect("ГШ", ruPC, [ruPC.id, uk.id], nil)
        for token in ["Гш", "гШ", "гш", "ЙЦ", "РУДДЩ", "ГШ2", "ГШ_ГЧ"] {
            expect(token, ruPC, four, nil)
        }
        for token in ["UI", "UX", "API", "myAPI"] { expect(token, us, four, nil) }
        precondition(layouts.decide(word: "ГЧ!", source: ruPC, selected: four, manual: false,
                                    isExcluded: { $0 == "ГЧ" }) == nil)
        let fr = apple("French"), br = apple("Brazilian-Pro")
        // Each candidate requires an exact uppercase spelling in its own pack,
        // even for consonant-only acronyms and layouts outside the English pair.
        for (target, acronym) in [(pl,"ZUS"),(de,"ZDF"),(es,"DNI"),(fr,"TGV"),(br,"CPF"),(us,"NASA")] {
            let pair: Set<String> = [ruPC.id, target.id]
            let wrong = layouts.convertSelection(word: acronym, in: [target, ruPC], to: ruPC)!
            expect(wrong, ruPC, pair, target, acronym)
            expect(acronym, target, pair, nil)
            precondition(!store.contains(acronym.lowercased(), language: target.language))
        }
        expect("JQ", us, [us.id, ruPC.id], nil) // explicitly protected command
        expect("JJY", us, [us.id, ruPC.id], ruPC, "ООН")
        expect("jjy", us, [us.id, ruPC.id], nil)
        let international = [ruPC, fr, br, de, es]
        let enabled = Set(international.map(\.id))
        precondition(fr.language == "fr" && br.language == "pt")
        precondition(otc_lexical_evidence("fenêtre") & 64 != 0 && otc_lexical_evidence("ônibus") & 128 != 0)
        precondition(otc_lexical_evidence("café") & 192 == 192)
        // Check words outside the seeds against the local dictionary fixtures.
        for (word, source) in [("bibliothèque", fr), ("liquidificador", br), ("Schmetterling", de), ("zanahoria", es)] {
            precondition(layouts.dictionaryAttests(word, language: source.language, as: .target))
        }
        precondition(layouts.selectionCycle(from: ruPC, selected: enabled).count == 5)
        // Russian PC physical keys into all four destinations at once. These
        // include AZERTY M, a French circumflex, a Brazilian acute, ß and ñ.
        for (typed, source, result) in [("жуксш", fr, "merci"), ("аутхуеку", fr, "fenêtre"),
                                        ("щикшпфвщ", br, "obrigado"), ("щдэф", br, "olá"),
                                        ("пкх-у", de, "grüße"), ("ьфжфтф", es, "mañana")] {
            expect(typed, ruPC, enabled, source, result)
            expect(result, source, enabled, nil)
            precondition(layouts.convertSelection(word: result, in: [source, ruPC], to: ruPC) == typed)
        }
        expect("сйа2", ruPC, enabled, fr, "café")
        expect("cqf2", us, [us.id, fr.id], fr, "café")
        for token in ["test2", "API2", "v2", "2e2", "123", "ghcr2", "user_2", "foo2.com"] {
            expect(token, us, [us.id, fr.id], nil)
        }
        precondition(layouts.decide(word: "сйа2", source: ruPC, selected: enabled, manual: false,
                                    isExcluded: { $0 == "сйа2" }) == nil)
        for source in international.dropFirst() {
            expect("ghbdtn", source, enabled, ruPC, "привет")
        }
        expect("ghbdtn", us, three, ru, "привет")
        expect("ghbdtn", ru, three, ru, "привет", true)
        expect("ghbdtn", ru, three, nil)
        expect("ntcn", uk, three, uk, "тест", true)
        // Outside the Rust seeds: a positive English dictionary lookup.
        expect("вфефифыу", ru, three, us, "database")
        expect("сфе", ruPC, [ruPC.id, us.id], us, "cat")
        expect("руддщ", ruPC, four, pl, "hello")
        expect("цщкдв", ruPC, four, pl, "world")
        expect("привет", ruPC, four, nil)
        expect("ghsdbn", us, three, uk, "привіт", true)
        let ukPC = apple("Ukrainian-PC")
        expect("ghbdsn", us, [us.id, ru.id, ukPC.id], ukPC, "привіт", true)
        expect("ntcn", us, three, uk, "тест")
        expect("ma;ana", us, five, es, "mañana")
        for (original, fixed) in [("ghbdtn,", "привет,"), ("ghbdtn.", "привет."),
                                  ("Ghbdtn?!", "Привет,!"), ("«ghbdtn…»", "«привет…»"),
                                  ("[ghbdtn]", "[привет]"), ("?ghbdtn!", ",привет!")] {
            expect(original, us, [us.id, ruPC.id], ruPC, fixed)
        }
        for (original, fixed) in [("¿ma;ana?", "¿mañana?"), ("¡ma;ana!", "¡mañana!"),
                                  ("+ma;ana_", "¿mañana?"), ("=ma;ana!", "¡mañana!"),
                                  ("¿ma;ana_", "¿mañana?"), ("+ma;ana?", "¿mañana?")] {
            expect(original, us, [us.id, es.id], es, fixed)
            expect(original, us, [us.id, es.id], es, fixed, true)
        }
        let ruUS: Set<String> = [ruPC.id, us.id]
        for (typed, fixed) in [("Пущкпу,", "George?"), ("Пущкпу.", "George/"),
                               ("«Пущкпу,…»", "«George?…»"), ("!Пущкпу,,", "!George??")] {
            expect(typed, ruPC, ruUS, us, fixed)
            expect(typed, ruPC, ruUS, us, fixed, true)
            expect(typed, us, ruUS, us, fixed, true)  // Infer the previous layout.
        }
        expect("rke,", us, ruUS, ruPC, "клуб")
        expect("rke,,", us, ruUS, ruPC, "клуб,")
        expect("ghbdtn,?!", us, ruUS, ruPC, "привет,,!")
        expect("здравствуйте,", ruPC, ruUS, nil)
        expect("Привет.", ruPC, ruUS, nil)
        expect("ghcr?", us, ruUS, nil)
        precondition(layouts.decide(word: "Пущкпу,", source: ruPC, selected: ruUS, manual: false,
                                    isExcluded: { $0 == "Пущкпу" }) == nil)
        precondition(layouts.wrappingOverride("Georgie", in: WordPunctuation("«Пущкпу,…»"),
                                               from: ruPC, to: us.id, selected: ruUS, manual: false) == "«Georgie?…»")
        precondition(layouts.wrappingOverride("Georgie", in: WordPunctuation("Пущкпу,"),
                                               from: us, to: us.id, selected: ruUS, manual: true) == "Georgie?")
        precondition(layouts.wrappingOverride("морж", in: WordPunctuation("xyz,?!"),
                                               from: us, to: ruPC.id, selected: ruUS, manual: false) == "морж,,!")
        expect("руддщб", ruPC, [ruPC.id, us.id], us, "hello,")
        expect("ghbdtn/", us, [ruPC.id, us.id], ruPC, "привет.")
        expect("¿mañana?", es, five, nil)
        expect("¿ghcr?", us, five, nil)
        expect("jq!", us, five, nil)
        expect("hello,", us, five, nil)
        expect("ghcr.com!", us, five, nil)
        expect("::ghbdtn", us, five, nil)
        expect("API?", us, five, nil)
        expect("ghbdtn_thing", us, five, nil)
        expect("qzxzzvq…", us, [ruPC.id, us.id], nil)
        expect("¡!?", us, five, nil)
        precondition(layouts.decide(word: "+ma;ana_", source: us, selected: [us.id, es.id], manual: false,
                                    isExcluded: { $0 == "ma;ana" }) == nil)
        expect("sch;n", us, five, de, "schön", true)
        expect("ywei", us, five, de, "zwei")
        expect("hello", us, five, nil)
        expect("hotel", es, five, nil)
        expect("ghcr", us, five, nil)
        expect("ghcr", us, [us.id, ru.id], nil, nil, true)
        expect("qzxzzvq", us, [us.id, ru.id], nil, nil, true)
        expect("ghbdtn", us, [ru.id, uk.id], nil)
        expect("a\u{0}bc", us, three, nil)
        precondition(pl.language == "pl" && plQwertz.language == "pl")
        precondition(otc_lexical_evidence("Dziękuję") & 32 != 0 && otc_lexical_evidence("łódź") & 32 != 0)
        precondition(otc_lexical_evidence("xqzvrp") & 32 == 0)
        expect("¬åka", us, [us.id, pl.id], pl, "łąka", true)
        expect(";'ka", us, [us.id, plQwertz.id], plQwertz, "łąka")
        expect("dziękuję", pl, four, nil)
        expect("matka", pl, four, nil)
        // Keep shared words on the current layout; switch on the first word
        // the other language attests, without changing even its punctuation.
        for shared in ["ну", "давай", "било"] { expect(shared, ruPC, four, nil) }
        for source in [ruPC, uk] {
            expect("проц", source, four, nil)
            expect("«Проц!»", source, four, nil)
        }
        // The downloaded Russian list lacks these loanwords. A positive
        // Ukrainian entry alone must not pull a shared spelling off Russian.
        for word in ["апдейт", "апдейтнуть", "«Апдейтнуть!»", "апдейтнули", "чекнуть", "лайкнуть", "гуглить"] {
            expect(word, ruPC, four, nil)
            expect(word, uk, four, nil)
        }
        expect("апдейтнул", uk, four, ruPC, "апдейтнул")
        for word in ["тикетах", "«Тикетах!»", "тикетами", "коммитах", "кринжовый"] {
            expect(word, ruPC, four, nil)
        }
        for word in ["тікетах", "Тікетами!", "комітах", "кринжовий"] {
            expect(word, uk, four, nil)
        }
        expect("nbrtnf[", us, [us.id, ruPC.id], ruPC, "тикетах")
        expect("nbrtnf[", us, [us.id, uk.id], uk, "тікетах")
        expect("nsrtnf[", us, [us.id, ukPC.id], ukPC, "тікетах")
        // Broad table entries never authorize changes on their own.
        for (language, word) in [("ru", "компьютерами"), ("uk", "мікроскопами")] {
            precondition(layouts.dictionaryAttests(word, language: language, as: .source))
            precondition(!layouts.dictionaryAttests(word, language: language, as: .target))
        }
        precondition(!layouts.dictionaryAttests("мікроскопами", language: "ru", as: .source))
        precondition(!layouts.dictionaryAttests("компьютерами", language: "uk", as: .source))
        precondition(!layouts.dictionaryAttests("тикетых", language: "ru", as: .source))
        expect("fgltqnyenm", us, [us.id, ruPC.id], ruPC, "апдейтнуть")
        for word in ["апдейтнути", "будемо", "тестити", "робити", "цю", "ти", "«цю?!»", "Будемо"] {
            expect(word, ruPC, four, uk, word)
            expect(word, uk, four, nil)
        }
        // With Ukrainian disabled, цю still cannot become a one-letter Polish
        // word followed by a period that was originally a Cyrillic letter.
        expect("цю", ruPC, [ruPC.id, pl.id, us.id], nil)
        expect("Co", us, four, nil)
        expect("ty", us, four, pl, "ty")
        expect("robisz?", us, four, pl, "robisz?")
        expect("robisz?", pl, four, nil)
        expect("robisz", us, [us.id, ruPC.id], nil)
        precondition(layouts.decide(word: "будемо!", source: ruPC, selected: four, manual: false,
                                    isExcluded: { $0 == "будемо" }) == nil)
        expect("gjikf", pl, four, ruPC, "пошла")
        expect("vzcjv", pl, four, ruPC, "мясом")
        expect("regedfns", pl, four, uk, "купувати")
        expect("gbikf", pl, four, uk, "пішла")
        expect("v`zcj", pl, four, uk, "м'ясо")
        expect("gbokf", pl, four, nil)
        expect("v`cj", pl, four, nil)
        expect("цн", ruPC, four, pl, "wy")
        expect("дщ", ruPC, four, us, "lo")
        expect("дщ", ruPC, [us.id, es.id, ruPC.id], us, "lo")
        expect("b[", us, four, ruPC, "их")
        expect("oj", us, four, uk, "що")
        expect("oj", pl, four, nil)
        expect("]q", us, four, uk, "їй")
        expect("jy", us, four, uk, "он")
        expect("рш", ruPC, four, pl, "hi")
        expect("рш", uk, four, pl, "hi")
        expect("to", us, four, nil)
        let pair: Set<String> = [us.id, ruPC.id]
        expect("ыр", ruPC, pair, us, "sh")
        expect("z", us, pair, ruPC, "я")
        expect("Ш", ruPC, pair, us, "I")
        expect("ш", ruPC, pair, nil)
        expect("I", us, pair, nil)
        expect("я", ruPC, pair, nil)
        expect("z", us, [us.id, ruPC.id, uk.id], uk, "я")
        expect("z", us, four, uk, "я")
        expect("z", us, four, uk, "я", true)
        expect("Ш", ruPC, four, pl, "I")
        expect("ш", ruPC, four, pl, "i")
        expect("I", us, four, nil)
        expect("я", ruPC, four, nil)
        expect("q", us, four, uk, "й")
        for letter in ["z", "i", "w"] { expect(letter, pl, four, nil) }
        expect("b", us, four, uk, "і")
        expect("b", us, four, uk, "і", true)
        order = [us.id, ruPC.id, pl.id, uk.id]
        layouts.refreshOrder()
        expect("z", us, four, ruPC, "я")
        expect("Ш", ruPC, four, pl, "I") // Equal distance on both sides: Polish follows Russian.
        order = [uk.id, us.id, "other.enabled.input", ruPC.id, pl.id]
        layouts.refreshOrder()
        expect("z", us, four, uk, "я") // The intervening unselected input still counts.
        order = [uk.id, us.id, ruPC.id, pl.id]
        layouts.refreshOrder()
        expect("z", us, four, ruPC, "я")
        for incomplete in [[us.id, uk.id], [uk.id, ruPC.id], [us.id, uk.id, ruPC.id, ruPC.id]] {
            order = incomplete
            layouts.refreshOrder()
            expect("z", us, four, uk, "я")
            expect("q", us, four, uk, "й") // A unique translation needs no order tie-break.
        }
        order = []
        layouts.refreshOrder()
        expect("b", us, four, ruPC, "и") // Stable ID order when no row or history is available.
        expect(";", us, pair, nil)
        expect("1", us, pair, nil)
        precondition(!layouts.dictionaryAttests("q", language: "en", as: .target))
        precondition(!layouts.dictionaryAttests("дщ", language: "pl", as: .source))
        precondition(layouts.dictionaryAttests("Psst", language: "de", as: .source))
        precondition(layouts.dictionaryAttests("psst", language: "en", as: .source))
        precondition(!layouts.dictionaryAttests("Psst", language: "de", as: .target))
        precondition(!layouts.dictionaryAttests("привет", language: "en", as: .source))
        precondition(!layouts.dictionaryAttests("привет", language: "en", as: .target))
        precondition(!layouts.select(us.id))

        order = [us.id, pl.id, uk.id, ruPC.id]
        layouts.refreshOrder()
        // Source history outranks static positions and retains the spelling
        // of the actual winning layout, including in unselected manual mode.
        layouts.observe(ruPC)
        layouts.observe(us)
        // A Ukrainian download alone used to pull Russian свитчер away
        // from the active keyboard and win even with Russian first in history.
        expect("свитчер", ruPC, four, nil)
        expect("«Свитчерами!»", ruPC, four, nil)
        expect("світчер", uk, four, nil)
        expect("cdbnxth", us, four, ruPC, "свитчер")
        expect("Cdbnxth!", us, four, ruPC, "Свитчер!")
        expect("cdbnxth", us, [us.id, uk.id], uk, "світчер")
        expect("ghsdbn", us, four, uk, "привіт")
        expect("b", us, four, ruPC, "и")
        expect("ns", us, four, ruPC, "ты")
        expect("ns", us, four, ruPC, "ты", true)
        expect("jy", us, four, ruPC, "он")
        expect("njve", us, four, ruPC, "тому")
        expect("руддщ", ruPC, four, us, "hello")
        // Manual inference can read these strokes using U.S. or German tables.
        // Even a known destination cannot resolve two words on the same layout.
        expect("zy", us, four.union([de.id]), nil, nil, true)
        expect("рш", ruPC, four, us, "hi")
        layouts.observe(uk)
        layouts.observe(us)
        expect("b", us, four, uk, "і")
        expect("cdbnxth", us, four, uk, "світчер")
        expect("свитчер", ruPC, four, nil)
        expect("світчерами", uk, four, nil)
        expect("ns", us, four, uk, "ти")
        expect("njve", us, four, uk, "тому")
        expect("тому", uk, four, nil)
        expect("b", us, pair, ruPC, "и") // A recent but deselected source cannot win.
        expect("ти", uk, four, nil)
        let reopened = NativeLayouts(includeDisabledForTesting: true, defaults: defaults, dictionaries: store, readOrder: { _ in order })
        precondition(reopened.decide(word: "ns", source: us, selected: four, manual: false)?.text == "ти")
        precondition(layouts.selectionCycle(from: uk, selected: four) == [uk, ruPC, us, pl])
        precondition(layouts.selectionCycle(from: ruPC, selected: [us.id, ruPC.id]) == [ruPC, us])
        precondition(layouts.selectionCycle(from: ru, selected: four).isEmpty)
        precondition(layouts.selectionCycle(from: us, selected: [us.id, "absent"]).isEmpty)

        let priorHistory = defaults.stringArray(forKey: "recentInputSourceIDs")
        precondition(layouts.manualCycle(from: us, selected: four) == [us, uk, ruPC, pl])
        precondition(layouts.manualCycle(from: us, selected: four, previous: ruPC.id) == [us, ruPC, pl, uk])
        for ineligible in [us.id, es.id, "missing-layout"] {
            precondition(layouts.manualCycle(from: us, selected: four, previous: ineligible) == [us, uk, ruPC, pl])
        }
        precondition(layouts.manualCycle(from: us, selected: [us.id, ruPC.id, pl.id]) == [us, ruPC, pl])
        precondition(layouts.manualCycle(from: ruPC, selected: [us.id, ruPC.id]) == [ruPC, us])
        precondition(layouts.manualCycle(from: ru, selected: four).isEmpty)
        precondition(layouts.manualCycle(from: us, selected: [us.id, "absent"]).isEmpty)
        precondition(defaults.stringArray(forKey: "recentInputSourceIDs") == priorHistory)
        // Old preference files may repeat a layout or include one that was removed.
        defaults.set(["absent", us.id, uk.id, uk.id, us.id], forKey: "recentInputSourceIDs")
        let repeats = NativeLayouts(includeDisabledForTesting: true, defaults: defaults, dictionaries: store, readOrder: { _ in order })
        precondition(repeats.manualCycle(from: us, selected: four) == [us, uk, ruPC, pl])

        func forced(_ word: String, _ source: InputLayout, _ target: InputLayout, _ text: String?) {
            let answer = layouts.convertSelection(word: word, in: [source, target], to: target)
            precondition(answer == text, "Forced \(word): expected \(text ?? "keep"), got \(answer ?? "keep")")
        }
        // Original content survives a complete cycle, including characters from other layouts.
        let mixed = "ghbdtn 🙂 Пример\ntext"
        forced(mixed, us, us, mixed)
        for origin in [us, pl, ruPC, uk] {
            let order = layouts.selectionCycle(from: origin, selected: four)
            for (target, expected) in [(uk, "реліз РЕЛІЗ 🙂"), (ruPC, "релиз РЕЛИЗ 🙂")] {
                for word in ["релиз РЕЛИЗ 🙂", "реліз РЕЛІЗ 🙂"] {
                    precondition(layouts.convertSelection(word: word, in: order, to: target) == expected)
                }
            }
        }
        forced("ы и Ы И", ruPC, uk, "и і И І")
        forced("и і И І", uk, ruPC, "ы и Ы И")
        forced("в В", ruPC, uk, "в В")
        forced("в В", uk, ruPC, "в В")
        forced("ми МИ", uk, ruPC, "мы МЫ")
        forced("мы МЫ", ruPC, uk, "ми МИ")
        forced("сир", uk, ruPC, "сыр")
        forced("сыр", ruPC, uk, "сир")
        forced("і и", ukPC, ruPC, "ы и")
        forced("ы и", ruPC, ukPC, "і и")
        forced("фжчи", uk, ruPC, "фжчы") // Unknown spelling still follows the active S key.
        forced("фжчи", ruPC, uk, "фжчі")
        let latinCycle = layouts.selectionCycle(from: us, selected: four)
        // The selection still contains Polish-layout keystrokes when the user
        // has already switched the active source into Cyrillic.
        for active in [pl, ruPC, uk] {
            let cycle = layouts.selectionCycle(from: active, selected: four)
            for (input, target, expected) in [
                ("matka gjikf pf vzcjv", ruPC, "ьфелф пошла за мясом"),
                ("matka gbokf regedfns v`cj", uk, "ьфелф піщла купувати м'со"),
                ("matka gbokf regedfns v`cj", pl, "matka gbokf regedfns v`cj")
            ] {
                precondition(layouts.convertSelection(word: input, in: cycle, to: target) == expected)
            }
        }
        precondition(layouts.convertSelection(word: "s b d", in: latinCycle, to: uk) == "и і в")
        precondition(layouts.convertSelection(word: "s b d", in: latinCycle, to: ruPC) == "ы и в")
        precondition(layouts.convertSelection(word: "релиз мы реліз", in: latinCycle, to: uk) == "реліз ми реліз")
        precondition(layouts.convertSelection(word: "релиз мы реліз", in: latinCycle, to: ruPC) == "релиз мы релиз")
        forced("релиз", us, ukPC, "релиз") // Other Ukrainian layouts use ordinary physical conversion.
        forced("реліз", us, ruPC, "реліз") // Legacy is absent from this cycle.
        forced("ghcr", us, ru, "прск")
        forced("GhCr", us, ru, "ПрСк")
        forced("hello", us, ru, "руддщ")
        forced("jq", us, ru, "ой")
        forced("g", us, ru, "п")
        forced("g1g", us, ru, "п1п")
        forced("ma;ana", us, es, "mañana")
        forced("test", us, de, "test")
        forced("прск", us, ru, "прск")
        forced("x🙂", us, ru, "ч🙂")
        forced("a b", us, ru, "ф и")
        forced(" GhCr\tjó\r\n👩🏽‍💻  g!\n", us, ru, " ПрСк\tоó\r\n👩🏽‍💻  п!\n")
        forced("ma;ana\nMA:ANA", us, es, "mañana\nMAÑANA")
        let full = String(repeating: "g🙂\n", count: StrokeSelection.maxUTF16 / 4)
        let mapped = String(repeating: "п🙂\n", count: StrokeSelection.maxUTF16 / 4)
        forced(full, us, ru, mapped)
        forced(mapped, ru, us, full)
        forced(full + "g", us, ru, nil)
        expect("ghbdtn\n ghbdtn", us, three, nil)
        expect(String(repeating: "g", count: 97), us, three, nil, nil, true)
        forced("", us, ru, nil)
        print("Native layout tests passed (2–5 selected macOS sources, including the French, Brazilian, German, Spanish and Russian combination).")
    }
}
