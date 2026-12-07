use std::collections::HashMap;

use crate::{detector::Detector, editor::Editor, layout::Layout, policy::AppPolicy};

struct Field {
    editor: Editor,
    skip_word: bool,
}

impl Field {
    fn new(layout: Layout) -> Self {
        Self {
            editor: Editor::new(layout),
            skip_word: false,
        }
    }
}

/// Each application has one simulated field. The current keyboard layout is
/// shared across applications unless an active focus binding selects another.
pub struct ReplaySession<'a> {
    detector: &'a Detector,
    policy: AppPolicy,
    app: String,
    current: Field,
    recent_layouts: Vec<Layout>,
    other_fields: HashMap<String, Field>,
    word: String,
}

impl<'a> ReplaySession<'a> {
    pub fn new(detector: &'a Detector, source: Layout) -> Result<Self, String> {
        if !detector.layouts().contains(&source) {
            return Err(format!(
                "starting layout {source} is outside the selected set"
            ));
        }
        Ok(Self {
            detector,
            policy: AppPolicy::new(detector.layouts()),
            app: "default".to_owned(),
            current: Field::new(source),
            recent_layouts: vec![source],
            other_fields: HashMap::new(),
            word: String::new(),
        })
    }

    pub fn editor(&self) -> &Editor {
        &self.current.editor
    }

    pub fn app(&self) -> &str {
        &self.app
    }

    pub fn paused(&self) -> bool {
        self.policy.paused()
    }

    /// Each supported physical key is inserted in order. An unsupported key
    /// stops the sequence with all earlier keys in the field.
    pub fn keys(&mut self, keys: &str) -> Result<(), String> {
        let enabled = self.policy.allows_auto(&self.app);
        for key in keys.chars() {
            let layout = self.current.editor.layout();
            let mut bytes = [0; 4];
            if is_key_boundary(key) {
                let delimiter = key.encode_utf8(&mut bytes);
                self.current.editor.type_text(delimiter);
                if enabled && !self.current.skip_word && !self.word.is_empty() {
                    let original = layout
                        .render(&self.word)
                        .ok_or("cannot render source word")?;
                    if let Some(snapshot) = self.current.editor.snapshot_word(&original, delimiter)
                    {
                        if let Some((target, replacement)) = self.detector.decide_with_recent(
                            layout,
                            &self.word,
                            &self.recent_layouts,
                        ) {
                            if self.current.editor.apply(&snapshot, target, &replacement) {
                                self.observe_layout(target);
                            }
                        }
                    }
                }
                self.current.skip_word = false;
                self.word.clear();
            } else {
                let glyph = layout.render_key(key).ok_or_else(|| {
                    format!("unsupported physical key {key:?} in {layout} for this replay")
                })?;
                self.current.editor.type_text(glyph.encode_utf8(&mut bytes));
                if enabled && !self.current.skip_word {
                    self.word.push(key);
                } else {
                    self.current.skip_word = true;
                }
            }
        }
        Ok(())
    }

    pub fn left(&mut self) {
        self.current.editor.left();
        self.current.skip_word = true;
        self.word.clear();
    }

    pub fn right(&mut self) {
        self.current.editor.right();
        self.current.skip_word = true;
        self.word.clear();
    }

    pub fn pause(&mut self, paused: bool) {
        if self.policy.paused() != paused {
            self.interrupt_word();
            self.policy.set_paused(paused);
        }
    }

    pub fn focus(&mut self, app: &str) {
        if app == self.app {
            return;
        }
        self.interrupt_word();
        let layout = self
            .policy
            .preferred_layout(app)
            .unwrap_or(self.current.editor.layout());
        self.current.editor.set_focus(false);
        let mut next = self
            .other_fields
            .remove(app)
            .unwrap_or_else(|| Field::new(layout));
        next.editor.set_layout(layout);
        next.editor.set_focus(true);
        let previous_app = std::mem::replace(&mut self.app, app.to_owned());
        let previous_field = std::mem::replace(&mut self.current, next);
        self.other_fields.insert(previous_app, previous_field);
        self.observe_layout(layout);
    }

    fn observe_layout(&mut self, layout: Layout) {
        if self.recent_layouts.first() != Some(&layout) {
            self.recent_layouts.retain(|&used| used != layout);
            self.recent_layouts.insert(0, layout);
        }
    }

    pub fn exclude(&mut self, app: &str) {
        let was_enabled = self.policy.allows_auto(app);
        self.policy.exclude(app);
        if app == self.app && was_enabled {
            self.interrupt_word();
        }
    }

    pub fn bind(&mut self, app: &str, layout: Layout) -> Result<(), String> {
        let was_enabled = self.policy.allows_auto(app);
        self.policy.bind(app, layout)?;
        if app == self.app && was_enabled {
            self.interrupt_word();
        }
        Ok(())
    }

    pub fn clear_rule(&mut self, app: &str) {
        let was_enabled = self.policy.allows_auto(app);
        self.policy.clear(app);
        if app == self.app && !was_enabled && self.policy.allows_auto(app) {
            self.interrupt_word();
        }
    }

    fn interrupt_word(&mut self) {
        self.current.editor.cancel_pending();
        if self
            .current
            .editor
            .char_before_caret()
            .is_some_and(|ch| !is_key_boundary(ch))
        {
            self.current.skip_word = true;
        }
        self.word.clear();
    }
}

fn is_key_boundary(key: char) -> bool {
    matches!(key, ' ' | '\t' | '\n')
}

/// Replay US-labelled physical keys in a simulated focused editor. A trailing
/// unfinished word stays as typed until a supported boundary is received.
pub fn replay(detector: &Detector, source: Layout, keys: &str) -> Result<Editor, String> {
    let mut session = ReplaySession::new(detector, source)?;
    session.keys(keys)?;
    Ok(session.current.editor)
}

#[cfg(test)]
mod tests {
    use super::*;
    use Layout::*;

    fn detector() -> Detector {
        Detector::new(vec![En, Es, De, Uk, Ru]).unwrap()
    }

    #[test]
    fn preserves_two_boundaries_and_uses_new_layout_for_next_key() {
        let editor = replay(&detector(), En, "ma;ana  ;").unwrap();
        assert_eq!(editor.text(), "mañana  ñ");
        assert_eq!(editor.layout(), Es);
    }

    #[test]
    fn already_correct_word_selects_language_before_the_next_key() {
        let editor = replay(&detector(), En, "gracias  ;").unwrap();
        assert_eq!(editor.text(), "gracias  ñ");
        assert_eq!(editor.layout(), Es);
    }

    #[test]
    fn handles_a_switch_back_to_english_without_a_second_delimiter() {
        let editor = replay(&detector(), En, "ghbdsn hello\nq").unwrap();
        assert_eq!(editor.text(), "привіт hello\nq");
        assert_eq!(editor.layout(), En);
    }

    #[test]
    fn short_words_follow_layouts_used_by_corrections_and_focus_bindings() {
        let detector = Detector::new(vec![En, Uk, Ru]).unwrap();
        let mut session = ReplaySession::new(&detector, En).unwrap();
        session.keys("ghbdtn hello yt ").unwrap();
        assert_eq!(session.editor().text(), "привет hello не ");
        assert_eq!(session.editor().layout(), Ru);

        session.bind("uk-editor", Uk).unwrap();
        session.focus("uk-editor");
        session.bind("en-editor", En).unwrap();
        session.focus("en-editor");
        session.focus("plain-editor");
        session.keys("yt ").unwrap();
        assert_eq!(session.editor().text(), "не ");
        assert_eq!(session.editor().layout(), Uk);
    }

    #[test]
    fn leaves_unfinished_and_ambiguous_words_alone() {
        let editor = replay(&detector(), En, "ghcr\thotel  sch;n").unwrap();
        assert_eq!(editor.text(), "ghcr\thotel  sch;n");
        assert_eq!(editor.layout(), En);
    }

    #[test]
    fn arrows_keep_the_edited_word_and_rearm_after_one_boundary() {
        let detector = detector();
        let mut session = ReplaySession::new(&detector, En).unwrap();
        session.keys("ghbdt").unwrap();
        session.left();
        session.right();
        session.keys("n ").unwrap();
        assert_eq!(session.editor().text(), "ghbdtn ");
        assert_eq!(session.editor().layout(), En);
        session.keys("ghbdtn ").unwrap();
        assert_eq!(session.editor().text(), "ghbdtn привет ");
        assert_eq!(session.editor().layout(), Ru);
    }

    #[test]
    fn navigation_at_field_edge_suppresses_even_a_recognizable_suffix() {
        let detector = detector();
        let mut session = ReplaySession::new(&detector, En).unwrap();
        session.keys("x.").unwrap();
        session.right();
        session.right();
        session.keys("ghbdtn\tghbdsn ").unwrap();
        assert_eq!(session.editor().text(), "x.ghbdtn\tпривіт ");
        assert_eq!(session.editor().layout(), Uk);
    }

    #[test]
    fn pause_and_resume_never_reconstruct_a_partially_typed_word() {
        let detector = detector();
        let mut session = ReplaySession::new(&detector, En).unwrap();
        session.keys("ghb").unwrap();
        session.pause(true);
        session.keys("dt").unwrap();
        session.pause(false);
        session.keys("n ").unwrap();
        session.pause(true);
        session.keys("ghbdtn ").unwrap();
        session.pause(false);
        session.keys("ghbdtn ").unwrap();
        assert_eq!(session.editor().text(), "ghbdtn ghbdtn привет ");
        assert_eq!(session.editor().layout(), Ru);
    }

    #[test]
    fn refocusing_a_field_keeps_its_text_and_abandons_its_partial_word() {
        let detector = detector();
        let mut session = ReplaySession::new(&detector, En).unwrap();
        session.keys("x.").unwrap();
        session.focus("chat");
        session.keys("hola ").unwrap();
        session.focus("default");
        session.keys("ghbdtn ghbdtn ").unwrap();
        assert_eq!(session.editor().text(), "x.ghbdtn привет ");
        session.focus("chat");
        assert_eq!(session.editor().text(), "hola ");
        assert_eq!(session.editor().layout(), Ru);
    }

    #[test]
    fn app_bindings_change_layout_on_focus_and_exclusions_keep_input_literal() {
        let detector = detector();
        let mut session = ReplaySession::new(&detector, En).unwrap();
        session.bind("mail", Es).unwrap();
        session.focus("mail");
        assert_eq!(session.editor().layout(), Es);
        session.keys("ghbdtn ").unwrap();
        assert_eq!(session.editor().text(), "ghbdtn ");

        session.exclude("mail");
        session.focus("notes");
        assert_eq!(session.editor().layout(), Es);
        session.keys("ghbdtn ").unwrap();
        assert_eq!(session.editor().layout(), Ru);
        session.focus("mail");
        assert_eq!(session.editor().layout(), Ru);
        session.keys("hello ").unwrap();
        assert_eq!(session.editor().text(), "ghbdtn руддщ ");
        session.clear_rule("mail");
        session.keys("hello ").unwrap();
        assert_eq!(session.editor().text(), "ghbdtn руддщ hello ");
        assert_eq!(session.editor().layout(), En);
    }

    #[test]
    fn focus_binding_waits_for_activation_and_stays_suspended_while_paused() {
        let detector = detector();
        let mut session = ReplaySession::new(&detector, En).unwrap();
        session.bind("default", De).unwrap();
        session.focus("default");
        assert_eq!(session.editor().layout(), En);
        session.pause(true);
        session.focus("notes");
        session.focus("default");
        assert_eq!(session.editor().layout(), En);
        session.pause(false);
        assert_eq!(session.editor().layout(), En);
        session.focus("notes");
        session.focus("default");
        assert_eq!(session.editor().layout(), De);
    }
}
