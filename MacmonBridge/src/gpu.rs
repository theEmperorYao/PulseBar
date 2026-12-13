// Adapted from macmon 0.12.2 src/app/procs.rs, MIT, © 2024 vladkens.
use core_foundation::array::CFArray;
use core_foundation::base::{CFAllocatorRef, CFType, CFTypeRef, TCFType, kCFAllocatorDefault};
use core_foundation::dictionary::{CFDictionary, CFDictionaryRef};
use core_foundation::number::CFNumber;
use core_foundation::string::{CFString, CFStringRef};
use std::ffi::CStr;
use std::{
    collections::HashMap,
    ffi::{c_char, c_int, c_void},
    mem,
};
#[link(name = "IOKit", kind = "framework")]
#[rustfmt::skip]
unsafe extern "C" {
  fn IOServiceMatching(name: *const c_char) -> CFDictionaryRef;
  fn IOServiceGetMatchingServices(main_port: u32, matching: CFDictionaryRef, existing: *mut u32) -> c_int;
  fn IORegistryEntryGetChildIterator(entry: u32, plane: *const c_char, iterator: *mut u32) -> c_int;
  fn IORegistryEntryGetRegistryEntryID(entry: u32, id: *mut u64) -> c_int;
  fn IORegistryEntryCreateCFProperty(entry: u32, key: CFStringRef, allocator: CFAllocatorRef, options: u32) -> CFTypeRef;
  fn IOIteratorNext(iterator: u32) -> u32;
  fn IOIteratorIsValid(iterator: u32) -> c_int;
  fn IOObjectRelease(object: u32) -> u32;
}
/// GPU share of `gpu_ns` GPU time in `elapsed_ns`.
fn gpu_pct(gpu_ns: u64, elapsed_ns: u64) -> f32 {
    match elapsed_ns {
        0 => 0.0,
        _ => (gpu_ns as f64 / elapsed_ns as f64 * 100.0).min(100.0) as f32,
    }
}

/// Share of `gpu_w`, the GPU power of the interval, for `gpu_ns` of the `total_ns` GPU time of
/// all processes. Clients busy at once add up to more than the interval, so shares of the time,
/// not GPU%, never bill more than the GPU drew.
fn gpu_share(gpu_w: f32, gpu_ns: u64, total_ns: u64) -> f32 {
    match total_ns {
        0 => 0.0,
        _ => (gpu_w as f64 * gpu_ns as f64 / total_ns as f64) as f32,
    }
}
/// `PROC_PIDTBSDINFO` of `pid`; `None` for other users' processes and gone ones.
pub(crate) fn bsd_info(pid: i32) -> Option<libc::proc_bsdinfo> {
    let mut info: libc::proc_bsdinfo = unsafe { mem::zeroed() };
    let size = mem::size_of::<libc::proc_bsdinfo>() as c_int;
    let ptr = &mut info as *mut libc::proc_bsdinfo as *mut c_void;
    let read = unsafe { libc::proc_pidinfo(pid, libc::PROC_PIDTBSDINFO, 0, ptr, size) };
    (read == size).then_some(info)
}
/// Number made of ASCII digits only (`str::parse` also accepts a leading `+`).
fn digits(s: &str) -> Option<u64> {
    if s.is_empty() || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    s.parse().ok()
}
// MARK: GPU

/// IOKit object handle, released on drop.
struct IoObject(u32);

impl Drop for IoObject {
    fn drop(&mut self) {
        if self.0 != 0 {
            unsafe { IOObjectRelease(self.0) };
        }
    }
}

impl IoObject {
    /// Copy of a registry entry property, None when it's missing.
    fn property(&self, key: &CFString) -> Option<CFType> {
        let key = key.as_concrete_TypeRef();
        let value = unsafe { IORegistryEntryCreateCFProperty(self.0, key, kCFAllocatorDefault, 0) };
        (!value.is_null()).then(|| unsafe { CFType::wrap_under_create_rule(value) })
    }

    /// Registry entry ID, unique for the entry's lifetime.
    fn id(&self) -> Option<u64> {
        let mut id = 0;
        (unsafe { IORegistryEntryGetRegistryEntryID(self.0, &mut id) } == 0).then_some(id)
    }
}

/// IOKit iterator yielding owned objects.
struct IoIter(IoObject);

impl IoIter {
    /// False when the registry changed during iteration and objects may have been skipped.
    fn is_valid(&self) -> bool {
        unsafe { IOIteratorIsValid(self.0.0) != 0 }
    }
}

impl Iterator for IoIter {
    type Item = IoObject;

    fn next(&mut self) -> Option<IoObject> {
        let next = unsafe { IOIteratorNext(self.0.0) };
        (next != 0).then_some(IoObject(next))
    }
}

/// Services of an IOKit class, its subclasses included.
fn matching_services(class: &CStr) -> Option<IoIter> {
    let matching = unsafe { IOServiceMatching(class.as_ptr()) };
    if matching.is_null() {
        return None;
    }

    let mut iter = 0;
    // Takes ownership of `matching`.
    let ret = unsafe { IOServiceGetMatchingServices(0, matching, &mut iter) };
    (ret == 0).then_some(IoIter(IoObject(iter)))
}

/// Children of a registry entry in the service plane.
fn children(entry: &IoObject) -> Option<IoIter> {
    let mut iter = 0;
    let ret = unsafe { IORegistryEntryGetChildIterator(entry.0, c"IOService".as_ptr(), &mut iter) };
    (ret == 0).then_some(IoIter(IoObject(iter)))
}

/// Pid from a user client's `IOUserClientCreator`: `"pid 631, WindowServer"`.
fn parse_creator(creator: &str) -> Option<i32> {
    let rest = creator.strip_prefix("pid ")?;
    let pid = rest.split_once(',').map_or(rest, |(pid, _)| pid);
    digits(pid).and_then(|pid| i32::try_from(pid).ok())
}

/// Total `accumulatedGPUTime` (ns) of a client's `AppUsage`, an array with one dict per command
/// queue. Entries without a non-negative number are skipped.
fn app_usage_ns(usage: &CFType) -> u64 {
    let Some(entries) = usage.downcast::<CFArray>() else {
        return 0;
    };
    let key = CFString::from_static_string("accumulatedGPUTime");

    let entry_ns = |entry: *const c_void| {
        let entry = (!entry.is_null()).then(|| unsafe { CFType::wrap_under_get_rule(entry) })?;
        let entry = entry.downcast_into::<CFDictionary>()?;
        let value = *entry.find(key.as_CFTypeRef())?;
        let value = (!value.is_null()).then(|| unsafe { CFType::wrap_under_get_rule(value) })?;
        u64::try_from(value.downcast_into::<CFNumber>()?.to_i64()?).ok()
    };
    entries
        .iter()
        .filter_map(|entry| entry_ns(*entry))
        .fold(0, u64::saturating_add)
}

/// `(entry ID, pid, GPU time in ns)` of every GPU user client. The clients are unregistered
/// children of the `IOAccelerator` services, so they're only found by walking the service plane.
fn read_gpu_clients() -> Option<Vec<(u64, i32, u64)>> {
    let creator_key = CFString::from_static_string("IOUserClientCreator");
    let usage_key = CFString::from_static_string("AppUsage");
    let mut clients = Vec::new();

    for gpu in matching_services(c"IOAccelerator")? {
        // Clients come and go; a registry change mid-walk invalidates the iterator, so walk again.
        walk_until_consistent(&mut clients, 3, |clients| {
            let mut iter = children(&gpu)?;
            for client in iter.by_ref() {
                let creator = client
                    .property(&creator_key)
                    .and_then(|v| v.downcast_into::<CFString>());
                let Some(pid) = creator.and_then(|creator| parse_creator(&creator.to_string()))
                else {
                    continue;
                };
                let Some(id) = client.id() else { continue };
                let gpu_ns = client
                    .property(&usage_key)
                    .map_or(0, |usage| app_usage_ns(&usage));
                clients.push((id, pid, gpu_ns));
            }
            Some(iter.is_valid())
        })?;
    }

    Some(clients)
}

/// Runs `walk` (it adds items to `items` and returns whether the walk was consistent) up to
/// `attempts` times, until a walk is consistent; the items of an inconsistent walk are dropped,
/// except the last one's. `None` from `walk` stops it.
fn walk_until_consistent<T>(
    items: &mut Vec<T>,
    attempts: usize,
    mut walk: impl FnMut(&mut Vec<T>) -> Option<bool>,
) -> Option<()> {
    for attempt in 1..=attempts {
        let start = items.len();
        if walk(items)? || attempt == attempts {
            break;
        }
        items.truncate(start);
    }
    Some(())
}

#[derive(Default)]
pub struct Clients(HashMap<u64, (i32, u64)>);

impl Clients {
    pub fn sample(&mut self, elapsed: u64, watts: f32) -> Option<Vec<serde_json::Value>> {
        let clients = read_gpu_clients()?;
        let mut next = HashMap::new();
        let mut times = HashMap::<i32, u64>::new();
        for (id, pid, time) in clients {
            if let Some(&(old_pid, last)) = self.0.get(&id) {
                if old_pid == pid && time >= last {
                    *times.entry(pid).or_default() += time - last;
                }
            }
            next.insert(id, (pid, time));
        }
        self.0 = next;
        let total = times.values().sum();
        Some(times.into_iter().filter_map(|(pid,ns)| {
            let info = bsd_info(pid)?;
            Some(serde_json::json!({
                "pid":pid, "uid":info.pbi_uid, "start":info.pbi_start_tvsec*1000000+info.pbi_start_tvusec,
                "percent":gpu_pct(ns,elapsed), "watts":gpu_share(watts,ns,total)
            }))
        }).collect())
    }
}
