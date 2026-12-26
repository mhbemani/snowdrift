# Phase 1: Snowdrift for Windows 1.2.x

Based on Windows 1.1.0 (`b21dbb5`) and the in-progress Windows port.
The goal is the snow, gifts and desktop behaviour of macOS 1.2.2, using the Windows tray and
portable `snowdrift.ini`. The settings window and update checker (M12) come in Phase 2.

## Implementation and verification

| Area | Implemented | Remaining Windows checks |
|---|---|---|
| Snow | Smoothed and shaded piles, lean and bounce, smoother sliding, powder on fast pushes | Check the HLSL on Windows, especially empty piles, overlapping windows and edges. |
| Window tracking | Restores hidden piles, resets stale motion and carries snow through fast system moves | Check actual minimize, maximize, virtual desktops, restore, close and Clear All Snow. |
| Santa | Candy cane replaces Santa's Encore at 8%; old counts survive. The pointer stays visible until the cane is opaque and drawn. | Check clicks, cursor recovery, pause, menu, display changes and forced exit. |
| Snowmen | Both platforms use the [same sprites](images/snowmen.png). Each snowman keeps its proportions, face, outfit and two independently chosen twigs. | Check the wave, snowball release and three-piece tumble on Windows. |
| Busy notice | CPU sampling, tray notification, cooldown and saved preference | Check Windows notification delivery, opt-out and click-to-quit. This uses system CPU; the Mac also checks GPU load. |
| Corners | DWM preference and window DPI select square, small or normal rounding; snapped and maximized windows stay square | Check actual frames and taskbar independently. DWM preferences are hints, not measurements of custom frames. |

**Local checks (2026-12-26):** the x64 Windows GNU release build cross-compiled on macOS
with Rust 1.100.1. The [portable runner](../windows/README.md#development-checks) passed the
[`--selftest` scenarios](../windows/src/selftest.rs). All nine HLSL entry points compiled with
glslang.

**Windows CI (2026-12-27):** the [Windows job](https://github.com/mhbemani/snowdrift/actions/runs/52015076843/job/160826122476)
passed the release build, self-test and Direct3D 11 off-screen render, including runtime shader
compilation. The log confirms the graphics device and BMP outputs. The tracker, visual review,
performance measurements and interactive desktop checks still need the test laptop.

## Regression checks

1. **Preserve collections on upgrade** ([settings.rs](../windows/src/settings.rs),
   [tray.rs](../windows/src/tray.rs)). `found_wish=3` and `found_encore=2` on separate lines
   should show 5 gifts, 0 canes and a retired Encore entry in the tray. On a test copy,
   open one cane, save and reload twice: 6 gifts, 1 cane. Preserve the other settings.
2. **Keep a visible pointer** ([main.rs](../windows/src/main.rs), [desktop.rs](../windows/src/desktop.rs),
   [gpu.rs](../windows/src/gpu.rs), [visit.rs](../windows/src/visit.rs)). The first active cane
   frame has zero opacity. Only hide the pointer when a visible replacement is on screen.
   Restore it on fade-out, pause, tray open, graphics failure and exit. Verify recovery after a
   forced exit on Windows. If sprites are unavailable, invisible gifts must not catch clicks.
3. **Preserve hidden piles.** For simulated window lifetimes set
   `Snowpack.window_exists` explicitly: the default treats every missing window as closed.
   With snowfall disabled in the simulation, a same-size restore must bring back the same pile
   without a burst or slide. Clear or close while hidden must prevent it from returning.
4. **Check the surface fit** ([snowpack.rs](../windows/src/snowpack.rs), [model.rs](../windows/src/model.rs),
   [shaders.rs](../windows/src/shaders.rs)). Use Windows corner information where available and
   a fallback where unknown. Match the drawn edge, landing height and gift position. Check a
   square window, a rounded one and a maximized one; snow behind the front window stays hidden.
5. **Verify the [busy notice](../windows/src/load.rs).** Five consecutive 2 s samples at or above 85% CPU should produce
   one notice, followed by 30 minutes of quiet. A low sample resets the streak. Check that a
   pause or disabled warning suppresses it, the preference survives restart and a click quits.

## Windows checks

Follow the [test laptop rules](windows-plan.md#working-on-the-test-laptop-a-friends-machine).
The current scripts use `F:\snowdrift`. From `windows/`, `./sync.sh` copies and builds, then
`./test.sh` runs `--selftest`, `--track-test` and `--render-test`. Both scripts propagate failures.
Inspect the BMPs for snow, team, gift, cane, square/small/normal corners and window jumps.
Compare `render-jump-19.98.bmp` before maximizing with `render-jump-24.05.bmp` after restoring.

In PowerShell from `F:\snowdrift`, compare the release build with 1.1.0 on the same machine:

```powershell
$exe = '.\target\release\snowdrift.exe'
& $exe --bench 30 --fps 60 | Out-String
& $exe --bench 120 --fps 60 --santa-every 15 --surprise-cycle --auto-open 1 | Out-String
```

Record GPU or WARP, average FPS, CPU share of one core, working set and peak memory. The
[1.1 reference](../README.md#code) at 1080p on RTX hardware is 0.5–1.2% of one core and
about 17 MB at 60 fps without visits. Compare like hardware and investigate regressions.

**At the Windows desktop**, use a separate test copy with its own INI, one run at a time.
Quit any other Snowdrift instance first. The headless checks cannot verify the real pointer,
tray or desktop transitions.

```powershell
.\Snowdrift.exe --seconds 120 --snowrate 60 --log
.\Snowdrift.exe --seconds 90 --santa 1 --surprise snowman --auto-open 1
.\Snowdrift.exe --seconds 90 --santa 1 --surprise snowball --auto-open 1
.\Snowdrift.exe --seconds 90 --santa 1 --surprise cane --auto-open 1
.\Snowdrift.exe --seconds 30 --busy-at 0 --log
```

- Drag and stop a snowy window, plow slowly and quickly, switch desktops and restore it.
  Check taskbar placement, overlap and a second display with different scaling if available.
- Watch the throwing hand: the ball should leave the twig tip without a jump. After the throw,
  the same snowman should wave, then topple with both twigs attached to the middle ball.
- Move and click through the cane, let it expire, then repeat with the tray menu and pause.
  Confirm the click point stays accurate and the normal pointer returns.
- With notifications enabled, check the busy notice and repeat with **Warn When PC Is Busy** off.

## Before release

- [ ] Windows release build, self-test, tracker, BMP review and desktop checks pass.
- [ ] Record benchmark results and verify the 1.1 INI upgrade with a copy.
- [ ] Set the release version in `windows/Cargo.toml` and rebuild. Keep release notes outside
      `windows/dist/`: `package.sh` recreates that directory. Verify the portable ZIP on Windows.
- [ ] Update the READMEs and milestone table with tested behaviour and the actual release version.
