# Snowdrift for macOS: 1.3 development checks

Last release: **1.2.2**. The settings window, illustrated collection, varied snowmen and
per-display frame pacing are in development. Windows has a [separate checklist](windows-phase-1.md).

## Checked locally, 2026-12-27

- Release builds for Apple Silicon and Intel, targeting macOS 14. Execution was on Apple Silicon.
- `--selftest`: physics, simulated display rates and changes, update selection and all five
  surprises. With every settling switch off, flakes still reach the screen edge and a manually
  sent gift lands, opens once and leaves a snowman standing. Only a fully opaque cane sprite
  is eligible to replace the pointer.
- `--window-shots`: all seven panes, light and dark appearances, compact and default layouts.
  Separate test preferences covered empty, partial and complete collections, retired `encore`
  counts, automatic visits off, Santa in flight, and out-of-range selection indices.
  The [README pictures](../README.md) use sample collection counts.

Two separate `--bench 8` runs after the 3 s warm-up, on an M2 with one 1920×1080, 75 Hz
display, 60 fps requested, Medium snow and Breeze wind. These are short samples with one
snow surface, not a long-running memory test.

| Window | Completed fps | CPU (% of one core) | Metal time | Footprint |
|---|---:|---:|---:|---:|
| Closed | 60.08 | 2.19% | 1.36% | 35.6 MiB |
| Home preview open | 60.00 | 6.46% | 1.33% | 62.2 MiB |

## Repeat locally

From `macos/`, with other Snowdrift instances closed:

```sh
swift build -c release
exe="$(swift build -c release --show-bin-path)/Snowdrift"
"$exe" --selftest
"$exe" --bench 30
"$exe" --bench 30 --open
shots=$(mktemp -d)
"$exe" --window-shots "$shots"
```

## Before release

- Use a test copy of 1.2.2 preferences. Confirm snowfall, wind, visits, sharing and busy warnings
  survive an upgrade. Check `giftsOpened` and `surpriseFinds` before and after a gift and restart;
  retired `encore` counts must not unlock `cane` or count toward the five current finds.
- Try two physical displays at different scales and refresh rates. Change just the refresh rate,
  switch Spaces, then unplug one display. Inspect piles and verify the cursor across the seam,
  including during a cane visit. Check fade-in, clicks, fade-out, menu opening, pause and quit.
- Check the preview with Reduce Motion, and exercise Launch at Login, both optional permissions,
  and Check for Updates from a signed app. Verify the memory footprint stabilizes after repeated
  window opens and closes and a long visit cycle.
- Build and verify the universal app and ZIP with `scripts/build-app.sh` when ready to release.
  The script recreates `macos/dist/`.
