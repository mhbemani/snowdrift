//! Tray warning for sustained CPU pressure. The system share is across all cores; the
//! process share is relative to one core, like --bench. All times use the frame clock.

#[derive(Default)]
pub struct LoadWatch {
    last: Option<(f64, Counters)>,
    next_poll: f64,
    streak: u8,
    quiet_until: f64,
}

#[derive(Clone, Copy)]
pub struct Counters { pub idle: u64, pub total: u64, pub own: u64, pub mb: f64 }
pub struct Sample { pub system: f64, pub own: f64, pub mb: f64, pub notify: bool }

impl LoadWatch {
    /// Paused or opted out: don't poll. Resume with a fresh baseline, keeping the cooldown.
    pub fn pause(&mut self) {
        self.last = None;
        self.next_poll = 0.0;
        self.streak = 0;
    }

    pub fn poll(&mut self, now: f64, threshold: f64, read: impl FnOnce() -> Option<Counters>) -> Option<Sample> {
        if now < self.next_poll { return None; }
        self.next_poll = now + 2.0;
        let Some(cur) = read() else { self.last = None; self.streak = 0; return None };
        let (then, prev) = self.last.replace((now, cur))?;
        let elapsed = now - then;
        let total = cur.total.saturating_sub(prev.total);
        // A long gap (e.g. a modal menu) isn't a string of consecutive busy readings.
        if total == 0 || elapsed > 4.0 || cur.idle < prev.idle || cur.own < prev.own {
            self.streak = 0;
            return None;
        }
        let system = total.saturating_sub(cur.idle - prev.idle) as f64 / total as f64 * 100.0;
        let own = (cur.own - prev.own) as f64 / 1e7 / elapsed * 100.0;
        self.streak = if system >= threshold { (self.streak + 1).min(5) } else { 0 };
        let notify = self.streak == 5 && now >= self.quiet_until;
        if notify { self.streak = 0; self.quiet_until = now + 30.0 * 60.0; }
        Some(Sample { system, own, mb: cur.mb, notify })
    }
}

#[cfg(windows)]
pub fn read() -> Option<Counters> {
    use windows::Win32::Foundation::FILETIME;
    use windows::Win32::System::ProcessStatus::*;
    use windows::Win32::System::Threading::*;
    let ft = |f: FILETIME| (f.dwHighDateTime as u64) << 32 | f.dwLowDateTime as u64;
    let (mut idle, mut kernel, mut user) = (FILETIME::default(), FILETIME::default(), FILETIME::default());
    let (mut c, mut e, mut k, mut u) = Default::default();
    let mut m = PROCESS_MEMORY_COUNTERS { cb: std::mem::size_of::<PROCESS_MEMORY_COUNTERS>() as u32, ..Default::default() };
    unsafe {
        GetSystemTimes(Some(&mut idle), Some(&mut kernel), Some(&mut user)).ok()?;
        GetProcessTimes(GetCurrentProcess(), &mut c, &mut e, &mut k, &mut u).ok()?;
        if !K32GetProcessMemoryInfo(GetCurrentProcess(), &mut m, m.cb).as_bool() { return None; }
    }
    // GetSystemTimes includes idle time in kernel time.
    Some(Counters { idle: ft(idle), total: ft(kernel) + ft(user), own: ft(k) + ft(u), mb: m.WorkingSetSize as f64 / 1_048_576.0 })
}
