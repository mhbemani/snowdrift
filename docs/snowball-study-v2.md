# Snowball splash · take two

**Review outcome:** the owner prefers this direction, with four requested
refinements. The owner subsequently approved [take three](snowball-study-v3.md): continuous release,
a softer edge, broken residue and independently melting splash fragments.

**January 1, 2027 · superseded by the approved take three.** The owner preferred the original
over the first experiment. Keep that original as the reference: a full irregular
splat, blue-grey edges, visible scattered snow and uneven drips. The first
experiment's compact powder shape and rounded sliding lump were not accepted.

Open [the second comparison](previews/snowball-study-v2.html). Original is on the
left; **Full splash** is on the right. **Inspect splash** enlarges the impact.
Replay, scrub, slow down and switch between light and dark sample desktops.
The [first comparison](previews/snowball-study.html) remains available.

![Take two, close-up](images/snowball-study-v2.png)

## What changed

- A full white center with unequal, rounded fingers of snow, a blue-grey edge,
  fine packed-snow texture and a shaded lower fold. Two seeded variants.
- Clusters of detached splashes around the main mass. These live on a separate
  sprite and stay at the impact point while the main splat slides. They fade
  gradually instead of travelling with it.
- Three attached drips with different widths and lengths; they stretch farther
  in the sliding artwork. The payload keeps its broad, ragged outline.
- A more visible wet trail with three uneven tracks. The existing timing, snow
  deposited at the bottom, collection and persistent thrower are retained.

The artwork stays in [snowball_art.py](../assets/visit/snowball_art.py), packed
into the shared atlas. `splash-flecks` is appended at index 67, after the earlier
experiment's two additions. Existing gifts and caption keep their IDs. Both
[Swift](../macos/Sources/Snowdrift/Visit.swift) and
[Rust](../windows/src/visit.rs) keep the scattered splash stationary.
The native `--snowball-demo` command now uses this second design.

The browser demo uses the actual native model export and embedded atlas. Its
close-up is a camera crop for inspection, not an enlargement of the actual
desktop effect. It works offline and writes no settings.

## Recreate

From `macos/`, export the new native model with
`swift run -c release Snowdrift --snowball-study /tmp/snowball-take-two.json`.
From the repository root, build the review:

```sh
python3 assets/visit/make-snowball-review.py BEFORE.json /tmp/snowball-take-two.json docs/previews/snowball-study-v2.html \
  --take 02 --name 'Full splash' \
  --description 'A fuller shape, scattered snow, and long, uneven drips.' \
  --caption 'Rounded splash lobes · stuck snow fragments · uneven drips · a visible wet trail'
```

The original capture remains embedded in the first comparison; the local
`before.json` is also in `/private/tmp/snowdrift-snowball-mtts4_zp/`. The first
experiment's source was backed up to `/private/tmp/snowdrift-snowball-v2-e0oy4sqa/`.
Temporary backups are not durable.

Validation covers Mac self-tests, Windows portable simulation tests, valid
sprite geometry, glass cleanup and stationary splash fragments during the slide.
The browser check covers playback, controls, close-up, background switching and
narrow layout. Native Windows appearance still needs HP. This is a local design
experiment, pending the owner's review.
