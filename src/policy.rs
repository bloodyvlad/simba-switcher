//! Global pause and per-application rules. An app is identified by the stable
//! identifier supplied by its adapter. Identifiers are matched exactly.

use std::collections::HashMap;

use crate::layout::Layout;

enum AppRule {
    Excluded,
    Preferred(Layout),
}

pub struct AppPolicy {
    selected: Vec<Layout>,
    paused: bool,
    rules: HashMap<String, AppRule>,
}

impl AppPolicy {
    pub fn new(selected: &[Layout]) -> Self {
        Self {
            selected: selected.to_vec(),
            paused: false,
            rules: HashMap::new(),
        }
    }

    /// Pausing suspends both word correction and layout selection on focus.
    /// Rules are retained for when the user resumes.
    pub fn set_paused(&mut self, paused: bool) {
        self.paused = paused;
    }

    pub fn paused(&self) -> bool {
        self.paused
    }

    /// Disable automatic actions in this app, replacing any preferred layout.
    pub fn exclude(&mut self, app: &str) {
        self.rules.insert(app.to_owned(), AppRule::Excluded);
    }

    /// Set a layout to select when this app gains focus. The binding replaces
    /// any previous rule and suppresses word correction in the app. An invalid
    /// layout leaves the previous rule intact.
    pub fn bind(&mut self, app: &str, layout: Layout) -> Result<(), String> {
        if !self.selected.contains(&layout) {
            return Err(format!("layout {layout} is outside the selected set"));
        }
        self.rules
            .insert(app.to_owned(), AppRule::Preferred(layout));
        Ok(())
    }

    /// Remove either type of rule and return the app to the global policy.
    pub fn clear(&mut self, app: &str) {
        self.rules.remove(app);
    }

    pub fn allows_auto(&self, app: &str) -> bool {
        !self.paused && !self.rules.contains_key(app)
    }

    /// Consult only on app activation. After activation the user can switch
    /// layouts manually until the app next gains focus.
    pub fn preferred_layout(&self, app: &str) -> Option<Layout> {
        if self.paused {
            return None;
        }
        match self.rules.get(app) {
            Some(AppRule::Preferred(layout)) => Some(*layout),
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Layout::{De, En, Es, Ru};

    #[test]
    fn app_rules_replace_each_other_and_clear_independently() {
        let mut policy = AppPolicy::new(&[En, Es, De]);
        assert!(policy.allows_auto("editor"));
        assert_eq!(policy.preferred_layout("editor"), None);

        policy.exclude("editor");
        assert!(!policy.allows_auto("editor"));
        assert_eq!(policy.preferred_layout("editor"), None);
        assert!(policy.allows_auto("editor.preview"));

        policy.bind("editor", Es).unwrap();
        policy.bind("chat", De).unwrap();
        assert_eq!(policy.preferred_layout("editor"), Some(Es));
        assert!(!policy.allows_auto("editor"));

        policy.exclude("editor");
        assert_eq!(policy.preferred_layout("editor"), None);
        policy.clear("editor");
        assert!(policy.allows_auto("editor"));
        assert_eq!(policy.preferred_layout("chat"), Some(De));
    }

    #[test]
    fn invalid_binding_preserves_the_previous_rule() {
        let mut policy = AppPolicy::new(&[En, Es]);
        policy.bind("chat", Es).unwrap();
        assert!(policy.bind("chat", Ru).is_err());
        assert_eq!(policy.preferred_layout("chat"), Some(Es));
        assert!(policy.bind("mail", Ru).is_err());
        assert!(policy.allows_auto("mail"));
    }

    #[test]
    fn pause_suspends_all_apps_and_resume_restores_their_rules() {
        let mut policy = AppPolicy::new(&[En, Es]);
        policy.exclude("editor");
        policy.bind("chat", Es).unwrap();
        policy.set_paused(true);
        assert!(policy.paused());
        for app in ["notes", "editor", "chat"] {
            assert!(!policy.allows_auto(app));
            assert_eq!(policy.preferred_layout(app), None);
        }
        policy.set_paused(false);
        assert!(!policy.paused());
        assert!(policy.allows_auto("notes"));
        assert!(!policy.allows_auto("editor"));
        assert!(!policy.allows_auto("chat"));
        assert_eq!(policy.preferred_layout("chat"), Some(Es));
    }
}
