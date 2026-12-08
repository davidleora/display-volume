# Handoff 2026-12-08: display mode lock and monitor brightness

For a Claude session on another Mac that has never seen this work. Everything here comes from the notes and the code written on 2026-12-08. Read it top to bottom before touching the branches.

## Summary

- Two branches, both off `main` (`2d353ac`), both pushed, no PRs yet:
  - `display-mode-lock` at `b906d7b`: keeps an external monitor at the mode you chose after reconnect, wake and login.
  - `monitor-brightness` at `f6bd6dc`: a brightness slider per external monitor (DDC/CI), and Open at Login turned on once on first launch.
- Both were built and passed `./build.sh test`. **Neither was installed or run on a real monitor.**
- During DDC brightness reads the 32M2V monitor dropped off the Mac once. **The cause is not confirmed.** The brightness branch, as written, reads DDC from every external monitor at launch, after every display change and every time the menu opens.

## 1. The branches

### `display-mode-lock` (`b906d7b`)

Commit: "✨ Keep each display's chosen mode after reconnect, wake and login".

| File | What it adds |
|---|---|
| `Sources/ModeRule.swift` | Pure rules: `DisplayIdentity` (vendor, model, serial), `ModeSpec` (size, pixel size, refresh rate), `modeAction` (keep / switch / unavailable), which display changes need a check, keep / forget a mode in the list |
| `Sources/ModeKeeper.swift` | CoreGraphics side: watches display changes and wake, lists modes, switches the mode with `CGConfigureDisplayWithDisplayMode` and `.permanently`, reads it back |
| `Sources/main.swift` | Menu items (below) and `modes.start()` at launch |
| `build.sh` | `./build.sh test` also compiles `Sources/ModeRule.swift` |
| `tests/main.swift` | Tests for the rules, using the 32M2V's real modes |

How it behaves:

- Menu items:
  - **Keep Display Modes**: on/off for the whole feature. On by default.
  - **Keep *monitor* at *current mode***: saves that monitor's current mode.
  - ***monitor*: keeping *mode***: shows what is saved.
  - **Stop Keeping *monitor* Mode**: forgets it.
  - **Mode error: …**: shown when the saved mode is not offered or the switch failed.
- Nothing happens until you choose "Keep *monitor* at …" once. A fresh install changes no mode.
- It checks:
  - at launch;
  - 2 s after a display is added, removed, enabled or disabled;
  - 2 s after wake, screen wake or session switch.
- A mode change on its own (for example from System Settings) is left alone. To change the kept mode, set the new mode, then choose "Keep *monitor* at *new mode* Instead".
- External displays only. Built-in and mirrored displays are skipped.
- A display is matched by CoreGraphics vendor + model + serial numbers.
- Saved in `UserDefaults` (domain `com.davidleora.display-volume`):
  - `keepModes`: Bool, the on/off.
  - `keptModes`: JSON list of identity + mode.
- Logs with `NSLog`: "Display Volume: set *monitor* back to *mode* (was *mode*)".

Verified:

- `./build.sh test` passes. `./build.sh` builds with no warnings.

Not verified:

- Never installed, never run. Reconnect and wake behaviour is untested on a monitor.

### `monitor-brightness` (`f6bd6dc`)

Commit: "🚧 Add DDC brightness slider and open at login by default (untested on monitors)".

| File | What it adds |
|---|---|
| `Sources/DisplayControl.swift` | Finds each external monitor's DDC service and reads / writes DDC/CI over I2C |
| `Sources/Core.swift` | `DDC` packet build and parse (VCP `0x10` = brightness), `BrightnessLevel` (percent ↔ monitor value) |
| `Sources/main.swift` | One brightness slider per external monitor; Open at Login on by default; the volume slider row moved into `sliderRow()` |
| `tests/main.swift` | Tests for the packets, the reply parser and the percent scaling |

How it works:

- Finds the DDC service:
  - IORegistry services of class `DCPAVServiceProxy` with `Location` = `External`.
  - Each one is paired with the `IOMobileFramebuffer` whose parent node has the same name before the first `:` (for example `dispext0`). The monitor name comes from that framebuffer's `ProductAttributes.ProductName`.
  - On the Mac this was written on (M2 Pro, macOS 26.7.3), the DDC service is not under the `dispextN` node itself. Its parent is named `dispextN:dcpav-service-epic:0`, so the pairing is done by name.
- Talks to the monitor:
  - `IOAVServiceCreateWithService`, `IOAVServiceWriteI2C` and `IOAVServiceReadI2C` are loaded with `dlsym` from IOKit. No new dependency.
  - I2C address `0x37`, offset `0x51`.
  - Read: up to 4 tries.
  - Write: sent twice, 10 ms apart. Slider moves are merged per monitor on a serial queue.
- Menu:
  - A monitor whose brightness read worked gets "*monitor* Brightness" and a slider with a percentage.
  - Otherwise the menu shows "*monitor*: brightness not available (DDC/CI)".
- Brightness reads happen at launch, 2 s after any screen change, and **every time the menu opens** (`readBrightness()` in `menuNeedsUpdate`).
- Open at Login:
  - On the first launch only, it registers `SMAppService.mainApp`, guarded by the `UserDefaults` key `loginDefaultApplied`.
  - The existing "Open at Login" menu toggle still works, and turning it off later sticks.
  - The key is set before the register call, so a failed register is not retried. The error only goes to the log.
- The app's volume control does **not** use DDC. It uses a Core Audio process tap, as on `main`.

Verified:

- `./build.sh test` passes. `./build.sh` builds.
- DDC by hand during development (the app was never installed):
  - H24T7: brightness read worked, 41/100.
  - 32M2V: the brightness read failed (4 tries).

Not verified:

- Never installed. The slider has never moved a monitor's brightness. Open at Login by default was never checked.

What happened to the 32M2V during the DDC reads:

- Right after the failed reads, the 32M2V dropped off the Mac.
- It came back as a nameless "Display" at 800×600, with 1920×1080 as its best mode. macOS also gave it a different display UUID, so the identity can change when the EDID is not read.
- After a replug and power cycle it was back to normal, but at 3840×2160 @120 Hz instead of the HiDPI mode.
- The H24T7 also lost its 270° rotation for a while.
- **Likely, not confirmed:** the DDC reads made the 32M2V drop. It may also have been going into standby at the same time.

## 2. Facts you need

### The monitors on the first Mac

| Monitor | Role | Notes |
|---|---|---|
| 32M2V | Main display | 3840×2160 panel, up to 120 Hz. CoreGraphics vendor 9699, model 36906. Its EDID serial is empty (CoreGraphics reports 0). |
| H24T7 | Second display | Portrait (rotated 270°), 1440×2560. DDC brightness read worked (41/100). |

The Mac also has a built-in display, which is sometimes on and sometimes off. That matters below.

### The 32M2V mode we keep

- **3008×1692 HiDPI (backing 6016×3384) @ 120 Hz.** The owner chose it ("this is good").
- HiDPI 3360×1890 exists only at 60 Hz. The largest HiDPI mode at 120 Hz is 3008×1692.
- Other modes on the same monitor:
  - 3008×1692 low resolution @ 120 Hz;
  - 3008×1692 HiDPI @ 60 Hz;
  - 3840×2160 @ 120 Hz (native, not HiDPI).
- What `system_profiler SPDisplaysDataType` shows in the kept mode: `Resolution: 6016 x 3384`, `UI Looks like: 3008 x 1692 @ 120.00Hz`.
- macOS's mode IDs (`ioDisplayModeID`) were 79 for the kept mode and 94 for 3840×2160 on the first Mac. Don't reuse them on another Mac; match by size, pixel size and refresh rate, as the app does.

### Why 3840×2160 came back after the power cycle and after a wake

macOS (WindowServer) saves display modes **per set of connected displays**, in the per-user ByHost `com.apple.windowserver.displays` preferences. Setting a mode only fixes it for the set you are in now. When the set changes, macOS loads the mode saved for the new set. Any set that was never changed still has 3840×2160.

Evidence:

- The mode was set to 3008×1692 HiDPI while the built-in display was on. About 20 s later the built-in display went off. The WindowServer log showed `Detected match in persistent store`, then `setting mode 79 -> 94` (back to 3840×2160).
- After a wake, the 32M2V dropped for 2.4 s and came back. The log showed `setting mode 56 -> 94`.
- After the mode was fixed by hand, the ByHost preferences had 4 sets with the 32M2V:
  - {32M2V, H24T7} and {built-in, H24T7, 32M2V}: 3008×1692, scale 2;
  - {32M2V} and {built-in, 32M2V}: still 3840×2160, scale 1.

Rejected:

- The monitor's identity changing: the log says it matched the saved store, and the 32M2V's usual UUID holds the 3840×2160 sets.
- macOS falling back to a default mode: the log has no `Applying default configuration` at those times. The 3840×2160 came from a saved set.

The fix is to apply the chosen mode again after every reconnect and wake, which is what `display-mode-lock` does.

### Google Meet could not share the main monitor

- Symptom: Google Meet in Chrome could not share the 32M2V with "Entire screen". The H24T7 could be shared.
- Checked:
  - Chrome's screen recording permission is fine, since the H24T7 shares.
  - No window was found that shows only on the main display.
  - At that time the 32M2V had come back at 3840×2160 non-HiDPI after the morning drop and power cycle. It was then set back to 3008×1692 HiDPI @ 120 Hz.
- **Likely, not confirmed:** the 32M2V reconnected (in the 3840×2160 mode) while Chrome was running, and that broke "Entire screen" for that display.
- Not retried yet after the mode was set back. Retrying the share is the next check.

## 3. Next steps, in order

Stop at the first failure and tell the owner what happened. Test on the monitors only when the owner says they are free, because a DDC drop takes the main display away.

1. **Get the branches.**

   ```sh
   git clone git@github.com:davidleora/display-volume.git   # or git fetch in an existing clone
   cd display-volume
   git log --oneline -1 origin/display-mode-lock   # b906d7b
   git log --oneline -1 origin/monitor-brightness  # f6bd6dc
   ```

2. **Open one PR per branch.** Both target `main`; they are not stacked. Make them ready for review, not draft, and assign `davidleora`.

   ```sh
   gh pr create --repo davidleora/display-volume --base main --head display-mode-lock --assignee davidleora --title "Keep each display's chosen mode after reconnect, wake and login" --body-file <body>
   gh pr create --repo davidleora/display-volume --base main --head monitor-brightness --assignee davidleora --title "Add DDC brightness slider and open at login by default" --body-file <body>
   ```

   Put the facts from sections 1 and 2 into the bodies, including what was not verified.

3. **Review them.** Points seen while reading the diffs:
   - `monitor-brightness` reads DDC from every external monitor at launch, 2 s after any screen change and on every menu open, including the 32M2V. Decide what to do for monitors that drop or fail before merging. The earlier plan was to skip reads for the 32M2V, or to use writes only.
   - `monitor-brightness` shows a slider only after a read worked, so a monitor that accepts writes but not reads gets no slider.
   - `monitor-brightness` sets `loginDefaultApplied` before calling `register()`, so a failed register is not retried.
   - `display-mode-lock` matches displays by vendor + model + serial. The 32M2V reports serial 0, so two 32M2V units would share one saved mode. When the 32M2V comes back nameless (EDID not read), it does not match, so nothing is switched. That is the safe side.
   - Neither branch updates `README.md`: the features list, and the file list under "Development".

4. **Merge order.** A test merge of the two branches (`git merge-tree`) shows:
   - `Sources/main.swift` merges cleanly.
   - `build.sh` is changed only by `display-mode-lock`.
   - **`tests/main.swift` conflicts.** Both branches add their tests right after the line `expect(samples(stereoOut, 0) == [0, 0, 0, 0], "no input gives silence")`.

   Suggested order:
   1. Merge `display-mode-lock` first. It is finished and fixes the 3840×2160 problem.
   2. Bring `monitor-brightness` up to date with `main`. Keep both test blocks in `tests/main.swift`.
   3. Run `./build.sh test` again, push, and merge after its review.

   Commits must be signed. If you rebase, use `git rebase origin/main --gpg-sign` and `git push --force-with-lease`.

5. **Build, then install to /Applications.** Install after each merge, so each change is tested on its own.

   ```sh
   git switch main && git pull
   ./build.sh test
   ./build.sh            # build/Display Volume.app
   ./build.sh install    # quits the running app, replaces /Applications/Display Volume.app, opens it
   ```

   The app is signed ad hoc, so macOS asks for **Accessibility** and **System Audio Recording** again after each install. Allow both.

6. **Test.**
   - **One reconnect (mode lock):**
     1. Put the monitor in the mode you want (System Settings → Displays).
     2. In the menu, choose "Keep *monitor* at 3008×1692 HiDPI @120 Hz" for the 32M2V.
     3. Unplug and replug the 32M2V, or turn it off and on, once.
     4. Within a few seconds after it comes back it should be at 3008×1692 HiDPI @120 Hz. Check with `system_profiler SPDisplaysDataType` (`UI Looks like: 3008 x 1692 @ 120.00Hz`) and in the log: `log show --last 10m --predicate 'process == "DisplayVolume"'`.
     5. If it stays at 3840×2160, note any "Mode error" line in the menu and stop.
   - **Brightness slider:**
     1. Start with the H24T7, whose read worked before. Move the slider and check that the monitor's brightness follows.
     2. Then the 32M2V, only with the owner watching. See "Watch out" below.
   - **Open at Login:**
     1. The "Open at Login" menu item should be checked after the first launch of the brightness build.
     2. Check System Settings → General → Login Items for Display Volume.
     3. Log out and back in once and check that the app starts. On the first Mac, `sfltool dumpbtm` waited for an admin dialog, so the login item was never confirmed there.

7. **Watch out: the DDC drop.** With the brightness build installed, the app reads DDC from the 32M2V at launch, so the drop can happen right at install, before anyone touches a slider. If the 32M2V drops:
   - It may come back as a nameless "Display" at 800×600.
   - Replug or power-cycle the monitor.
   - Check that the H24T7 is still rotated 270°.
   - Quit Display Volume before trying again.
   - Write down exactly what was running when it dropped. That is the evidence for or against the DDC cause.

## 4. Set up another Mac the same way

The goal: the monitor stays at a sharp (HiDPI) mode, brightness is in the menu bar, and Display Volume starts at login. Don't copy the 32M2V values; find that Mac's own.

### Find the monitor and its HiDPI mode

1. `system_profiler SPDisplaysDataType` shows each display's `Resolution` (real pixels) and `UI Looks like`. The mode is HiDPI when `Resolution` is twice `UI Looks like`.
2. To see every mode with its refresh rate, list them with the same CoreGraphics call the app uses. This script only reads; it changes nothing.

   ```swift
   // list-modes.swift — run with: swift list-modes.swift
   import CoreGraphics

   var ids = [CGDirectDisplayID](repeating: 0, count: 16)
   var count: UInt32 = 0
   CGGetActiveDisplayList(16, &ids, &count)
   for id in ids.prefix(Int(count)) where CGDisplayIsBuiltin(id) == 0 {
       print("display \(id) vendor \(CGDisplayVendorNumber(id)) model \(CGDisplayModelNumber(id))")
       let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
       let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
       for mode in modes where mode.isUsableForDesktopGUI() {
           let hidpi = mode.pixelWidth > mode.width ? " HiDPI" : ""
           print("  \(mode.width)x\(mode.height) pixels \(mode.pixelWidth)x\(mode.pixelHeight) @\(mode.refreshRate) Hz\(hidpi)")
       }
   }
   ```

3. Pick the largest HiDPI mode at the refresh rate you want. On the 32M2V the trade-off was 3360×1890 HiDPI at 60 Hz or 3008×1692 HiDPI at 120 Hz; the owner took 120 Hz.
4. Set it in System Settings → Displays. If the mode is not offered there, it can be set with CoreGraphics. This is how the 32M2V was set on the first Mac; replace the display ID and the numbers with the ones from step 2:

   ```swift
   // set-mode.swift — run with: swift set-mode.swift
   import CoreGraphics

   let id = CGDirectDisplayID(2)
   let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
   let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
   guard let mode = modes.first(where: { $0.width == 3008 && $0.height == 1692 && $0.pixelWidth == 6016 && $0.refreshRate == 120 }) else {
       print("mode not found")
       exit(1)
   }
   var config: CGDisplayConfigRef?
   CGBeginDisplayConfiguration(&config)
   CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
   print("result", CGCompleteDisplayConfiguration(config, .permanently).rawValue)
   ```

5. Then choose "Keep *monitor* at *mode*" in the Display Volume menu, so the mode comes back after reconnect and wake. Without the app, you would have to set the mode once in every set of displays you use (for example with the built-in display on and off), because macOS saves modes per set.

### Turn the mode lock and the login start on or off

- **Mode lock:**
  - **Keep Display Modes** turns re-applying on or off. Saved modes are kept while it is off.
  - **Stop Keeping *monitor* Mode** forgets one monitor.
  - `defaults read com.davidleora.display-volume` shows `keepModes` and `keptModes`.
- **Login start:**
  - The **Open at Login** menu item turns it on or off. It is also listed in System Settings → General → Login Items.
  - The brightness build turns it on once at first launch. To get that first-launch behaviour again, run `defaults delete com.davidleora.display-volume loginDefaultApplied`.

### What needs DDC on the monitor

- **Only the brightness slider.** Volume control and the mode lock don't use DDC.
- The monitor must support DDC/CI and answer a brightness read (VCP `0x10`). If the monitor's own on-screen menu has a DDC/CI setting, it must be on. When the read fails, the menu shows "*monitor*: brightness not available (DDC/CI)" and no slider.
- The code only looks at `DCPAVServiceProxy` services, which are Apple Silicon display services. An Intel Mac gets no brightness rows.
- If a monitor gets no brightness row at all (not even "not available"), the pairing by node name did not match on that Mac. Compare what `ioreg -l -w0 -r -c DCPAVServiceProxy` shows with the `dispextN:…` naming described in section 1.
- DDC reads may make some monitors drop, as seen once (not confirmed) on the 32M2V. Try a new monitor while you can replug it.
