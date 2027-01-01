# Snowdrift for Windows · Phase 4

## Final checks for 1.3.0

The owner reviewed the corrected Preview 4. Windows 1.1.0 remains the public release.
The next test is a native **1.3.0** build with the version and license changes. Wait for
the owner to confirm HP is available. Follow the [workspace rules](windows-plan.md#working-on-the-test-laptop-a-friends-machine).

**Local preparation · 2026-12-31.** The portable Rust tests passed on the Mac. Rust 1.100.1
cross-compiled the candidate offline as an x64 Windows GUI executable. `Cargo.lock` pins the
same dependencies used in the earlier preview cross-build. A local packaging run with simulated
transfers verified the executable, `LICENSE` and `NOTICE` byte for byte. The ZIP check rejected
a missing notice, a modified license and an extra INI. Native tests and the desktop launcher
still need HP. Use the native build for the release.

1. Use the local `release/windows-1.3.0` candidate (`3a09f65`), based on `main` at `eec94cb`.
   Use a separate worktree: `git worktree add --detach ../snowdrift-win-qa 3a09f65`.
   The `feature/living-snowmen` checkout still builds Preview 4. Quit running copies from the tray.
   From the candidate's `windows/` folder run
   `./sync.sh --check`, `./sync.sh`, `./test.sh`, `./package.sh`, then `./test.sh --package`.
   The stable staging folder is `D:\snowdrift\Snowdrift` (previously the 1.2 candidate).
   Check that the executable there matches the extracted ZIP. Record the ZIP and EXE hashes.
2. In a disposable copy under `qa`, upgrade from the 1.1 baseline using an INI with three
   wishes and two retired Encores. Check for five gifts, no canes, and preserved settings.
   Change the weather and open a gift. Restart twice and check the collection and Custom.
   Compare `--bench 30 --fps 60 --log` with a 120 s run adding `--santa-every 15
   --surprise-cycle --auto-open 1`. These are off-screen measurements.
3. On the visible desktop run [release-check.cmd](../windows/README.md#test-laptop) once:
   pause and resume, switch virtual desktops and back, click the busy notification, then
   let the cane expire over an app with the tray closed. Check `qa\release-desktop\result.txt`
   for the **1.3.0** executable hash, actual pause/resume, parked and restored snow, notice
   click, and cursor handoff and restoration. Confirm the visible behaviour separately.
4. Finish the [settings and hardware checks](#still-to-confirm-on-the-visible-desktop) on
   that same build. Record results and any untested hardware before preparing a Windows release.

## Preview 4 · 2026-12-28

**Try on HP:** choose **Quit Snowdrift** in the running copy’s tray menu, then open
`D:\snowdrift\Preview-4\Snowdrift.exe`. The first Preview 4 build in `target\release` has
the same version number and can show two sets of window buttons. A second launch opens
the already-running version. Preview 3 is in `Preview-3` and [Preview 2](windows-phase-2.md) is in `Preview`
with its own INI. To try a previous collection, copy its `snowdrift.ini` beside the new
executable before starting. The 1.2 candidate is in `Snowdrift`.

| Home · 125% | Santa & Gifts · compact, 150% |
|---|---|
| ![Weather presets and live preview](images/windows-preview4-home.png) | ![Gift illustrations and sample counts](images/windows-preview4-gifts.png) |

## Preview 4 · Settings and artwork

Preview 3 used integer GDI primitives and a static illustration behind the animated dots.
[Direct2D and DirectWrite](../windows/src/paint.rs) now draw the controls, type, icons and
illustrations at the window's DPI. The pane heading also serves as the drag strip. The three
caption buttons use Windows system commands. The other buttons retain native keyboard focus.

- **Title bar:** the first Preview 4 build asked Windows for a title bar as well as drawing
  its own buttons. The [settings window](../windows/src/appwindow.rs) now requests a resizable
  frame without a native caption. Check for a single row of minimize, maximize/restore and
  close buttons, including after maximizing and restoring the window.
- **Home:** choose Winter Evening. The [miniature desktop](../windows/src/miniature.rs)
  uses the [Mac preview's](../macos/Sources/Snowdrift/SnowPreview.swift) moonlight,
  overlapping mountains, rounded windows, flake paths and shaded piles. The foreground
  window slides every five seconds. Try Clear All Snow and watch the piles return over six
  seconds. Try turning off **Appearance → Let snow lean and bounce**. With desktop snow off,
  the sample is labelled and still. Windows animation effects and battery limits still apply.
- **Weather:** the renderer sends a short history of incoming snow to the preview during
  changes. To see a clear spell quickly, run `Snowdrift.exe --open --natural-demo --seconds 120`.
  Each preview flake uses the weather when it entered. The shorter fall in the miniature
  means it clears sooner than the full desktop.
- **Santa & Gifts:** same snowman pose code as the desktop, layered artwork for the star
  and cane, a wind symbol for the blizzard, and an explicit lock for undiscovered gifts.
- **System:** CPU and memory have separate readouts. Usage and gift counts in screenshots
  are sample values. The review output also includes [Home in light mode](images/windows-preview4-light.png).

## Preview 3 · First Windows parity build

[Earlier Home](images/windows-home.png) · [Earlier collection](images/windows-gifts.png)

- **Dragging, resizing and tray menus.** Win32 handles these interactions inside a nested
  message loop. Preview 2 waited for that loop to return before drawing another frame.
  [The UI thread](../windows/src/ui.rs) now owns the window, tray and popup. It exchanges
  settings and actions with the desktop thread, which keeps its own frame timer, Direct3D
  objects, physics and gift windows. The normal cursor returns before a menu opens.
- **Settings.** More compact navigation and switches, grouped rows, colour swatches and
  illustrated gift counts. The Snow icon no longer depends on a missing Windows 10 glyph.
  A [window timer](../windows/src/appwindow.rs) moves the miniature snow even inside the
  native loops. Its landscape is cached between frames.
- **Weather.** Home offers Gentle Snowfall, Winter Evening, Snowstorm and Custom. Manual
  changes start from the displayed weather. The last custom combination stays in the five
  original INI keys. Changing density reuses the flake buffers and the existing overlays.
- **Natural snowfall** in Snow is off by default. [One weather clock](../windows/src/weather.rs)
  tracks when flakes entered each screen. The last ones finish falling before a clear spell.
  An unchanged scene can skip presentation until a surface, visit or the weather changes.
- **Smart Battery Saver** in System defaults on. The desktop and preview are capped at 30/15
  fps on battery and 20/still at 20% or below. Windows Energy Saver applies the 30/15 limits
  even if the app switch is off. Windows power notifications refresh the source and charge.
- **Living snowmen** blink, look towards the pointer and greet it. The snowball thrower
  stays after the throw. Disabling Windows animation effects keeps standing snowmen still.
  `--snowman-demo` and `--natural-demo` skip collection changes for the test run.

## Rebuilding on HP

Source: `windows/` in the `feature/living-snowmen` development checkout. The earlier
`feature/windows-phase-4` worktree contains a Preview 2 snapshot. From `windows/` run
`./sync.sh --check`, `./sync.sh`, `./test.sh`, `./package.sh --preview`, then
`./test.sh --package` following the [HP workspace rules](windows-plan.md#working-on-the-test-laptop-a-friends-machine).
The scripts now stage numbered previews separately.

## Preview 4 checks

- **Washed-out sky and exit crash:** the cached sky comes from a device context whose
  alpha byte is undefined. [Treat it as opaque](../windows/src/paint.rs); only WIC sprites
  use premultiplied alpha. [Home's screenshot test](../windows/src/windowart.rs) compares a
  preview-only repaint with the same area of a full page. At least half should be night sky;
  at most 1% of pixels may differ by more than four channel levels. Release the thread-local
  drawing factories on the UI thread before its COM apartment closes. Waiting for process
  teardown crashed the initial screenshot build even after it had written the images.
- **Screenshot coverage:** expect 21 BMPs, seven each at 96 DPI (light, 864×536 DIPs),
  120 DPI (dark, 864×536) and 144 DPI (dark, compact 720×464). Check the process exit code
  too. The candidate's CI counts seven per DPI, replacing the older two-size assumption.
- **Duplicate buttons:** the original `--window-shots` images only covered the client area.
  A new `GetTitleBarInfo` check failed on HP with the old window style: Windows reported a
  28-pixel-high title bar with its own minimize, maximize and close buttons. With the fix,
  Windows reports its title bar hidden on opening, maximizing, restoring from maximized
  and minimized states, and reopening. The check also exercises the top resize edge,
  drag strip, all three integrated buttons and preview pausing on minimize.
- **Build:** the original executable was running on HP, so the offline release build used
  `qa\p4-caption\target`. The staged `Preview-4\Snowdrift.exe` matched the single executable
  in `windows/dist/Snowdrift-windows-1.3.0-preview.4.zip`. ZIP SHA-256:
  `89146ffc901f7f1fc573e2d706beeb631aedd21c82cf92d6b22569080455a80b`.
- **Tests:** the portable simulation and Windows cross-check passed on the Mac. Both the HP
  build and extracted ZIP passed `--selftest`, `--track-test`, `--render-test`, `--window-shots`
  and `--interaction-test`. All seven panes rendered at 100%, 125% and 150%. During move,
  resize and tray-menu tests the packaged build drew 60 Direct3D frames per mode with pixel
  changes and 19, 21 and 22 distinct Direct2D preview updates respectively. These checks ran on
  the hidden SSH desktop.
- **Desktop review:** after trying the corrected Preview 4 build, the owner reported no
  visible problems. The duplicate-button report is closed. The specific hardware and
  interaction checks below still need individual confirmation.

## Preview 3 checks

- The portable Rust simulation suite passed on the Mac. On HP the release build and
  extracted ZIP passed `--selftest`, `--track-test`, `--render-test`, `--window-shots` and
  `--interaction-test`. The ZIP has one executable, byte-identical to the staged copy.
  `windows/dist/Snowdrift-windows-1.3.0-preview.3.zip` SHA-256:
  `1e9f25fa74d192334e4b9926a80914854f5febd91c82bb8ef5dbf97cb0336c2f`.
- `--interaction-test` runs the native settings window and popup with no tray registration
  or settings writes. `GetGUIThreadInfo` confirms the UI thread is inside the requested
  mode. These are 60 samples per mode, paced at 60 Hz, from the extracted ZIP. Both the
  640×400 D3D target and the miniature GDI preview are **off-screen**. Windows does not
  deliver normal paint requests to the hidden SSH desktop, so the test draws the preview
  into its own bitmap at each timer tick and compares it with the previous image.

  | Windows mode | D3D frames in mode | D3D pixels changed | Distinct preview updates |
  |---|---:|---|---:|
  | Move | 60 | yes | 20 |
  | Resize | 60 | yes | 21 |
  | Tray menu | 60 | yes | 22 |

- D3D weather check: the 400-DIP sky had zero visible pixels at 47 s, a blizzard drew
  across both halves at the same time, returning snow drew 60 pixels above the midpoint
  and zero below at 55 s, and both halves had snow again at 80 s. The landing triangle,
  overlap, pointer, throw and tumble checks also passed. The low-frame-rate simulation
  now samples the first tumbling frame, before the bottom ball can shatter on the taskbar.
- All seven panes rendered in light and dark mode. The controls test covers preset selection,
  both new switches, pausing, closing, reopening and a simulated 20% charge.
- `--bench 20 --fps 60 --snowman-demo --log` on the extracted HP build drew 1,198 frames
  (59.88 fps, 0.31% of one CPU core). The benchmark automatically pushes the snowman over:
  its sprite sheet was loaded at 2 and 4 seconds and released by 6 seconds. This measures
  the off-screen renderer and simulation, excluding settings, desktop tracking and composition.

## Still to confirm on the visible desktop

1. Pick Winter Evening, drag the settings window slowly, hold the title bar still, resize,
   then leave the tray menu and a submenu open. Check both snowfalls and a Santa flight.
   Select Pause Snow and Resume Snow, then open the menu during a cane visit.
2. Change wind in the tray while Home is visible. Check Custom, the previous collection
   after relaunch, keyboard focus, switching monitors and the System readings.
3. Try unplugging, reconnecting and low charge on battery. Check sleep/wake and the Windows
   animation effects setting. The [earlier desktop results](windows-phase-1.md#desktop-checks)
   explain which scenarios still need visual confirmation.

Phase 5 remains postponed.
