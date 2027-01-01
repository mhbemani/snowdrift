# Snowdrift · project handoff

**31 December 2026 · Stabilize and release 1.3.0.** This is the starting point after the
14 development sessions of 26–31 December. Both apps implement the planned features through
M16. Release each platform separately after its final tests. **Phase 5 is on hold.**

**Approved design · January 1, 2027:** [take three of the snowball redesign](snowball-study-v3.md)
replaces the original impact and slide, with a smooth release, pale edge, broken
residue and individually melting splashes. The owner approved the
[interactive comparison](previews/snowball-study-v3.html). Both platforms already
use it in this development checkout. The release candidates below predate it;
include the accepted implementation, rebuild and retest before publication.
Native Windows rendering and performance still need the HP check.
The [runtime cost review](snowball-study-v3.md#runtime-cost-review--january-1-2027)
caches fixed geometry and stationary drawing state; local benchmarks and
appearance comparisons are recorded there.

## Resume here

1. **Mac:** read the [publication status and final ZIP hash](macos-1.3.md) before doing anything
   with a release. `main` at `eec94cb` is the GPLv3 Mac release source, including the new
   README, screenshots and license notices. A push, a draft, and a published release are
   different states. Verify the [GitHub release list](https://github.com/mhbemani/snowdrift/releases)
   and [build](https://github.com/mhbemani/snowdrift/actions/runs/52847110805) before resuming.
2. **Windows:** the owner will say when `hp` is available. Wait for that message before
   connecting. Use the local **`release/windows-1.3.0` at `3a09f65`** for the [final checks](windows-phase-4.md#final-checks-for-130).
   The Mac cross-build and portable simulation passed. Native tests and the visible desktop
   check are still required on **this** binary. Windows 1.1.0 is the last public Windows build.
3. **After testing:** record the exact build, executable and archive hashes, what the owner saw,
   what the logs proved, and anything still untested. Refresh release descriptions, screenshots,
   install/upgrade instructions and the milestone table to match the actual downloads.
   Follow the [release and test guide](development.md) for package and source verification.

### Which checkout is which?

| Ref | Purpose |
|---|---|
| `main` / `publish/macos-1.3.0` at `eec94cb` | Final Mac code and packaging. Windows parity work was kept out of this commit. |
| `release/windows-1.3.0` at `3a09f65` | Local candidate on top of `eec94cb`. Same Rust app sources as corrected Preview 4, version 1.3.0, locked dependencies, license packaging and updated tests. |
| `docs/session-handoff` | Local documentation snapshot on the Windows candidate. For the current state, check the release refs and GitHub rather than relying on the date of this snapshot. |
| `feature/living-snowmen` | Development checkout. Its HEAD `f68df15` alone is **not** the current work: there are substantial working-tree changes and new files. `windows/Cargo.toml` here still says Preview 4. |
| `feature/windows-phase-4` at `f68df15` | Earlier Windows Preview 2 snapshot, before the interaction and artwork fixes. |
| `release/macos-1.3.0` at `dc1485d` | Earlier Mac candidate, before the final license packaging. Its ZIP digest differs from the final one. |
| `fix/macos-1.2.3-flake-landing` at `07f2b8c`, `fix/windows-1.2-flake-landing` at `958b500` | Intermediate hotfix candidates. The landing fix is in both 1.3 builds. The current plan goes directly to 1.3.0. |

Use `git status -sb`, `git worktree list` and `git branch -vv` to orient yourself. Temporary
worktrees can disappear; local refs persist. Use a fresh worktree for a release build rather
than resetting the development checkout. The ignored `dist/`, `.build/` and `target/` folders
are local artifacts, not the source of truth. In particular, earlier Mac packaging scripts
recreate the whole `macos/dist/` directory.

## Where the session history is recorded

The following index covers all 14 earlier sessions in this directory, grouped by start
date. It includes the owner's choices from the interactive questions, including changes of
direction. The detailed reports retain the measurements, commands and known limitations.

| Sessions | Work and record |
|---|---|
| 26 Dec · 2 | Original goals, Windows migration and cross-build, [snowman appearance](living-snowmen.md#art-direction-and-shared-assets), frame pacing and first settings redesign. |
| 27 Dec · 5 | Mac settings and CI compatibility, [upgrade, endurance and idle work](macos-1.3.md), M13–M16, [flicker and overlap](phase-3.md), initial HP setup. |
| 28 Dec · 7, continuing through 31 Dec | [HP tests, pointer recovery and memory](windows-phase-1.md), [early Windows UI](windows-phase-2.md), [landing fixes](phase-3.md#preview-4--diagonal-white-flash--2026-12-28), Mac candidate, [Windows interaction and artwork](windows-phase-4.md), final Mac tests, GPLv3 and publication. |

## Roadmap and decisions

The [starter sheet](Snowdrift-Starter-Sheet.pdf) ([editable copy](Snowdrift-Starter-Sheet.docx))
describes M0–M6 and the original goals. The [project README](../README.md) describes the apps
as implemented. These are the decisions that supersede earlier proposals:

| Work | Decision and evidence |
|---|---|
| Phase 1 · Windows catch-up | Port the Mac's softer snow, plow and window physics, pile preservation, candy cane, varied snowmen and busy warning. [1.2 test record](windows-phase-1.md) includes the hardware results and outstanding desktop checks. |
| Phase 2A · Mac settings (M12) | Native seven-pane window, live miniature, illustrated collection, manual updates. Closing settings returns to the menu bar. [Mac results](macos-1.3.md). |
| Phase 2B · reliability and power | Profile real completed frames, idle work, upgrades and memory over time. The CPU target is still open. [Performance evidence](macos-1.3.md#where-to-profile-next). |
| Phase 3 · M13–M16 | [Living snowmen](living-snowmen.md), [weather presets](../README.md#weather-presets-macos), [Smart Battery Saver](phase-3.md#smart-battery-saver--2026-12-27), [Natural snowfall](phase-3.md#m16--natural-snowfall--2026-12-27). Complete. |
| Phase 4 · Windows parity | [Early settings](windows-phase-2.md) → [Preview 3 and corrected Preview 4](windows-phase-4.md). The owner resumed Phase 4 after the temporary hold, and approved the corrected appearance. That visual review did not cover every hardware test. |
| Phase 5 · postponed | Uncommitted ideas only: more rare gifts, distinct snowman personalities, changing wind/gusts, seasonal events, melting/miniature avalanches and a shared Rust simulation core. No M17 has been selected. |

- **One weather setting across displays.** Independent weather per monitor was deliberately
  dropped. Monitor geometry, scale, landing surfaces and frame timing still need testing
  independently. Mac pacing follows each display; the Windows overlay still uses a common
  simulation scale. Check actual mixed-DPI behaviour before claiming parity there.
- **M16 replaced scheduled hours.** Changes should be infrequent and smooth. Vary around the
  chosen intensity, let the last flakes land, hold a clear spell, then restart from the top.
  Do not snap from Light to off or replay missed weather after sleep. Natural snowfall is
  optional and separate from the preset. Custom restores the last manual combination.
- **Visual parity means detail and behaviour.** The owner wanted the restrained Mac look on
  Windows, including moonlight, layered mountains, moving windows, shaded snow that leans and
  regrows, and illustrated, lockable gifts. Test motion while dragging, resizing or browsing a
  tray menu. For design reviews, show one concrete proposal with adjustable details, then
  iterate. See [snowman art direction](living-snowmen.md#art-direction-and-shared-assets),
  [design tokens](../design.md) and the [Windows comparison](windows-phase-4.md#preview-4--settings-and-artwork).
- **Native strengths differ.** Swift/AppKit/SwiftUI, Metal and Core Animation on Mac; Rust,
  Win32, Direct3D/DirectComposition and Direct2D/DirectWrite on Windows. The physics ports
  share scenarios and assets, not a linked engine. Mac offers optional exact Dock/corners;
  Windows uses taskbar geometry and DWM hints. The Mac busy warning considers CPU and GPU;
  Windows uses system CPU. Do not require extra permissions or background network access.
- **Licensing:** the owner chose **GPL-3.0-only** over a custom license. It allows commercial
  use and redistribution under its terms, including source obligations. It is not a ban on
  commercial use. The earlier MIT grants remain in force through public `9605b9d`, including
  macOS 1.2.2 and Windows 1.1.0. Keep [LICENSE](../LICENSE) and [NOTICE](../NOTICE) together.

## Reports to remember

| User-visible symptom | Resolution or follow-up |
|---|---|
| Snow hitched every two seconds with Mac settings open | [System pane](phase-3.md#preview-2--system-pane-flicker--2026-12-27): cache login state and sample resource counters off the UI thread. |
| Snow from a rear window showed through a front one | [Mac](phase-3.md#preview-3--snow-behind-other-windows--2026-12-27) and [Windows](windows-phase-1.md#windows-checks): mask both sampled and predicted positions, including windows without ledges. Restore the pile when uncovered. |
| Fast diagonal white line | [Landing shader](phase-3.md#preview-4--diagonal-white-flash--2026-12-28): regression reproduced and fixed on both renderers. Still ask an affected user to retest. The deliberate wishing-star trail includes a dark sky and caption. |
| Cane vanished behind apps | [Independent click-through cane window](windows-phase-1.md#desktop-checks). Owner confirmed visibility and restoration. Check expiry without opening the tray, and recovery on interruptions. |
| Windows froze snow during native interactions or showed two title bars | [Separate UI thread and integrated caption](windows-phase-4.md#preview-4-checks). The first and corrected Preview 4 executables share a version string; use the recorded digest. |

## Remaining work beyond the release builds

- [Mac hardware](macos-1.3.md#remaining-hardware-checks): mixed refresh/scale, Spaces, unplug,
  real power changes and lid sleep, Reduce Motion, permissions, login, and an Intel Mac if
  available. Rosetta and simulated notifications are useful but do not cover those devices.
- [Windows desktop](windows-phase-4.md#still-to-confirm-on-the-visible-desktop): confirm the
  actual tray actions, notification click, virtual desktops, battery and sleep, cursor recovery,
  keyboard and mixed monitors. HP runs Windows 10; Windows 11 rounded/snapped corners need a
  separate machine. See the [HP workspace rules](windows-plan.md#working-on-the-test-laptop-a-friends-machine).
- Original targets: under 3% of one CPU core while snowing, under 1% settled, under 80 MB,
  60 fps with smooth dragging and under 10 MB for the app. [Recent M2 samples](macos-1.3.md#release-retest--2026-12-31)
  were 5.09–6.30% and about 37 MiB at 60 fps. A 0.83% clear-sky sample is not an ordinary
  snowfall result. Compare equal workloads before attributing improvements.
