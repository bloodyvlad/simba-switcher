import unittest

from build_forms import DATA, paradigms, spellings


class FormTests(unittest.TestCase):
    def test_scoped_inflections(self):
        item = {
            "lang_code": "ru", "word": "баг", "pos": "noun",
            "senses": [{"glosses": ["bug"], "tags": ["slang"], "topics": ["computing"]}],
            "forms": [
                {"form": "ба́гах", "tags": ["plural", "prepositional"]},
                {"form": "багы", "tags": ["incorrect", "plural"]},
                {"form": "багахъ", "tags": ["plural", "dated"]},
                {"form": "багахх", "tags": ["alternative"]},
                {"form": "баґах", "tags": ["plural"]},
            ],
        }
        self.assertEqual(list(spellings(item)), [("багах", True, True)])
        self.assertFalse(list(spellings(dict(item, lang_code="pl"))))
        self.assertFalse(list(spellings(dict(item, pos="name"))))
        self.assertFalse(list(spellings(dict(item, tags=["abbreviation"]))))

    def test_generated_families(self):
        forms = paradigms()
        self.assertEqual(set(forms), {"ru", "uk"})
        for code, words in forms.items():
            stored = (DATA / "forms" / (code + ".txt")).read_text(encoding="utf-8").splitlines()
            self.assertEqual(sorted(words), stored)
        self.assertTrue({"свитчер", "свитчерами", "тикетах", "деплоями", "багах", "вайбовый", "лайкнёшь"} <= forms["ru"])
        self.assertTrue({"світчер", "світчерами", "тікетах", "комітів", "вайбовий", "лайкнеш"} <= forms["uk"])
        self.assertFalse({"тікетах", "тикетых", "багы"} & forms["ru"])
        self.assertFalse({"тикетах", "тикетов", "коммитами"} & forms["uk"])


if __name__ == "__main__":
    unittest.main()
