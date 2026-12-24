//! Live-daemon registry: the FFI handle safety boundary.
//!
//! A handle is NOT a pointer to the daemon. It is a monotonically
//! increasing, never-reused integer id (encoded in the opaque
//! `*mut c_void` the ABI has always returned, and in the `jlong`
//! the JNI bridge passes through). The registry owns an
//! `Arc<Daemon>` per live id; every FFI call clones that `Arc`
//! under the lock before touching daemon state.
//!
//! Why: the previous registry stored raw allocation addresses and
//! `daemon_ref` checked membership, then dereferenced the pointer
//! with an unbounded lifetime. A concurrent `rga_daemon_stop`
//! (Kotlin dream-cycle thread vs Dart UI thread is a real pairing
//! in this app) could unregister and drop the `Box` while another
//! thread was still using the reference — a use-after-free the
//! membership check did not prevent. It also had the ABA shape:
//! a stopped handle's address could be reused by the next daemon,
//! resurrecting a stale handle as a valid one. Ids + `Arc` close
//! both: stopping removes the id (later calls fail explicitly),
//! in-flight calls keep the daemon alive until they finish, and
//! a stale id can never name a later daemon.

use parking_lot::RwLock;
use std::collections::HashMap;
use std::ffi::c_void;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, OnceLock};

use crate::Daemon;

static LIVE: OnceLock<RwLock<HashMap<u64, Arc<Daemon>>>> = OnceLock::new();
static NEXT_ID: AtomicU64 = AtomicU64::new(1);

fn live() -> &'static RwLock<HashMap<u64, Arc<Daemon>>> {
    LIVE.get_or_init(|| RwLock::new(HashMap::new()))
}

fn id_of(h: *mut c_void) -> Option<u64> {
    let id = h as usize as u64;
    if id == 0 { None } else { Some(id) }
}

/// Register a daemon and return its opaque handle. Ids increase
/// monotonically for the life of the process and are never reused,
/// so a stopped handle stays invalid forever.
pub fn register(daemon: Arc<Daemon>) -> *mut c_void {
    let mut g = live().write();
    loop {
        let id = NEXT_ID.fetch_add(1, Ordering::SeqCst);
        if id != 0 && !g.contains_key(&id) {
            g.insert(id, daemon);
            return id as usize as *mut c_void;
        }
    }
}

/// Clone the `Arc` for a live handle, or `None` for a null,
/// unknown, or already-stopped handle. The clone keeps the daemon
/// alive for the whole call even if another thread stops it
/// concurrently.
pub fn get(h: *mut c_void) -> Option<Arc<Daemon>> {
    let id = id_of(h)?;
    live().read().get(&id).cloned()
}

pub fn is_live(h: *mut c_void) -> bool {
    match id_of(h) {
        Some(id) => live().read().contains_key(&id),
        None => false,
    }
}

/// Remove a handle. Returns true exactly once per registered
/// handle; a second stop (or an unknown handle) is a safe no-op.
/// In-flight calls holding a clone keep the daemon alive until
/// they return.
pub fn unregister(h: *mut c_void) -> bool {
    let Some(id) = id_of(h) else { return false };
    live().write().remove(&id).is_some()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn daemon() -> Arc<Daemon> {
        Arc::new(Daemon::new("{}").unwrap())
    }

    #[test]
    fn register_get_unregister_cycle() {
        let h = register(daemon());
        assert!(!h.is_null());
        assert!(is_live(h));
        assert!(get(h).is_some());
        assert!(unregister(h));
        assert!(!is_live(h));
        assert!(get(h).is_none());
        assert!(!unregister(h));
    }

    #[test]
    fn null_and_unknown_are_never_live() {
        assert!(!is_live(std::ptr::null_mut()));
        assert!(get(std::ptr::null_mut()).is_none());
        assert!(!unregister(std::ptr::null_mut()));
        let unknown = 0xDEAD_BEEFusize as *mut c_void;
        assert!(!is_live(unknown));
        assert!(get(unknown).is_none());
        assert!(!unregister(unknown));
    }

    #[test]
    fn stopped_handle_never_names_a_later_daemon() {
        let first = register(daemon());
        assert!(unregister(first));
        let second = register(daemon());
        assert_ne!(first, second);
        assert!(get(first).is_none(), "stale handle must stay invalid");
        assert!(get(second).is_some());
        assert!(unregister(second));
    }

    #[test]
    fn in_flight_clone_survives_concurrent_stop() {
        let d = daemon();
        let weak = Arc::downgrade(&d);
        let h = register(d);
        let in_flight = get(h).expect("live handle");
        assert!(unregister(h));
        assert!(weak.upgrade().is_some(), "in-flight clone keeps it alive");
        assert_eq!(in_flight.tick(), 1);
        drop(in_flight);
        assert!(weak.upgrade().is_none(), "last clone drops the daemon");
    }
}
