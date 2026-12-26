# Snowdrift for macOS: 1.3 development checks

Last release: **1.2.2**. The settings window, illustrated collection, varied snowmen and
per-display frame pacing are in development. Windows has a [separate checklist](windows-phase-1.md).

## Build and test checks, 2026-12-27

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

## Before release

- Try two physical displays at different scales and refresh rates. Change just the refresh rate,
  switch Spaces, then unplug one display. Inspect piles and verify the cursor across the seam,
  including during a cane visit. Check fade-in, clicks, fade-out, menu opening, pause and quit.
- Check the preview with the system Reduce Motion setting, actual Launch at Login after logging
  back in, and both permission grant/revoke flows. Check power use on battery and sleep/wake
  on a MacBook with the lid closed and reopened.
- Build and verify the universal app and ZIP with `scripts/build-app.sh` when ready to release.
  The script recreates `macos/dist/`.
