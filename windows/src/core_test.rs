//! Run the Windows simulation checks on a non-Windows development machine with rustc alone.
//! See windows/README.md. OS, GPU and tray checks still require the Windows executable.
#![allow(dead_code)]

mod atlas;
mod load;
mod model;
mod physics;
mod selftest;
mod settings;
mod snowpack;
mod visit;

#[test]
fn windows_core() {
    let failures = selftest::run();
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}
