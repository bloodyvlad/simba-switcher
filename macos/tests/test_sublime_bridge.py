"""Sublime API fixtures and in-process socket pairs. No running editor required."""
import importlib.util
import json
import os
import socket
import sys
import threading
import time
import types
import unittest
from pathlib import Path
from unittest.mock import patch


class Region:
    def __init__(self, a, b):
        self.a, self.b = a, b

    def begin(self): return min(self.a, self.b)
    def end(self): return max(self.a, self.b)
    def empty(self): return self.a == self.b


class Selections(list):
    def add(self, region): self.append(region)


class View:
    def __init__(self, text, selection, window):
        self.text, self.window_, self.selection = text, window, Selections([selection])
        self.revision = 0
        self.largest_read = 0

    def id(self): return 20
    def window(self): return self.window_
    def element(self): return None
    def sheet(self): return self
    def is_valid(self): return True
    def is_read_only(self): return False
    def change_count(self): return self.revision
    def sel(self): return self.selection
    def size(self): return len(self.text)

    def substr(self, region):
        self.largest_read = max(self.largest_read, region.end() - region.begin())
        return self.text[region.begin():region.end()]

    def replace(self, edit, region, text):
        self.text = self.text[:region.begin()] + text + self.text[region.end():]
        self.revision += 1


class SublimeTests(unittest.TestCase):
    def setUp(self):
        self.window = types.SimpleNamespace(id=lambda: 10, active_panel=lambda: None,
                                            active_view=lambda: self.view)
        api = types.SimpleNamespace(Region=Region, active_window=lambda: self.window,
                                    set_timeout=lambda fn, delay: fn() if delay == 0 else None)
        classes = types.SimpleNamespace(TextCommand=object, EventListener=object)
        path = Path(__file__).resolve().parents[1] / "Resources" / "OTCSwitcher.py"
        spec = importlib.util.spec_from_file_location("test_otc_sublime", path)
        self.plugin = importlib.util.module_from_spec(spec)
        with patch.dict(sys.modules, {"sublime": api, "sublime_plugin": classes}):
            spec.loader.exec_module(self.plugin)
        self.plugin._owns_focus = lambda: True

    def editor(self, text, a, b):
        self.view = View(text, Region(a, b), self.window)
        def run(name, args):
            self.assertEqual(name, "otc_switcher_replace")
            self.assertEqual(set(args), {"ticket"})
            command = self.plugin.OtcSwitcherReplaceCommand()
            command.view = self.view
            command.run(None, **args)
        self.view.run_command = run

    def query(self, op, **kwargs):
        result = []
        self.plugin._dispatch(dict(op=op, pid=os.getppid(), deadline=time.time() + 1, **kwargs),
                              result.append)
        return result[0]

    def wire(self, op, **kwargs):
        # Exercise fragmented requests and responses with the same newline frame as Swift.
        client, server = socket.socketpair()
        with client, server:
            client.settimeout(2)
            def serve():
                with server:
                    self.plugin._exchange(server)
            worker = threading.Thread(target=serve)
            worker.start()
            request = dict(op=op, pid=os.getppid(), deadline=time.time() + 0.24, **kwargs)
            payload = json.dumps(request).encode("utf-8") + b"\n"
            for start in range(0, len(payload), 9973):
                client.sendall(payload[start:start + 9973])
            with client.makefile("rb") as stream:
                reply = stream.readline(self.plugin._MAX_FRAME + 1)
            worker.join(1)
            self.assertFalse(worker.is_alive())
            self.assertTrue(reply.endswith(b"\n") and len(reply) <= self.plugin._MAX_FRAME)
            return json.loads(reply.decode("utf-8"))["result"]

    def test_auto_word_preserves_spaces_and_can_be_reversed(self):
        self.editor("✅ ghbdtn   rest", 11, 11)
        snapshot = self.query("word")
        self.assertEqual(snapshot["text"], "ghbdtn")
        self.assertEqual(snapshot["trailing"], "   ")
        changed = self.query("replace", expected=snapshot, replacement="привет")
        self.assertEqual(self.view.text, "✅ привет   rest")
        self.assertEqual(changed["focus"]["caret"], 11)
        self.assertGreater(changed["focus"]["revision"], snapshot["focus"]["revision"])
        self.assertIsNotNone(self.query("replace", expected=changed, replacement="ghbdtn"))
        self.assertEqual(self.view.text, "✅ ghbdtn   rest")

    def test_verified_abbreviation_pair_preserves_connector_and_caret(self):
        self.editor("😺 ГШ и ГЧ after", 10, 10)
        last = self.query("caretWord")
        saved = dict(last, start=2, text="ГШ и ГЧ")
        self.assertTrue(self.query("matches", expected=saved))
        self.assertFalse(self.query("matches", expected=dict(saved, start=3, text="Ш и ГЧ")))
        self.assertFalse(self.query("matches", expected=dict(saved, text="АБ и ГЧ")))
        for invalid in ("UI\nи UX", "UI v UX", "UI UX"):
            self.assertIsNone(self.query("replace", expected=saved, replacement=invalid))
        changed = self.query("replace", expected=saved, replacement="UI и UX")
        self.assertEqual(self.view.text, "😺 UI и UX after")
        self.assertEqual(changed["focus"]["caret"], 10)
        self.assertFalse(self.query("matches", expected=saved))
        self.assertIsNotNone(self.query("replace", expected=changed, replacement="ГШ и ГЧ"))
        self.assertEqual(self.view.text, "😺 ГШ и ГЧ after")

    def test_kept_word_confirms_one_letter_without_returning_document_text(self):
        self.editor("hola! ", 6, 6)
        saved = self.query("word")
        self.view.text += "a"
        self.view.revision += 1
        self.view.selection[0] = Region(7, 7)
        self.assertIs(self.query("kept", expected=saved), True)
        self.view.text = "otra! a"
        self.assertIs(self.query("kept", expected=saved), False)
        self.view.text = "hola! a"
        self.view.revision += 1
        self.assertIs(self.query("kept", expected=saved), False)

    def test_reversed_selection_remains_reversed(self):
        self.editor("one ghbdtn two", 10, 4)
        snapshot = self.query("word")
        changed = self.query("replace", expected=snapshot, replacement="друг")
        self.assertEqual(self.view.text, "one друг two")
        self.assertEqual((changed["focus"]["anchor"], changed["focus"]["caret"]), (8, 4))

    def test_stale_revision_selection_or_focus_never_edits(self):
        self.editor("ghbdtn", 6, 6)
        saved = self.query("word")
        self.view.revision += 1
        self.assertIsNone(self.query("replace", expected=saved, replacement="привет"))
        saved = self.query("word")
        self.view.selection[0] = Region(0, 6)
        self.assertIsNone(self.query("replace", expected=saved, replacement="привет"))
        saved = self.query("word")
        self.plugin._owns_focus = lambda: False
        self.assertIsNone(self.query("replace", expected=saved, replacement="привет"))
        self.assertEqual(self.view.text, "ghbdtn")

    def test_single_bounded_token_and_focused_editor_only(self):
        self.editor("x" * 10000, 10000, 10000)
        self.assertIsNone(self.query("word"))
        self.assertLessEqual(self.view.largest_read, 113)
        self.editor("two words", 0, 9)
        self.assertIsNone(self.query("caretWord"))
        self.assertEqual(self.view.largest_read, 0)
        self.assertEqual(self.query("word")["text"], "two words")
        self.view.selection.append(Region(1, 1))
        self.assertIsNone(self.query("focus"))
        self.editor("test", 4, 4)
        self.window.active_panel = lambda: "find"
        self.assertIsNone(self.query("word"))

    def test_long_multiline_selection_round_trips_on_the_socket(self):
        self.plugin._trusted_client = lambda conn: True
        # Force JSON escaping, supplementary characters and many chunks, up to
        # the exact UTF-16 limit. Sublime points count Unicode characters.
        sample = 'g🙂\t\\"\n\x01'
        units = len(sample.encode("utf-16-le")) // 2
        repeats, tail = divmod(self.plugin._MAX_UTF16, units)
        source = sample * repeats + "g" * tail
        target = source.replace("g", "п")
        self.editor("pre" + source + "post", 3 + len(source), 3)
        saved = self.wire("word")
        self.assertEqual(saved["text"], source)
        self.assertIsNone(self.wire("caretWord"))
        changed = self.wire("replace", expected=saved, replacement=target)
        self.assertEqual(self.view.text, "pre" + target + "post")
        self.assertEqual((changed["focus"]["anchor"], changed["focus"]["caret"]), (3 + len(target), 3))
        self.assertIsNone(self.wire("replace", expected=saved, replacement=source))
        restored = self.wire("replace", expected=changed, replacement=source)
        self.assertEqual(self.view.text, "pre" + source + "post")
        self.assertEqual((restored["focus"]["anchor"], restored["focus"]["caret"]), (3 + len(source), 3))
        # The larger-than-limit string has fewer than 65,536 Unicode characters.
        self.editor(source + "x", 0, len(source) + 1)
        self.assertIsNone(self.query("word"))
        self.editor("ghbdtn", 6, 6)
        self.assertIsNone(self.query("replace", expected=self.query("caretWord"), replacement=target))

    def test_reports_only_eligible_fresh_carets_and_next_boundaries(self):
        self.editor("one  two", 4, 4)
        self.assertTrue(self.query("focus")["freshBoundary"])
        self.assertTrue(self.query("caretWord")["nextIsBoundary"])
        self.view.selection[0] = Region(5, 5)
        self.assertFalse(self.query("focus")["freshBoundary"])
        self.assertFalse(self.query("caretWord")["nextIsBoundary"])
        self.view.selection[0] = Region(0, 8)
        self.assertFalse(self.query("focus")["freshBoundary"])

    def test_edit_rechecks_revision_inside_the_text_command(self):
        self.editor("ghbdtn", 6, 6)
        saved = self.query("word")
        original_command = self.view.run_command
        def concurrent_change(name, args):
            self.view.revision += 1
            original_command(name, args)
        self.view.run_command = concurrent_change
        self.assertIsNone(self.query("replace", expected=saved, replacement="привет"))
        self.assertEqual(self.view.text, "ghbdtn")


if __name__ == "__main__":
    unittest.main()
