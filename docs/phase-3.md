# Snowdrift Phase 3 · macOS 1.3

**[macOS 1.3.0](macos-1.3-release-notes.md)** includes [living snowmen](living-snowmen.md),
[weather presets](../README.md#weather-presets-macos), [Smart Battery Saver](../README.md#smart-battery-saver-macos)
and [Natural snowfall](../README.md#natural-snowfall-macos). Weather stays the same across
displays. Each display still paces its own frames.

See the [final package and upgrade checks](macos-1.3.md). The notes below describe
earlier test builds. The fix tested in the 1.2.3 candidate ships in 1.3.0.

## macOS 1.2.3 hotfix candidate · 2026-12-28

Use `macos/dist/Snowdrift-1.2.3.zip` for testers on the stable version. Quit the running copy
before opening the extracted app. It uses the **release** preferences and menu. The separate
preview uses its own settings. The candidate is local, built with `macos/scripts/build-app.sh 1.2.3`
on `fix/macos-1.2.3-flake-landing` (`07f2b8c`) from the published `v1.2.2` tag (`9b492ee`).
The hotfix branch's script recreates `macos/dist` so run it in a dedicated worktree. Draft
release notes are in `docs/macos-1.2.3-release-notes.md` on that branch.

- With the 1.2.2 shader the Metal regression below failed: the triangle drawn before vertex 0
  produced 12 pixels on contact. The candidate drew zero and passed `--selftest` and `--pile-test`.
- Verified the extracted ZIP on an M2. Both `arm64` and `x86_64` slices target macOS 14. The
  ad-hoc signature passed `codesign --verify --strict`. The bundle identifier and designated
  requirement match the public release. ZIP SHA-256:
  `bddbd1205677098a2324b5a05f3ab156daf903d8176a34cd8008ee95cf8d42bd`.
- **Upgrade:** used the digest-checked GitHub 1.2.2 ZIP (its binary differed from the local
  1.2.2 copy). Re-signed copies of both apps with one disposable bundle ID. Three wishes and
  two retired Encores became six gifts with a manual snowman delivery in 1.2.2, then seven
  with a second in 1.2.3. Two restarts preserved the collection, Heavy snow, Calm wind,
  automatic visits off, sharing protection off and busy warnings off.
- **Pending:** ask affected users to try the window test below. The deterministic test checks
  the shader defect; only a retest on their machines can confirm it accounts for their reports.

## Preview 5 · Clear skies and resuming snow · 2026-12-28

Quit any running copy, then open `macos/dist/Snowdrift-1.3.0-preview.5/Snowdrift.app`.
To rebuild on this branch, run `macos/scripts/build-app.sh 1.3.0-preview.5`. The script keeps
the previous ZIPs and uses the preview identifier, preferences and signing requirement.
Both slices target macOS 14. The extracted app passed strict signature verification and
`--selftest` on Apple Silicon. ZIP SHA-256:
`e23f49e87ee53146e4292fb55aecdb36aee72c4aa4b09dae986e103ccb00d62a`.

- **Clear skies:** [the renderer](../macos/Sources/Snowdrift/Renderer.swift) keeps the last
  picture on each display while the sky and piles are still. It checks for changes before asking
  Metal for another drawable. Snow physics, window tracking, the pointer, weather and Santa
  keep running. Try `--natural-demo --seconds 120` and move a window during the gap in snowfall.
- **Window tracking:** an unchanged, stationary window list no longer triggers another pass over
  every corner and overlap. A window moving without a mouse press used to stay at four samples
  per second because its first slow sample had no velocity estimate. A change in position or
  size now triggers fast tracking even before velocity is known. Z-order changes also redraw.
- **Pause and wake:** turn snow off, move the pointer across a pile, then turn it back on.
  The gap shouldn't plow snow. The next real push should. The same reset applies to locking,
  display sleep and rearranging screens. Each display checks flake landings using the same
  weather clock that positions the flakes. Previously the first tick after a pause could
  advance the weather by one second and test only 0.1 seconds of travel for landings.

### On battery · M2 MacBook Air, 1470×956 pt, 60 Hz

Ran the extracted Preview 5 binary in test bundles with disposable settings, Medium snow,
Breeze wind and the settings window closed. The Mac was unplugged. Each `--bench 60 --log`
run included a three-second warm-up. CPU is a percentage of one core. Power is the kernel's
estimate for the process, not the Mac's battery drain.

| Ordinary snowfall | Completed fps | CPU | Metal time | Million instructions/s | Estimated power |
|---|---:|---:|---:|---:|---:|
| Saver off, 80% charge | 59.26 | 5.12% | 9.10% | 65.9 | 12.7 mW |
| Saver on, 79% charge | 29.99 | 3.75% | 0.37% | 36.0 | 4.2 mW |

CPU was above the 3% goal in both runs. System load and window activity differed (27% vs
21% system CPU, 418 vs 257 window polls). Metal time is elapsed command-buffer time. Its high
60 fps readings also occurred in Preview 4. Four 15-second runs with 76 polls each
gave 18.02%, 15.94%, 9.94% and 17.35% (versions 4, 5, 5, 4). Both builds contain identical Metal
source. Recheck on a quiet desktop before attributing changes in ordinary snowfall to the renderer.

For the **clear sky** comparison, a temporary app advanced the Natural snowfall clock to the
first fully clear spell, then measured the live overlay with Smart Battery Saver on, one tracked
window and one surface. These 24-second samples start after a three-second warm-up. Zero frames
means the existing picture stayed on screen. System load differed (21% and 13%).

| Clear sky | Completed frames | CPU | Metal time | Million instructions/s | Estimated power |
|---|---:|---:|---:|---:|---:|
| Preview 4 | 720 | 2.00% | 0.40% | 30.0 | 14.8 mW |
| Preview 5 changes | 0 | 0.83% | 0.00% | 7.3 | 0.6 mW |

In a second run with a test panel, movement triggered 74 window samples in two seconds
(previously eight). Changing shading, clearing snow, waking and resuming each drew one frame.
A snow burst drew 46 frames. Simulated display sleep stopped drawing and polling, and wake
preserved a manual pause. In the first second after wake the weather clock advanced 0.98 s
(previously 1.97 s). Snow restarted from the top when the clear spell ended.

## Preview 4 · Diagonal white flash · 2026-12-28

The fix is included in Preview 4 and later, and in the 1.2.3 candidate. To check the report,
try Heavy snow over several staggered window tops, including while dragging a window. A thin, momentary line
from a ledge towards the upper right is the symptom under investigation. The wishing star
is a separate, deliberate 2.4-second trail with a darkened sky, glitter and “Make a wish”.

![Simulated out-of-order landing with the old Metal shader, on a plain background](images/flake-landing-before.png)

The [Metal shader](../macos/Sources/Snowdrift/Shaders.swift) draws a flake as two triangles
sharing four corners. Vertex 0 recorded a landing and
all four vertices read that record in the same draw. Those reads could disagree. The old
shader moved each hidden corner to `(2, 2, 2, 1)` in clip space. Even one corner there could
stretch a triangle across the desktop for one frame. The same pattern is in macOS 1.2.2
and Windows 1.1.0. All four corners now compute the crossing from position and elapsed time.
The record is only read on non-crossing frames. Hidden flakes collapse at their own centre.

- **Reproduction:** on an M2, ordinary draws did not show a line. A temporary Metal probe
  forced the three non-writing corners to see the prior value on a crossing. In a 640×400
  render of one 5-point flake, the 1.2.2 shader drew 490 nontransparent pixels, spanning
  x=170–563. The fix drew zero on contact and kept the normal airborne sample at 21 pixels.
  The image above is the forced case, not a capture from a reporting user.
- **Regression:** `--selftest` now [draws the second triangle alone](../macos/Sources/Snowdrift/Renderer.swift)
  before the writer. This failed with 12 pixels on the original preview and passed with zero
  after the fix. It checks that an already-passed ledge doesn't swallow a flake, a landed
  one stays hidden when the ledge disappears, and the next trip is visible. The extracted
  universal preview ZIP passed strict signature verification and `--selftest` on Apple Silicon.

## Preview 3 · Snow behind other windows · 2026-12-27

Quit the earlier preview from the ❄ menu, then open `macos/dist/Snowdrift-1.3.0-preview.3/Snowdrift.app`.
To test quickly, run its `Contents/MacOS/Snowdrift` executable with `--snowrate 100 --seconds 90`.
Cover part of a snowy window with another one, move the front window up against the menu bar,
then bring the rear window forward. Its snow should still be there when uncovered.

The Metal depth pass used to draw only windows with a snow surface. Tops at or within one
point of the menu bar, or with their midpoint off screen, were skipped. The whole window
then disappeared from the depth pass too. During a drag, extrapolating the mask could also
expose a strip of snow at the trailing edge.

[WindowTracker](../macos/Sources/Snowdrift/WindowTracker.swift) now includes floating app
panels and Snowdrift's settings as covers. [Snowpack](../macos/Sources/Snowdrift/Snowpack.swift)
keeps window bodies separate from ledges, masking both sampled and predicted positions in
front of rear piles. [Metal](../macos/Sources/Snowdrift/Renderer.swift) clips the covered
parts of each supporting edge too, so a deep pile can't peek over a nearly level window.
The landing map and pointer use the same visibility information.

- Before the fix, a 200 × 8 pt overlap showed all 1,600 rear snow pixels behind tiled,
  maximized and partly off-screen windows, and 120 during a simulated 900 pt/s drag.
  [The regression test](../macos/Sources/Snowdrift/PileTest.swift) now checks for zero in
  each case, 800 when only the upper half is covered, and 1,600 after uncovering. It also
  checks z-order changes, the landing map and preservation of the original pile. `--selftest`
  runs the pixel checks when Metal is available.
- A temporary two-process AppKit test used real window positions and ordering. The overlay's
  alpha was 0 at the overlap and 255 on the exposed side for normal, tiled and floating
  foreground windows. Both positions read 255 after bringing the snowy window forward.
- The extracted universal ZIP passed strict signature verification and `--selftest` on Apple Silicon.

## Preview 2 · System pane flicker · 2026-12-27

The local test build is `macos/dist/Snowdrift-1.3.0-preview.2/Snowdrift.app`, with the ZIP
beside its folder. Quit the earlier preview from the ❄ menu before opening this one. It uses
the same preview preferences. To check the fix, keep **System** visible for 15 seconds and
watch the snow while the CPU, GPU and memory figures change. Compare with the window closed.

Previously each two-second update refreshed the entire form. Six synchronous Launch at Login
queries per update took 22–30 ms together. On the M2 at 75 Hz with Snowstorm, all six updates
in a timing run coincided with 40–53 ms gaps between presented frames. The form now reads a
cached status, refreshed when System opens or regains focus. Only the usage row observes new
samples. A separate actor reads the system counters, and pausing discards any in-flight result.

- In a temporary instrumented build, six updates caused no form redraws or login queries after
  setup. The longest gap between presented frames after warm-up was 26.7 ms both with System
  visible and with settings closed (15 seconds each, target 60 fps).
- With a deliberate 200 ms delay in each of 17 samples, the overlay presented 12–13 frames
  during every read. There was one 40 ms gap as the first figures appeared. Subsequent updates
  stayed within 26.7 ms. Accuracy also showed the current permission states.
- The universal ZIP contains `arm64` and `x86_64` builds targeting macOS 14. The extracted app
  passed strict signature verification and `--selftest` on Apple Silicon.

## M16 · Natural snowfall · 2026-12-27

![Snow pane with Natural snowfall enabled and Light snow selected](images/window-natural.png)

**Snow → Natural snowfall** is optional and saved independently of the weather preset. The
[weather clock](../macos/Sources/Snowdrift/NaturalSnowfall.swift) runs on desktop frames. It
holds a level for 8–16 minutes, then eases toward a lighter or heavier level over 90–180 seconds.
After three to five variations it tapers to zero over 2–4 minutes. No new flakes enter for 4–8
minutes. The restart takes 90–180 seconds. Pauses and sleep don't replay missed weather.

The Metal shader looks up the intensity when each flake **entered** the screen. Only new flakes
are affected. The final few land normally; returning snow starts at the top. This uses one second
of history per entry in a 1 KiB buffer during changes, with one static set of flake paths per
screen. A clear sky skips the ordinary flake draw. Piles respond with a delay based on surface
height. The mouse, window physics and gift effects still work, including blizzards.

- `--selftest` simulates eight hours and checks the rate of change, rare stops, gradual restarts,
  in-flight flakes, accumulation during clear spells, a blizzard and turning the option off.
- A separate test app verified the switch starts off, saves through the settings binding,
  survives a relaunch, pause and preset change, and can be turned off again.
- The final Phase 3 preview ZIP contains `arm64` and `x86_64` builds. Its extracted app passed
  strict signature verification and `--selftest` on Apple Silicon.
- A temporary off-screen Metal test rendered Light snow at 1920×1080 with `--natural-demo`.
  By 45 s the upper third was clear while flakes remained lower down. At 68 and 72 s the entire
  sky was clear. A blizzard still rendered at 72 s. At 81 s new flakes appeared only in the upper
  third and at 116 s all thirds had snow again. Also checked continuity at the 4,096 s shader
  clock boundary. Times depend on display height and the random flake paths.
- To review the transition, run `swift run -c release Snowdrift --natural-demo --seconds 120`
  from `macos/`. On taller displays allow longer for flakes to finish falling. This demo changes
  the weather timing only for the current run.

## Smart Battery Saver · 2026-12-27

[BatterySaver.swift](../macos/Sources/Snowdrift/BatterySaver.swift) reads the active power source
and charge through IOKit. A power notification, a macOS Low Power Mode change, a wake or a change
to the switch in **System** refreshes that snapshot. The desktop and Home preview use the same
policy. A Space switch can boost drawing only at normal power.

On an M2 on external power with a 1920×1080, 75 Hz display, a temporary test app simulated
power notifications while drawing the real Metal overlay. It used separate preferences, Medium
snow and Breeze wind. Two passes in opposite order gave these 12-second samples with one tracked
window, the settings window closed and 48–49 window queries per sample:

| Simulated source | Completed fps | CPU (% of one core) | Metal time | Million instructions/s |
|---|---:|---:|---:|---:|
| Battery, 20% | 20.00 | 1.00% | 0.43% | 27.7 |
| Battery, 55% | 29.99 | 1.45% | 0.64% | 37.6 |
| External power | 60.02 | 1.76% | 1.29% | 57.8 |

The table shows the return pass. Window activity changed during the first pass. No power reads
occurred within any sample. These measurements show rendering cost, not battery life.

- With Home visible, a draw counter measured 14.57 fps on battery, zero at 20%, 14.75 fps
  back at 21% and 30.42 fps after disabling the saver. The opt-out survived a restart.
- Checked the live System labels in light and dark appearances, including a 720×480 window,
  the 20% threshold, Low Power Mode with the saver off, plugging in while paused, and waking
  on a different power source. The ground pile kept its identity across transitions.
- At 20 fps on 75 Hz, the old 50 ms simulation limit discarded part of each four-refresh frame.
  A parachute fell 52.25 instead of 55 points in one second. Snow and visits now allow steps up
  to 1/15 s. `--selftest` switches to the low battery cap during a delivery and checks the distance.
- Built for `arm64` and `x86_64`, minimum macOS 14. After extraction the ad-hoc signed universal
  app passed `codesign --verify --strict` and `--selftest` on Apple Silicon. It produced all seven
  `--window-shots` images and ran the [active snowman benchmark](living-snowmen.md#local-results-2026-12-27).

## Repeat on a MacBook

From `macos/` with other instances closed:

```sh
swift run -c release Snowdrift --selftest
swift run -c release Snowdrift --open --snowman-demo --log
```

1. Pick a preset, then open **System**. Unplug and reconnect. Check the source and frame limit
   under Smart Battery Saver, the existing piles and the snowman. Check Home above and below
   20% charge. Switch the saver off and back on. Repeat with macOS Low Power Mode on.
2. Change power source during lid sleep. After wake, check that the limit follows the new source
   and manually paused snow stays paused. Quit before running benchmarks.
3. Compare `swift run -c release Snowdrift --bench 60 --log` with the saver on and off while
   actually unplugged. Keep display, windows, weather and system load comparable. Record completed
   fps and process power alongside CPU. Real power-source transitions, lid sleep, low charge
   and mixed-display tests are still pending.
