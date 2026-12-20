# Focal release checklist

Focal targets macOS 14 or later on Intel and Apple silicon. Distribution is manual. Builds use ad-hoc signing with App Sandbox enabled. There is no signing service, notarization step, automatic update or publication job.

The current candidate is [Focal 1.0.1](../CHANGELOG.md#v101), build 2. Use `v1.0.1` for the release tag.

## Build a candidate

Use a logged-in Mac with Xcode, its command-line tools and Python 3. The reference machine uses Xcode 27.3. Select the full Xcode toolchain. Keep the desktop available to UI automation. Close windows containing personal material before recording evidence. Use a disposable macOS account for manual file tests.

```sh
git status --short
xcodebuild -version
make release-check
```

The command runs the checks below sequentially. It records failures, continues with independent checks and exits unsuccessfully if a step failed. Review `dist/release-report.md` and the run directory it names. A green automation run still needs human sign-off.

| Command | Coverage |
| --- | --- |
| `make check` | Ten optimized Swift executables, including real AppKit windows, navigation, file operations, migrations, edit persistence and export |
| `make sandbox-check` | Separately signed fixture app with Focal’s entitlements, isolated container, Finder tags, Live Photos and video frames |
| `make volume-check` | Detach and remount a temporary disk image, preserving cached entries |
| `make analyze` | Xcode analysis, Swift compiler warnings as errors and inspection of the result bundle |
| `make address` and `make thread` | Address and Thread Sanitizer in separate builds of the image, animation and catalog suites |
| `make ui-check` | Native journeys including corrupt-file recovery, a second window over a draft, editing across relaunch, rename, batch Trash progress and Undo using isolated fixtures |
| `make accessibility-check` | Hit regions and explicit labels and actions on six screens. Review remaining audit observations in XCTest attachments |
| `make visual-check` | Light and dark captures of welcome, library, viewer, filmstrip, editor and crop |
| `make stress-check` | Isolated mixed library, controller release, continuous scrolling, navigation bursts, sidebar toggles, viewer returns and a 48 MP edit |
| `make performance-check` | Three optimized archive, grid and image runs with samples and medians in `.build/quality/performance/results.json` |
| `make dmg` | Fresh universal Release build, compressed installer, mounted verification and SHA-256 check |
| `make launch-smoke` | Three isolated launches of a test copy of the built Release app |

For a standalone install build use `make app` or `make dmg`. The styled DMG uses Finder to lay out the icons. Allow automation for the build tool if you want this layout. For unattended builds use `FOCAL_DMG_STYLE=plain make dmg`. This keeps the app and Applications link in a standard Finder window. Both paths verify both architectures, the signature, entitlements, deployment target, Finder associations and the mounted executable. Only use artifacts from the current successful build.

For a manual GitHub release, upload `dist/Focal-macOS.dmg` and `dist/Focal-macOS.dmg.sha256` from the same successful build. Keep both filenames unchanged. Use the release tag and title for the version. Each build replaces the previous pair in `dist/`.

## Review the evidence

- **Visuals** — The `UITesting` configuration uses the sandbox `app.focal.viewer.uitesting`, generated fixtures and private recents. The scene code is excluded from production. Inspect `.build/ui/results/` for XCTest bundles, screenshots and differences. Compare at 1× in sRGB. Changes over 32 channel values on more than 0.5% of pixels fail. Without a matching OS baseline, the suite warns and checks regional layout against macOS 27. This fallback checks 12-point blocks. It fails on over 4% changed blocks or at least three lost high-contrast details. Review differences on that platform. Use `make visual-record` on a clean desktop, review each PNG, then commit only intentional changes under `Tests/VisualBaselines/macOS-<major>/`. Never accept a failing diff by blindly recording over it.
- **Performance** — Compare three-run medians on an idle reference Mac on power. Keep OS build, toolchain, model, memory and architecture constant. `make performance-gate` requires this match and fails on regressions over 10% against `Tests/PerformanceBaseline.json`. Review missed absolute targets separately. Keep other machines as trends. Repeat noisy results. Keep the earlier baseline when updating the README.
- **Responsiveness** — In Instruments, record Hangs, Time Profiler, Animation Hitches, Allocations and Energy while scrolling, resizing the sidebar and scrubbing exposure. Filter signposts to `app.focal.viewer` and category `Performance`. Record display refresh rate and distinguish main-thread work from frame delivery. Check stalled I/O, cancellation and idle CPU after navigation. The grid jump benchmark excludes asynchronous decode.
- **Endurance** — Run `make endurance-check` separately. Inspect pass-by-pass RSS and peak memory, window release, the 256 MiB thumbnail disk budget and five idle samples after an hour. Investigate persistent growth with Instruments. A single peak does not establish a leak.
- **Startup** — Use `make launch-smoke` for three launches of a test copy of the Release build. It uses an isolated bundle ID and no document registrations. The test checks that sandbox entitlements survive re-signing and requests normal termination only for its own copy. The first window timing observes a visible window, which may precede drawing. macOS may keep the test container. `make launch-check` opens the actual Release app with the current account’s library. Quit Focal first. Report the median of three comparable launches. Record first drawable thumbnail separately from Launch Services completion.

## Manual sign-off

Use copies of fixtures and record the machine, OS, commit, result and evidence for each check. Do not send media to a sharing service or print a physical copy.

- [ ] **Distribution** — On a clean account verify the checksum and drag the app to Applications. Eject, launch, quit and reopen. Repeat after upgrading an existing installation. Test a quarantined download using [Apple’s app security guidance](https://support.apple.com/en-us/102445). Confirm bookmark access, preferences, albums and edits survive or have a clear recovery path.
- [ ] **Compatibility** — Check macOS 14 on a real compatible Mac, an Intel Mac and a current Apple silicon Mac. Verify supported RAW cameras and system codecs. Exercise fallback controls when newer glass and symbol effects are unavailable.
- [ ] **Finder and storage** — Open one file and a mixed selection on cold and warm launch. Cancel and grant temporary folder access. Check overlapping folders, offline drives, write permission upgrades, relaunch and removal. Verify canceled actions leave originals intact.
- [ ] **File safety** — Replace a source during a draft, clipboard operation and export. Confirm Focal preserves the draft, declines stale actions and can retry a repaired file. Test rename collisions and immediate moves to Trash. Verify a held shortcut moves only one selection, batch progress counts successful moves, and one Undo restores them after partial failure. Confirm Finder’s Put Back guidance if sandbox restoration fails. Compare source checksums and exported metadata.
- [ ] **Window behavior** — Check compact, wide and full-screen layouts at 1× and 2×. Open a second window while editing. Confirm toolbar independence, keyboard focus and selection restoration. Try closing or quitting during an export or file operation. Check sharing, printing and Open With cancellation.
- [ ] **Motion and accessibility** — Test VoiceOver, Full Keyboard Access, Reduce Motion, Reduce Transparency and Increase Contrast. Check arrow keys in text fields, Tab in the viewer, zoom and crop menus, slider names, sidebar landmarks, light and dark appearance, and playback suspension. Review every native audit advisory.
- [ ] **Quality gates** — Review local visual differences, diagnostics, endurance and performance regressions alongside the GitHub native check results. Resolve or document exceptions with evidence.
- [ ] **Licensing** — Choose and add an open-source license separately. Check redistribution rights for included artwork and promotional screenshots before publishing.

## GitHub Actions

**Mac checks** runs `make -j 2 check` on pull requests and pushes to `main` using the Xcode 27 runner. Run `make release-check` on your Mac for the full release verification and `make endurance-check` for the separate endurance run.

**Build DMG** runs on demand. It builds and verifies the plain installer and uploads the DMG and its SHA-256 checksum as a temporary Actions artifact. Publishing remains manual.

For regressions, use the crash, performance or interface issue form. Share only the minimal redacted evidence needed to reproduce the problem. Keep full XCTest bundles, traces, paths, location metadata and personal photos private.
