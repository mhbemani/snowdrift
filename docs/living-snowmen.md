# Living snowmen · macOS 1.3

Snowmen react to the pointer in [macOS 1.3](macos-1.3-release-notes.md).
Windows 1.1 still has the original wave. See the [macOS release checks](macos-1.3.md).

![The same snowman at rest, raising a twig, looking left, blinking, looking right and resting again.](images/living-snowman.png)

## Try it

From `macos/`, with other Snowdrift instances closed:

```sh
swift run -c release Snowdrift --snowman-demo --seconds 60
```

- Look in the middle of the Dock, or at the bottom of the main screen if the Dock isn't a snow surface.
  The demo starts on the first desktop frame and doesn't record gifts or show permission offers.
- Move in an arc about 60–90 points above the snowman's head. The eyes and carrot turn together.
  Move away, then come back a few seconds later for a wave. The hat tilts with the head, and the
  same arm always waves. After two seconds, sweep through the head or body to knock it over.
- With macOS **Reduce Motion** on, standing snowmen keep their original pose. They can still ride
  a window, fall, melt or be knocked over. The snowball throw uses a simpler arm pose.

## How it works

[`SnowmanMotion.swift`](../macos/Sources/Snowdrift/SnowmanMotion.swift) keeps each snowman's
expression separate from its permanent features. It reuses the snowplow's pointer sample in global
points. Attention tapers off between 140 and 240 points. A greeting needs movement within 100 points,
an exit beyond 135 before the next approach and at least three seconds between waves. Blinks take
0.2 seconds, with a random delay between them. Once the gaze settles, the sprite list becomes
identical again and Core Animation skips updates until the next change.

## Checks

- `swift run -c release Snowdrift --selftest` simulates 20, 30, 60 and 120 Hz, both facing directions,
  negative screen coordinates, blinking, returning to rest, greetings and Reduce Motion. It exercises
  a push after pause, all three tumbling pieces, snow on impact, melting and idle scheduling. It also
  checks the snowball's release point, the thrower's return to rest and gift placement at a seam
  between vertically stacked screens.
- For a live throw, run `swift run -c release Snowdrift --bench 40 --santa 0 --surprise snowball --auto-open 0.5 --log`.
  Watch the twig lift the ball and settle back down. The thrower stays and is then pushed over
  automatically. Benchmark runs don't add to the collection.
- Still to try on hardware: two stacked displays with different scales, the real Reduce Motion
  switch during a greeting, and moving a window beneath a stationary pointer.

### Local results, 2026-12-27

The initial demo ran at 60.00 fps, 2.50% of one core and 40.8 MiB on an M2 with a single
1920×1080, 75 Hz display, Medium snow and Breeze wind (`--snowman-demo --bench 20 --log`).
This sample predates the throw and sleep fixes. The pose strip above uses the app's sprite
sheet and Core Animation layers with a simulated pointer.

The final universal preview passed strict signature verification and `--selftest` on Apple Silicon.
Both `arm64` and `x86_64` slices target macOS 14. In two `--bench 30` runs started with the
display already asleep, window queries fell from 138 to one startup query after the sleep fix.
Both runs rendered zero frames.

On an awake desktop, the [Phase 3 preview](phase-3.md) extracted from the universal ZIP completed
1,800 frames in 30 s at 60.00 fps with the same display and weather, on external power. It used
5.46% of one core, 1.19% Metal time, 42.2 MiB and 66.9 million instructions/s. CPU time exceeded
the 3% goal, even though the instruction rate was close to the initial demo's 67.1 million/s.

A test app launched with the display already asleep, then received simulated wake, sleep and
wake notifications. It showed one click-through snowman across 200 frames, removed the panel
on sleep, restored it once on wake and released it after melting.
