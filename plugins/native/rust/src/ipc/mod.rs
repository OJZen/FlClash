#[cfg(any(target_os = "linux", target_os = "macos", windows))]
mod access;
#[cfg(any(target_os = "linux", target_os = "macos", windows))]
mod frame;
#[cfg(any(target_os = "linux", target_os = "macos", windows))]
mod outbox;
#[cfg(any(target_os = "linux", target_os = "macos", windows))]
mod server;
#[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
mod unsupported;

#[cfg(any(target_os = "linux", target_os = "macos", windows))]
pub use server::Server;
#[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
pub use unsupported::Server;

#[cfg_attr(
    not(any(target_os = "linux", target_os = "macos", windows)),
    allow(dead_code)
)]
#[derive(Debug, PartialEq, Eq)]
pub enum Event {
    /// `connection` is never reused within the process.
    Connected {
        pid: Option<u32>,
        connection: u64,
    },
    Message(Vec<u8>),
    Disconnected {
        error: Option<String>,
    },
    Failed(String),
}

/// Returns false once nobody listens any more, which ends the server.
pub type EventSink = Box<dyn Fn(Event) -> bool + Send>;
