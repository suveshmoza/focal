# Repository Guidelines

## Project Structure

Focal is a sandboxed Swift photo viewer and editor for macOS 14 and later.

- `Focal/` contains the app. Start with `Application.swift` for windows and toolbars, `Workspace.swift` for navigation and editing state, and `Grid.swift` for the AppKit collection view.
- `PhotoEditor.swift` contains the inspector. `Editing.swift` manages crop drafts and edit history. `ImageViewer.swift` handles the canvas and gestures.
- `LibraryScanner.swift` discovers files, `LibraryDatabase.swift` manages the SQLite index, and `ImagePipeline.swift` handles decoding, caching, and export.
- `Focal/AppIcon.icon/` holds the Icon Composer app icon. `Focal/Assets.xcassets/` holds the onboarding logo. `Config/` contains build settings, entitlements, and Finder file associations.
- `Tests/` contains standalone Swift checks. Keep generated files in `.build/` and `dist/` out of Git.

## Build, Run, and Test

Open `Focal.xcodeproj` and run the **Focal** scheme, or use these commands from the repository root in a logged-in macOS desktop session.

| Command | Purpose |
| --- | --- |
| `make app` | Build the Release app and verify its signature. |
| `open dist/Focal.app` | Launch the local build. |
| `make check` | Run image, library, workspace, and grid checks. |
| `make benchmark` | Measure indexing, scrolling, and memory with 100,000 entries. |
| `make volume-check` | Test disconnection and reconnection using a temporary disk image. |
| `make launch-check` | Time startup with your current library. Quit Focal first. |

## Swift Style

Use four spaces, UpperCamelCase for types, and lowerCamelCase for methods and properties. Match nearby code. The repository has no configured formatter or linter.

Keep UI state on `@MainActor`. Run directory scans and image decoding off the main thread. Preserve security-scoped folder access and keep edits separate from original files.

## Testing Guidelines

Add regression cases to the relevant `Tests/*Checks.swift` executable. Use temporary fixtures and clean them up with `defer`. The Makefile lists Swift sources explicitly, so update affected targets when adding files. Run `make check` before submitting. No numeric coverage threshold is configured.

## Commits and Pull Requests

Keep each commit focused on one logical change. Review `git diff --cached` before committing. If the subject needs “and,” check whether the changes can be reviewed or reverted independently. If so, split them into separate commits, even within one file. Use `git add -p` to stage individual hunks.

Use Conventional Commits for all new commits. Write `type(scope): description` with an optional scope and a short, imperative description. Use `feat` for features, `fix` for bug fixes, and `docs`, `test`, `refactor`, or `perf` where appropriate. Mark breaking changes with `!` before the colon.

- `feat(library): add date navigation`
- `fix(grid): restore focus after closing the viewer`
- `docs(readme): refresh benchmark results`
- `docs(readme): clarify how Focal saves edits`

In pull requests, describe the user-visible change, link related issues, and list the checks you ran. Include screenshots for UI changes and before-and-after measurements for performance work.
