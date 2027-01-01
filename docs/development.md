# Snowdrift · building, testing and releasing

[Current handoff](README.md) · [Mac package tests](macos-1.3.md#repeat-locally) · [Windows final checks](windows-phase-4.md#final-checks-for-130)

## Common test cases

| Change | What to check on both platforms |
|---|---|
| Weather or pile depth | Start with a shallow, full pile and switch to Snowstorm. Growth must resume. Editing a preset starts from the weather on screen. Re-selecting Custom restores the remembered five controls. Surface choices, motion and Santa's schedule are independent. |
| Window tracking | Cover/uncover a rear pile, drag, change stacking, minimize/restore and clear while hidden. A non-collecting foreground window still masks snow. Exercise a top against the menu bar, a partly off-screen window and a near-level overlap. |
| Multiple displays | Test negative coordinates and a vertical seam in both enumeration orders. A flake, lump, gift and the resulting surprise must land on the right screen. Use the supporting edge or a point inside the object, not x alone. |
| Pause, sleep or display removal | Move the pointer during the interruption. Resume without plowing the gap, fast-forwarding weather or replaying missed frames. Snow stays manually paused across wake. The next real push still works. |
| Gifts | Even with all settling surfaces disabled, flakes reach the bottom and a manually sent gift lands and opens once. A new cane must be opaque, successfully presented and on top before hiding the pointer. Verify restoration on fade, menu, pause, display changes and quit. |
| UI and power | Test all seven panes, small and default sizes, light/dark and a second launch. Home should animate when visible, freeze when minimized and respect the OS animation setting. Test external power → battery → 20% → 21% → external; compare the desktop and preview separately. |

### Upgrade fixture

Start from **the published artifact**, verified against the GitHub asset digest. A local
1.2.2 Mac executable differed from the public download. Test in a disposable profile, never
the owner's collection. Seed three wishes and two retired Encores. Expect **five gifts,
zero canes**. Add a known gift in the older app, upgrade, add another and restart twice.
Check totals, the per-gift counts, retired Encores and manual preferences. Do not use a demo
that suppresses collection writes for this test.

- **Mac:** re-sign *copies* of both versions with the same temporary bundle identifier, as
  in the [battery harness](../macos/scripts/bench-battery.sh). Preferences include `giftsOpened`,
  `surpriseFinds` (`wish`, `encore`), `santaVisits`, `hideFromSharing` and `warnWhenBusy`.
  Test Heavy, Calm, visits off, sharing protection off and busy warnings off. Only delete the
  temporary domain. Preview builds use `com.mhbemani.snowdrift.phase3-preview`; stable builds
  use `com.mhbemani.snowdrift`. Replacing a preview is not an upgrade of the stable profile.
- **Windows:** use a separate writable folder under `D:\snowdrift\qa` and keep `snowdrift.ini`
  next to the executable. `found_wish=3` and `found_encore=2` go on separate lines. Quit before
  changing binaries: a second interactive launch opens the existing instance. A read-only
  directory cannot persist changes. Do not toggle Launch at Login on a borrowed machine.

## Mac reproducibility

From `macos/`, the Mac CI commands are `swift build -c release` then
`.build/release/Snowdrift --selftest`. The shaders compile at runtime. Keep preview geometry
in `Double` until conversion at the drawing boundary: older CI Swift could not infer the
mixed `sin` expression (`59a0f11`). Use the [packaging script](../macos/scripts/build-app.sh)
at the release ref for universal builds. Run [the extracted ZIP checks](macos-1.3.md#repeat-locally)
on both slices when possible; Rosetta verifies x86_64 execution, not physical Intel graphics.
The Mac app is ad-hoc signed, not notarized. Its identifier and designated requirement
matter for existing user permissions.

For profiling, quit other Snowdrift instances, keep windows and power state comparable,
and run benchmarks **sequentially**. Record target and completed fps per screen, polls,
system load, one-core CPU, footprint, instructions/s and process power. One early optimization
reduced steady model work from roughly 130–146 to 50–56 µs/tick by reusing buffers and skipping
unchanged surfaces. Its 1.83% CPU sample ran at only 37.5 fps on a 75 Hz display. Do not use
that as a 60 fps baseline. See the [controlled comparison](macos-1.3.md#frame-rate-comparison)
and [presentation experiments](macos-1.3.md#where-to-profile-next). Zero frames can mean
an asleep display or an intentionally cached clear sky; check before attributing a saving.

## Windows checks from the Mac

The [portable simulation](../windows/README.md#development-checks) needs no Windows SDK.
The following optional **offline cross-build** reproduces the December candidate preparation.
Start in the development checkout's `windows/` directory. The ignored `target/preview-cargo`
and `target/cross-tools` are local caches, not part of the repository. Use the **matching**
Rust 1.100.1 compiler, x64 Windows GNU standard library, MinGW archives and supplied `rust-lld`.
If those caches are missing use the [native workflow](../windows/README.md#test-laptop).

```sh
tools="$PWD/target/cross-tools"
triple=x86_64-pc-windows-gnu
std="$tools/rust-std-1.100.1-$triple/rust-std-$triple"
libs="$tools/rust-mingw-1.100.1-$triple/rust-mingw/lib/rustlib/$triple/lib/self-contained"
lld="$(rustup run stable rustc --print sysroot)/lib/rustlib/aarch64-apple-darwin/bin/rust-lld"
# For the release candidate set manifest to its separate windows/Cargo.toml instead.
manifest="$PWD/Cargo.toml"
RUSTC="$(rustup which rustc)" CARGO_HOME="$PWD/target/preview-cargo" \
CARGO_TARGET_X86_64_PC_WINDOWS_GNU_RUSTFLAGS="--sysroot=$std -Clinker-flavor=ld.lld -Clinker=$lld -Clink-self-contained=yes -Lnative=$libs -Clink-arg=-mi386pep" \
rustup run stable cargo build --manifest-path "$manifest" --offline --locked --release --target "$triple"
```

This verifies compilation and linkage, not Direct3D rendering, native UI or desktop behaviour.
On HP, use the [isolated workspace](windows-plan.md#working-on-the-test-laptop-a-friends-machine)
and `build.ps1` so an unrelated MSYS2 linker does not process the icon resources. Never
substitute an older test host. Shell commands run on a hidden desktop: a swap-chain error
`0x887A0022` there is not evidence of a failure on the visible desktop. Pipe GUI program
output through PowerShell, check exit codes and use bounded tests. [Native checks](windows-phase-4.md#final-checks-for-130)
cover the build and extracted package. Always follow with a person at the laptop.

## Release conventions

| Platform | Stable tag | Release ZIP | Updates |
|---|---|---|---|
| macOS | `vX.Y.Z` | `Snowdrift-X.Y.Z.zip` | [Swift](../macos/Sources/Snowdrift/AppWindow.swift) |
| Windows | `windows-vX.Y.Z` | `Snowdrift-windows-X.Y.Z.zip` | [Rust](../windows/src/updates.rs) |

1. Use a clean, platform-specific commit. Match the app version, notes, screenshots and
   download links. Keep [the GPL and original MIT notice](../NOTICE) in the package and
   link to the matching tagged source and build instructions. An existing preview ZIP with
   only an EXE predates this change. Keep binary ZIPs and preferences out of Git.
2. Run the appropriate native tests **on the extracted asset**. Record its SHA-256, not just
   the executable's. A rebuild or re-signing requires a fresh digest and verification.
3. Check `gh release list`, `gh release view TAG --json isDraft,targetCommitish,assets` and
   `gh run view RUN_ID --json headSha,status,conclusion,jobs`. Verify the commit and asset
   digest. A queued runner or a timeout before any steps ran is different from a compiler
   error. Reuse an existing draft. After publication verify the tag, public ZIP digest,
   source archive, README images, install links and **About → Check for Updates**.
4. Both update checks are manual, inspect the first 30 GitHub releases and ignore drafts,
   prereleases, malformed versions and the other platform. A stable release outranks the
   same version with a preview suffix. On Windows 10, repeat the check: closing the last
   WinRT apartment between workers caused the second check to crash. Keep the UI apartment
   alive and run the three-worker fixture in `--selftest`.
