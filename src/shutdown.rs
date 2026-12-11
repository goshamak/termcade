//! A caught termination follows the ordinary render-loop exit, restoring the terminal.
#[cfg(unix)]
mod platform {
    use signal_hook::{
        SigId,
        consts::{SIGHUP, SIGINT, SIGTERM},
        flag, low_level,
    };
    use std::{
        io,
        sync::{
            Arc,
            atomic::{AtomicBool, Ordering},
        },
    };
    pub struct Shutdown {
        requested: Arc<AtomicBool>,
        hooks: Vec<SigId>,
    }
    impl Shutdown {
        pub fn arm() -> io::Result<Self> {
            let mut this = Self {
                requested: Arc::new(AtomicBool::new(false)),
                hooks: vec![],
            };
            for signal in [SIGHUP, SIGINT, SIGTERM] {
                this.hooks
                    .push(flag::register(signal, this.requested.clone())?);
            }
            Ok(this)
        }
        pub fn requested(&self) -> bool {
            self.requested.load(Ordering::Relaxed)
        }
    }
    impl Drop for Shutdown {
        fn drop(&mut self) {
            for hook in self.hooks.drain(..) {
                low_level::unregister(hook);
            }
        }
    }
}
#[cfg(not(unix))]
mod platform {
    pub struct Shutdown;
    impl Shutdown {
        pub fn arm() -> std::io::Result<Self> {
            Ok(Self)
        }
        pub fn requested(&self) -> bool {
            false
        }
    }
}
pub use platform::Shutdown;
