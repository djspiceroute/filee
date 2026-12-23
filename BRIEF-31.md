# Brief: new arrivals glow once (Filee item 31, issue #85)

You are writing production code in this clone of Filee, a native macOS file manager (Swift, AppKit, macOS 26+). No SwiftUI,
no packages. Read CLAUDE.md first (layout, rules, AppKit lessons), then the files named here. You can't run commands: write
code that compiles with zero new warnings. Someone else builds, tests and reviews it. Only change files inside this clone.
Don't touch .agy/, .private or git. Read files with your file-viewing tools, not shell commands.

## What the person gets
A file that just arrived in a folder by copy, move or download gets a soft glow on its row for 2 s, once, so it can be found in a
long list. While that copy is still the next thing Undo would undo, its rows offer Undo: a small button on the row under the
pointer, and an item in the row's right-click menu. No new setting, no new key. Filee must stay instantaneous: no work per row
when nothing arrived, no timers per row, nothing on the main thread that grows with the folder.

## Rules
- Each arrival glows once. Reloads, sorting, scrolling, a theme or zoom change, another tab and coming back never start it
  again; a row rebuilt during its 2 s goes on from where the glow was.
- The 2 s start when the row is first really on screen (inside the table's visibleRect, in a window that isn't hidden), in
  any pane. An arrival not seen within 60 s never glows. The same item in 2 panes glows in both, on 1 clock.
- Rows off screen do no work: 10,000 copied files start only the glows of the rows on screen.
- Filee's own copies and moves arrive when the job ends (done, failed or cancelled part way: whatever landed), not while the row
  still shows the copy's progress fill.
- Other apps' files (downloads, Finder copies) arrive when a folder already listed is listed again and has a new item. Not a
  rename, not a file that was there before, not the first listing of a folder.
- New Folder, New File and templates made in Filee don't glow (they open for renaming).
- Search results and the Size Browser start nothing themselves. List, Columns and Thumbnails glow. The Size Browser doesn't.
- Reduce Motion or calm motion off (`Theme.motion` false): the same tint, still, for 2 s, then gone at once.

## 1. FileeCore/Sources/FileeCore/Arrivals.swift (new, no AppKit, unit tested)
`public struct Arrivals` holds entries by path. Times are passed in (seconds from a monotonic clock), never read inside.
Constants: `glow` 2 s, `wait` 60 s.
- `land(_ paths:, step: Int?, at:)`: Filee's own. Always a fresh entry, also over an older one for the path.
- `notice(_ paths:, at:)`: from a listing. A path that already has an entry (not expired) is left alone.
- `ignore(_ path:, at:)`: an entry that never glows, so a later notice does nothing.
- `start(_ path:, at:) -> TimeInterval?`: the time its glow started, starting it now if it hasn't; nil when there's no entry, it's
  ignored, its wait is over, or its 2 s are over. `started(_ path:, at:) -> TimeInterval?`: the same without starting.
- `step(of path:, at:) -> Int?`: the undo step, until 60 s after it landed.
- `purge(at:)` drops entries older than 60 s; `isEmpty`; `waiting: Bool` true while some entry hasn't started. Keep a count for it, no scan per call.
Pure function for listings, called off the main thread:
`static func found(old: [FileItem], new: [FileItem], now: Double (Unix time), sinceLast: TimeInterval) -> [String]`
- Fast path first: with nothing recent, no set is built and no string is hashed. A candidate has `added` within 60 s of `now`
  (some seconds in the future is fine, clocks differ). When `added` is 0 (the drive doesn't record it) the candidate is any item, only
  if `sinceLast` < 60 s, and only then may names be compared.
- A candidate whose name was in `old` isn't new.
- A renamed item isn't an arrival: an item gone from `old` with the same kind, created date and size as the new one.
- Partial downloads (extensions crdownload, download, part, partial, opdownload, aria2, !ut; any case) never glow themselves. When one
  goes and an item with the same created date is there in `new` (a new name, or a name whose created date changed or whose size
  was 0 before), that item HAS arrived: this wins over the rename rule and doesn't need a recent `added`. Safari's .download is a folder: the file moved
  out of it has a new `added`, so the first rule finds it.
- Hidden items never count.
Transfer.swift: `UndoRecord.arrivals: [String]`: the paths `.created` made and `.moved` moved to, through groups, never `.trashed`.
FileeCore/Tests/FileeCoreTests/ArrivalsTests.swift: every rule above.

## 2. FileeMac/Sources/ArrivalGlow.swift (new)
- `enum ArrivalGlow` (main thread only): the Arrivals value, `static let changed = Notification.Name(...)` posted after land and
  notice, clock `CACurrentMediaTime()`. `land` first canonicalises parents with `canonicalFolder`, once per distinct
  parent. Purge: 1 `asyncAfter` for all, not 1 per item. `undoStep(for path)` returns the step only while `undoStack.isNext(step)`.
- `final class GlowTint` (shape it like `HoverTint` in RowHover.swift): 1 CALayer made at the first glow, above the selection's
  fill and under the cells, the selection's box (inset Theme.Space.xs, 1). Tint `Theme.accent` at 0.16 (the copy fill's, text stays readable)
  with a 1.5 pt border of the accent at 0.6. On a selected row: no tint, border `Theme.accentFillText` when the pane is active (a
  selected row is solid accent there), else the accent. Colours resolved in the row's appearance and again on a theme switch.
  The glow is 1 CAKeyframeAnimation on opacity, 2 s: in over 0.15 s, full until 1.2 s, out by 2 s; `beginTime` = the glow's
  start, so a row rebuilt later joins in the middle. The layer's own opacity is 0, so it needs no timer and no cleanup.
  Still version: calculationMode discrete, 1 until 2 s. Called again with the same path and start it does nothing.
- `FileRowView` (FileView.swift) owns a `glow`. `updateGlow()`: returns at once when there are no arrivals and no layer shows. A
  started glow shows as soon as the path is set; one not started starts only if the row is on screen (superview is the table,
  frame meets its visibleRect, window visible by `occlusionState`; under QA (`FILEE_QA`) the window counts as visible). Reuse,
  layout, isSelected, appearance: as `hoverTint` and `fill` are handled there. `SizeView` also uses FileRowView: its rows must not glow
  (a flag on the row set by the Size Browser, reset on reuse).
- When to look: rows come in (`didAdd`, on the next main-queue turn, 1 pass for all of them), the table scrolls, `ArrivalGlow.changed`, the window's
  `didChangeOcclusionState`. Only while `Arrivals.waiting`. RowHover already hears the first 2 for its table: use it, don't
  add a 2nd scroll observer; its own early returns (no pointer) must not skip the glow. Sidebar uses RowHover too and has no FileRowViews.
- ThumbnailsView: the tile gets the same glow behind its picture (whole tile, `.medium` corners), from `itemForRepresentedObjectAt`, scrolling
  (1 observer) and `changed`. The tile's own layer background draws its selection. Reset it when a tile is reused.
- Undo button: `NameCellView` gets an optional small button "Undo" (made for the first row that needs one, like the Git tag) at the
  right end of the name column; the name gives it room while it shows. It shows on the row under the pointer when
  `ArrivalGlow.undoStep(for: path)` isn't nil (List and Columns; follow `hoverTint.pointed`, selected rows too). A click checks the step is still
  next, then runs the window's `perform("undo")`. Text with 4.5:1 contrast on plain, hover, tinted and selected rows, light and
  dark; Theme sizes. Tooltip: "Undo Create 3 Items" style is wrong for a copy: say "Undo this copy" or "Undo this move" (+ " of 3
  items" for more than 1). VoiceOver label the same. It goes when `undoStack.onChange` fires, when the pointer leaves, after 60 s,
  and on reuse. A click on it must not change the selection, open or drag the file.
- Right-click (BrowserWindow.contextMenu): when every item clicked belongs to the same arrival step, "Undo This Copy" or "Undo
  This Move" as the first item, then a separator. Same check at the click as the button (a menu can stay open while another copy ends). It gets
  the "undo" icon in FileeCore's MenuIcons (titles or command: see how others do it), with its test.
- VoiceOver row words (Accessibility.swift, notes): "just arrived" for 60 s.

## 3. Who reports arrivals
- TransferQueueCenter.end: after the record is pushed, before `touched`: `land(record.arrivals plus t.results, no doubles, step)`. Quick Actions' jobs too.
- FolderModel: the listing's background work computes `Arrivals.found` from the items before and after, only when the model was `loaded`
  without an error, isn't a search and isn't inside an archive (also in the `sync` path). In `finish`, on main: `ArrivalGlow.notice`,
  before `resort`/`onChange`. Not while one of OperationCenter's jobs that has started has this folder, or a folder above
  it, as its destination: those files are still being written and are reported when the job ends. Capture `items` once, by value.
- Operations: newFolder (with or without items), newFile, both templates: `ignore` the path before `touched`.
- Extract, compress, convert and PDF need nothing: the listing finds their files.

## 4. QA: a new suite `arrivals` in qa.py (read undo_suite, rows_suite, slow_suite and QAHarness's `pointer`, `queue`, `rowFill`)
QAHarness: only added lines. New op or expects: `glowing` (names whose glow runs now in the pane, any view), `glowStarts` (how often a
name's glow started, counted in ArrivalGlow only), `glowStill`, `undoOnRow` (the name whose Undo button shows, "" for none), `rowUndo` (clicks it).
Steps: a copy glows in the other pane and not after 2.2 s; sort, reload and zoom during it don't restart it; leaving and
coming back within the 2 s goes on, later shows nothing; a move; a file written by the script (an op that writes a file off Filee's own
operations) glows; a rename outside doesn't; x.crdownload doesn't, renamed to x.zip it does; New Folder doesn't; 3,000 files
copied: only the rows on screen start; a copy into a folder not on screen glows when it's opened; Columns and Thumbnails; Reduce
Motion; pointer on an arrived row: Undo shows, a click undoes the copy, a newer copy takes the older one's Undo away; the right-click item;
`shots` light and dark: glow on plain, selected and other-pane rows, the Undo button, thumbnails. A step must not
take longer than the glow it checks: `shots` switches the theme, so start a fresh copy for each picture.
Add the suite to `full` in qa_map.json, the 2 new files with their suites, and `arrivals` to the entries of the files that drive it.

## 5. Docs
CHANGELOG.md (a new bullet at the top of 2026-12-23), SPEC.md (section 3, beside Rows and buttons, and 5.6-5.7's Undo sentence), CLAUDE.md
(the 2 files in the layout, the suite in Commands), README if it lists such things.

Style: match the code around you: short doc comments that say why, plain English, no dead code, no TODOs, no magic font sizes
(design_test.py). Finish with a list of the files you changed and anything you left out or weren't sure would compile.
