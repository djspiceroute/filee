# Changelog

Changes in this fork (`djspiceroute/filee`) since it diverged from
[`ndeville/filee`](https://github.com/ndeville/filee). Upstream keeps no
changelog of its own; this one only covers what's fork-specific, newest
first. `git log upstream/main..main` is the exact, authoritative list —
this file is the human-readable summary of it.

## 2026-12-24

- **The Size Browser's headings work like the list's**: a click sorts by
  that column (largest first is still the start), and any column's edge
  drags to any width.
- **Column widths you drag last until the next folder**: sorting, a new file
  or the line between the panes no longer resets them.
- **The left pane's last column can be dragged where it meets the line
  between the panes**: the line used to take every press there.
- **A lighter top bar**: Filee draws the buttons itself, on macOS's glass,
  instead of macOS's own controls, which slowed the start.
- **Smoother panel slides in large folders**: with 10,000 files in both
  panes, the sidebar and the preview slide in 9 to 16 steps, not 4 to 6.
  Dragging the line between the panes gains the same: the columns fit
  again without going through every file.

## 2026-12-23

- **15 more bugs fixed** (45, 46, 49 to 53 and 56 to 63, issues #221 to #240):
  - A move to a USB disk no longer removes an original that was saved while it
    was being copied, on disks whose dates are too coarse to show it. Undo of
    New Folder with Selection never puts a file's only copy in the Trash.
  - Undo works for a rename that swaps 2 names' capitals, and an Undo of a
    comment or a default app that fails can be tried again.
  - A slow or sleeping drive no longer freezes Filee when a folder on it is
    opened in place in the list or as the next column: grey rows show until
    its files come.
  - Ejecting "Work" leaves a pane on "Work 2" alone. Invert Selection in a
    deeper column turns round that column's files. Large text no longer cuts
    sizes. A selected thumbnail in the other pane has the right grey in Dark.
    The drive bar and messages follow the interface font. Compare, Search and
    Copy to Other have 1 icon each, everywhere.
  - `filee --json status` prints JSON, as `filee status --json` does.
    `build.sh --install` never replaces a Filee that is still running.
- **No more freezes**: Undo and Redo of a move between 2 disks, New Folder
  with Selection and New from a template run in the transfer queue when files
  have to be copied, with progress and Cancel. Group By Tags reads a big
  folder's tags in the background.
- **Less to build at start**: the buttons of the Compare and archive bars, the
  Transfers header, the search switch and the message buttons are made when
  they first show. The top bar's icons are read on another thread, and
  a two-colour icon is painted once.
- **Plain folder icons in the sidebar**: favourites no longer show a folder's
  own icon or logo (`.filee-icon.svg`, Dropbox). Looking for them slowed the
  start.
- **Finished copies leave the memory**: each one stayed until Filee quit.
- **Safer with odd files**: Git badges can't start another program, whatever a
  folder's Git settings say. Duplicate and Keep Both work on a name that ends
  in a very large number (it crashed). The `filee` command shows a name's
  control characters as text in Terminal.
- **Differences on the line between the panes**: Compare Panes puts a small
  tick beside each changed item's place in its folder, even off screen.
  Left ticks belong to the left pane, right ticks to the right. Click one
  to select and show both copies; drag it to move the divider. Next and
  Previous Difference (⌥⌘] and ⌥⌘[) do the same from the keyboard.
- **Compare marks go when Compare ends**: rows just out of view kept their
  mark and a shortened name until they were drawn again.
- **Copy and Move on the line between the panes**: select files and 2
  buttons open on it, pointing at the other pane. 1 click copies or moves
  there, like F5 and F6. Settings > Window has a switch.
- **A copy flows across**: while files go from one pane to the other, the
  line between them fills from top to bottom in the accent colour. Its row
  in the Transfers panel stays, for Pause, Cancel and Undo.
- **Each disk has a colour**: with Location colours on, the line over a pane,
  the disk in the drive bar and the icon at the start of the path are 1 colour.
  Right-click a disk in the drive bar or the sidebar > Disk Colour to pick it.
  A zip now takes the colour of the disk it is on.
- **New arrivals glow once**: files and folders that arrive by copy, move,
  download or another app get a soft 2 s glow when they first appear on screen
  in List, Columns or Thumbnails (still under Reduce Motion). While that copy
  or move is still the next undo step (within 60 s), hovering an arrived row
  shows an **Undo** button and its right-click menu starts with **Undo This
  Copy** or **Undo This Move**. Renames and New Folder never glow.
- **Text size sliders change the text as you drag**: File list > Text size
  and Sidebar > Text size show every size before you let go, about 5 times
  faster than before with 10,000 files. After a zoom, Settings shows the size
  you see, and the slider ends the zoom. The list keeps your place: the
  selected file, or the first one on screen, stays where it is (⌘+ and ⌘-
  too).
- **Large text leaves names their room**: above 14 pt, Kind hides first, then
  the date, then the size, always whole columns. File icons and column titles
  grow with the text. In a large sidebar, free space gives way to the disk's
  name.
- **Long names under thumbnails** show "…" in the middle and keep their whole
  extension. Before, the letters that didn't fit were dropped without a sign.
- **Nothing lost** (bug hunt, 1 to 6): a typing mistake in `settings.json` no
  longer lets the next change in Settings wipe your settings. An Undo that
  can't finish stays the next step instead of being thrown away. New Folder
  with Selection can always be undone. Move and Replace to another disk removes
  the original last. A rename never replaces a broken link, nor `FOO.txt` with
  `foo.txt` on a case-sensitive disk. Undo of a batch rename that passes names
  on (1 to 2, 2 to 3) works.
- **Small things that went wrong** (bug hunt, 7 to 22): Replace on a disk
  without a Trash says that it deletes, then works; Stop inside a merge leaves
  that folder for Retry. Closing another tab keeps your selection. **Open in
  Other Pane** brings a hidden second pane on screen. A name typed in columns or
  thumbnails is kept when you click elsewhere. ⌘↑ and ⇧⌘⌫ stay with the text
  while you type a path. The interface font you pick is used. Invisible files
  follow Settings at once. Tabs whose folder is gone stay, with the reason. A
  workspace keeps the sort of tabs not shown yet. **Points to** in Get Info
  opens relative links. **Select by Pattern** takes the pattern on screen.
  Cloud, compare and Git marks return after Esc in a rename. Columns keep the
  open folder marked. The Go menu names your terminal. Files from several
  folders open in 1 tab each, in order.
- **Nothing lost, part 2** (bug hunt, 34, 35, 37, 39): a file that an app saves
  into a folder while Filee moves it to another disk is never deleted: the
  original stays, and the row says why. After a crash, a half-copied file is
  never taken for the whole one because the original's disk is away: Filee
  asks for that disk. An item that was copied but whose original can't be
  removed isn't offered for Retry, which made a second copy. A damaged zip no
  longer makes Filee quit.
- **More small things that went wrong** (bug hunt, 23 to 44): a click on a tab
  in the other pane gives it the keyboard, so ⌘⌫ never acts on the files you
  left. **Move Here** keeps skipped files in the Drop Stack. A drop on a search
  tab's name is refused. Folders opened in place follow invisible files. Invert
  Selection with everything selected works in columns, and a deleted folder's
  column gives the keyboard back. A custom action's name is only text in the
  terminal. **Calculate Folder Sizes** stops when you leave the folder or choose
  it again. Details of the last file don't return once nothing is selected.
  Thumbnails appear in both panes. Speed and time left leave out waits and
  pauses. A cancelled video job doesn't say it did everything. Back finds a
  search in a folder with a line break in its name. Settings on screen follows
  `settings.json`, and a workspace's **Holds** isn't a field.
- **Glass strength changes what you see**: the 5 steps are further apart, so
  each one shows. Before, one step could change the sidebar's colour by 2 of
  255. The step's name (Standard, More see-through) is beside the setting,
  live, and Standard looks as it did.
- **Settings gives its memory back**: a minute after it's closed, the window
  and its pages go. The next open is as it was left (section and size).
- **Settings opens and changes section faster**: it no longer runs 2 Terminal
  commands each time it opens or comes forward, and the other sections' pages
  are made ahead while it's open.

- **Scrolling gives its memory back**: rows that scroll out of a list or the
  sidebar are used again. Each one stayed in memory before, about 7 MB for
  every 600 rows.
- **Location colours: 1 colour picker, not 2**: picking a colour from the
  small grid in Settings > Look no longer opens the round colour window too.
  **Show Colors…** in the grid still opens it.

## 2026-12-22

- **Custom actions editor**: Settings > Files and menus > Your own actions now
  lists every action from `actions.json` with a sheet to add or edit one
  (name, command, file types, run mode, shell, refresh and key). It checks the
  command, placeholders, file types and key live as you type, offers one-click
  fixes for bare program names, `.app` bundles and shell operators, and shows a
  preview of what will run. Edits keep hand-written comments and unknown fields,
  never overwrite a file with a mistake, and support Undo. **Filee > Custom
  Actions…** and the right-click menu open it, and Keyboard Shortcuts adds
  **Edit Action…** for action keys.
- **Open zips like folders**: browse a zip in a read-only tab, preview its
  files and copy or drag them out. Extract All keeps the usual extraction
  and Undo. Paths show the zip's name, and Up returns to its real folder.
  Downloads keep their quarantine warning; files opened in other apps get
  a separate locked copy. Filee clears its browsing copies at quit. A double-click no longer extracts:
  use Extract All or Extract Here.
- **Settings in 8 sections**: General, Window, Sidebar, Look, Browsing, Copies
  and moves, Files and menus, Tools and keys, instead of 17 panes. Every
  setting has 1 plain sentence, and a key named in it is the key as it is now.
- **Search in Settings finds the setting itself** and says where it is
  ("Copies and moves › Safety"). A click or ↩ opens its page there and tints it
  for a moment.
- **Menus that lead to a setting open that setting**: right-click a sidebar
  section's title or a tag, the drive bar or the Git branch, or click the
  Transfers panel's gear.
- **18 settings are gone**, and Filee always does what they did by default:
  the divider's grip, help in empty folders, the larger type filter, recovery
  after a crash, the question before quitting during a copy, both items in the
  name-clash sheet, transfer history, Get Info's checksums and permissions,
  SHA-256 for checked copies, Share, Connect to Server, Names / Contents,
  Compare Panes and its sizes, Download and Remove Download, folder menus in
  the path bar, and the Size Browser's delay. An old `settings.json` still
  loads.
- **Copy progress moves smoothly**: the bar glides between real reports and
  never runs ahead of them. A paused or failed copy stops it at once. When the
  last copy is done, the panel slides away.
- **Type filters have short labels**: PDF, PPT, DOC, XLS, MD, VID and IMG under
  the app icons. Buttons that are off keep their full colours.
- **The accent colour is for the selected row**: lit buttons, the drive, the
  current folder and the active pane's edge take a light tint of it.
- **Glass sidebar**: the desktop shows softly through the sidebar, and only
  there. Solid while another app is in front, with macOS's Reduce transparency
  or Increase contrast, and in full screen. **Settings > Look** turns it off,
  or makes it more see-through or more solid.
- **The sidebar stays readable behind other windows**: its text no longer goes
  pale when another app is in front.
- **The sidebar and the preview slide** in and out in 180 ms, and turn round
  mid-way. At once under Reduce motion.
- **Narrow windows fold the sidebar** to a thin strip below 900 points wide. Click it
  to open the sidebar; it comes back by itself when the window is wider.
- **Find Duplicates**: right-click a folder (Tools) or empty space to find
  files with the same contents in a folder or disk. Choose which copy stays;
  the others go to the Trash, with 1 Undo for all of them. A file that changed
  since the search is left alone, cloud-only files are never downloaded, and a
  disk with no Trash keeps its files.
- **Undo of a big Move to Trash puts back all it can**: 1 item that can't
  return no longer leaves the rest in the Trash, and the message says how many
  stayed.
- **Keyboard Shortcuts window** (⌘/, or the new **Help** menu): every command
  and its key in 1 searchable list. Click a key and press another one. Filee
  asks before it takes a key from another command, and **Undo** and **Restore
  Defaults…** bring the old keys back. It writes `keybindings.json` and keeps
  your comments there. ⌘D and ⌘F stay free for macOS App Shortcuts. The menus
  show a changed key at once, without a restart.
- **The ▸ of a folder in the list has a name for VoiceOver**, and the
  accessibility check now reads inside table rows in every window.
- **Sort by 2 columns**: Shift-click a second column heading to sort within
  the first, for example by kind, then newest. A small 1 and 2 show the order.
  View > Then Sort By, the Sort button and the empty area's right-click do the
  same. Each folder and workspace remembers both, and `sortBy` and
  `folderSorts` in `settings.json` take them ("kind ascending, modified
  descending"). A first click on the Kind or Extension heading now sorts A to
  Z, as Sort By does.
- **Sorting reaches every row**: files inside a folder opened in place, and the
  other pane showing the same folder, follow a new sort at once. A workspace's
  sort no longer changes when a setting does.
- **Copies and moves in the menu bar**: while any runs, an icon shows the
  progress of them all, even with Filee hidden. Its menu lists each one with
  Pause, Cancel and Show in Filee. Settings > Actions: `menuBarTransfers`.
- **Change a file from the preview**: the details under the preview now set
  Finder tags, the comment, the app that opens that type of file and the
  permissions, each with Undo.
- **More in New**: a blank PowerPoint file, your own templates (any file in
  `~/.filee/templates`, listed by name) and Other…, for a name with any
  extension. The same list is in File > New, the right-click menu and the
  top bar.
- **Hide File and Show File** in the right-click and File menus, for one item
  or many, with Undo.
- **The path field suggests folders as you type**: recent folders first, then
  the folders in the typed path. Click one, or ↓ and ↩. Tab still completes.
- **Git status**: inside a repository the path bar shows the branch, with a
  menu, and changed files carry a small tag (M, A, R, U, !). Read only and in
  the background. Settings > Panes > "Show Git status", on by default.
- **The folder's name stays whole in the path bar**: in a narrow pane or at a
  large zoom the free space, the branch and the item count give way to it.
- **Slow folders open at once**: a folder on a slow drive no longer freezes the
  window. Files show as they arrive, with soft grey rows for the rest. Folders
  on this Mac open as before, never with grey rows.
- **Previews are off on network drives**: thumbnails and the side preview read
  whole files, which is slow there. **Show Preview** in the preview shows 1
  file; Settings > Browser > "Previews on network drives" turns them all on.
- **Accessibility**: VoiceOver reads each row as name, kind, size and date,
  and every button by name. The keyboard reaches every button, with a focus
  ring (⌃F5 for the top bar; Esc goes back to the files). Grey text is darker,
  so all text meets WCAG AA contrast in Light and Dark. `qa.py --only a11y`
  checks every view, sheet and Settings pane.
- **Compare shows whole names**: a name with room to spare is no longer cut to
  make place for its mark. The search results' icon shows on Dark too.
- **Names get their space first**: in a narrow pane the Kind column gives way
  before the name does. Kind uses short words (Excel, Movie, Word), with the
  whole kind in its tooltip, and sizes are never cut ("MB" lost part of its B).
- **Rows answer the pointer**: a soft tint shows the row a click will hit, in
  the list, the columns, the Size Browser and the sidebar.
- **One look for on and selected**: every button that is on has the accent of
  the selected row. The view buttons, the type filter and the drive bar each
  had their own.
- **One date style, one size style**: the list, Get Info, the preview, search
  results, the clash sheet, the transfer history and every message say a date
  and a size the same way ("3 days ago", "1.43 MB"). Get Info adds the exact
  time. Settings > Panes > "Sizes: always 3 digits" now covers them all. The
  words match too: "invisible files" and "Added" everywhere.
- **Search results show the useful part of the path**: Where starts at the
  folder you searched ("Projects/2026/Q4"), with the whole path in its
  tooltip. "(folder walk)" is now "Including subfolders".
- **Preview details in tidy rows**: labels and values line up, and the type
  ID, permissions, exact dates and inode fold away under Technical details.
- **A tab's close button has its own space**: the name ends before the ×, at
  every zoom level. A long name is cut with "…" instead of running under it.
- **Command palette**: a plain **Copy** command, and a height that fits the
  results instead of a half-empty box.
- **One small set of design rules**: every view now takes its spacing (4, 8,
  12, 16, 24), text (11, 12, 13, 14, 16), corners (4, 6, 10) and animation
  times from `Design.swift`, so text sizes and margins line up across the
  window, sheets and Settings. Messages follow Reduce motion too. Your font
  size, corner and motion settings work as before. `design_test.py` fails a
  size typed by hand.
- **Name clashes: the sheet says what happens to folders**: what Merge does,
  and, when "Do this for the other clashes" would also answer folders, that
  Keep Newer merges them and Replace swaps them whole.
- **A failed copy looks failed**: its row names what failed and where it was
  going, over an empty track, with a warning, the reason and Retry. Before,
  the bar stayed full and red. Every running copy now names its destination,
  and a copy waiting for a disk that gets ejected says so.
- Fix: **the preview follows Filee's theme**. With Filee set to Light on a
  Mac in Dark mode (or the reverse) its details were unreadable.
- Fix: **Undo belongs to its own message**. The message after a copy ("Dark
  theme") offered an Undo that undid the copy. A finished copy or move now
  has Undo on its own row for 5 s, and a message's Undo goes once it would
  revert a newer step.
- **A missing folder says what to do**: "Folder moved or unavailable" (or
  "Disk not connected"), the path on its own line, then the way on, whole in
  a narrow pane too. A folder that is gone or refused says "Unavailable"
  instead of "0 items".
- **Compare Panes counts make sense**: "Different items: 4 here, 4 there"
  instead of "8 items differ"; "matching details" instead of "same"; folders
  both panes have are marked ⓘ, contents not compared.
- **Copy and Move name the folder**: the right-click and Edit menus say
  "Copy to Lisbon Offsite" instead of "Copy to Other Pane".
- **Tidier right-click menus**: Group By shows once, New is only in the empty
  area's menu, and a separator sits before Delete Immediately.
- **Faster GitHub checks**: a pull request runs the build, the unit tests and
  only the QA suites its files map to (`qa_map.json`); shared or unmapped files
  still run everything, and so does `main`. The suites now run 3 at a time.
  Docs-only PRs no longer wait for a Mac.
- **Locations: 1 iCloud Drive**: a dated copy of iCloud Drive that macOS left
  in `~/Library/CloudStorage` showed as a second "i Cloud Drive". It's now
  "Old iCloud" with its date, and stays listed: it can hold files.
- **README rewritten for the fork**: what Filee is now, a credit to the
  original [Filee by Nicolas Deville](https://github.com/ndeville/filee) and a
  line that he doesn't endorse this version, and screenshots taken again with
  the current look. SPEC.md's header and design goals and CLAUDE.md's intro,
  signing and key-rule notes now describe the fork.
- Fix: the `test` check failed on GitHub's runner ("unable to type-check this
  expression in reasonable time" in PaneCompareTests); the closure is now
  typed in steps.

## 2026-12-21

- **Workspaces** (Window > Workspaces, the sidebar's Workspaces section,
  Settings > Workspaces): save both panes' tabs, views and sorts and the
  window's layout under a name, and open them again. A folder that moved, or
  a disk that isn't connected, keeps its tab and says why, with Try Again.
  Delete offers Undo. `qa.py --only workspaces`.
- **Quick Actions** in the right-click menu, by file type: Shrink PDF and
  Combine into One PDF; Convert to JPEG, Resize Images, Remove Photo Location
  and Create PDF from Selection; Make Video Smaller (1080p, 720p, 480p, with
  the estimated size), run as a job in the transfer queue. Only the actions
  that work on every selected item show. `qa.py --only quick`.
- **Compare Panes** (View > Compare Panes, the top bar's Compare button, the
  empty-space right-click menu): each item is marked only here, newer, older
  or different next to the other pane's folder, by name, size and date; the
  same items fade. A bar under each pane counts them and offers Select
  Differences and Differences Only. It follows both panes as they change.
  Metadata only, never a sync. Settings > Compare. `qa.py --only compare`.
- **Sort per folder**: each folder keeps the sort you give it (a header click
  or Sort By); Downloads opens newest first; every other folder follows
  Settings > Browser > Sort folders by. Sort By says where a folder's sort
  comes from, with Reset to Default Sort and Use as Default for All Folders.
  In Columns, each column sorts by its own folder. `qa.py --only sorts`.
- **Right-click menu icons**: every item of the menus on files, folders, the
  empty area, group headers, path crumbs, tabs, sidebar rows and drives has a
  Phosphor icon; Sort By and Group By choices keep just their check mark, and
  the menu bar stays text only. Settings > Icons > Icons in right-click menus.
  Locations' Google Drive, Dropbox, OneDrive and Proton Drive get their own
  line marks, like Finder's sidebar. `qa.py --only menuicons`.
- **Copy verification** (Settings > Actions > Verify copies, off by default):
  Moves and replaces checks a move to another disk before the original is
  deleted, and a Replace before the old item goes to the Trash; Every copy
  and move checks plain copies too. The check compares names, kinds, link
  targets and every file's bytes by SHA-256 (or SHA-1, MD5). A copy that
  differs is removed and the original kept; the row says "verified" when all
  matched. Metadata fidelity tests copy tags, comments, resource forks,
  modes, flags, ACLs, dates and links onto APFS, Mac OS Extended, exFAT and
  FAT32 disk images. `qa.py --only verify`.
- **Name-clash sheet**: a copy or move onto a name already there shows both
  items side by side, with preview, kind, date, size and which is newer.
  Skip, Keep Both, **Keep Newer** and Replace; 2 folders get **Merge** (each
  clash inside asked in turn); "Do this for the other N clashes". It sits on
  the window as a sheet, so the rest of Filee keeps working while it waits.
  Settings > Features: Keep Newer as the default policy, and a switch for the
  short question instead. `qa.py --only clash`.
- **Transfer queue** (Window > Transfers): copies and moves to a disk another
  copy is using wait their turn, 1 per disk at a time, in order; a copy to
  another disk runs alongside. Each row has **Pause** (the copy stops at the
  next chunk and goes on from the same byte), **Resume**, **Move Up**, and a
  right-click menu (Move to Top, Move Down, Cancel). **Pause All** and
  **Resume All** in the panel's header and the Window menu. A **History** tab
  keeps the last 100 copies and moves with what failed and why, and **Retry**
  copies again only the items that weren't done. Quit or eject that waits
  resumes a paused copy. Settings > Actions: `transferQueue`,
  `transferHistory`. `qa.py --only queue`.
- **View > Group By** (roadmap item 15): the list's rows under collapsible
  headers by Kind, Date Modified, Size or Tags. A click on a header folds
  its group (⌥-click: every group); its right-click has Collapse All Groups
  and Expand All Groups. Headers are never files: arrow keys and Select All
  pass over them, and a drop on one goes to the folder. Also in the Sort ▾
  button's menu and the empty-space right-click. Each folder remembers its
  own; Settings > Browser sets the default. `qa.py --only groups`.
- **Tabs shrink before they hide.** A pane's tabs now share the strip's
  room exactly (margins, gaps and the + counted) before any goes behind the
  » chevron. Since the larger type filter (PR 22) narrowed the strip, 4 tabs
  in a half-width pane hid 1 by a few pixels (the worst suite's
  "4 tabs fit" check, failing on main since 20th December).
- macOS 27.3 fixes. **Square window corners** are gated by macOS version:
  Filee answers AppKit's private corner question only on a release its
  corners suite passed on (26.0 to 27.3.x). Anywhere else the windows keep
  the system's rounded corners and Settings > Appearance greys Square with a
  line saying why. **Menu icons**: macOS 27 hides menu images by default, so
  Filee now says it per item: text only in the menu bar, icons in right-click
  and pop-up menus. **Quick Look Markdown**: a QA check that the side preview
  shows a .md file and that Quick Look draws it as Markdown on 27.3.
  `qa.py --only macos27` and `--only macos27-fallback`.
- **Edit > Select by Pattern…** (⌃⌘A, also on the empty-space right-click):
  wildcards (`*.pdf`, `*.jpg; *.png`) or a regular expression, Case sensitive,
  Add to selection, and the count as you type. Slow regular expressions stop
  within 1 s instead of hanging. **Edit > Invert Selection** joins it.
  Settings > Browser: which kind it starts with.
- **Names / Contents** switch beside the search box: Contents looks for the
  words inside files (the same as `text:word`), and explains when Spotlight
  doesn't index the folder, with Search Names Instead. Settings > Search turns
  the switch off. `qa.py --only select`.
- **`./release.sh`** makes a release DMG (`build/release/Filee-<version>.dmg`,
  with a `.sha256` and `release.json`). With a Developer ID and a `notarytool`
  keychain profile it signs, notarises and staples the app and the DMG and
  checks them with Gatekeeper; without one it makes an ad hoc DMG and says so.
  `--check` reports what's set up. `release_test.py` tests the Developer ID
  path with fake Apple tools; CI runs it and an ad hoc release of each build.
- **Go > Connect to Server…** is now ⌘K, as in Finder. The command palette
  moved from ⌘K to ⇧⌘P (it was free); ⇧⌘P in the palette closes it again.
- QA memory budgets now check the memory Filee holds: the footprint without
  freed memory malloc still keeps. QA's own 2x screenshots left 40-80 MB of
  it, so the menus suite failed at 162-165 MB (125 MB budget) with 44 MB live.
  Each screenshot's bitmap is also freed as soon as its PNG is written. Reports
  show both numbers (`memoryMB` is the footprint, `memoryHeldMB` what's held).

## 2026-12-20

- New look for icons: the interface uses Phosphor icons (MIT, credited in
  About Filee) and 5 Filee symbols (Copy to Other, Drop stack, Size Browser,
  Location colours, the Filee mark) instead of SF Symbols, all through
  `Icons.symbol`. Filee's own features are duotone with the accent colour.
  Settings > Icons (a new pane): Phosphor or SF Symbols, Icon weight, Duotone
  accents. The app icon is now the Path chevrons on indigo, and the title bar
  shows the chevrons as a symbol (no more red tile). A Size Browser button
  joins the view buttons. `qa.py --only icons`.
- File actions: **Delete Immediately** (File menu, right-click, ⌥⌘⌫) asks
  first with Cancel as the default button and refuses the home folder and
  volumes; a **Share** menu (AirDrop, Mail, Messages…) in the right-click
  menu and the File menu; **Go > Connect to Server…** (⌘K) mounts SMB, AFP,
  NFS and FTP through macOS and keeps 10 recent servers without passwords.
  A new Settings > Actions pane has a switch for each. New `actions` QA
  suite, light and dark.
- Fix: Edit > Undo after a paste did nothing (the menu item stayed grey;
  ⌘Z worked). Undo and Redo now target Filee and Undo names the step
  ("Undo Create 2 Items"). New in the menus: View > Sort By (the Sort
  button's items, built at launch so menu search finds them), View > Show
  or Hide Path Bar (⌥⌘P) and Window > Transfers (⌥⌘L), the last 2 with
  switches in Settings > Window. New `menus` QA suite drives each through
  the menu bar and shoots it in light and dark.
- Settings window covers the features built since: a new **Window** pane
  (command bar, sidebar and its width, preview pane, single or dual pane,
  Make Panes Equal Width), a new **Sidebar** pane (edit Favourites and Jumps
  in tables, clear Recent folders and the Drop Stack), list column
  checkboxes in Browser, an Accent Colour button in Appearance, and
  Edit settings.json / Show Settings Folder in General. Settings refreshes
  its controls whenever its window comes forward. New `settings` QA suite
  draws every pane in light and dark and drives each new control.

## 2026-12-15

- Draggable divider between the 2 panes: each keeps at least 240 px, snaps
  to equal halves near the middle, double-click (or View > Make Panes Equal
  Width) resets it. Kept in `state.json` as `paneSplit`.

## 2026-11-14

- Settings window (⌘,): toggle Filee as the default file browser, hide
  Finder's desktop icons, quit Finder when Filee launches.
- Fix: the title bar showed a black gap in full screen (an empty toolbar
  confused AppKit's title-bar sizing; hidden now while full screen).
- Fix: `Blank.docx`/`Blank.xlsx` opened in Word/Excel's Compatibility Mode
  instead of natively.
- CI: PR and issue templates, a required `test` check, and a separate
  non-blocking `perf` check for the worst-case QA suite.
- `benchmark.py`: starts Setapp first, so Path Finder and ForkLift (Setapp
  installs) don't hang at launch waiting on their license check; numbers
  refreshed.

## 2026-11-13

- Open With: option-click an app in the submenu to make it the default
  for that file extension.
- Final-review fixes: truncated-image safety, paste into a right-clicked
  folder, a tighter image-selection check.

## 2026-11-12

- Right-click menu: Cut/Copy/Paste, a real New submenu (Folder, Text
  File, blank Word Document / Excel Spreadsheet).
- Convert to JPEG (keeps EXIF orientation) and Create PDF from Selection,
  both images-only and non-destructive.
- QA: `expect`'s `menuContains`/`menuExcludes` check the right-click
  menu's actual contents.
