//! Hardware media keys use one registration thread and emit one action per press.
use std::sync::{
    atomic::{AtomicBool, AtomicU32, Ordering},
    Arc,
};

pub(crate) struct MediaKeys {
    stop: Arc<AtomicBool>,
    #[cfg(windows)]
    thread_id: Arc<AtomicU32>,
    thread: Option<std::thread::JoinHandle<()>>,
}
impl Drop for MediaKeys {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        #[cfg(windows)]
        {
            let tid = self.thread_id.load(Ordering::Acquire);
            if tid != 0 {
                unsafe {
                    use windows_sys::Win32::UI::WindowsAndMessaging::{PostThreadMessageW, WM_NULL};
                    PostThreadMessageW(tid, WM_NULL, 0, 0);
                }
            }
        }
        if let Some(thread) = self.thread.take() {
            if thread.thread().id() != std::thread::current().id() {
                let _ = thread.join();
            }
        }
    }
}
pub(crate) fn start(
    enabled: Arc<AtomicBool>,
    handler: impl Fn(&'static str) + Send + 'static,
) -> MediaKeys {
    let stop = Arc::new(AtomicBool::new(false));
    #[cfg(windows)]
    let thread_id = Arc::new(AtomicU32::new(0));
    let thread;
    #[cfg(windows)]
    {
        let finish = stop.clone();
        let tid_slot = thread_id.clone();
        thread = Some(std::thread::spawn(move || {
            use windows_sys::Win32::{
                System::Threading::GetCurrentThreadId,
                UI::{
                    Input::KeyboardAndMouse::{
                        RegisterHotKey, UnregisterHotKey, MOD_NOREPEAT, VK_MEDIA_NEXT_TRACK,
                        VK_MEDIA_PLAY_PAUSE, VK_MEDIA_PREV_TRACK,
                    },
                    WindowsAndMessaging::{
                        MsgWaitForMultipleObjects, PeekMessageW, MSG, PM_REMOVE, QS_ALLINPUT,
                        WM_HOTKEY,
                    },
                },
            };
            tid_slot.store(unsafe { GetCurrentThreadId() }, Ordering::Release);
            let keys = [
                (1, VK_MEDIA_PLAY_PAUSE, "toggle"),
                (2, VK_MEDIA_NEXT_TRACK, "next"),
                (3, VK_MEDIA_PREV_TRACK, "previous"),
            ];
            let mut registered = [false; 3];
            let mut configured = None;
            while !finish.load(Ordering::Acquire) {
                let wanted = enabled.load(Ordering::Relaxed);
                if configured != Some(wanted) {
                    for (index, (id, key, _)) in keys.iter().enumerate() {
                        unsafe {
                            if registered[index] {
                                UnregisterHotKey(std::ptr::null_mut(), *id);
                                registered[index] = false;
                            }
                            if wanted {
                                registered[index] = RegisterHotKey(
                                    std::ptr::null_mut(),
                                    *id,
                                    MOD_NOREPEAT,
                                    u32::from(*key),
                                ) != 0;
                            }
                        }
                    }
                    if wanted && registered.iter().any(|value| !*value) {
                        handler("registration-error");
                    }
                    configured = Some(wanted);
                }
                let mut message: MSG = unsafe { std::mem::zeroed() };
                while unsafe {
                    PeekMessageW(&mut message, std::ptr::null_mut(), 0, 0, PM_REMOVE)
                } != 0
                {
                    if message.message == WM_HOTKEY && wanted {
                        if let Some((_, (_, _, action))) =
                            keys.iter().enumerate().find(|(index, (id, _, _))| {
                                registered[*index] && *id as usize == message.wParam
                            })
                        {
                            handler(action);
                        }
                    }
                }
                if !finish.load(Ordering::Acquire) {
                    // Block at 0% CPU until a hotkey or shutdown message arrives.
                    unsafe {
                        MsgWaitForMultipleObjects(0, std::ptr::null(), 0, 500, QS_ALLINPUT);
                    }
                }
            }
            tid_slot.store(0, Ordering::Release);
            for (index, (id, _, _)) in keys.iter().enumerate() {
                if registered[index] {
                    unsafe {
                        UnregisterHotKey(std::ptr::null_mut(), *id);
                    }
                }
            }
        }));
    }
    #[cfg(not(windows))]
    {
        let _ = (enabled, handler);
        thread = None;
    }
    MediaKeys {
        stop,
        #[cfg(windows)]
        thread_id,
        thread,
    }
}
