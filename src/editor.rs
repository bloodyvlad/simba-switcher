//! An in-memory edit target for replay. Cursor positions are UTF-8 byte offsets.
//! This models one focused field with a single insertion point.

use std::ops::Range;
use std::sync::atomic::{AtomicU64, Ordering};

use crate::layout::Layout;

static NEXT_EDITOR_ID: AtomicU64 = AtomicU64::new(1);

pub struct Editor {
    id: u64,
    text: String,
    caret: usize,
    layout: Layout,
    focused: bool,
    revision: u64,
}

pub struct Snapshot {
    editor_id: u64,
    revision: u64,
    layout: Layout,
    word: Range<usize>,
    caret: usize,
    // Retain the exact original word and delimiter to verify before replacement.
    expected: Box<str>,
}

impl Editor {
    pub fn new(layout: Layout) -> Self {
        Self {
            id: NEXT_EDITOR_ID.fetch_add(1, Ordering::Relaxed),
            text: String::new(),
            caret: 0,
            layout,
            focused: true,
            revision: 0,
        }
    }

    pub fn text(&self) -> &str {
        &self.text
    }

    pub fn layout(&self) -> Layout {
        self.layout
    }

    pub fn type_text(&mut self, displayed: &str) {
        if self.focused && !displayed.is_empty() {
            self.text.insert_str(self.caret, displayed);
            self.caret += displayed.len();
            self.revision += 1;
        }
    }

    /// Returns false for an offset outside the field or inside a UTF-8 code point.
    pub fn move_caret(&mut self, byte_offset: usize) -> bool {
        if !self.text.is_char_boundary(byte_offset) {
            return false;
        }
        if byte_offset != self.caret {
            self.caret = byte_offset;
            self.revision += 1;
        }
        true
    }

    pub(crate) fn char_before_caret(&self) -> Option<char> {
        self.text[..self.caret].chars().next_back()
    }

    pub(crate) fn left(&mut self) {
        if let Some(ch) = self.char_before_caret() {
            self.caret -= ch.len_utf8();
        }
        // Even an arrow at the edge of the field cancels a queued correction.
        self.cancel_pending();
    }

    pub(crate) fn right(&mut self) {
        if let Some(ch) = self.text[self.caret..].chars().next() {
            self.caret += ch.len_utf8();
        }
        self.cancel_pending();
    }

    pub(crate) fn cancel_pending(&mut self) {
        self.revision += 1;
    }

    pub fn set_layout(&mut self, layout: Layout) {
        if layout != self.layout {
            self.layout = layout;
            self.revision += 1;
        }
    }

    pub fn set_focus(&mut self, focused: bool) {
        if focused != self.focused {
            self.focused = focused;
            self.revision += 1;
        }
    }

    /// Capture after a delimiter was inserted. The caller supplies the complete
    /// word it tracked. Reject a suffix inside a longer word or identifier.
    pub fn snapshot_word(&self, original: &str, delimiter: &str) -> Option<Snapshot> {
        if !self.focused || original.is_empty() || original.chars().any(char::is_whitespace) {
            return None;
        }
        if delimiter.is_empty() || !delimiter.chars().all(is_boundary) {
            return None;
        }
        let before_word = self.text[..self.caret]
            .strip_suffix(delimiter)?
            .strip_suffix(original)?;
        if before_word
            .chars()
            .next_back()
            .is_some_and(|ch| !is_boundary(ch))
        {
            return None;
        }
        let start = before_word.len();
        Some(Snapshot {
            editor_id: self.id,
            revision: self.revision,
            layout: self.layout,
            word: start..start + original.len(),
            caret: self.caret,
            expected: self.text[start..self.caret].into(),
        })
    }

    /// Commit text and layout together if this field still owns the captured edit.
    pub fn apply(&mut self, snapshot: &Snapshot, target: Layout, replacement: &str) -> bool {
        if !self.focused
            || self.id != snapshot.editor_id
            || self.revision != snapshot.revision
            || self.layout != snapshot.layout
            || self.caret != snapshot.caret
            || self.text.get(snapshot.word.start..snapshot.caret) != Some(&*snapshot.expected)
            || replacement.is_empty()
        {
            return false;
        }
        if self.text.get(snapshot.word.clone()) != Some(replacement) {
            self.text.replace_range(snapshot.word.clone(), replacement);
            self.caret = self.caret - snapshot.word.len() + replacement.len();
        }
        self.layout = target;
        self.revision += 1;
        true
    }
}

fn is_boundary(ch: char) -> bool {
    ch.is_whitespace()
        || matches!(
            ch,
            '.' | ','
                | '!'
                | '?'
                | ';'
                | ':'
                | '('
                | ')'
                | '"'
                | '«'
                | '»'
                | '…'
                | '¿'
                | '¡'
                | '“'
                | '”'
                | '„'
                | '—'
                | '–'
        )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn correction_in_the_middle_preserves_delimiter_and_surrounding_text() {
        let mut editor = Editor::new(Layout::En);
        editor.type_text("🪴 ghbdtn…Résumé");
        assert!(editor.move_caret("🪴 ghbdtn…".len()));
        let snapshot = editor.snapshot_word("ghbdtn", "…").unwrap();
        assert!(editor.apply(&snapshot, Layout::Ru, "привет"));
        editor.type_text("а");
        assert_eq!(editor.text(), "🪴 привет…аRésumé");
        assert_eq!(editor.layout(), Layout::Ru);
        assert!(!editor.apply(&snapshot, Layout::Uk, "привіт"));
    }

    #[test]
    fn new_input_cancels_the_old_word_and_preserves_the_next_key() {
        let mut editor = Editor::new(Layout::En);
        editor.type_text("ghbdtn ");
        let snapshot = editor.snapshot_word("ghbdtn", " ").unwrap();
        editor.type_text("x");
        assert!(!editor.apply(&snapshot, Layout::Ru, "привет"));
        assert_eq!(editor.text(), "ghbdtn x");
        assert_eq!(editor.layout(), Layout::En);
    }

    #[test]
    fn leaving_and_returning_invalidates_a_pending_edit() {
        let mut editor = Editor::new(Layout::En);
        editor.type_text("ghbdtn ");
        let focus_snapshot = editor.snapshot_word("ghbdtn", " ").unwrap();
        editor.set_focus(false);
        editor.type_text("elsewhere");
        assert!(editor.snapshot_word("ghbdtn", " ").is_none());
        editor.set_focus(true);
        assert!(!editor.apply(&focus_snapshot, Layout::Ru, "привет"));

        let caret_snapshot = editor.snapshot_word("ghbdtn", " ").unwrap();
        assert!(editor.move_caret(0));
        assert!(editor.move_caret("ghbdtn ".len()));
        assert!(!editor.apply(&caret_snapshot, Layout::Ru, "привет"));

        let layout_snapshot = editor.snapshot_word("ghbdtn", " ").unwrap();
        editor.set_layout(Layout::De);
        editor.set_layout(Layout::En);
        assert!(!editor.apply(&layout_snapshot, Layout::Ru, "привет"));
        assert_eq!(editor.text(), "ghbdtn ");
        assert_eq!(editor.layout(), Layout::En);
    }

    #[test]
    fn capture_requires_the_exact_suffix_and_a_valid_caret() {
        let mut editor = Editor::new(Layout::En);
        editor.type_text("x_кофе\r\n");
        assert!(!editor.move_caret(3)); // Inside the two-byte к.
        assert!(!editor.move_caret(100));
        assert!(editor.snapshot_word("кофе", "\r\n").is_none());
        assert!(editor.snapshot_word("x_кофе", "!").is_none());
        assert!(editor.snapshot_word("x_кофе", "").is_none());
        assert!(editor.snapshot_word("x_к", "офе\r\n").is_none());
        assert!(editor.snapshot_word("", "\r\n").is_none());
        assert!(editor.snapshot_word("x_кофе", "\r\n").is_some());
    }

    #[test]
    fn arrows_step_over_unicode_scalars_and_cancel_even_at_the_edge() {
        let mut editor = Editor::new(Layout::En);
        editor.type_text("Привіт ");
        let snapshot = editor.snapshot_word("Привіт", " ").unwrap();
        editor.right();
        assert!(!editor.apply(&snapshot, Layout::Uk, "привіт"));
        editor.left();
        editor.left();
        editor.right();
        editor.type_text("!");
        assert_eq!(editor.text(), "Привіт! ");
    }

    #[test]
    fn snapshots_belong_to_one_editor_and_can_only_commit_once() {
        let mut first = Editor::new(Layout::En);
        let mut second = Editor::new(Layout::En);
        first.type_text("ghbdtn ");
        second.type_text("ghbdtn ");
        let snapshot = first.snapshot_word("ghbdtn", " ").unwrap();
        assert!(!second.apply(&snapshot, Layout::Ru, "привет"));
        assert!(first.apply(&snapshot, Layout::Ru, "привет"));
        assert!(!first.apply(&snapshot, Layout::Uk, "привіт"));
        assert_eq!(second.text(), "ghbdtn ");
        assert_eq!(second.layout(), Layout::En);
    }
}
