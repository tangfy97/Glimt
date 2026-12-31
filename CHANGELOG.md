# Changelog

All notable changes to Glimt are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.8] - 2026-12-31

### Added
- Show on Another Screen (⌥⌘A, in the View menu and the toolbar) fills an Apple TV, any other screen that receives AirPlay, a projector or a monitor with the picture you are looking at. Page turns, zoom, videos and slideshows follow, and only the picture shows: the window, file names and messages stay on your Mac.
- Connect a Screen… opens the right settings, and the picture appears as soon as the screen connects. If macOS mirrors your Mac to it, Glimt switches it to an extended display.
- The first time you look at a picture next to a screen that Glimt can use, a short message says how.

## [0.1.7] - 2026-12-29

### Added
- A new icon: a glint of light across four photographs. It follows the light, dark, clear and tinted icon styles of macOS 26 and later.
- The viewer works with a mouse: double-click to look closely at that spot and again to see the whole picture, drag to move around a zoomed picture, and right-click for the same menu as in the grid. While you are zoomed in, the scroll bars show which part of the picture you are looking at.
- Drop files or a folder anywhere in the window to open them, not only on a picture in the viewer.
- Undo and redo say what they did ("Undid Move"). In the grid the restored pictures are selected; in the viewer the restored picture comes back into view.
- The buttons on the welcome page and on an empty folder can be used from the keyboard: Tab reaches them, and Return presses the main one.
- Folder columns can be resized: drag the line to the right of a column, or double-click it to fit the longest name. Glimt remembers the width for each folder.
- A picture that can't be read has a warning sign in the grid instead of an empty frame.

### Changed
- Glimt has its own accent colour, the yellow of the icon, for selected pictures, switches and links, chosen to stay readable in light and dark. If you have picked an accent colour in System Settings, Glimt uses yours.
- When pictures leave the grid or come back, the others slide into their new places instead of jumping. With Reduce Motion on, they move at once.
- The filter button in the toolbar is filled in while a filter is on.
- The toolbar groups sorting and filtering apart from sharing, the slideshow and info.
- The folder columns always start with a whole column at the left, and a folder without subfolders no longer leaves an empty column.
- Opening a folder no longer flashes "Reading the folder…" when it takes only a moment.
- The welcome page explains the number keys once, and hides the thumbnail size slider.
- Confirmations such as "3 moved to Keepers" appear once the files have actually moved, and count only the pictures you chose, not their RAW partners and sidecars.
- After you sort or delete several pictures at once, only the next picture is selected.
- The keyboard shortcuts panel has a solid background, easier to read symbols and lined-up columns, fits narrow windows, and closes with Esc before the viewer does.
- Small grey text in Settings, the Info panel, the file info and the shortcuts panel is darker in light mode.

### Fixed
- ⌘↑ could quit Glimt when the folder columns were showing.
- The selection could jump to other pictures when files were added, removed or renamed in the open folder.
- Number keys pressed in the folder columns moved the pictures selected in the grid. They now jump to a folder whose name starts with that digit.
- Pictures in a folder you had just opened could look selected when they weren't.
- Pressing ↑ and ↓ quickly in the folder columns could skip back to the folder before, as if a key press had been lost.

## [0.1.6] - 2026-12-03

### Changed
- Small text is easier to read: the sort bar's keys and folders, file names under thumbnails, and the recent folders on the welcome page now meet a 4.5:1 contrast ratio in light and dark.
- When the keyboard is in the folder columns, the open folder also gets the system focus ring, so you can tell where the keyboard is without relying on colour.
- Opening and closing the viewer is quicker, and a key pressed during the transition is no longer ignored.
- Confirmations such as "Moved to Keepers" also appear over the grid, not only in the viewer.
- "Nothing matches" now has a button that clears the search and filter.
- Settings and menus use the same names for the same options.

### Fixed
- VoiceOver can now use the sort bar (each folder is a button, with Copy Here and the other menu items as actions), names the picture in the viewer and each thumbnail, reads confirmations aloud, and names the thumbnail size slider.

## [0.1.5] - 2026-10-31

### Added
- A Mac App Store version that runs in the App Sandbox with the fewest permissions possible. It asks for nothing up front; the first time you open a folder it hasn't been given, it asks for that folder only, and remembers the answer.

## [0.1.4] - 2026-10-22

### Changed
- Closing the viewer puts the keyboard back in the folder columns, so ↓ goes on to the next folder. Return in the columns views the folder's pictures; Tab still moves into the grid.

## [0.1.3] - 2026-10-22

### Changed
- The keyboard stays in the folder columns after you pick a folder there, so ↑ and ↓ go on to the next folder while the grid follows. Return or Tab moves into the pictures; Tab moves back. Whichever has the keyboard shows the accent colour, the other turns grey.

## [0.1.2] - 2026-10-21

### Fixed
- Glimt could quit when it first opened a RAW file. macOS's RAW support changes a setting from a background thread, which Glimt didn't expect.

## [0.1.1] - 2026-10-21

### Fixed
- Recent folders on the welcome screen showed only "…".

### Added
- A privacy policy ([PRIVACY.md](PRIVACY.md)) and a privacy manifest. Glimt still collects nothing.

## [0.1.0] - 2026-10-21

The first public version.

### Browse
- Folder columns above the grid with places and volumes, type-to-select and arrow-key navigation.
- Thumbnail grid with pinch-to-resize, a disk cache, sorting, filtering by kind and Finder tag, search, and optional subfolders.
- Back and forward through visited folders; multiple windows and tabs.

### Look
- Three-stage decoding (embedded thumbnail, screen size, full resolution) into GPU-ready memory; page turns in about 3 ms.
- System pinch-to-zoom, smart zoom, hold-Z loupe, keep zoom while paging, open large images at 100%.
- Embedded previews for RAW files; inline video and animated images.
- File info on the picture, an Info panel with camera and exposure details, and slideshows that respect the selection.

### Sort
- Nine number-key sort folders, a sort bar, Move to Trash, rename, lossless rotate and flip, Finder tags.
- RAW+JPEG pairs, Live Photo movies and sidecars stay together.
- Undo and redo for every change.

### Fit in
- English and Simplified Chinese; light and dark appearance; Reduce Motion support.

[Unreleased]: https://github.com/tangfy97/Glimt/compare/v0.1.8...HEAD
[0.1.8]: https://github.com/tangfy97/Glimt/compare/v0.1.7...v0.1.8
[0.1.7]: https://github.com/tangfy97/Glimt/compare/v0.1.6...v0.1.7
[0.1.6]: https://github.com/tangfy97/Glimt/compare/v0.1.5...v0.1.6
[0.1.5]: https://github.com/tangfy97/Glimt/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/tangfy97/Glimt/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/tangfy97/Glimt/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/tangfy97/Glimt/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/tangfy97/Glimt/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/tangfy97/Glimt/releases/tag/v0.1.0
