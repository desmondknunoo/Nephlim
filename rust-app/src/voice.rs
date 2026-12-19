#[cfg(all(target_os = "macos", feature = "mac-dictation"))]
extern "C" {
    fn nephlim_voice(command: i32, out: *mut i8, size: i32);
    fn nephlim_speak(selection: i32, text: *const i8) -> i32;
}
pub const AVAILABLE: bool = cfg!(all(target_os = "macos", feature = "mac-dictation"));
pub fn record(command: i32) -> (String, String) {
    #[cfg(all(target_os = "macos", feature = "mac-dictation"))]
    {
        let mut data = [0u8; 32768];
        // Called on the UI thread. Swift copies a NUL-terminated snapshot into our buffer.
        unsafe {
            nephlim_voice(command, data.as_mut_ptr().cast(), data.len() as i32);
        }
        if let Ok(snapshot) = std::ffi::CStr::from_bytes_until_nul(&data) {
            if let Some((state, text)) = snapshot.to_string_lossy().split_once('\n') {
                return (state.into(), text.into());
            }
        }
    }
    let _ = command;
    (
        "error".into(),
        "Open the bundled Nephlim app for dictation.".into(),
    )
}
pub fn speak(selection: i32, text: Option<&str>) -> bool {
    #[cfg(all(target_os = "macos", feature = "mac-dictation"))]
    {
        let string = text.and_then(|s| std::ffi::CString::new(s).ok());
        // Swift copies the message before returning.
        unsafe {
            nephlim_speak(
                selection,
                string.as_ref().map_or(std::ptr::null(), |s| s.as_ptr()),
            ) != 0
        }
    }
    #[cfg(not(all(target_os = "macos", feature = "mac-dictation")))]
    {
        let _ = (selection, text);
        false
    }
}

#[cfg(all(target_os = "macos", feature = "mac-dictation"))]
extern "C" {
    fn nephlim_hotkey() -> i32;
    fn nephlim_desktop(op: *const i8, text: *const i8, output: *mut i8, size: i32);
}
pub fn hotkey() -> i32 {
    #[cfg(all(target_os = "macos", feature = "mac-dictation"))]
    unsafe {
        nephlim_hotkey()
    }
    #[cfg(not(all(target_os = "macos", feature = "mac-dictation")))]
    {
        -1
    }
}
pub fn desktop(op: &str, text: &str) -> String {
    #[cfg(all(target_os = "macos", feature = "mac-dictation"))]
    {
        let mut data = [0u8; 2048];
        let (Ok(op), Ok(text)) = (std::ffi::CString::new(op), std::ffi::CString::new(text)) else {
            return "Invalid command".into();
        };
        unsafe {
            nephlim_desktop(
                op.as_ptr(),
                text.as_ptr(),
                data.as_mut_ptr().cast(),
                data.len() as i32,
            );
        }
        if let Ok(s) = std::ffi::CStr::from_bytes_until_nul(&data) {
            return s.to_string_lossy().into_owned();
        }
    }
    let _ = (op, text);
    "Desktop adapter unavailable".into()
}
