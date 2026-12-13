mod gpu;
use macmon::Sampler;
use std::{
    ffi::{CString, c_char},
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
    time::Instant,
};

pub struct Session {
    sampler: Sampler,
    clients: gpu::Clients,
    last: Instant,
    failed: bool,
}

#[unsafe(no_mangle)]
pub extern "C" fn pulse_macmon_create() -> *mut Session {
    catch_unwind(|| {
        Sampler::with_clpc().ok().map(|sampler| {
            Box::into_raw(Box::new(Session {
                sampler,
                clients: gpu::Clients::default(),
                last: Instant::now(),
                failed: false,
            }))
        })
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

/// # Safety
/// The handle must belong to the caller's serial sampling queue. Free results with pulse_macmon_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pulse_macmon_read(handle: *mut Session, collect_clients: bool) -> *mut c_char {
    let Some(s) = (unsafe { handle.as_mut() }) else {
        return ptr::null_mut();
    };
    if s.failed {
        return ptr::null_mut();
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        let m = s.sampler.get_chip_metrics_now().ok()?;
        let now = Instant::now();
        let elapsed = now.duration_since(s.last).as_nanos() as u64;
        s.last = now;
        let clients = if collect_clients {
            s.clients.sample(elapsed, m.gpu_power)
        } else {
            None
        };
        if clients.is_none() {
            s.clients = gpu::Clients::default();
        }
        let data = serde_json::json!({
            "tiers":m.cpu_tiers, "gpuMHz":m.gpu_freq_mhz, "gpuActive":m.gpu_active_ratio,
            "gpuScaled":m.gpu_scaled_ratio, "clients":clients,
            "watts":{"CPU":m.cpu_power,"GPU":m.gpu_power,"ANE":m.ane_power,"DRAM":m.ram_power,
                "DCS":m.dcs_power,"Media":m.media_power,"Chip":m.chip_power,"System":m.sys_power}
        });
        CString::new(data.to_string()).ok().map(CString::into_raw)
    }));
    if result.is_err() {
        s.failed = true;
    }
    result.ok().flatten().unwrap_or(ptr::null_mut())
}

/// # Safety
/// Pass a non-null output from pulse_macmon_read exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pulse_macmon_free(p: *mut c_char) {
    if !p.is_null() {
        unsafe { drop(CString::from_raw(p)) }
    }
}

/// # Safety
/// Pass a live handle only once, after the final read.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pulse_macmon_destroy(p: *mut Session) {
    if !p.is_null() {
        let _ = catch_unwind(|| unsafe { drop(Box::from_raw(p)) });
    }
}
