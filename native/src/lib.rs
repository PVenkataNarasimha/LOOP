pub mod api;
pub mod host;
pub mod utils;

use std::ffi::{c_char, CStr, CString};

/// # Safety
/// `input` must be a valid NUL-terminated string. Free the result with `loop_free`.
#[no_mangle]
pub unsafe extern "C" fn loop_call(input: *const c_char) -> *mut c_char {
    let out = std::panic::catch_unwind(|| {
        if input.is_null() {
            return r#"{"error":"null input"}"#.to_string();
        }
        host::call(&CStr::from_ptr(input).to_string_lossy())
    })
    .unwrap_or_else(|_| r#"{"error":"native panic"}"#.to_string());
    CString::new(out).unwrap_or_default().into_raw()
}

/// # Safety
/// `s` must come from `loop_call` and be freed once.
#[no_mangle]
pub unsafe extern "C" fn loop_free(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}
