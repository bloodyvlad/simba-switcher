use crate::{detector::Detector, layout::Layout};
use std::{
    ffi::{c_char, CStr},
    sync::OnceLock,
};

/// The caller supplies a NUL-terminated UTF-8 word. The bit contract is in
/// macos/NativeLexicon.h. All layout rendering stays with the native adapter.
#[no_mangle]
pub unsafe extern "C" fn otc_lexical_evidence(word: *const c_char) -> u32 {
    if word.is_null() {
        return 1 << 8;
    }
    let Ok(text) = (unsafe { CStr::from_ptr(word) }).to_str() else {
        return 1 << 8;
    };
    static LEXICON: OnceLock<Detector> = OnceLock::new();
    LEXICON
        .get_or_init(|| {
            Detector::new(vec![
                Layout::En,
                Layout::Es,
                Layout::De,
                Layout::Uk,
                Layout::Ru,
            ])
            .expect("fixed unique language selection")
        })
        .lexical_evidence(text)
}
