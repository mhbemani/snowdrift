# Snowdrift for macOS: 1.3.0 release checks

The 1.3.0 Mac candidate includes the settings window, weather, living snowmen and
[approved snowball replacement](snowball-study-v3.md). See the
[release notes](macos-1.3-release-notes.md). Windows release work is postponed
until the owner confirms HP availability.

## Snowball replacement · January 1, 2027

The owner approved the appearance and requested Mac testing and GitHub publication.
The release source starts from the earlier Mac candidate at `eec94cb` and adds the
approved, optimized effect. Windows code and its packaged atlas are unchanged.
The old GitHub draft asset is being replaced; its recorded hash below is historical.

The new universal ZIP is `Snowdrift-1.3.0.zip`, SHA-256:
`958c42a64db072ca55b9ba06a46e9d76ed154ff52b1f40376b085c47d2c577a4`.
Executable SHA-256: `8ade7f052f2ff8e90784c369a0503281026c10806e6888bd5c29e267585bcd10`.

The extracted ZIP passed strict ad-hoc signature verification with the stable
`com.mhbemani.snowdrift` designated requirement. Both arm64 and x86_64 target
macOS 14. Both slices passed `--selftest` and the offscreen Metal `--pile-test`
(on Apple Silicon and under Rosetta respectively). License resources match the
source. All 781 exported snowball frames from each slice, plus reduced motion,
match the approved effect exactly at the capture precision.

The same extracted package was copied, assigned disposable bundle identifiers
and re-signed for live tests so the owner's settings and gifts were isolated.
On this M2, one 1920 × 1080 display at 75 Hz, external power and Medium/Breeze:

| Workload | Completed fps | CPU (% of one core) | Metal time | Footprint / peak MiB |
|---|---:|---:|---:|---:|
| Snow only · 30 s | 59.99 | 6.02% | 1.44% | 37.2 / 37.3 |
| Snowball demo · 16 s, after 3 s warm-up | 60.00 | 7.05% | 1.43% | 44.7 / 50.6 |
| Home open · 30 s | 59.82 | 7.63% | 1.47% | 64.1 / 69.5 |
| Rapid accumulation, one manual snowman · 120 s | 60.40 | 8.43% | 2.45% | 38.4 / 51.8 |
| Rapid accumulation, all five surprises twice · 120 s | 59.97 | 19.23% | 2.53% | 49.8 / 55.6 |

These are live samples, not a matched before/after benchmark. Desktop activity
and system load varied, including pointer interaction during the full cycle.
The first 120-second run kept automatic visits disabled and opened only one
manual snowman; it did not cover all surprises. A separate corrected fixture
with automatic visits enabled opened ten gifts, covering all five twice.
Collection counts remained unchanged in both test profiles. The pointer was
visible after quitting the full cycle, including its last active cane.
Ordinary snowfall still exceeds the original 3% CPU goal; the isolated snowball
calculation savings in the design report do not imply the same whole-app saving.

- All seven native settings panes rendered, including About showing 1.3.0.
- Direct upgrade from the verified public 1.2.2 ZIP passed with one disposable
  identifier shared by the old and new copies. Three wishes and two retired
  Encores (five gifts) became six after an old-version delivery, then seven after
  a new-version delivery. Two restarts retained seven, the two Encores, no canes,
  Heavy snow, Calm wind, visits off, sharing protection off and busy warnings off.
- Captured and inspected the actual Core Animation layer tree during the new
  splash and slide, with sample windows drawn as plain boxes. These captures are
  excluded from performance measurements.
- [GitHub CI for the application change](https://github.com/mhbemani/snowdrift/actions/runs/53181000613)
  passed the macOS release build and self-test. Its unchanged Windows source
  also passed CI. Subsequent release preparation only changes documentation.
- [Package metadata and hashes](release-checks/macos-1.3.0-2027-01-01/package.json),
  [benchmark output](release-checks/macos-1.3.0-2027-01-01/benchmarks.txt),
  [upgrade result](release-checks/macos-1.3.0-2027-01-01/upgrade.json) and
  [surprise cycle](release-checks/macos-1.3.0-2027-01-01/surprise-cycle.json)
  preserve the exact result. The final public asset, source tag and live update
  check are verified after publication.

Rosetta does not cover physical Intel graphics; mixed physical displays, actual
battery/sleep transitions and permission/login flows remain the hardware checks
listed at the end of this report. The app remains ad-hoc signed and not notarized.

## Earlier draft · December 31, 2026

The earlier unpublished GitHub draft targeted `eec94cb`. Its ZIP hash was
`0e9667c46b9d6cd14d94d3a9322382bef64c7895518789da95f3d64257dd4fec`.
Its Mac CI job was cancelled before any setup steps because a runner was not
available; the Windows job passed. These observations concern that earlier
source and asset, not the replacement.

## Release retest · 2026-12-31

**Functional checks passed locally. Ordinary snowfall still exceeds the 3% CPU goal.**
Tested on an M2, macOS 27.3.1, one 1920×1080 display at 75 Hz, external power.

- **Package:** rechecked the [1.3.0 ZIP below](#macos-130-candidate--2026-12-28) against its
  recorded SHA-256. The extracted app passed strict signature verification, `--selftest`
  and `--pile-test` on arm64 and with the x86_64 slice under Rosetta. Both slices target
  macOS 14. A clean universal build from the candidate sources with Swift 6.4.2 also passed signature
  verification and the native self-test. All 29 macOS files matched the development tree.
- **Direct upgrade:** verified GitHub's 1.2.2 download against the published digest, then
  used copies of 1.2.2 and 1.3.0 re-signed with one disposable identifier. Five gifts
  (including two retired Encores) became six after one delivery in 1.2.2 and seven after
  one in 1.3.0. Two more launches retained the counts, Heavy snow, Calm wind, automatic
  visits off, sharing protection off and busy warnings off. Reviewed all seven settings
  panes in light and dark appearances. About showed 1.3.0.

The live measurements used re-signed copies of the extracted app with isolated preferences,
Medium snow, Breeze wind, Smart Battery Saver on and a three-second warm-up. CPU is a
percentage of one core. The stress run used `--snowrate 60 --santa-every 15 --auto-open 0.5
--surprise-cycle` and opened 14 gifts across all five surprises without changing saved counts.

| Workload | Completed fps | CPU | System CPU | Footprint (peak MiB) |
|---|---:|---:|---:|---:|
| Snow only, 60 s | 59.99 | 6.30% | 27.0% | 36.8 (36.9) |
| Snow only, 35 s | 60.00 | 5.09% | 22.5% | 36.7 (37.0) |
| Home open, 30 s | 59.72 | 9.62% | 19.9% | 67.7 (75.6) |
| Fast accumulation and visits, 240 s | 60.00 | 9.85% | 15.2% | 48.2 (52.3) |

Median footprint per minute in the stress run was 43, 48, 48 and 48 MiB. With **75 fps
requested** in separate runs, the last 15 two-second readings averaged 9.52% of a core on
1.2.2 and 9.24% on 1.3.0 (system CPU 31.7% and 31.1%). Only 1.3.0 reports completed fps
(74.98). These samples do not establish a performance improvement.

- **Pointer:** one immediate visibility reading after a cane expired was false. An independent
  process saw the pointer return on natural expiry and by 25 ms after quitting mid-cane.
  A temporary test build reproduced a false immediate reading after a successful show call;
  the pointer was visible at 100 ms on all six checks across fade, menu, pause and sleep.
- **Temporary test build:** simulated 58%, 20%, 21% and external power produced 29.64,
  20.23, 30.00 and 59.99 fps, preserving the ground pile. Simulated display sleep and
  disconnection stopped rendering, weather progression and window polling. Reconnecting
  resumed drawing. A manual pause survived wake. Ten settings open/close cycles returned
  to menu-bar mode; paused CPU after close was 0.04% over five seconds. The login status
  query completed and the live GitHub update check reported no newer version.

See [remaining hardware checks](#remaining-hardware-checks) and [GitHub Actions](https://github.com/mhbemani/snowdrift/actions/workflows/build.yml) for coverage beyond this machine.

## macOS 1.3.0 candidate · 2026-12-28

The candidate used stable settings and the existing collection. For the final package,
run `macos/scripts/build-app.sh 1.3.0` from the repo root at `v1.3.0`. This produces
`macos/dist/Snowdrift.app` and `macos/dist/Snowdrift-1.3.0.zip`.

- **ZIP verified:** `598bb0fa4cfba0e593165501fc7ff48c20167d6cafb2e7bb8b6d6974aac976b2`
  (SHA-256). Extracted the archive with `ditto`. `codesign --verify --strict` passed and
  the ad-hoc designated requirement matches the published 1.2.2 and local 1.2.3 builds.
  Both `arm64` and `x86_64` target macOS 14. `--selftest` and `--pile-test` passed on M2.
- **Upgrade:** re-signed disposable copies of the published 1.2.2, hotfix 1.2.3 and extracted
  1.3.0 with one test identifier. Three wishes and two retired Encores became eight gifts after
  opening one manual snowman delivery on each version. The 1.3 window showed two of five
  current surprises found, eight gifts opened, two retired Encores and no canes. Two relaunches
  preserved those counts, Heavy snow, Calm wind, automatic visits off, sharing protection off
  and busy warnings off. Checked all seven `--window-shots` panes, including About → 1.3.0.

### Changes since Preview 5

- **Stacked displays:** previously an upper ledge could take lower-screen landings, and
  falling lumps used the first screen at their x coordinate. The landing maps and renderer
  now check the supporting edge's height. Falling lumps check where the step started, so
  they can land even after overshooting the seam. `--selftest` failed in both display orders
  before the change. It now passes with a 75 Hz screen above an offset 60 Hz screen and a
  simulated 20 fps step. This is a synthetic test.
- **Full-screen windows:** a rectangular window that covers the entire area below the menu
  bar can hide all the piles. In that case Metal skips both the window masks and the piles.
  The simulation continues. Off-screen tests check that a pile in front still shows, and that
  a one-point gap at the bottom reveals exactly one row of ground snow.
- **Check for Updates:** the new comparison treats `1.3.0-preview.5` as older than `v1.3.0`.
  Only three-part numeric Mac tags qualify. The regression test includes Windows, beta and
  malformed tags. The existing Preview 5 ZIP predates the fix.
- **Battery:** fast window polling follows the 30/20 fps power limits, with the same
  velocity smoothing half-life. A click still requests a sample immediately. Stationary
  windows still use four samples per second.

### Landing-map cost

The simulation now borrows the two arrays for each screen once per rebuild and reuses
the standard corner cut. In a temporary release harness on an M2, each row below exercised
2,500 simulation steps on a 1470×956 pt display with the renderer and window polling off.
The ground-only case cleared the pile each step. The others moved the first of several
overlapping windows. The final landing-height sums matched in each pair.

| Forced rebuild | Before (µs CPU/step) | Candidate (µs CPU/step) | Instructions/step, before → after |
|---|---:|---:|---:|
| Ground only | 32.5 | 4.8 | 441k → 89k |
| One window | 39.4 | 9.5 | 500k → 142k |
| Six windows | 59.4 | 24.3 | 726k → 323k |
| Sixteen windows | 80.1 | 41.3 | 955k → 475k |

These numbers measure a forced rebuild. On a still desktop, most frames reuse the map.

### Battery checks

Two 60-second runs of the extracted 1.3 executable on an unplugged M2 MacBook Air,
1470×956 pt at 60 Hz, Medium snow, Breeze wind, settings closed. Each used a disposable
bundle ID, automatic visits off, a three-second warm-up and `--bench 60 --log`.

| Saver | Completed fps | CPU (one core) | Metal time | Peak MiB | Million instructions/s | Process mW | Window polls¹ |
|---|---:|---:|---:|---:|---:|---:|---:|
| On, 53% charge | 29.80 | 4.73% | 0.39% | 31.3 | 56.1 | 8.3 | 597 |
| Off, 52% charge | 60.01 | 4.91% | 0.61% | 31.0 | 56.1 | 7.8 | 308 |

¹ Poll counts include warm-up. The first run logged 44 windows leaving the tracked list;
the second logged none. Mean system CPU was 31% and 27%, respectively. Both runs exceeded
the 3% target. Don't use these two runs to estimate battery savings.

The [battery comparison script](../macos/scripts/bench-battery.sh) gave a closer match at
60 fps with a full-screen app, one tracked window, one surface, 50% charge and 134 polls
per run. Both builds completed 59.98 fps over 30 seconds:

| Saver off | CPU (one core) | System CPU | Snow tick¹ | Million instructions/s | Process mW | Metal time |
|---|---:|---:|---:|---:|---:|---:|
| Preview 5 | 6.80% | 10.3% | 33.4 µs | 56.7 | 4.2 | 1.95% |
| 1.3.0 | 6.44% | 9.4% | 17.4 µs | 53.4 | 4.3 | 9.68% |

¹ Mean wall time in the simulation. The candidate executed about 6% fewer instructions/s.
Metal command-buffer times fluctuated as in [Preview 5](phase-3.md#on-battery--m2-macbook-air-1470956-pt-60-hz).
With the saver **on**, 1.3.0 completed 30.01 fps at 3.88% CPU, 30.2 million instructions/s
and 2.5 mW (136 polls, 9.4% system CPU). A separate 20-second run reached 2.91% at 30 fps,
but the CPU goal isn't met consistently. Power figures estimate the process only.

In a separate test build, a moving AppKit panel triggered 20 and 30 polls/s in stable
five-second segments with simulated 19% and 55% charge. The 95th-percentile difference
from the scripted position was 2.5 and 1.9 pt, respectively. Other segments had large
stalls, also seen with the previous tracker. Verify actual window drags on a quiet desktop.

### Where to profile next

Earlier temporary builds isolated the frame loop. At 60 fps, simulation without Metal
submissions used 13.7 million instructions/s; skipping physics but still drawing used 52.4
million/s. A sample showed substantial time in display timing and drawable acquisition. An
experimental `CAMetalDisplayLink` path still used 56.6–57.3 million instructions/s at 60 fps
versus 56.8–58.2 million/s with `MTKView`, and raised footprint from about 31 to 42 MiB.
The candidate keeps `MTKView`, including the ability to skip acquiring a drawable under a
clear sky. For further work, compare presentation cost at equal completed frame rates,
window activity and power mode. Record system load and instruction rate as well as CPU.

## Earlier development builds · 2026-12-27

- Release builds for Apple Silicon and Intel, targeting macOS 14. Execution was on Apple Silicon.
- [GitHub Actions on `59a0f11`](https://github.com/mhbemani/snowdrift/actions/runs/52016364919)
  passed on both platforms. The first macOS job timed out waiting for a runner; the retry
  confirmed the preview compiles and the self-test passes on `macos-15`.
- `--selftest`: physics, simulated display rates and changes, update selection and all five
  surprises. With every settling switch off, flakes still reach the screen edge and a manually
  sent gift lands, opens once and leaves a snowman standing. Only a fully opaque cane sprite
  is eligible to replace the pointer.
- `--window-shots`: all seven panes, light and dark appearances, compact and default layouts.
  Separate test preferences covered empty, partial and complete collections, retired `encore`
  counts, automatic visits off, Santa in flight, and out-of-range selection indices.
  The [README pictures](../README.md) use sample collection counts.

## Upgrade and regression checks (`59a0f11`)

- Ran a copy of the 1.2.2 app, then the new universal binary, with the same disposable
  bundle identifier and preferences. Light snow, Windy, automatic visits off, sharing protection
  off and busy warnings off survived. The initial five gifts (three wishes, two retired Encores)
  became six after opening a snowman on 1.2.2, then seven after another on the new build.
  Two restarts preserved all counts. The window showed two of five current finds, no canes.
- In a signed test harness using the app's update code, GitHub returned `v1.2.2` for a 1.2.1
  bundle and no newer release for a 1.3.0 bundle. Checked the ungranted permission state
  and read the login-item status without registering a login item.
- In the same harness with the desktop overlay paused, ten Home window open/close cycles
  returned to menu-bar mode every time. Footprint after close: 47.8 MiB on the first cycle,
  47.9 MiB on the tenth. CPU over the next five seconds was 0.04% of one core.
- Unpacked the development ZIP, verified the ad-hoc signature and `arm64`/`x86_64` slices,
  then ran `--selftest` from the unpacked app on Apple Silicon.

## Performance (`59a0f11`)

Separate runs after a 3 s warm-up, on an M2 on AC power with one 1920×1080, 75 Hz display,
60 fps requested, Medium snow and Breeze wind. Metal time measures the overlay's command
buffers, not the entire system's GPU utilization.

| Workload | Completed fps | CPU (% of one core) | Metal time | Footprint (peak) |
|---|---:|---:|---:|---:|
| Snow only, 30 s | 59.99 | 3.17% | 1.33% | 36.3 MiB (36.4) |
| Home preview open, 30 s | 60.00 | 8.68% | 1.32% | 62.7 MiB (66.7) |
| Fast accumulation and visits, 240 s | 59.98 | 4.61% | 1.45% | 48.3 MiB (51.6) |

The four-minute run opened 13 gifts covering all five surprises, with no changes to the
saved collection. WindowServer reported the pointer visible again after both cane visits.
Median footprint by minute was 42, 47, 47 and 47 MiB across 120 samples.

Ordinary snowfall was slightly above the original <3% CPU goal. In separate 65 s runs with
the same settings, the last 30 two-second readings averaged 2.99% of one core on 1.2.2 and
3.39% on this build. Both showed 36 MiB. System load differed (20% vs 59%), and 1.2.2 can
draw at 37.5 fps on a 75 Hz display.

## Frame-rate comparison

Built the 1.2.2 sources (`9b492ee`) with a temporary counter in the existing Metal completion
handler and the same 3 s warm-up. At `--fps 60` the M2's 75 Hz display completed 37.47 fps
on 1.2.2 and 60.00 fps on `59a0f11`. At `--fps 75` both completed about 75 fps (15 s each):

| Build | Completed fps | CPU (% of one core) | System CPU | Footprint |
|---|---:|---:|---:|---:|
| 1.2.2 with frame counter | 74.95 | 3.05% | 25.1% | 36.4 MiB |
| `59a0f11` | 75.00 | 3.21% | 26.8% | 36.3 MiB |

These short samples had two tracked windows. Use the same power mode, display and window
activity for comparisons; dragging or switching Spaces temporarily raises the polling rate.

## Power and idle work (`ecb755e`)

- The visit loop now sleeps from the end of a surprise until the next scheduled departure.
  `--selftest` checks the first automatic visit, disabling visits, manual departures and all five
  surprises through the same scheduling check. The cane uses the snowplow's mouse-button sample.
- The preview groups its flakes into four fills. In a temporary app harness with a draw counter,
  the Home canvas stopped drawing when minimized and returned to 30 fps on restore. Simulating
  Low Power Mode gave 30 fps on the desktop and 15 in Home. Simulated Reduce Motion stopped
  just the preview. Posting display sleep/wake notifications inside the test app stopped both
  and restored 60/30 fps. The harness used its own defaults and did not change system settings.
- On another Space, the window reported itself occluded and the preview drew zero frames.
  With snow off, the hidden System pane stopped sampling and resumed with simulated visibility.
  A corner-cache check with seeded profiles kept a real minimized window, pruned a nonexistent
  ID and skipped a redundant query. No screen capture was needed for that check.
- The universal development ZIP passed strict signature verification and `--selftest` after
  extraction. `lipo` verified both architectures; execution was on the M2. A copy with an
  isolated bundle ID produced all seven `--window-shots` images.

Final snow-only runs on the same M2, 30 s after warm-up, four tracked windows, one surface:

| Build | Completed fps | CPU (% of one core) | System CPU | Mean idle visit time/tick | Footprint |
|---|---:|---:|---:|---:|---:|
| `59a0f11` | 59.85 | 4.40% | 43.7% | 26.1 µs | 36.6 MiB |
| `ecb755e` | 60.03 | 4.45% | 70.1% | 1.5 µs | 36.6 MiB |

The idle visit callback took about 94% less wall time. Overall CPU remained above the <3%
goal in this run. The new counters reported 62.9 million instructions/s and 19.2 mW for the
process. System load varied too much to infer a whole-app CPU or battery saving. Repeat on a
quiet desktop on battery, recording both actual fps and system load (`--log`).

## Repeat locally

Check the archive that will go to testers, after extraction. Run from the repository root:

```sh
archive=macos/dist/Snowdrift-1.3.0.zip
shasum -a 256 "$archive"
qa=$(mktemp -d)
ditto -x -k "$archive" "$qa"
app="$qa/Snowdrift.app"
exe="$app/Contents/MacOS/Snowdrift"
codesign --verify --strict --verbose=2 "$app"
codesign -d -r- "$app"
lipo -archs "$exe"
otool -arch all -l "$exe" | grep minos
"$exe" --selftest
"$exe" --pile-test "$qa/piles.png"
```

For a matched comparison, quit Snowdrift, unplug the Mac, leave the same windows on screen
and avoid moving them. From the repo root, `macos/scripts/bench-battery.sh "$app" 60` runs
the extracted app in a disposable copy with Smart Battery Saver on, then off. The script
uses fresh preferences and removes its copy and test settings on exit. Check the reported
targets: macOS Low Power Mode still applies even with the app's saver off.

From `macos/`, with other Snowdrift instances closed. On supported Macs `--bench` also
reports instructions/s and average process power in mW, from changes in `ri_instructions`
and `ri_energy_nj` over the measurement interval. These counters are read twice per run.
They don't measure the display, the compositor or total battery drain.

```sh
swift build -c release
exe="$(swift build -c release --show-bin-path)/Snowdrift"
"$exe" --selftest
"$exe" --bench 30 --log
"$exe" --bench 30 --log --open
"$exe" --bench 240 --log --snowrate 60 --santa-every 15 --auto-open 0.5 --surprise-cycle
shots=$(mktemp -d)
"$exe" --window-shots "$shots"
```

## Remaining hardware checks

- Try two physical displays at different scales and refresh rates. Change just the refresh rate,
  switch Spaces, then unplug one display. Inspect piles and verify the cursor across the seam,
  including during a cane visit. Check fade-in, clicks, fade-out, menu opening, pause and quit.
- Check the preview with the system Reduce Motion setting, actual Launch at Login after logging
  back in, and both permission grant/revoke flows. Check power use on battery and sleep/wake
  on a MacBook with the lid closed and reopened.
- Confirm the [landing fix](phase-3.md#preview-4--diagonal-white-flash--2026-12-28) with
  someone who saw the original flash. Check on an Intel Mac if one is available.
- Repeat the ZIP checks after any rebuild. On the Phase 3 branch, preview builds use a
  versioned folder and separate preferences. Older branches recreate the whole `macos/dist/` folder.
