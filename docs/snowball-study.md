# Snow on glass · design experiment

**Review outcome:** the owner prefers the original. This first experiment was
not accepted. Continue with [take two](snowball-study-v2.md), which retains the
full irregular splash and reworks its lobes, scattered snow and drips.
The final production replacement is the approved [take three](snowball-study-v3.md).

**January 1, 2027.** A local redesign requested as the first Codex experiment.
The owner has not approved it for production. The 1.3.0 release refs and packages
remain the release candidates described in the [handoff](README.md).

Open [the interactive comparison](previews/snowball-study.html) in a browser.
It is self-contained and works offline. Play, pause, scrub, choose quarter or half
speed, and compare against a light or dark desktop.

![Original and redesigned impact](images/snowball-study.png)

## Design

The old effect keeps the outlined splat and its satellite flecks together as one
image, stretches it on the way down, and draws a broad translucent smear behind it.

The experiment uses two irregular, shaded powder impacts with fine grain and no
heavy outline. Eighteen loose crumbs disperse and fade during the first 0.8 seconds.
Three small melt beads escape before the whole clump slides. As it releases, the
impact changes into a compact, rounded payload with a heavier lower lip. Thin wet
edges and broken frost replace the broad smear. The trail fades for 1.3 seconds
after the payload has cleared the screen. Melt beads stop at that screen's edge.

The existing throw, three-second cling, gravity, collection rules, persistent
thrower and snow deposited at the bottom remain. Reduce Motion removes the
springy impact and loose powder. Both ports use the same time-based formulas and
sprite atlas. The two new sprite IDs follow the caption, preserving all gift IDs.

## Source and review

- Artwork: [snowball_art.py](../assets/visit/snowball_art.py), called by
  [make.py](../assets/visit/make.py). Run `python3 make.py` then
  `swift make-atlas.swift` from `assets/visit/` on a Mac. Generated SVGs, the
  Windows PNG and both atlas definitions belong together.
- Motion: [Swift](../macos/Sources/Snowdrift/Visit.swift) and
  [Rust](../windows/src/visit.rs).
- Capture: [SnowballStudy.swift](../macos/Sources/Snowdrift/SnowballStudy.swift)
  exports the actual model's sprite positions and embedded atlas at 60 fps.
  It uses a synthetic 960 × 600 screen and writes no user preferences or collection.
  The review background is illustrative; it is not a desktop recording.
- Viewer builder: [make-snowball-review.py](../assets/visit/make-snowball-review.py).
  The original capture is embedded permanently in the comparison. Its thrower was
  captured with Reduce Motion on; the new capture shows normal motion. The glass
  effect has the same throw, impact and slide timestamps in both captures.

To run the new throw on the Mac, close any other Snowdrift copy and run:

```sh
cd macos
swift run -c release Snowdrift --snowball-demo --seconds 16
```

The demo starts on the first awake desktop frame, exits automatically, skips
permission offers and does not add gifts. The normal animation settings still apply.

To export the new model and rebuild the comparison:

```sh
cd macos
swift run -c release Snowdrift --snowball-study /tmp/snowball-after.json
cd ..
python3 assets/visit/make-snowball-review.py BEFORE.json /tmp/snowball-after.json docs/previews/snowball-study.html
```

Add `--reduce-motion` to the export command to inspect the reduced version.
Original working-tree files and `before.json` were also saved locally in
`/private/tmp/snowdrift-snowball-mtts4_zp/`; that temporary backup is not durable.
No branch switch, commit, release publication or HP connection was made.

## Validation

- Mac release build and `--selftest`, including sliding payload, increasing fall
  distance, trail presence and complete glass cleanup.
- Windows portable simulation suite: four seeds each at 20, 30, 60 and 120 fps,
  including the real delivery, release, impact, slide, trail, tumble and cleanup.
  Every sampled sprite must have a valid atlas index, finite geometry and valid opacity.
- Headless Chrome: embedded artwork, playback, replay, timeline, chapter buttons,
  background switch, narrow layout and absence of JavaScript exceptions.
- Exact RGBA comparison: all 62 existing sprites outside the three redesigned
  glass sprites are unchanged, including the snowmen, gifts and candy cane.
- Normal and reduced exports have finite geometry and valid opacity throughout;
  the reduced export omits loose powder and melt beads remain on their display.

Windows native rendering and the visible HP desktop remain untested for this
experiment. The browser review does not measure native frame pacing or power use.
