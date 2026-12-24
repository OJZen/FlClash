#[cfg(any(target_os = "linux", target_os = "macos", windows))]
mod keys;
#[cfg(any(target_os = "linux", target_os = "macos", windows))]
mod owner;
#[cfg(any(target_os = "linux", target_os = "macos", windows))]
mod service;
#[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
mod unsupported;

#[cfg(any(target_os = "linux", target_os = "macos", windows))]
pub use service::{listen, set_hot_keys};
#[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
pub use unsupported::{listen, set_hot_keys};
