# Snowdrift for Windows

Released (1.1): see the main [README](../README.md). The original plan: [../docs/windows-plan.md](../docs/windows-plan.md).

In progress: [Phase 1 — Windows 1.2.x](../docs/windows-phase-1.md), including the upgrade, desktop and performance checks.

Build on the current Windows test machine: `build.ps1` expects the Rust GNU toolchain in `F:\snowdrift\rust` and this folder in `F:\snowdrift\src`. It sets up the build for that PowerShell process only.

## Development checks

On Windows with Rust installed, from `windows/`:

```powershell
cargo build --release --target x86_64-pc-windows-gnu
$exe = '.\target\x86_64-pc-windows-gnu\release\snowdrift.exe'
& $exe --selftest | Out-String
& $exe --track-test | Out-String
& $exe --render-test render.bmp | Out-String
```

On macOS or Linux, run the same Rust simulation, collection and CPU warning checks with
Rust 1.88+ from `windows/` (no Windows libraries or Cargo downloads needed):

```sh
rustc --edition=2024 --test src/core_test.rs -o "${TMPDIR:-/tmp}/snowdrift-core-test"
"${TMPDIR:-/tmp}/snowdrift-core-test"
```

If only `rustup` is on the path, use `rustup run stable rustc` in the first command. The
[desktop checks](../docs/windows-phase-1.md#windows-checks) still need Windows.
