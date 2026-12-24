---
title: Filee - specification and build plan
status: waves 1-3 of DJ's fork built and merged (21st December 2026)
version: 1.1
created: 2026-10-10 (Nicolas Deville, upstream)
updated: 2026-12-22
owner: DJ (fork djspiceroute/filee)
---

# Filee - specification and build plan

Filee is a native macOS file manager. This fork (DJ's, of [ndeville/filee](https://github.com/ndeville/filee)) keeps upstream's speed and adds Windows Explorer's spatial clarity and mouse-driven workflows. Upstream's plan: it replaces Path Finder first, then Find Any File and Path Finder's Size Browser. Later versions may take a part of DaisyDisk.

The 3 design goals, in order:

1. **Security.** Filee reads the whole disk. It never leaks what it reads.
2. **Speed.** Launch, list, filter and search without a perceptible wait.
3. **Mouse and keyboard alike.** Every action works without the mouse, and every key has a mouse path: a button, a menu item, a right-click or a drag (the fork's rule, DJ, December 2026).

Low memory is a hard budget under all 3 (section 1.3).

Inputs (private notes, not in this repo): the fsearch architecture and security research, an analysis of how Nic used Path Finder, and 52 decisions taken in 3 rounds of questions. The decision numbers in this spec refer to them.

---

## 1. Technology

### 1.1 Decision

| Layer           | Choice                                                     | Why                                                    |
| -               | -                                                          | -                                                      |
| Language        | Swift 6.3, 1 toolchain                                     | Same as Notee. fsearch's data structures port well      |
| UI              | AppKit, frame-based layout                                 | Fastest, lightest UI layer. Notee's lessons apply       |
| Listing         | `getattrlistbulk(2)`, FileManager as fallback              | 100s of entries per syscall, no `stat` per file         |
| List view       | View-based `NSOutlineView`                                 | Tree list, lazy children, 10,000s of rows               |
| Column view     | Own Miller columns: 1 `NSTableView` per column             | Full control of widths and keys                         |
| Thumbnails      | `NSCollectionView` + `QLThumbnailGenerator`, bounded cache | Thumbnails only for visible items                       |
| Copy and move   | `copyfile(3)` with clone and a progress callback           | APFS clones are instant, big files show progress        |
| Archives        | `/usr/bin/ditto`                                           | Zip only (decision 26), system tool                     |
| Quick Look      | `QLPreviewPanel`                                           | System previews, no own renderers                       |
| File watching   | 1 FSEvents stream per visible folder                       | Kernel-level, near zero cost                            |
| Global hotkey   | Carbon `RegisterEventHotKey`                               | Needs no Accessibility permission                       |
| Config          | JSON (comments allowed) in `~/.filee/`                     | Nic and Claude edit them, Filee reloads them live       |
| Shared logic    | Swift package `FileeCore`, no AppKit, unit tested          | Listing, operations, rename planner, keymap, fuzzy      |

Notee's code (fuzzy matcher, key chords, FSEvents hub, JSONC) is copied, not shared. The 2 apps stay independent (decision 38).

### 1.2 Process model

- Phase 1: 1 process. No helper, no socket, no index.
- Phase 2: the search engine runs inside the app for queries. A login item helper (`SMAppService`) keeps the index live while Filee is closed. App and helper talk over XPC with a code-signing requirement on both ends. No Unix socket.
- Phase 2: a `filee` CLI for name search only, allowed only for signed clients (decision 36).

### 1.3 Budgets

Path Finder today: 305 MB footprint, 486 MB resident (measured 10th October 2026). Finder: 141 MB.

| Metric                                           | Budget            |
| -                                                | -                 |
| Cold launch to a usable window                   | < 300 ms          |
| List a 10,000-file folder                        | < 150 ms          |
| Filter keystroke to screen, 10,000 files         | < 16 ms           |
| Memory footprint at idle, 2 panes, 4 tabs        | < 125 MB          |
| Thumbnail cache                                  | ≤ 40 MB, evicted  |
| Phase 2 helper at idle, index mapped             | < 150 MB          |
| Phase 2 name query, whole disk                   | p50 < 5 ms        |

`qa.py` measures every budget. A phase doesn't ship if it breaks one.

---

## 2. Phases

| Phase | Content                                                                                   | Exit                              |
| -     | -                                                                                         | -                                 |
| 1     | Browser, views, keyboard, file operations, rename, zip, actions, drop stack, "new today"  | Nic uses Filee instead of Path Finder |
| 1.5   | Folder size view (Size Browser), Get Info details, default file viewer switch             | Path Finder cancelled             |
| 2     | Whole-disk name index, query language, search results as a folder, helper, CLI            | Find Any File retired             |
| 3     | Content index: text and code, then Office and PDF text, behind the deny-list              | Budgets met with the index live   |
| Later | DaisyDisk-style disk map, native rules engine (decision 49: revisit)                      | -                                 |

Switch-over (decision 42): Filee runs next to Path Finder. Path Finder is cancelled after 2 weeks as the default viewer without a fallback.

---

## 3. Window and layout

```
+--------------------------------------------------------------------------------+
| ● ● ●  ✿ Filee              ~/Dropbox/Work/clients                             |
+--------+-----------------------------------+-----------------------------------+
|Sidebar | [tab] [tab] [+]                   | [tab] [+]                         |
|        | ~/Dropbox/Work/clients       (path)| ~/code/output                     |
|Favour. |===================================|-----------------------------------|
|Volumes | Name            Size  Modified Kind| Name            Size  Modified    |
|Recent  | > abb            -    2 days   Fold| ...                               |
|        |   ...                              |                                   |
|Drop    |                                    |                                   |
|stack   | filter: roadmap  (3 of 412)        |                                   |
+--------+-----------------------------------+-----------------------------------+
| 3 items selected, 12.4 MB    |  Copying 2 of 9 - 1.2 GB of 4.0 GB  |  412 GB free |
+--------------------------------------------------------------------------------+
```

- **Top bar** (DJ's Keep list, PR 3, 21st December 2026; canvas board "Top bar: capsule toolbar"): 1 row, the window's own toolbar (NSToolbar), beside the traffic lights. Left to right: Back and Forward; the Filee symbol (the app icon's chevrons, a template image) with the active pane's folder name and its path in grey under it (not a button: no glass; the copy button beside it copies the path); then capsules, each 1 piece of macOS's glass with buttons that Filee draws (macOS's own segmented controls slowed the start; DJ, 24th December 2026): the views (List, Columns, Thumbnails, Size Browser), Sort ▾, file actions (New ▾, Copy, Paste, Trash), Filee actions (Copy to Other, Stack ▾: add, copy here, move here, clear), panes (sidebar, preview, single or dual pane); and the filter field (types the same filter as typing in the files; Esc clears both). Every button runs the same command as its key, names it in its tooltip (Paste and Copy to Other name the folder they go to), greys out when it can't run (`canRun`) and is lit while on (`isOn`). A menu button opens its menu at the press. Icons only by default; **Words beside toolbar icons** (Settings > Window, settings.json `toolbarLabels`, View > Toolbar Labels, or a right-click on any capsule: Icon Only / Icon and Text) puts the word beside each icon. Right-click > **Customize Toolbar…** (also in the View menu) drags groups in and out; the old command bar's other buttons (Cut, Rename, Move to Other; Quick Look, Info; Undo, Redo; Type ▾; Search; invisible files) wait there. A narrow window puts the groups that don't fit in AppKit's » menu, Back/Forward and the views last. View > Show or Hide Toolbar hides it (`state.json`). The window's own title is hidden; the bar still moves the window and zooms it on a double-click.
- **Menu bar parity** (DJ, 20th December 2026, Keep plan PR 1): what a button or a key does is also in the menu bar, built at launch so macOS's menu search (Help) finds it. **View > Sort By** holds the Sort ▾ button's items (Name, Kind, Extension, Size, Date Modified, Date Added, Date Created, Item Count, Ascending, Descending), checked for the active pane, followed by **View > Then Sort By** (None, the 8 keys with the first key greyed, Ascending and Descending). **View > Show or Hide Path Bar** (⌥⌘P) hides each pane's path row (Back, Forward, Up, the path, the count); ⌘L, ⌘O, a search and search results still show it while they need it. **Window > Transfers** (⌥⌘L) opens the copy and move progress panel any time: with nothing running it says so in 1 line, with a ✕ that closes it. Both are kept in `state.json` (`pathBarVisible`, `transfersVisible`) and have switches in Settings > Window. **Edit > Undo** targets Filee itself and names the step ("Undo Create 2 Items", "Undo Move"): sent down the responder chain, `undo:` stopped at the window's own empty undo manager, so the menu item stayed grey after a paste while ⌘Z worked. Text being edited keeps its own Undo.
- **Sort per folder** (roadmap item 39, 21st December 2026): each folder keeps its own sort, including an optional second sort to break ties (issue #92, 22nd December 2026). A plain click on a list header, **View > Sort By**, the Sort ▾ button, the empty area's right-click > Sort By or the palette sets the first key and direction (a different key drops any second sort; the current first key keeps it, flipping direction on a header click). **Shift-click** on another column heading, **View > Then Sort By**, Sort ▾ > Then Sort By or the empty area's right-click > Then Sort By sets a second sort; Shift-click it again to flip its direction, Shift-click the first heading to flip the first while keeping the second, or choose **None** to clear it. The same key can't be both (greyed in Then Sort By; Ascending and Descending are greyed with no second sort). Small `1` and `2` marks appear beside the headings' arrows only while 2 columns sort, and each heading's tooltip says how to use it. Items tied in both keys fall back to name order, and folders stay first. The files inside a folder opened in place follow, and so does the other pane when it shows the same folder (a workspace's tab keeps its saved sort). Both keys are kept in `state.json` (`folders[path].sort`, `ascending`, `then`), in workspaces (`TabState.then`), and accepted in `settings.json` (`sortBy` and `folderSorts`, e.g. `"kind ascending, modified descending"`). A folder without its own takes a `settings.json` `folderSorts` rule for exactly that folder (path -> "key direction"; Filee starts with `"~/Downloads": "added descending"`, newest first), else `sortBy` (default "name ascending"; Settings > Browsing > Sort folders by: a key, then Ascending or Descending; a new key starts in its own direction and drops any second sort, a new direction keeps it). Sort By's menus end with a grey line naming where the sort comes from (Kept for This Folder, From a Folder Rule, Default for All Folders), **Reset to Default Sort** (forgets the folder's own, including any second sort; greyed when it has none) and **Use as Default for All Folders** (writes this sort to `sortBy`; greyed when it already is). A settings change re-sorts open folders that follow it at once. Searches take the default and keep nothing. In Columns, each column sorts by its own folder's sort; Sort By changes the pane's folder (the first column). `qa.py --only sorts`.
- **Group By** (roadmap item 15, 21st December 2026): the list view's rows under collapsible headers by **Kind** (Folders, Applications, Documents, Presentations, Spreadsheets, Images, Movies, Music, Archives, Code, Other), **Date Modified** (Later, Today, Yesterday, Previous 7 Days, Previous 30 Days, Earlier This Year, then each year, No Date), **Size** (Folders until their size is calculated, then Huge over 1 GB down to Zero bytes) or **Tags** (each file under its first Finder tag, by name, No Tags last). Rows keep the sort's order inside each group. A header shows ▾ or ▸, the group's name and its count, and floats at the top while its rows scroll; 1 click folds or opens it, ⌥-click every group. A header is never a file: arrow keys, ⇧-arrows, Select All and Invert Selection pass over it, it can't be renamed or dragged, and a drop on it goes to the folder itself. Its right-click has Collapse or Expand “name”, Collapse All Groups and Expand All Groups, then the empty area's menu. Mouse paths: **View > Group By** (None, Kind, Date Modified, Size, Tags, Collapse All Groups, Expand All Groups), the Sort ▾ button's Group By submenu, the empty-space right-click's Group By, and the palette (Group by …). Only the list draws groups: in Columns, Thumbnails and the Size Browser the items are greyed. A folder keeps its own Group By in `state.json` (`folders[path].group`), like its sort; folders without one follow `settings.json` `groupBy` (none, kind, date, size or tags; Settings > Browsing > Group lists by). Tags are read with 1 `getxattr` a file, only while grouping by Tags: up to 200 files at once, a bigger folder or a network drive in the background, the list without headers until then. The filter narrows the groups, and its best match in a folded group opens it. `qa.py --only groups`.
- **Preview** (DJ, 15th December 2026): View > Show or Hide Preview, or the top bar's Preview button, shows a 320 px column right of the panes: a live Quick Look of the selected file, and under it its kind, size, dates, image dimensions, type identifier, permissions and folder (read off the main thread). Hidden by default; hiding it frees Quick Look's memory. Kept in `state.json`.
- 1 window. 2 panes side by side; ⌘1 shows 1 pane, ⌘2 shows 2 (decisions 5 and 43). ⌘N opens a second window.
- **Glass sidebar** (item 73, DJ, 22nd December 2026): the sidebar is macOS's own glass, so what's behind the window shows softly through. Only the sidebar: the top bar and the files stay solid, and nothing is tinted. Between the glass and the text lies a veil of the sidebar's neutral colour (`Theme.sidebarVeil`). **Settings > Look** has a switch, **Glass sidebar** (`glassSidebar`, on), and under it a slider, **Glass strength** (`glassStrength`, 1 to 5, 3 at first; DJ, 23rd December 2026), live in every window, with the step's name beside the setting's: 50, 62, 75, 87 or 97% veil in dark and 55, 70, 85, 92 or 98% in light (FileeCore's `SidebarGlass`). Each step is one the eye can see over a window that shows it (white behind the dark sidebar, black behind the light one); the first ones moved the colour by as little as 2 of 255, and the slider seemed to do nothing (DJ, 23rd December 2026). White behind the light sidebar and black behind the dark one hardly change at any strength: the glass has the sidebar's colour there. It stops where the small text would fall under 4.5:1. The slider is hidden while the switch is off, or while macOS keeps the sidebar solid; then a line says which macOS setting does. It is even up to its edges, where 1 thin line parts it from the files. While another app is in front, the sidebar is solid, with a short fade (at once under Reduce Motion); Filee's own Settings and sheets change nothing. Its text keeps its full strength then, with glass or without: macOS would dim it to half. A row under the pointer is a step away from the glass: solid from Standard up, a see-through tint below it (glass over white or black has the solid one's colour there), and so is the grey selection; their small text is one shade stronger. Solid as before in full screen, and at once when macOS's Reduce transparency or Increase contrast is on. 
- **Sliding panels** (item 24, 22nd December 2026): the sidebar and the preview slide in and out in 180 ms, ease out, and the panes take or give the room as they go. A second click in the middle turns the slide round from where it is. At once under Reduce motion or with `calmMotion` off. Folders, tabs and views never slide. The rules are FileeCore's `PanelSlide`.
- **Narrow window** (item 32, 22nd December 2026): below 900 pt the sidebar folds to a 36 pt strip with its button, and comes back when the window is wider. A click anywhere on the strip, ⌘B, the top bar's button or files held over it open the sidebar beside the panes; the same button folds it again. Right-click: Show Sidebar, Hide Sidebar. Only the person's own choice, shown or hidden, is kept in `state.json`, never the fold (`SidebarFold`).
- **Pane divider**: drag the line between the 2 panes to give one more room. Each pane keeps at least 240 px, a drag that ends within 8 px of the middle snaps to equal halves, and a double-click on the line (or **View > Make Panes Equal Width**, also in ⇧⌘P) gives equal halves again. The split is a share of the room, so it follows the window when it resizes; it is kept in `state.json` (`paneSplit`) and survives ⌘1 and ⌘2.
- Each pane has its own tabs, path bar, view and history.
- **Active pane** (decision 11): a 3 px bar in half the accent across the top of the active pane, and its path in bold. The inactive pane is dimmed to 85%. Tab switches the active pane.
- **The Spine** (DJ, 23rd December 2026, issues #81 and #82): the line between the 2 panes works for the files on both sides. While files are selected, Copy and Move open on it, above and below its grip, with their icons pointing at the other pane and its folder in the tooltip; a click is F5 or F6, and the keyboard stays in the files. They go when nothing is selected, with 1 pane, and when both panes show the same folder. `dividerButtons` (on), Settings > Window. While a copy or move goes from one pane's folder to the other's (either way, by any command, paste or drop), the line fills from top to bottom in the accent colour, 5 px wide, never ahead of the copy; paused, it stands still in grey; done, it fills to the bottom and fades; cancelled or failed, it empties at once. No setting. The copy keeps its row in the Transfers panel (5.7), where Pause, Cancel, Undo and a failure's reason are; a copy to anywhere else has only that row.
- **Differences on the Spine** (item 29, issue #83): while Compare Panes is on, ticks down both sides of the divider map the whole displayed folder order, including rows off screen. Left ticks belong to the left pane, right ticks to the right. The copy's filling line stays clear between them, and Copy and Move stay above the ticks. Clicking a tick shows its file in both panes; dragging it still moves the divider. No setting. See 3.8.
- **Breadcrumb menus** (DJ, 15th December 2026): a click on a "›" lists the folders inside the folder before it (the one on the path checked), as Windows Explorer does. A right-click on a folder in the path, or on a tab, opens its menu: Open in New Tab, Open in Other Pane, Copy Path, Paste Into Folder, Add or Remove from Favourites, Open Terminal Here, Reveal in Finder. Since 21st December 2026 (DJ's Keep list, PR 5): the arrow turns into ▾ under the mouse and while its menu is open, and a › after the current folder lists the folders inside it. No setting (item 35).
- **Drive bar** (DJ, 21st December 2026, Keep list PR 5): a 26 px row above each pane's tabs with every mounted drive, in the sidebar's order, icons and colours; the pane's drive is filled, as a selected row. A click goes back to the last folder that drive showed (`state.json` `volumeFolders`, by mount point, kept for 30 drives), the home folder for the startup disk the first time, and a second click on the drive the pane is on goes to its top. Drop files on a drive to copy them onto it (Finder's rules: ⌘ moves). Removable drives (everything under `/Volumes`) have a ⏏. Drives that don't fit go behind », the pane's own drive kept in view. Right-click: Open, Open the Top of the Drive, Open in Other Pane, Reveal in Finder, Disk Colour, Eject. 1 view draws it, like the path bar. Settings > Window > Drive bar (`driveBar`, on by default).
- **Tabs**: the active tab, and any tab under the mouse, shows a × that closes it. The name never runs under the ×: it is cut before it (item 13, 22nd December 2026). A tab wide enough for its name keeps the ×'s room, shown or not; a narrower one gives that room to the name until the × shows. Drag a tab sideways to move it. Its tooltip is its folder's path. Its right-click menu adds Close Tab, Close Other Tabs and Duplicate Tab. Files dropped on a tab go into its folder; hovering a moment shows the tab first.
- **Context menus grey out** what can't run (no files on the clipboard, nothing to undo) instead of beeping. A folder's menu adds Open in New Tab, Open in Other Pane and Add or Remove from Favourites. The empty-space menu adds Undo, View, Sort By, Show or Hide Invisible Files, Reload, the Drop Stack's Copy and Move Here, Add Folder to Favourites and Get Info.
- **Path bar** (decision 13): the folder path as clickable folders, from the home folder down (outside home: from the volume or Macintosh HD). It uses the file list's font and size, as the tab names do, and grows with ⌘+. The current folder is highlighted (a light tint of the accent in the active pane, grey in the other) and accent arrows separate the folders. A click on a folder goes there and selects the folder you came from. A drop on a folder moves or copies into it (Finder's rules: move on the same volume, copy across volumes, ⌥ copies). Folders that don't fit fold into `…`, a menu. 1 view draws the whole path: no disk access, a new layout only when the path or the width changes (under 1 ms). A click on the current folder or the free space after it, ⌘O, ⌘L, ⌘G or ⌃G makes it editable with all of it selected, ready for a paste, with Tab completion and a list of folders that match (4.4). Enter goes there; a file path goes to its folder and selects the file. A pasted path can carry quotes, `file://` or shell escapes. The copy button right of the folder in the title bar copies the active pane's full path (from `/`). **The current folder's name is the last thing to be cut** (22nd December 2026): in a narrow pane or at a large zoom the free space goes first, then the Git branch's name, the item count, the Git icon, the folders above. The count's tooltip has the whole line.
- **File-type filter**: right of each pane's tabs, All, then 1 button per family: PDF, PowerPoint, Word, Excel (with CSV), Markdown, video, images. Each button shows the icon of the app that opens the family on this Mac (Word, Excel, Notee); when 2 families share an app (PDF and images in Preview), the later one takes an installed fallback (Photos), so no 2 buttons look the same. Under each icon is its word: ALL, PDF, PPT, DOC, XLS, MD, VID, IMG (roadmap item 33, 22nd December 2026; always there, no setting). A button that is off keeps its full colours, and a gap keeps the tabs' + apart from the buttons. A click shows only that family in the active tab, a 2nd click (or All) shows everything again. Folders always show. The filter stays with the tab from folder to folder, applies to every view and to expanded folders in the list, and shows in the pane's count ("PDF · 2 folders · 3 files"). New tabs and launches start with All. Also in **View** and ⇧⌘P ("Show Only PDF Files"). Hidden in a pane narrower than 420 px.
- **Pane count** (Nic, 18th October 2026): right of the path, under each pane's tabs, in the file list's font and size: the folders and files in the listing, then the free space on the folder's volume ("16 folders · 63 files · 9.7 TB free"). While a filter runs: "5 of 79". The free space loads off the main thread at each folder change and disk change. The selection stays out of it, so the path keeps its room.
- **Status bar**: the selection (name, or count) and its size.
- **Select by Pattern** (roadmap item 4, DJ, 21st December 2026): Edit > Select by Pattern… (⌃⌘A; ⌘+ is Zoom In) and the empty-space right-click open a sheet: the pattern, Wildcards or Regular expression (it starts with the last one picked, `selectPatternMode`), Case sensitive, Add to selection, and "12 of 48 match" as you type (120 ms after the last key, off the main thread). Wildcards: `*`, `?`, `[a-z]`, several with `;`, no wildcard means contains; the whole name, case and accents ignored (`SelectPattern`, FileeCore). A regular expression gets 50 ms a name and 1 s in all: a pattern that backtracks without end stops and says so. It acts on the names the list shows. Edit > Invert Selection and the empty-space right-click invert it.
- **Messages** (copied path, moved to Trash, errors): a pill at the bottom centre of the window, in large type with inverted colours (black in light mode, white in dark mode, red for errors). A copied path shows in full on a second line. It goes after 2.5 s, errors after 6 s.
- **P2 mouse polish** (DJ, 15th December 2026): the message pill offers **Undo** for 5 s after an operation that can be undone. Undo belongs to the message that reports the operation (22nd December 2026): a finished copy or move has it on its own row, a message about anything else ("Dark theme") never shows it, and it goes when a newer step or ⌘Z means it would undo something else. A failed copy or move keeps its row, text selectable, until its ✕ is clicked. Get Info stays open when another app is in front; Where and Points to are links that show the folder in Filee, and Copy Path, Show in Filee and Reveal in Finder sit at the bottom. An empty pane offers what to do: New Folder (empty), Clear Filter (no match), Show All Files (type filter), Open Privacy Settings (no access). A click on the status bar's selection opens Get Info. A right-click on Back or Forward lists the history. Settings fields for a folder, the terminal app and the fonts have Choose… buttons.
- **Copy and move progress**: a panel above the status bar, 1 row per running copy or move: item `n of m` and its name, a progress bar in the accent colour that glides from one report to the next, bytes done of total, speed, time left, and a cancel button. The finished row turns green at 100% and goes after 2 s (5 s for an error, or while it offers Undo). The bar never runs ahead of the last report, a glide takes 500 ms at the most, and a paused, failed or cancelled copy stops it at once (roadmap item 25, 22nd December 2026). The panel slides out of the status bar and back into it in 180 ms, its last row with it, and turns round half way when a new copy starts. With Motion off or Reduce motion on, all of it happens at once.
- **Look** (decision 14, changed by DJ on 15th December 2026): neutral Mac greys and the user's macOS accent colour (System Settings > Appearance, Graphite included), Lato for the interface. A new accent applies at once. Errors are red and never use the accent. The title bar is a flat neutral strip, not red. Light and dark follow macOS until you switch: ⌃⌘L, the moon or sun button at the right of the title bar, the half-circle button at the right of the status bar, or **View > Switch Light or Dark Theme** pins the other theme; **View > Use System Theme** follows macOS again. The choice is kept in `state.json`. The bar over the active pane, the selection in the active pane and the current folder in the path take the accent colour.
- **App icon** (DJ, 20th December 2026, final): Path chevrons, 3 white chevrons from faint to solid on an indigo plate that fills the whole canvas (`assets/AppIcon.svg`; `assets/AppIcon-small.svg`, simpler chevrons, for 16 to 64 px). No name and no logo on it. It ships layered (Icon Composer, `FileeMac/Resources/AppIcon.icon`, from `app_icon.py`): each chevron is a Liquid Glass layer, so macOS 26 shows it in Default, Dark (the dark variant in `assets/app-icon-variants/`), Tinted and Clear. The graphite variant is kept there too. Not to be redrawn.
- **Icons** (DJ, 20th December 2026): the interface icons are Phosphor 2.1.1 (MIT, phosphoricons.com) and 5 Filee symbols drawn on Phosphor's grid (Copy to Other, Drop stack, Size Browser, Location colours, the Filee mark), shipped as template SVGs in `Resources/Icons` (about 60 icons, 64 KB; no package). `icons.json` maps the names the code asks for (SF Symbols' names) to them; `icons.py` copies them in. Every icon goes through `Icons.symbol` (1 shared image per name and size). Regular weight, Bold at 16 points and below. Filee's own features (Copy to Other, Size Browser, the drop stack, Location colours) are duotone: a soft fill in the accent colour under the line; the sidebar's folders and drives get a soft fill in their own colour. Everything else stays plain, so the accent means "this is Filee". Settings > Look: **Icon style** (Filee's own or Apple's, `iconSet`), **Icon weight** (`iconWeight`: auto, regular, bold) and **Soft fill in icons** (`duotoneSymbols`), applied at once. About Filee credits Phosphor; the MIT licence ships in the app and in `LICENSES/`.
- **Each right-click menu holds what fits what was clicked**: New is in the empty area's menu (and the top bar), not in a file's; Group By is 1 item of the empty area's menu, not also inside its Sort By (the Sort ▾ button keeps both).
- **Right-click menu icons** (roadmap R15, DJ, 21st December 2026): every item of the right-click menus (a file, a folder, several items, the empty area, a group header, a path crumb's folder, a tab, a sidebar row, a drive) has an icon beside it, through `Icons.symbol` like every other icon (FileeCore's `MenuIcons`: by the item's command, else by its title). The choices of a list (Sort By's keys, Group By's groups, the type filter) keep only their check mark, as macOS's own menus do; Share and Open With bring their own. The menu bar stays text only (macOS 27 rule, `MenuImages`). Settings > Look > **Icons in right-click menus** (`menuIcons`, on). A new right-click item gets its icon by adding its command to `MenuIcons.commands` (and the icon to `icons.json`). QA suite `menuicons`: each menu checked item by item and drawn in light and dark.
- **Location colours** (opt-in, DJ, 20th December 2026): Settings > Look > Pane colours, or `colourTheme` in `settings.json`: `accent` (default, the look above) or `location`. In `location`, each pane takes the colour of the place it shows, so in dual pane you see which side is which before you copy: a 3 px bar over the pane (on the inactive pane too), a faint wash behind its tabs and path, its selection and its current folder in the path. The active tab is a plain tab on the tinted row. Everything else keeps the accent. A volume keeps its sidebar colour (the sidebar icon and the pane always agree), the startup disk is blue, and `locationColours` maps a folder path (`"~/Clients/Acme"`) or a volume name (`"Backup"`, or the startup disk's name) to a hex or a Finder tag colour name (red, orange, yellow, green, blue, purple, pink, teal, grey). A folder colours everything inside it, the deepest folder wins, and whole names count (`~/Clients2` is not in `~/Clients`); a bad colour is skipped. Selections are darkened until white text reads at 4.5:1. Settings > Look lists the mounted volumes and every entry, each with a colour well (click to change, Reset or Remove), and Add Folder… gives a folder the first free tag colour. **Each disk has 1 colour** (roadmap item 30, 23rd December 2026): the line over a pane, the disk's icon in the drive bar and the icon its path starts with are the same shade; the names stay, so colour is never the only sign. In a folder with its own colour the line is the folder's and the icons stay the disk's. A zip takes the colour of the disk it is on. Right-click a disk in the drive bar or the sidebar > Disk Colour: a tag colour (it turns the pane colours on), Automatic, Colour Panes by Disk (the same switch as Settings > Look > Pane colours) and Location Colours Settings…. Not done yet: colours from Finder tags.
- **Row under the pointer** (roadmap item 10, 22nd December 2026): a file row (list, columns, Size Browser) and a sidebar row take a soft neutral tint under the pointer, so you see what a click will hit: 100 ms in, out at once, no fade under Reduce motion. It stays under a still pointer while the list scrolls or reloads. A selected row and a heading take none. No setting. 1 tracking area per table (`RowHover`).
- **New arrivals glow once** (item 31, 23rd December 2026; issue #85): a file or folder that arrives by copy, move, download or another app gets a soft 2 s accent glow once, when its row or tile is first really on screen in List, Columns or Thumbnails (never in the Size Browser; search results never start one). Under Reduce Motion or with `calmMotion` off it shows still for 2 s, then vanishes at once. Reloads, sorting, scrolling, zooming and tab switches never restart it; an arrival unseen for 60 s never glows. A pane hidden by Single Pane isn't seen: its arrivals glow when it shows again. Filee's own copies and moves arrive when the job ends; external writes are found when an already-listed folder reloads, folders opened in place and deeper columns too, also while Filee copies into the same folder (renames, partial downloads and New Folder / New File / templates never glow; a partial download glows once renamed to its final name). VoiceOver adds "just arrived" for 60 s. No setting, no key. `qa.py --only arrivals`.
- **The accent is the selected row's** (roadmap items 11 and 34, 22nd December 2026): only a selected row, in the files, the sidebar or a list of results, has the solid accent. A button that is on (the top bar's views and toggles, the type filter, Names / Contents, Queue / History) is filled with a light tint of it (`Theme.accentOn`, 30% over the background, opaque) and keeps the normal text colour; off is plain. What shows where a pane is (its drive, the current folder, the type button that is on) takes the same tint in the active pane of the key window and grey elsewhere; the bar and the edge of the active pane take half the accent (35% in dark, where macOS darkens the selected row). Location colours: inside a pane, the pane's colour.
- **Pane polish** (DJ, 20th December 2026, each on by default; a switch in Settings and a `settings.json` key for all but the type filter's size): `activePaneEdge`, a 3 px edge in half the accent on the left of the active pane with 2 panes, no shadow, grey while the window isn't key; the accent selection also needs the key window. `sizeThreeDigits`, the list's Size column always in 3 significant digits (8.40, 84.0, 625; bytes below 1,000 as they are) in tabular digits, the unit in its own greyer column, so numbers and units each line up; every other place shows the same number (item 12). Type-filter buttons are 28 px wide with a hover highlight. `calmMotion`, 150 ms and no bounce: a dragged row lifts (half opacity) until the drag ends, the spring-loading ring fades in and pulses once just before the folder opens, and the row of the item being copied or moved fills with its progress (source and target). None of it runs while Reduce motion is on (System Settings > Accessibility > Display).
- **Empty folders and the divider grip** (DJ, 21st December 2026, roadmap 32 and 33; no setting): an empty folder shows a tray icon, "This folder is empty" and "Drop files here, or" over 2 buttons: New Folder, and Paste 3 Items while the clipboard holds files (Move 3 Items Here after a cut); the count follows the clipboard when Filee comes back to the front. The divider has a grip: 3 dots half way down the line between the 2 panes, under its drag strip (↔ cursor), in the accent colour under the pointer; a double-click splits the panes 50/50.
- **Design rules** (item 26, DJ, 22nd December 2026; no setting): every view takes its sizes from 1 small set, `Theme` in `Design.swift`. **Spacing** 4, 8, 12, 16, 24 (`Theme.Space`: xs between an icon and its text, s between controls, m inside a bar or card, l between groups and round a sheet, xl round a Settings page). **Text** 11 caption, 12 body, 13 control, 14 message, 16 title (`Theme.TextSize`). **Corners** 4 rows and buttons, 6 thumbnails and cards, 10 messages (`Theme.radius`). **Motion** 0 for folders and tabs, 100 ms hover, 150 ms feedback, 180 ms panels, 220 ms sheets (`Theme.animate`), easing out, never a bounce. Settings still scale them: the file list, its tabs and path follow `fontSize` and the zoom, the sidebar `sidebarFontSize`, the corners `cornerRadius`, and `calmMotion` or macOS's Reduce motion turn motion off. A text size, corner, animation time or stack spacing typed by hand fails `design_test.py`; QA suite `design` checks the labels on screen.
- **Corners**: 2 keys in `settings.json`, live. `windowCorners`: `rounded` (default, the macOS window) or `square`. `cornerRadius`: the radius of the highlights inside the window (file and sidebar selection, current folder in the path, tab, type filter buttons, key caps, progress bars, thumbnails), 0 (square) to 10, default 4; thumbnails and cards get 1.5 times it, messages 2.5 times. The sidebar draws its own selection, like the file list: the accent colour while it has the keyboard, grey when not. Square windows use a private AppKit method (`_cornerMask`, see `CLAUDE.md`), so Filee uses it only on a macOS it has been tested on (26.0 to 27.3.x today). On any other release, or if a macOS update drops the method, the windows keep the system's rounded corners, nothing else changes, and Settings greys Square with a line saying why. A change of either key, or a zoom, keeps the selections.
- **Font** (decision 10): the file list font and size live in `settings.json`. Default: SF Pro 13 pt. Folders bold, aliases and symlinks italic, extensions always shown (as in Path Finder today).
- Window frame, panes, tabs and views come back at launch.

### 3.1 Views

| Key | View       | Notes                                                                         |
| -   | -          | -                                                                             |
| ⌘3  | Thumbnails | Grid, thumbnail size 64-384 px with ⌘+ and ⌘-, per folder. A name too long for its 2 lines shows "…" in the middle and keeps its whole extension |
| ⌘4  | Columns    | Miller columns. → enters a folder, ← goes back. Each column fits its content  |
| ⌘5  | List       | Tree list: → expands a folder in place, ← collapses (decision 7). ⌥⌘→ expands all folders 1 level per press, ⌥⌘← collapses all |
| ⌘6  | Size       | Size Browser (phase 1.5, section 3.5): largest first, with a bar for each item's share of the folder |

- The view is remembered per folder. A folder with no saved view uses the default (list).
- Folders where Path Finder used icon view (image folders) open in thumbnails on first visit if more than half the items are images.

### 3.2 List columns (decision 8)

Visible by default: name, size, modified, kind. Available: date added, created, extension, items (folder entry count). A right-click on the header shows or hides a column. Dates are relative under 7 days ("today 14:05", "yesterday 09:12", "3 days ago"), else `2026-10-08 14:05`. Sizes use base 2 (as Path Finder today), shown as "KB/MB/GB". **1 style everywhere** (item 12, DJ, 22nd December 2026): the list, Get Info, the preview, search results, the clash sheet, the transfer history, the status bar and messages all word a date and a size through FileeCore's `Format`, whose `sizeStyle` follows `sizeUnitBase1000` and `sizeThreeDigits`. Get Info adds the exact date where the words leave the time out: "3 days ago (2026-10-08 14:05)". A new place that shows a date or a size calls `Format`, never its own formatter. 1 word per thing: Modified, Created, Added, Kind, Where, invisible files.

### 3.3 Auto-size (decision 9)

Every column fits its content, every time the folder loads or changes. The name column fits the longest name, up to the space left by the other columns. Nothing is stored per folder. Dragging a column edge is allowed but lasts only until the next folder.

Names get their space first (roadmap item 9, 22nd December 2026): in a narrow pane Kind gives way before the name does, down to the width of "Archive" (`ColumnFit`). Kind uses short words (Excel, Movie, Word, Image; `Format.shortKind`), and sorting by Kind follows them; the whole kind ("Office Open XML spreadsheet") is in its tooltip and in Get Info. The Size column always has room for the widest size there is, its unit included, and can't be dragged narrower. No setting.

Larger text (DJ, 23rd December 2026): above the size Filee comes with (14 pt), the name's least width grows with the text (160 pt at 14, 320 at 28; `ColumnFit.minName`), and whole columns hide to give it that room, never a cut one: Kind, then Extension, Items, Added and Created, then Modified, then Size (`ColumnFit.hidden`). In search results Where drops its middle first and never hides. A wider pane or smaller text brings them back; the columns chosen stay chosen. Up to 14 pt nothing hides: a list too wide for its pane scrolls sideways. File icons (`Theme.listIcon`) and column titles (`Theme.headingFont`) grow with the text above 14 pt.

**Text sizes** (same day): both Text size sliders in Settings are live, at every whole number; the number shows first, the text right after it, and a change slower than the mouse skips to the newest number (`slidLive`). A step touches only what is on screen (`sizeChanged`): nothing is listed, sorted, reloaded or read from the disk again. Settings shows the size drawn, zoom included; moving the slider sets `fontSize` to the number picked and ends the zoom. Past the slider's ends the number is the true one and the knob waits at its end. A size change, by slider or by ⌘+, keeps the reader's place (`ListPlace`): the selected row stays at its height if it was on screen, else the first row stays first.

### 3.4 "New today" marker (decision 50)

A file or folder added to its folder today shows a red dot before its name. "Today" starts at 00:00 local time; at midnight every pane refreshes, so the markers reset each day. Date added comes from the file system (`ATTR_CMN_ADDEDTIME`), with the creation date as fallback. Nothing is written to disk. Nic turns off the 2 Hazel red-tag rules.

### 3.4.1 Cloud status (roadmap R7, DJ, 21st December 2026)

In a cloud folder (iCloud Drive and every File Provider cloud: Dropbox, Google Drive, OneDrive, Proton Drive, Box…) a small badge after the name, and in a thumbnail's top right corner, says the item's sync state. One per row, the most urgent first: sync error (red), conflict (orange), downloading, uploading (accent), in the cloud only, shared (grey). A file on this Mac and synced shows none. The tooltip and VoiceOver say what it means.

- One code path for every provider: the public ubiquitous URL keys. Provider-only decorations (OneDrive's Shared, Finder Sync badges) can't be read by other apps and aren't shown.
- Cloud-only is free: `SF_DATALESS` from the listing's `ATTR_CMN_FLAGS`. The other states cost about 1.7 ms a file, so they're read in the background only for the rows a view draws in a folder under `~/Library/CloudStorage` or `~/Library/Mobile Documents` (`~/Dropbox` links there), never a whole folder; a download or upload on screen is read again every 1.5 s.
- **Download Now** (the contents aren't here, or are older) and **Remove Download** (a downloaded item whose changes are all in the cloud) in the right-click menu, File menu, palette and the top bar's Cloud capsule (Customize Toolbar). Each appears only when it has something to do. Remove Download is `evictUbiquitousItem`: the local copy goes, the file stays in the cloud. Never a delete; an item uploading, in conflict or failing keeps its copy.
- A cloud-only file's thumbnail is its type icon: Quick Look would download it.
- Settings > Browsing: `cloudBadges`, on. The Download and Remove Download commands are always there.

### 3.5 Size Browser (phase 1.5)

Path Finder's Size Browser, inside a pane: where the space in a folder went, without leaving the keyboard.

- ⌘6, **View > as Size Browser**, the Size Browser button with the view buttons in the command bar, View > Size Browser on a folder's empty-space right-click, or ⇧⌘P ("View as Size Browser"). A view like the others: remembered per folder, every file action works on its rows. It stays on from folder to folder (→, ↩, ←, ⌘↑, the path bar) until ⌘3, ⌘4 or ⌘5.
- Rows: the folder's folders and files, largest first. Columns: name, a bar (the item's share of the folder, in the accent colour), size, percent, items inside. Sizes are logical bytes, in the list's unit (`sizeUnitBase1000`).
- The walk runs in the background (`SizeTree` in FileeCore, reading each folder with `DirectoryLister.FolderReader`, the same `getattrlistbulk` reader as the folder totals; no symlinks followed, package contents counted). Rows fill in largest first while it runs, with totals "so far" every 0.25 s in a line above the rows ("Sizing… 3.4 GB in 12,345 files so far"), then the folder's total, files and folders. Esc (with no filter typed) stops it and keeps the totals so far; leaving the view cancels it.
- 1 walk gives every folder under the root: ↩ or → enters a folder at once, ← or ⌘↑ goes back up without a new walk. Going above the folder the walk started from starts a new one.
- The tree keeps folders only (about 100 bytes each), never files: a folder's own files come from its listing. It belongs to the pane's Size view and goes with it (another view, another tab in another view, the pane closed).
- A change on disk under the root (FSEvents, 1 tree subscription on the root) reads the changed folders again after 1 s of quiet and updates their parents: a changed folder's own files are read again, its sub-folders that are still there keep their sums, new ones are walked, gone ones drop out. No new walk of the root. Changes during the walk wait for its end. FSEvents dropping events ("must scan sub-dirs") walks the root again.
- Unreadable folders (no permission) are counted and shown in that line.
- Privacy folders (`PrivacyFolders` in FileeCore): a walk skips the folders macOS guards with a prompt or Full Disk Access when they sit under its root: Desktop, Documents, Downloads, iCloud Drive, `~/Library/CloudStorage`, Mail, Messages, Safari, Calendars, Contacts and the like, and every other app's folder in `~/Library/Containers` and `~/Library/Group Containers` (Filee's own is walked). So sizing `~` never asks. A skipped folder shows "--" and the line says "2 folders skipped (open one to size it)". Opening one (→, ↩, double-click) starts a walk there: the prompt, if any, then comes from a folder Nic chose. A walk that starts inside one reads it.
- Settings > Tools and keys (and `settings.json`): "Skip private folders" (`sizeSkipPrivateFolders`, on) and "Also skip" (`sizeSkipFolders`, more folders left out the same way, `~` allowed). A change on disk is read after 1 second of quiet. A change to either setting walks the view's root again.
- Budgets: the main thread never walks. The QA suite `sizes` checks ⌘6, the order (largest first), → and ← without a new walk, and ⌘5 back to the list. The suite also checks that a file landing from outside updates the order without a new walk, a skipped folder and opening it. The worst suite walks the 50,000-file folder (1 s budget, scaled in CI) and the worst-case names (the locked folder counts as unreadable, the symlink loops aren't followed); its memory check after the 50,000-file folder runs once the view and its tree are gone.

### 3.6 Folder access (DJ, 21st December 2026)

Filee asks for single folders, never for Full Disk Access. It isn't sandboxed, so outside the protected places it reads what the user can.

- macOS asks once per protected folder (Desktop, Documents, Downloads, iCloud Drive, other apps' data, a removable or network volume) the first time a pane opens it, with Filee's usage text (`NS…UsageDescription` in `project.yml`). The Size Browser skips them when they sit under its root (3.5), so the prompt comes from a folder Nic opened.
- After a refusal (EPERM from the listing: `FolderAccess.Refusal.privacy`) the pane says so calmly instead of an error: "Filee can't see this folder yet", "macOS keeps it private until you allow it. Nothing is broken.", with 2 buttons. **Grant Access…** (the default) opens an open panel inside the protected folder that holds the one shown (`FolderAccess.grantTarget`: ~/Desktop for ~/Desktop/a/b, an app's folder in ~/Library/Containers, a volume in /Volumes), so its Grant Access button is 1 click. A folder picked there is the user's own choice, which macOS honours; Filee keeps it as a security-scoped bookmark in `state.json` (`folderGrants`, path to bookmark) and opens it again at every launch before any pane lists. **Open Privacy Settings** opens System Settings > Privacy & Security > Files & Folders (`Privacy_FilesAndFolders`). macOS 27.3 removed the old Full Disk Access link (`Privacy_AllFiles`): Filee never uses it.
- A folder's own permissions (EACCES) still say "You don't have permission…" and point to Get Info: no Grant button, since macOS isn't the one refusing.
- Settings > General lists the kept folders: + adds one ahead of time (an open panel), − forgets one (macOS's own Files & Folders switch stays as it is), Open Privacy Settings. A grant lists again every pane macOS had refused.
- QA (`access` suite): the op `folderAccess` lists a fixture folder as refused (QA can't answer a real prompt), grants and revokes folders without a panel, and the suite checks the message, both buttons, the link, state.json and the Settings pane, in light and dark.

### 3.7 Workspaces (roadmap item 7, 21st December 2026)

A workspace is a saved pane setup: both panes' tabs, each with its own view (List, Columns, Thumbnails, Size Browser) and sort, and the window's layout: single or dual pane, the divider's place, the sidebar (shown, width) and the preview. It owns that state: opening it puts every tab back as saved, whatever each folder's own memory (`folders`) says since. A tab sorted again, or moved to another folder, follows the folder's memory from then on. The window's frame stays where it is.

- **Mouse paths**: **Window > Workspaces** (Save Workspace…, Update “current”, each workspace with the current one checked, Manage Workspaces…), the sidebar's **Workspaces** section under Favourites (a click opens one; its + saves the window; right-click: Open Workspace, Update with This Window, Rename…, Delete Workspace, Manage Workspaces…), **Settings > Window** (a table: + saves the front window under its folder's name, a click on a name renames it, ↑ ↓ order, − deletes; Open Selected Workspace) and the palette (Save Workspace…, Update Workspace, Manage Workspaces…, Open Workspace “name”). No keys.
- Save Workspace… asks for a name in a sheet, suggested from the active pane's folder ("Clients", "Clients 2" when taken). A name that exists (case and accents ignored) is saved over, in its place. 30 at most. Names are 1 line, 60 characters. Delete has no question: the message offers Undo, which puts it back in its place.
- **Folders that aren't there keep their tabs.** A folder that was moved, renamed or deleted: 3 lines, "Folder moved or unavailable", the path on its own line, and "The tab keeps its place: Try Again shows the folder if it comes back.", with **Try Again** and **Open “nearest folder”**. A folder on a disk that isn't connected (`/Volumes/<disk>` gone): "Disk not connected", the path, and "Connect “Archive”, then click Try Again. The tab keeps its place.", with Try Again and Close Tab (Open “Home” for a pane's only tab). A folder macOS refuses shows 3.6's Grant Access… message. Opening a workspace says how many of its folders aren't there. `MissingFolder` (FileeCore) writes these words; any tab whose folder disappears shows them. The path is cut in the middle when it's long (the tooltip has it whole), the rest wraps, and the buttons sit under it. A folder that is gone, refused or unreadable has no count: the path row and the status bar say **Unavailable**, never "0 items". In the path row it steps aside when it would cut the folder's own name.
- `state.json`: `workspaces` (the list, in order; a tab's `view`, `sort`, `ascending` appear only there) and `currentWorkspace`. 1 workspace that doesn't decode is dropped, not the file. `settings.json` `sidebarWorkspaces` (on) shows the sidebar section; Window > Workspaces stays either way.
- QA (`workspaces` suite): saves and opens through the menu, the sidebar and Settings, renames, deletes with Undo, reorders and renames in the table, a gone folder (removed, then made again for Try Again), a disk that isn't connected (a workspace in state.json from the start), a refused folder, the sidebar switch, and memory after repeated opens, with light and dark shots.

### 3.8 Compare Panes (DJ, 21st December 2026, roadmap item 8)

The 2 panes' folders side by side, by name, presence, size and date. Metadata only: nothing is read inside a file, nothing is copied or synced.

- **Turned on** from the top bar's Compare button (Panes capsule), View > Compare Panes, the palette, or the empty-space right-click menu's Compare submenu. It turns on Dual Pane if needed. Off again from the same places, the compare bar's ✕, Single Pane, or Settings.
- **Marks.** After each name (list and columns), in a thumbnail's top left corner: ⊕ green, only in this pane; ↑ orange, newer than the other pane's copy; ↓ grey, older; ≠ red, the same date but not the same size, or a folder against a file. A file with matching details (name, size, date) fades a little: its contents aren't read, so Filee never calls it "the same". ⓘ grey, a folder or package both panes have: "In both panes. Folder contents not compared". The tooltip and VoiceOver say what differs ("Newer than the other pane's copy, and bigger").
- **Rules** (FileeCore `PaneCompare`): names match after Unicode normalisation (NFD and NFC are 1 name) and, by default, without case, as on APFS. Folders and packages are compared by name only (their dates change with every file inside). Dates more than 2 s apart are newer or older (FAT and SMB round times); a date of 0 is unknown and never newer. Invisible files only while they're shown. The whole listing counts, whatever the filter or the type buttons show.
- **The compare bar**, under each pane's path: what differs ("1 only here · 1 newer · 2 differ", or "No differences"), and on a second line what doesn't ("2 with matching details · 1 folder, contents not compared"), **Select Differences** (only here, newer, older, different), **Differences Only** (both panes hide the files with matching details and the folders both have; also View > Show Differences Only), and ✕. A pane where everything is hidden says "No differences here. Folder contents aren't compared.", with Show All. Starting it says "Different items: 4 here, 4 there" (here: the active pane), never 1 total of both panes.
- **It follows the panes**: another folder, a change on disk, a setting: compared again each time (50,000 items in well under a second). The same folder in both panes, a search, or a folder that can't be read: the bar says why and nothing is marked.
- **The difference map**: ticks beside the divider show every represented difference at `(row + 0.5) / row count` of its pane's file-list height, without moving as it scrolls. Group headers and expanded children count as rows; children have no marks. A folded group's differences sit on its header. The Size Browser uses its size order; Columns uses the compared folder's column; Thumbnails uses collection order. Filters narrow the map, while the compare bar still counts the whole folder.
- **Ticks**: 3 pt high, left x=7…13 and right x=18…24 in the 29 pt Spine; older is half length as well as grey. While ticks show, the left pane's scroll bars move 7 pt in, clear of them. They start below the column headings. Hover grows to 5 pt. Ticks closer than a 1 pt gap merge at the first position, keeping their count, first and last names, and strongest mark (different, newer, only here, older). Tiny heights clip the tick to fit. A tooltip names the item and its difference, or “12 differences, from “a.txt” to “k.txt””. The map is one VoiceOver group naming each side's difference count.
- **Jump**: a click selects its first item, opens its folded group if needed, selects its actual paired name in the other pane, and centres either off-screen item without animation; an item already in view stays still. A filtered-out twin does not move that pane. Only here keeps the other selection and scrolls to the twin of the nearest preceding represented item, else the nearest following one, else nowhere. The keyboard stays in the active files. The actual compare pairs survive case and Unicode spelling differences.
- **Next Difference / Previous Difference** (⌥⌘] / ⌥⌘[): View beside Select Differences, the empty-space Compare submenu, the palette and Keyboard Shortcuts. They jump from the active pane's selected row, wrapping at the ends; without a selection, next starts at the first difference and previous at the last. Greyed when that pane shows no difference. A tick press moving over 3 pt hands the drag to the divider, including its release. A double-click on a tick is only the jump: equal halves stays on the free middle of the line.
- **Refresh**: compare marks, sorting, filtering, groups and their folds, expanded folders, views, tabs, size-walk updates, layout and theme changes update the map. Changes in one turn coalesce; scrolling never rebuilds it and divider dragging reuses cached row positions. Compare off, an unreadable/search/same folder pair, one pane or no represented differences removes the map. QA (`ticks`) checks drawn hit targets, both-pane jumps in 400-file folders, row changes, divider forwarding, merging, commands, every view and a timed 10,000-file refresh, with Light and Dark pictures.
- Settings > Tools and keys: `compareDates`, `compareIgnoreCase` (both on), `compareDifferencesOnly` (off: the start state of the checkbox). Sizes always count.
- QA (`compare` suite): folders CL and CR with every case; the marks as each row draws them, the counts, Select Differences, Differences Only, a change on disk, each setting, another folder, thumbnails and columns, every mouse route, in light and dark.

### 3.9 Git status (item 58, 22nd December 2026)

Inside a Git repository: which branch, and which files changed. Read only.

- **The branch**, between the path and the item count: an icon and the name in a thin outline (a long name is cut in its middle; the icon alone where the pane is narrow). A commit without a branch shows its first 7 letters. The tooltip says "4 changed · 2 new" and what there is to push or pull. A click opens a menu: the same words, **Copy Branch Name**, **Go to** the repository's top folder.
- **Tags** after the name (list and columns), in a thumbnail's bottom right corner: M changed, A added, R renamed, U new, ! a merge conflict, and a dot on a folder that holds changes. A letter as well as a colour; the tooltip and VoiceOver say it in words. Ignored files have none, in a new folder either.
- **Fast**: the branch is read from `.git/HEAD`, so it shows at once. `git status` runs in the background, 1 at a time, again after a change in the repository or its branches (FSEvents; a push may change only those), and never more often than 5 times its own length apart. A listing never waits for it. On a network share and in a cloud folder only the branch shows: a status there is slow and could download files. The home folder and `/` never count as repositories.
- **Safe** (FileeCore `GitRunner`): a repository can name commands that git runs during a status (a file system monitor, filters). Filee switches them all off, lets git start no other program, takes no lock, allows no network, and doesn't run git when it can't switch one off. It never runs the `/usr/bin/git` stub, which opens an install window on a Mac without developer tools: no git, no tags, the branch still shows.
- Settings > Browsing > **Git status** (`gitStatus`, on).
- Code adapted from Strata Files (MIT, © 2026 Cristian Pufu): `LICENSES/Strata-MIT.txt`, in the app and in About Filee.
- QA (`pathbar` suite): a repository with each kind of change, the 3 views, a file made later, the menu, the setting, in light and dark. Unit tests run git on repositories whose own commands must never run.

### 3.10 Slow folders and network drives (roadmap items 21 and 22, 22nd December 2026)

A folder that answers slowly never holds the window. Its listing runs in the background and hands over files in batches (`DirectoryLister.list(_:onBatch:)`); the main thread waits for it 0.3 s at most, 0.05 s on a network drive (`SlowFolder.hold`), so a local folder still opens whole, in 1 step.

- **Placeholder rows.** After 0.3 s the files that have arrived show, and soft grey bars stand for the rest, in the list, the columns and the thumbnails. A local folder that lists in less never shows them. The bars are never files: no selection, no menu, no drag, not in any count. The path row says "Loading… 1,240 so far" and never "Empty folder". New files are added every 0.25 s, less often as the folder gets longer (`SlowFolder.pause`). A selection or a scroll made meanwhile stays; if there is none, the first file is selected at the end. Leaving the folder stops its listing. No setting.
- **Folders opened inside a view** (a row opened in place in the list, a deeper column; 23rd December 2026) list the same way (`SubfolderLoad`): in the background, held for no longer, with 1 grey row in the list or 3 in the column until the files come, all at once. While 1 is late, the next wait 0.02 s.
- **Previews off on network drives.** A thumbnail or a preview reads the whole file, which is slow over SMB, AFP, NFS or WebDAV. There, thumbnails are type icons, an image folder doesn't open in thumbnails on its own, and the side preview shows the type icon, "Previews are off on network drives" and **Show Preview**, which shows that 1 file (remembered until Filee quits). The details that need the file open (dimensions, duration) wait for it too. Quick Look (Space) is a request for 1 file, so it always works. Settings > Browsing > **Previews on network drives** (`networkPreviews`, off) turns them all on.
- Which folders: `NetworkVolumes` reads the mount table (`getfsstat`, never a disk) and takes the volume that isn't `MNT_LOCAL`; a link to one counts. Cloud folders aren't network drives (3.4.1 covers them).
- QA (`slow` suite): the op `slowFolder` lists a fixture folder in delayed batches and counts it as on a network drive. Grey rows in every view, leaving mid-way, a selection kept, a 10,000-file local folder without any, Show Preview, the setting, in light and dark.

### 3.11 Accessibility (issue #77, 22nd December 2026)

No setting: it is how Filee works.

- Every control and picture that means something has a name for VoiceOver. Decorative icons are left out. Drawn buttons (the drive bar, the path) are elements with a press (`DrawnControls`).
- A row reads as name, kind, size and date, then what it shows only as a picture: a compare mark, a cloud badge, a Git tag, new today, cut (`RowText`, `RowWords`). A thumbnail reads the same. A folder nobody measured says no size.
- A click on a button leaves the keyboard in the files. The keyboard itself reaches every button (⌃F5 for the top bar, then Tab), with macOS's focus ring; Esc goes back to the files.
- Text has a contrast of 4.5:1 or more (WCAG AA) in Light and Dark, in the other pane (`Theme.otherPane`), on a selection and in faded rows (`Theme.fade`). An accent colour too light for white text is darkened under it. The palette's chosen result is white on the accent, as a selected file is. What macOS dims by itself (the sidebar while the window is inactive) is macOS's own. So are the colours of the top bar's search field, which the check doesn't measure.
- Nothing is said by colour alone: each compare mark and cloud badge has its own symbol, and a failed copy has an icon and its reason.
- `qa.py --only a11y` checks all of this in every view, sheet and Settings pane, light and dark (`AccessibilityAudit`); the Keyboard Shortcuts and Find Duplicates windows are checked the same way in `--only shortcuts` and `--only duplicates`. It reads the same tree VoiceOver does, but can't hear VoiceOver speak.

---

## 4. Keyboard

### 4.1 Rules

- The keymap sees every key before the views and menus (as in Notee).
- **Filter with the mouse** (DJ, 15th December 2026): the command bar's Filter button opens the active pane's filter bar, empty with a caret, so the next letter filters; a ✕ in the bar clears it, as Esc does. The button shows on while a filter is on, and a click on it then clears it. (Not in the path row: the path keeps its room.)
- **Cut files** fade (to 70%) in every view until they're pasted, and the status bar shows "✂︎ n items cut · Paste moves them" with a ✕ that cancels the cut. Copying something else ends the cut. The command bar's tooltips name where a paste or a Copy to Other goes (in Columns view, the folder in focus).
- **Type ▾** in the command bar lists the file-type families by name, checked, at any pane width; its label shows the family while one is on, in the accent colour.
- **Rename in place in every view**: ⌘R or a second, slow click on a selected name (list) edits the name where it is. Columns and thumbnails lay a field over the name; ↩ renames, Esc keeps the old name.
- **History**: Back and Forward return to the selection the folder had. Mouse buttons 4 and 5 and a swipe go back and forward in the pane under the mouse.
- **Typing filters** (decision 17): a letter or digit starts a fuzzy filter on the current folder. Esc clears it. ↑↓ move in the filtered list. Enter opens. A bar at the top of the list shows the typed text in large bold type with a blinking accent caret, the match count and the keys (Esc, ⌫). Spaces show as `·`.
- Copy (⌘D) and Paste (⌘F) come from Nic's global App Shortcuts, which act on the **Edit > Copy** and **Edit > Paste** menu items. Filee keeps those 2 menu titles and binds nothing else to ⌘D or ⌘F. Hammerspoon's `editKeysTap` presses the same menu items.
- `~/.filee/keybindings.json` applies on top of the defaults, in VS Code's format. `"-command"` removes a default key.
- **Keyboard Shortcuts** (⌘/, Help and Filee menus, Settings > Tools and keys, item 40): every command and its keys, searchable by name or key. Click a key, press another one; right-click a row to add, remove or reset. A key another command has is asked about first. It writes `keybindings.json` and keeps its comments and hand-written entries; the last change can be undone. Refused: ⌘D, ⌘F, the Edit menu's own keys, macOS's own, ⌘J (it starts the jumps) and plain letters. Jumps and custom actions' keys show there, but change in their own files. Menus and tooltips show a changed key at once, and a key a custom action has is greyed. While the window or one of its sheets has the keyboard, the menu bar runs only commands about the app itself, never one on the files behind it; Edit > Undo undoes the last shortcut change.
- Folder jumps use the ⌘J prefix: `⌘J K`, `⌘J A`. A plain `g` prefix can't work, because letters start the filter.

### 4.2 Default keymap

Path Finder keys are kept wherever Nic set one (decision 15).

| Key        | Command                                | Key        | Command                               |
| -          | -                                      | -          | -                                     |
| ↩          | Open (folder: enter, file: default app) | ⌘↑ / ⌘↓    | Enclosing folder / last item          |
| ⌘[ / ⌘]    | Back / forward                         | Tab        | Switch active pane                    |
| ⌘O / ⌘L    | Go to a path (also ⌘G, ⌃G)             | ⇧⌘P        | Command palette                       |
| ⌘H         | Home                                   | ⌥⌘D        | Downloads                             |
| ⌘J D / ⌘J H | Jumps: Downloads / Home (`jumps`)     |            |                                       |
| ⌘1 / ⌘2    | Single pane / dual pane                | ⌘3 ⌘4 ⌘5 ⌘6 | Thumbnails / columns / list / size  |
| ⌘T / ⌘W    | New tab / close tab                    | ⇧⌘] / ⇧⌘[  | Next / previous tab                   |
| ⌘D / ⌘X / ⌘F | Copy / cut / paste (menu)            | ⇧⌘D        | Copy path                             |
| F5 / F6    | Copy / move to the other pane          | ⌘R         | Rename (1 item) / batch rename (more) |
| ⇧⌘N        | New folder, next to the selected item  | ⌥⌘N        | New text file                         |
| ⌘⌫         | Move to Trash                          | ⇧⌘⌫        | Empty Trash (confirm)                 |
| ⌥⌘⌫        | Delete immediately (confirm, Cancel default) | ⌘K    | Connect to Server (as in Finder)      |
| ⌘Z / ⇧⌘Z   | Undo / redo                            | ⌘E         | Eject volume                          |
| ⌘/         | Keyboard Shortcuts (change any key)    |            |                                       |
| Space      | Quick Look                             | ⌘I         | Get Info (⌃⌘I also works)             |
| ⇧⌘I        | Show invisible files                   | ⇧⌘R        | Reload                                |
| ⌥⌘F / ⇧⌥⌘F | Keyboard to Favourites / Volumes       | ⌥⌘R        | Reveal in Finder                      |
| ⌃⌘T        | Open terminal here                     | ⌃⌘D        | Add selection to drop stack           |
| ⌃⌘S        | Calculate folder sizes                 | ⌃⌘C        | Compress to zip                       |
| ⌘A         | Select all                             | ⌘,         | Settings                              |
| ⌥⌘↑       | Enclosing folder in the other pane     | ⌃⌘A        | Select by pattern (`*.pdf`, or a regex) |
| ⌘+ / ⌘-    | Zoom files, tab names, type icons      | ⌘0         | Default size (`fontSize`, 14 pt)      |
| ⌃⌥⌘F       | Bring Filee to the front (global)      | ⌃⌘L        | Switch light or dark theme            |
| F1         | Toggle single or dual pane (Fn+= on the Kinesis, as in Path Finder) | ⇧⌘F | Add or remove the selection's folder in Favourites |
| ⌥⌘→ / ⌥⌘←  | Expand all / collapse all (tree list)  |            |                                       |

Vim keys (`hjkl`) are off and available as a setting (decision 19).

### 4.3 Command palette

⇧⌘P opens 1 box over the window. It matches, fuzzy, in this order: commands (with their key), custom actions, favourites and jumps, recent folders, items in the current folder. Enter runs the top hit. Esc (from the field or the list), ⇧⌘P, ⌘W, ⌘. or a click outside the palette closes it: the palette never stays open without the keyboard. Its height fits its results, up to 12 rows, then the list scrolls; with no result only the field shows. The field stays where it is while the list grows and shrinks. **Copy** copies the selection, as ⌘C does (item 14, 22nd December 2026).

### 4.4 Folder suggestions in the path field (item 17, 22nd December 2026)

From the first letter typed or pasted into the path field, a list under it offers folders, as Windows Explorer's address bar does.

- **Recent folders first** (up to 5, with a clock), then the folders in the typed path whose names start with the last part, then those that hold it. A plain word looks among the recent folders and the folders here. Invisible folders only after a `.`. Case and accents don't matter.
- **Mouse**: a click goes there. **Keyboard**: ↓ ↑ choose, ↩ goes to the chosen folder, ⇥ fills it in and lists what's inside, Esc closes the list and a second Esc ends the edit. Nothing is chosen until you choose, so ↩ and ⇥ alone do what they always did: go to the typed path (or search for the words), and complete it.
- Folders are read off the main thread, each once per edit. The list floats over the files, up to 10 rows, then scrolls. No setting: it's how the field works.
- Filee's own list, not macOS's text suggestions, so that QA can type, choose and click in the background.

---

## 5. File operations

### 5.1 Rules

- Every operation runs off the main thread. Undo, Redo, New Folder with Selection and New from a template are done at once when they only rename on 1 disk; between 2 disks they are jobs of the transfer queue (5.7), with progress, Pause and Cancel, and no line in History. A cancelled Undo keeps what is left for the next ⌘Z. A second Undo waits for the first. The status bar shows progress; Esc on the status bar or the palette command "Cancel operation" stops it between files.
- Copy uses `copyfile` with `COPYFILE_CLONE`: an instant clone on the same APFS volume, a real copy elsewhere, progress in bytes.
- A move on the same volume is a rename. A move across volumes is a copy, then a delete of the source only when the copy succeeded.
- Name conflicts: the clash sheet (5.8) asks Skip, Keep Both ("name 2.ext"), Keep Newer or Replace (2 folders: Merge), with "Do this for the other N clashes".
- No copy verification in phase 1 (decision 23: parked).
- Trash only (decision 27). No permanent delete, with 1 exception (Nic, 17th October 2026): a volume without a Trash (a network share, for example) can't take the item, so Filee asks "Delete immediately?" like Finder and deletes it for good only after **Delete**. ⇧⌘⌫ empties the Trash after a confirmation.
- **Delete Immediately** (DJ, 20th December 2026): File > Delete Immediately… (⌥⌘⌫) and the right-click menu delete the selection for good, without the Trash. Filee always asks first ("Delete 3 items immediately? They skip the Trash. You can't undo this."), and **Cancel** is the default button, so Return keeps the files. It refuses the startup disk, the home folder (or a folder holding it) and a volume's root before asking; a link goes, not what it points to. The deletes run off the main thread; deleted items leave the drop stack. There is no undo. Move to Trash stays the normal path. Settings > Files and menus turns it off (`deleteImmediately`; in the right-click menu a separator keeps it apart from Move to Trash): the menu items go and ⌥⌘⌫ says where to turn it on.
- Undo (decision 24): rename, move, trash (put back), new folder and copy (the copy goes to the Trash). ⌘Z and ⇧⌘Z, Edit > Undo and Redo, the command bar and the empty-space menu, 50 steps, for the session. An Undo or Redo that can't finish (a name is taken again) puts back what it can and stays the next step, so ⌘Z again retries the rest and never reaches an older step; only what can never work (the item is gone, the disk has no Trash) is dropped (23rd December 2026).
- **New Folder with Selection**: Undo never puts the folder in the Trash while it holds the only copy of a file (an original that could be removed only in part). A folder and a file inside it both selected go as 1; the same name from 2 folders gets a number; an item that can't move stays, with a message, and the rest is still 1 Undo step.
- Copy and paste: ⌘D puts the selected files on the pasteboard (with their paths as text, for other apps). ⌘F pastes files into the active folder. ⌘X marks them, then ⌘F moves them.
- ⌥⌘↑ shows the enclosing folder in the other pane, with the active pane's folder selected. The active pane keeps the keyboard. With 1 pane shown, it opens the second pane.
- F5 and F6 copy or move the selection to the other pane's folder. With 1 pane shown, they ask for a folder in the palette. The right-click and Edit menus name that folder (`TransferTitle`): "Copy to Lisbon Offsite", "Move to Lisbon Offsite" (over 40 characters, cut in the middle; the tooltip has the path), and "Copy to Folder…" with 1 pane.
- Drag and drop: between panes, to and from other apps, to the drop stack. ⌥ forces copy, ⌘ forces move.
- Sidebar rows take drops (DJ, 15th December 2026): files dropped on a favourite, a volume or a recent folder are copied or moved into it, with the same rules. Dropped between favourites or on the Favourites title, a folder is pinned; on the Drop Stack, files are stacked.
- A folder a drag hovers gets an accent ring (thumbnails: the tile), filled for a moment just before it springs open. Thumbnails show no insertion bar between tiles.

### 5.2 Batch rename (decisions 25, 45, 46)

⌘R with more than 1 item selected opens the rename sheet. The preview shows old and new names live; a conflict shows in red and blocks the rename.

| Mode            | Effect                                                                                       |
| -               | -                                                                                            |
| Sequence        | 1 base name for all: `261008-world-summit-ai` gives `261008-world-summit-ai_01.jpg`, `_02` ... |
| Find and replace | Plain text or regex, case sensitive or not                                                   |
| Prefix date     | Insert `YYMMDD-` from the capture date                                                       |
| Prefix today    | Insert `YYMMDD-` from today's date                                                           |
| Slugify         | Lower case, accents removed, spaces and `_` to `-`                                           |
| Case            | lower, UPPER, Title                                                                          |

Sequence rules:

- Numbers follow the pane's current sort order and start at `_01`.
- The width follows the count: 2 digits up to 99 files, 3 up to 999, and so on.
- Extensions stay as they are.
- 1 selected file gets no number.
- `YYMMDD` in the base name is replaced with each file's capture date: EXIF `DateTimeOriginal` for photos, else the creation date. A typed date stays as typed.

**Add Today's Date (YYMMDD-)** (context menu, **File** menu, palette, no default key) renames the selection at once, without the sheet: `notes.md` becomes `261110-notes.md`. A name that already starts with 6 digits and `-`, `_` or a space keeps its date. A conflict opens the sheet in the "Prefix today" mode to show it.

**Slugify Names** (same places, no default key) works the same way with the Slugify rules: `Café Menu_Final.PDF` becomes `cafe-menu-final.PDF`. The extension keeps its case. A name that is a slug already stays as it is.

Renames run in 2 steps through temporary names, so swaps (`a`→`b`, `b`→`a`) work. 1 undo step reverts the whole batch. A rename never replaces another item: a broken link counts as taken, and so does the same name in another case on a case-sensitive disk.

### 5.3 Archives (decision 26)

Zip only, through `ditto`. ⌃⌘C compresses the selection to `<name>.zip` (1 item) or `Archive.zip` (several), next to the items. Extract Here unpacks into a folder named after the zip, lifting a single matching folder as before.

Opening a zip (Return, double-click) browses it in the current tab as a read-only folder, with its original structure. Open as Folder is also in the right-click menu and palette. The Settings switch “Open zips in Filee” (`openZipsInFilee`, on by default) controls normal opening; off, the default app opens the zip. Open as Folder still works. Several selected zips open in separate new tabs.

An archive bar above the files shows “photos.zip · Read-only” and Extract All. Up from its top returns to the real folder with the zip selected; history, crumbs and typed paths cross the same boundary. Display paths read `/Downloads/photos.zip/2025`, including nested zips. Saved tabs and workspaces return to the outer zip's real folder; temporary paths never enter saved folders, favourites, drop stack or transfer logs. The live agent state keeps the actual active path and adds `archive` with the outer zip's path.

Each zip is unpacked once per path it's opened by (a zip in a linked folder keeps that folder's path), size, nanosecond modification date and inode into a private session under `NSTemporaryDirectory()/filee-archives`. Simultaneous opens share the result; a changed zip gets a new snapshot. Opening runs in the background with Cancel, and redirected or closed tabs reject late results. More than 1 GB declared asks first, offering Open, Extract All and Cancel. Filee removes its session at quit and clears abandoned sessions at launch, respecting the locks held by other running copies.

Browsing permits views, previews, selection, navigation, copy, sharing, compare and extraction. Commands use a default-deny allowlist, and every mutation in OperationCenter checks all touched paths, resolving links. Files dragged or moved out are copied; mixed archive and real-file moves are refused. Drops into an archive and editing permissions, tags, comments or names are refused. A link that resolves outside its archive is shown as a link and can be copied as a link, but is never followed for navigation, opening or preview.

External apps (double-click, Open With, Quick Look's Open button) receive a separate copy with no write permission, retaining quarantine. A drag gives the browsed file itself, so a copy dropped in Finder isn't locked. Apps, document packages and folders must be extracted first; Space on one says so. A link that leaves the zip is followed nowhere: not in a new tab, the other pane, a list's ▸ or the path field's suggestions. Extract All, including Extract Here within an archive, extracts the outermost real zip next to itself through the normal operation and Undo.

When `ditto` fails, Filee tries `/usr/bin/unzip` through a link with a plain name: unzip reads `[`, `*` and `?` in an archive's name as wildcards (`report[1].zip` would open `report1.zip`). Filee does this itself because Archive Utility refuses some valid zips, such as a .pptx renamed to .zip. Browsing and extracting share the same validation, password handling, size watchdog, exact size check and removal of `__MACOSX`. Cancellation is separate from a zip-bomb refusal. The source zip's exact `com.apple.quarantine` value replaces archive metadata on every extracted file and folder without following links, including files with no write permission. Failure to preserve it removes the whole extraction. Browsing grants owner read/write access to files and read/write/search access to folders for copying and cleanup.

Before any tool runs, `ZipCheck` reads the zip's central directory (Zip64 and self-extractor stubs included) and refuses, with a message that says why and nothing written:

- a path that leaves the new folder: `..`, a leading `/` or `\`, a NUL byte (backslashes count as separators);
- an entry under a symbolic link from the same zip, or with the link's own name, compared without case or Unicode normalization as APFS does: it would be written wherever the link points. A link alone is kept as a link;
- 2 entries that share compressed data (non-recursive zip bombs), an entry whose local header isn't where the directory says;
- more declared content than the volume's free space, more than 1,000,000 entries;
- a zip that writes more than it declares (10%, at least 256 MB, of slack): the tool is stopped while it runs (free space, 20 times a second) and the folder's size is checked once it's done. The folder is removed.

A zip with a password (an encrypted entry) goes to Archive Utility, by its bundle id, which asks for the password: Filee can't. These checks have no setting.

### 5.4 Custom actions (decisions 28, 47, 48)

`~/.filee/actions.json` lists actions. Each one shows in the palette and the context menu, and can have a key. Edit them in **Settings > Files and menus > Your own actions** (also **Filee > Custom Actions…**, the command palette, the right-click menu when an action fits, and **Edit Action…** on action rows in Keyboard Shortcuts): a sheet edits name, command (with Choose… and placeholder Insert ▾), file types, run mode, shell, refresh and key, with a live check, fixes and command preview. It writes `actions.json` as text, keeping comments, unknown members and other actions intact, refuses to overwrite a file with a mistake, and supports Undo. `actions.json` can still be edited by hand. Settings stays open while that sheet is, so an action half made is never lost with the window; the last change can still be undone after Settings is closed and opened again.

```json
{
  "name": "Optimise image (1920 px)",
  "command": ["~/scripts/venv/bin/python", "~/scripts/resize_image.py", "{path}"],
  "extensions": ["jpg", "jpeg", "png", "heic", "webp"],
  "mode": "background",
  "each": true,
  "key": null
}
```

- `{path}` is 1 selected path, `{paths}` all of them, `{dir}` the current folder, `{name}` and `{stem}` the name parts.
- `each: true` runs the command once per file, 2 at a time.
- Filee also puts the selected paths on the clipboard before it runs an action, 1 per line, because Nic's older scripts read the clipboard.
- `mode: background` runs without a window, shows ✅ or ❌ in the status bar, writes the output to `~/.filee/logs/actions.log` and refreshes the folder. `mode: terminal` opens the command in Ghostty, for scripts that ask questions.
- The command runs directly, never through a shell, unless the action says `"shell": true`.
- Filee never runs an action on its own. Every run starts from a key, the palette or a menu.

Default actions at first launch, as examples: open in TextEdit, compare 2 files (`opendiff`), SHA-256 checksum, make executable. Nic's own actions (uploads, transcription, image scripts, recorder import) live in his `~/.filee/actions.json`.

### 5.5 Other file features

- Preview details (item 16, DJ, 22nd December 2026; no setting): under the side preview, the name, then a label and a value a row, the values at 1 edge: kind, size, dimensions (images), created, modified, where. **Technical details** below them opens and folds with a click (or Show or Hide Technical Details in the Preview, in the command palette): type ID, permissions, exact dates, inode. Folded at first; open or folded is kept in `state.json` (`previewTechnical`). Values can be selected and copied. The area scrolls past 45% of the preview's height.
  - **Changing them** (item 18, DJ, 22nd December 2026; no setting): with 1 file or folder selected, 4 rows can be changed, each with Undo (⌘Z, Edit > Undo, the message's Undo). Values that open a menu are in the accent colour with a ▾. **Opens with**: the apps that open the file, the default checked, and Other…; picking one makes it the default for every file of that type, as Finder's Change All does. **Tags**: Finder's 7 tags with their colours, the file's own others, New Tag…, Remove All Tags. **Comment**: click and type; ↩ saves, ⌥↩ starts a new line, Esc cancels, and a click elsewhere or another file selected saves it to the file it was typed for. **Permissions** (in Technical details): Owner, Group, Everyone and Runs as a Program, with Get Info's rules.
  - From the keyboard: Change Tags…, Edit Comment…, Change Default App… and Change Permissions… in the command palette (no keys by default) show the preview if needed and open the row.
  - Finder keeps comments in its own `.DS_Store`, so Filee asks Finder to set them (`osascript`, off the main thread; macOS asks once for permission to control Finder). Everything else is written directly. Plain, not clickable: several items, a link (its target would change), `FILEE_READONLY=1`; no Opens with for folders and apps.
- **New** (item 19, DJ, 22nd December 2026; no setting): File > New, right-click > New and the top bar's New ▾ list the same: Folder, Text File, Word Document, Excel Spreadsheet, PowerPoint Presentation (blank files that ship with Filee), then the person's own templates, then Other… and Open Templates Folder. Any file or folder in `~/.filee/templates` is a template, listed by its name (with the extension when 2 share a name) and read each time the menu opens; picking one copies it, dated now, and starts a rename. Other… asks for a name with any extension: `.docx`, `.xlsx` and `.pptx` get the blank document, `.rtf` a valid empty one, the rest an empty file. A taken name gets the next free one. Blank Pages, Numbers and Keynote files aren't included: only those apps can make them, so save one into the templates folder.
- **Hide File, Show File** (item 20, DJ, 22nd December 2026; no setting): in the right-click menu and the File menu, sets or clears the item's own invisible flag (Finder honours it too), for 1 item or many, with Undo. The words follow the selection (Hide Folder, Hide 3 Items); a mixed selection hides the rest. A name that starts with a dot is always invisible: the item is greyed and its tooltip says to rename it. Copy Name is in Copy As.
- Get Info (⌘I, and ⌃⌘I): kind, where, size and size on disk (folders walked in the background, with totals "so far" every 0.25 s), the number of files and of folders inside (1 row each), dates (created, modified, added, last opened), image dimensions, camera and date taken, video resolution, frame rate and codec, media duration, PDF pages, app version, the app that opens the file, tags, where a download came from, permissions, Locked and Hidden flags, the symlink target, and the volume with its free space. The main thread shows only what the listing and 1 stat give; the rest loads in the background, and a new Get Info cancels the walk of the previous one. A panel, not a window per file.
  - **Checksum** (roadmap R3, DJ, 21st December 2026; settings.json `infoChecksumAlgorithm` keeps the last algorithm picked, `sha256` at first): a file's Checksum row says SHA-256 ▾ · Calculate. Nothing is read until Calculate is clicked (or another algorithm is picked from the ▾ menu: SHA-256, SHA-1, MD5). The digest is worked out in the background by FileeCore's `Checksum`, a streaming service reused later by copy verification and duplicates: 1 MB chunks, so memory stays flat; Cancel, or a new Get Info, stops it between chunks; a file whose size, dates or identity change while it is read (it grew, was rewritten, or a save renamed a new file over it) gives no digest but says so. Then the digest in monospaced type, Copy, and Compare with Clipboard: ✓ Matches the clipboard, ✗ Doesn't match, or no checksum there. The clipboard may hold the bare digest, BSD's `SHA256 (file) = …` or GNU's `…  file`, in either case. It is compared on its own after each calculation.
  - **Permissions**: under the mode (`-rw-r--r-- (644)`), Owner (name, "you"), Group (name) and Everyone rows, each Read & Write ▾, Read only ▾, No access ▾, and Write only (Drop Box) for folders; a file also has Executable ▾ (Yes sets x where it can be read, No clears it). A folder's x follows read, as in Finder; a file keeps x while it can be read, and loses it with No access. Mode only: 1 item, never recursive, never ownership or ACLs, special bits kept. Each change can be undone (⌘Z, Edit > Undo, the message pill's Undo) and starts from the mode on disk, not the one the panel showed. Not editable: a link (chmod would change its target), several items, an item someone else owns (unless Filee runs as root), or `FILEE_READONLY=1`.
- Folder sizes (⌃⌘S): computes the size of every folder in the listing in the background and fills the size column. Cached until the folder changes. The same command again stops it, and so does leaving the folder.
- Open in: Ghostty at the folder (⌃⌘T), Notee for `.md`, CotEditor for text, default app otherwise.
- Copy path variants in the palette: full path, `~` path, name, Markdown link.
- Reveal in Finder (⌥⌘R, context menu, sidebar) sends Finder an Apple Event (`reveal`, then `activate`). `NSWorkspace.activateFileViewerSelecting` would go to the app in `NSFileViewer`, which can be Filee itself. Before the event, Filee writes `last_action` `revealInFinder` (with `epoch`) to `live.json`, so a script that sends new Finder windows to Filee can leave this one open.
- **Share** (DJ, 20th December 2026): the standard macOS share menu (`NSSharingServicePicker`: AirDrop, Mail, Messages, Notes and the share extensions installed) for the selection, in the right-click menu and in File > Share. The File menu's item is made again each time the menu opens, for the selection then. The Share… command (palette) shows the share popover under the first selected item.
- **Connect to Server** (DJ, 20th December 2026): Go > Connect to Server… (⌘K, as in Finder: DJ, 21st December 2026; the palette moved to ⇧⌘P) and the right-click menu of a folder's empty area. A window with an address field and the 10 recent servers (a click fills the field, a double-click connects). An address without a scheme is SMB (`nas.local/Projects`), a Windows path (`\\server\share`) works too. macOS mounts it (NetFS, with its own sign-in window and the Keychain, as Finder's Connect to Server): SMB, AFP, NFS, FTP (read-only) and WebDAV. The share then shows under Locations (or Volumes) in the sidebar and opens in the active pane. SFTP is recognised but not mounted or remembered yet: macOS has no SFTP, so Filee's own SFTP and FTP connections come later. The recent list lives in `state.json` (`recentServers`) and never keeps a password.
- Open With (context menu) is a submenu: the default app first, then the other apps A to Z, each with its icon, 1 entry per app (a 2nd copy with the same bundle id is left out), then Other… (any app in /Applications). It fills itself when it opens, so a right-click doesn't pay for the lookup. The Open With command (palette) shows the same menu next to the file.

### 5.6 Transfers that survive a crash, and safe quit and eject (DJ, 21st December 2026, roadmap items 13 and 34)

- **Journal.** Each copy and move keeps a record in `~/.filee/run/journal/` while it runs: `<id>.plan.json` once (mode, sources, destination, the destination volume's UUID and name, the process id), and `<id>.state`, a fixed 16 KB record rewritten in place before each item and at each phase change (which item, its phase, where it lands, bytes done, the items that failed). In place (`pwrite`, about 5 µs) keeps it cheap on 50,000 small files, and an app crash can't tear it. Both files go when the transfer ends, finished, failed or cancelled (a cancel removes its own half-copied item). A record left by a process that no longer runs is an interrupted transfer.
- **Phases.** `copying` (a copy, a move to another volume, a Replace's hidden staging copy, or a rename on the same volume): a crash leaves a partial item at the landing, the source untouched. `removingSource` (a move to another volume whose copy is complete): the copy stays, nothing is redone. `replacing` (a Replace whose new item is complete): the old item is still in place. In a move to another volume the original is still there too: Filee never removes it after a crash, the row and Resume's message say where it is. The original of a move is removed only after its copy is whole (`FileOps.moveItem`'s `willRemoveSource` marks the boundary), and only if nothing was added to it or changed in it since the copy began (`SourceSnapshot`): else it stays, and the row says which item. Some disks keep dates too coarse to show a save made moments after another (FAT, ExFAT, some shares): where a date can't prove it, the original is compared with its copy, byte by byte, before it goes. copyfile has no byte offset to resume from, so Resume starts the stopped item again.
- **Recovery.** At the next launch each interrupted transfer gets a row above the status bar: "Filee quit while copying", "“04 Build” (2 of 3) to DJ_SSD stopped at 62% (1.20 GB of 1.90 GB). The copied part is kept aside." **Remove Partial Copy** moves the half-copied item (or a Replace's unused copy, the old item staying) to the Trash. **Resume** does the same, finishes a Replace whose copy was complete, then copies or moves again what failed, the stopped item and the items not started (not the ones done). With nothing half-done the first button is **Forget**. ✕ is Later: the row goes and comes back at the next launch. If the destination isn't there, or another disk (by UUID) is mounted at its path, nothing is touched: the row says so and offers only Forget. If an original's disk isn't connected, the row names it and Resume waits for it: a copied part is never taken for the whole item. A record of an older Filee can't always tell a whole moved item from a copied part (the original's folder is gone too): that item is kept, beside the old one after a Replace, and the row says so.
- **Safe quit.** Quit while a copy or move runs asks "Filee is still copying 2 items" ("“04 Build” to DJ_SSD is 62% done. Quitting now would leave a half-copied item."): **Wait, Then Quit** (Return), **Cancel Copies** (each stops cleanly, then Filee quits) or **Don't Quit** (Esc). While it waits, Filee stays usable (✕ on a row still cancels it).
- **Safe eject.** Eject (sidebar, drive bar, ⌘E, right-click) of a volume a transfer reads from or writes to asks the same way: Wait, Then Eject, Cancel Copies, Don't Eject. A volume going away outside Filee (Finder's eject, a share that disconnects) stops its transfers at once, cleanly, with "DJ_SSD was ejected" on the row (5.7). A transfer reads its destination's volume UUID at the start and checks it before each item: another disk mounted at the same path stops it ("The destination disk changed").
- No setting: a copy that outlives a crash is not a matter of taste (item 35). QA suite `recovery`.

### 5.7 The transfer queue (DJ, 21st December 2026, roadmap item 11)

- **1 copy per disk at a time.** Each copy or move uses its disks: the destination's and each source folder's (volume roots; `/Volumes/<name>` is read from the path, never with a stat that could hang on a share). A job whose disks another running job uses waits, in queue order, and a waiting job keeps its disks too, so a later job on the same disk never jumps ahead. A copy between 2 other disks runs alongside. A move within 1 disk is a rename and never waits. The rules are FileeCore's `TransferLanes`, unit-tested.
- **Rows.** A waiting job's row says "Waiting · Copy 2 items to DJ_SSD", "waiting for Copy 3 items to DJ_SSD" (or "after …", the job ahead of it). The row's button: **Pause** while it runs, **Resume** when paused, **Move Up** while it waits behind another waiting job, **Retry** when it failed. Every row names where it's going ("Copying 2 of 3 to DJ_SSD · name"). Right-click: Pause or Resume, Move to Top, Move Up, Move Down, Cancel, Show History. ✕ cancels: a waiting job goes at once, a running or paused one stops cleanly (its half-copied item removed, SPEC 5.6).
- **A failed row can't pass for a done one** (design review, 22nd December 2026). Only a finished transfer keeps a filled (green) bar. A failed or stopped one shows "Copy of 2 items to DJ_SSD failed: 1 of 2 done", an empty track, then a warning with the reason (all of them in the tooltip; the text can be selected) and Retry, until its ✕ is clicked. A waiting job whose disk is ejected is stopped with the same reason, not "cancelled". A cancelled row has an empty track and no warning, and goes after 5 seconds.
- **What Pause and Resume mean.** Pause stops the copy at its next chunk (copyfile's progress callback waits) or before its next item, and the job gives up its disks, so the next job on them starts. Resume puts it back in the queue: it waits until its disks are free, then goes on from the same byte of the same file. Nothing is copied twice. A clone on APFS can't stop half way: it pauses before the next item. Resume after a crash is SPEC 5.6's (the stopped item starts again).
- **Header.** With 2 or more rows, or with the panel opened from Window > Transfers, a header shows **Queue · N** and **History · M**, Pause All, Resume All (only those that apply) and, on History, Clear History. Choosing History pins the panel.
- **History.** The last 100 copies and moves, newest first, in `~/.filee/run/transfer-history.json` (mode 600): what, where to, when, how much, how long, the first 5 errors, and up to 2,000 items not done. **Retry** (on the row, a failed row in the queue, and the right-click) copies or moves again only the items that weren't done and are still there. Right-click also has Show Destination, Remove from History and Clear History.
- **Window menu**: Transfers (⌥⌘L), Transfer History, Pause All Transfers, Resume All Transfers (palette too).
- **Quit and eject** (SPEC 5.6) count waiting and paused jobs; Wait, Then Quit or Eject resumes the paused ones, Cancel Copies cancels the waiting ones too. Queued jobs that hadn't started aren't journaled: a crash forgets them (History doesn't list them either).
- **In the menu bar** (DJ, 22nd December 2026, item 66). While any transfer runs, waits or is paused, an icon in the menu bar fills a ring with the whole queue's progress, there with Filee hidden or its window closed. It comes after 1 second (a quick copy never flashes it) and goes with the last transfer. Every transfer weighs the same in the ring, and the ones done count as full, so it doesn't jump back when 1 ends. All paused: a pause sign in the ring. Its menu has a line per transfer ("Copy 3 items to DJ_SSD", "45% · 1.20 GB of 2.60 GB · 110 MB/s · 13 s left") with Pause or Resume, Cancel and Show in Filee: right under it when it's the only one, else in its submenu, with Pause All and Resume All below. The menu follows the queue while it's open. Show in Filee brings the window with the transfer's row to the front; with that window closed, the row moves to another one, or to a new one. Settings > Copies and moves: `menuBarTransfers` (Progress in the menu bar, on). The rules are FileeCore's `MenuBarProgress`. A Live Activity is a separate, parked item (81). QA suite `menubar`.
- **Undo on arrived rows** (item 31, 23rd December 2026): while a finished copy or move is still the next thing Undo would revert (within 60 s), hovering any of its arrived rows in List or Columns (selected rows too) shows a small **Undo** button, and right-clicking items from that same step starts the menu with **Undo This Copy** or **Undo This Move** above a separator. Both re-check that the step is still next when clicked, and disappear as soon as another undoable step runs, Undo is used, or 60 s pass.
- `filee status` (live.json): `transfers` (every job), `transfers_waiting`, `transfers_paused`.
- Settings > Copies and moves: `transferQueue` (1 copy per disk at a time; off, every copy starts at once, Pause still works), on by default. The history is always kept until Clear History. QA suite `queue`.

### 5.8 The name-clash sheet (DJ, 21st December 2026, roadmap item 10)

- **Both items.** A copy or move onto a name already there asks on a sheet attached to its window (not an app-modal alert: the transfer waits on its own thread, the window keeps working). "“Budget 2027.xlsx” is already in Selects", then 2 cards side by side, the item being copied (or moved) and the one there, each with its Quick Look preview (the icon until it's ready), kind, date modified, size (a folder: its item count) and path. A badge says which is newer ("NEWER · copying", "OLDER · there"); the newer card is outlined in the accent. Dates within 2 seconds (FAT, SMB) count as the same time.
- **Answers.** Skip, Keep Both (↩: nothing is lost), Keep Newer, Replace (to the Trash, once the new item is complete), and Stop (Esc). Keep Newer replaces only when the item being copied is newer, else skips. Each button's tooltip says what it will do here ("This one is newer: it replaces the one there"). Where the disk has no Trash (many network shares), the sheet says that Replace deletes the old item for good, and it shows even when Settings has an answer set: nothing is deleted without a word. The old item goes only once the new one is complete, and Undo can't bring it back. A disk whose Trash was never used counts as having one, and if the Trash takes the old item after all, it goes there.
- **Merge.** 2 real folders (not packages, not links) get Merge in place of Keep Newer: the copied folder's items go into the existing one, its own items stay, and each clash inside gets its own sheet (inside a merge, the tick reads "Do this for the other clashes inside"). `.DS_Store` never asks: the folder there keeps its own. A merged move removes the emptied source folder, and leaves it where an item inside was skipped. Undo takes away what the merge added and brings back what it replaced; a merged move's undo puts the folder back first. In the journal (5.6) each item inside a merge is recorded as it lands; a rename on the same volume is recorded only once whole.
- **What happens to folders, on the sheet** (design review, 22nd December 2026), not only in a tooltip. 2 folders: "Merge adds this folder's items to the one there, which keeps its own, and asks about each clash inside." and, with files among the other clashes, that the ticked box covers folders only. A file, with folders among the others: "3 of the other clashes are folders. With the box ticked, Keep Newer merges them (newer files win inside), and Replace swaps each whole folder." The words are FileeCore's `Clash.folderNote`.
- **Apply to all.** "Do this for the other 4 clashes" (the transfer's own clashes still to come), shown only when there are others. A file's answer also covers folders (Keep Newer merges them, newer items winning inside); a folder's Merge covers the other folders, and files still ask.
- Settings > Copies and moves > When a name is taken gains Keep Newer (folders: Merge). QA suite `clash` (sheets drawn alone in Light and Dark, then real copies and moves answered on the sheet).

### 5.9 Copy verification and metadata fidelity (DJ, 21st December 2026, roadmap items 12 and 35)

- **Opt-in.** Settings > Copies and moves > Check copies (`verifyCopies`): **Off** (default), **Moves and replaces**, or **Every copy and move**. By SHA-256, through FileeCore's streaming `Checksum` (1 MB chunks, flat memory, cancellable).
- **What is checked.** `CopyVerifier` compares the copy with its original: the same names in every folder, the same kind of item at each name, the same link targets, and each file's bytes by checksum. A file that changes while it's read gives no verdict ("The original changed while it was checked"), never a wrong one. Metadata is not part of the verdict, because exFAT, FAT and SMB can't hold all of it.
- **When.** Moves and replaces: a move to another disk is checked after the copy and before the original is deleted (`FileOps.moveItem`'s `verify`, before `willRemoveSource`), and a Replace is checked at its hidden staging name before the old item goes to the Trash. Every copy and move: plain copies as well. A rename on the same disk moves no bytes and is never checked. The journal stays in `copying` while a check runs, so a crash during a check recovers like a crash during the copy.
- **A mismatch.** The copy is removed, the original stays, and so does the item a Replace would have replaced. The row says "“photo.raw”: not verified. The copy's bytes differ from the original, so Filee removed the copy and kept the original." The row shows "Verifying 1 of 3 · name" while it checks, and the result ends ", verified" when every item matched.
- **Metadata fidelity.** `MetadataSnapshot` records what a disk keeps beside the bytes (mode, BSD flags, modification date, extended attributes such as Finder tags, comments and resource forks, ACLs, link targets). The FileeCore tests copy a fixture with each kind onto APFS (nothing may be lost) and onto disk images in other formats (Mac OS Extended, exFAT, FAT32), pinning what each loses. SMB needs a server, so it isn't covered by the automated tests yet.
- QA suite `verify` (a disk image as the second disk).

---

### 5.10 Quick Actions (DJ, 21st December 2026, roadmap item 38)

A **Quick Actions** submenu in the right-click menu, with only the actions that work on every selected item, told by each file's type (UTI from its extension, and for images and videos whether macOS can read the type: SVG, MKV and AVI get none). A folder, another kind of file, or 2 kinds together (a PDF and a photo) show no submenu at all.

- **PDFs:** Shrink PDF (macOS's Reduce File Size filter, as in Preview: images scaled down and saved as JPEG; text and pages stay), and with 2 or more, Combine into One PDF (every page, in the order shown, as "Combined.pdf" next to the first).
- **Images:** Convert to JPEG (not offered when every image already is one), Resize Images (Large 2560, Medium 1600, Small 1024, Tiny 640 px on the longest side; same format where macOS can write it, else JPEG; metadata kept, the photo turned upright), Remove Photo Location (GPS in EXIF and XMP; JPEG, PNG and TIFF without saving the pixels again; only for types macOS can write), Create PDF from Selection.
- **Videos:** Make Video Smaller: 1080p, 720p or 480p by the picture's short side (a phone video stays upright), each with the estimated size of the new files, read in the background while the menu is open. HEVC with Apple's encoder (AVFoundation, the Mac's hardware), the sound passed through. It runs as 1 job in the transfer queue (5.7) with progress, Pause, Resume and Cancel, waiting for other copies on its disk; History keeps it, without Retry (it's started again from the menu).

Every action writes a new file next to the original, "<name> (<what>).<ext>" ("clip (720p).mov", "photo (1600 px).jpg", "photo (no location).jpg", "scan (smaller).pdf"), unique in the folder; the original is never opened for writing. Each writes into a hidden `.filee-quick-*` file in the same folder, checks it (pages, pixels, no location left, HEVC finished), and only then gives it its name: a stop or a failure leaves nothing. Files with nothing to gain are skipped with why: an image already that small, a video already at the size or one that wouldn't come out smaller, a PDF that doesn't shrink by 5%, a photo with no location, a PDF with a password. 1 Undo moves all the new files of an action to the Trash. Settings > Files and menus: `quickActions` (on); off, the submenu is gone and Convert to JPEG and Create PDF go back to Tools.

### 5.11 Find Duplicates (22nd December 2026, roadmap item 43)

**Find Duplicates…** is next to Calculate Folder Sizes in View and the empty-space right-click menu, in Tools when exactly 1 folder is selected, and in the palette (`findDuplicates`, no default key). View and the palette use the single selected folder, else the pane's folder; search results without a real folder disable it. A disk's top folder searches that disk; from the startup disk's, macOS's own `/System` is left out. A link to a folder searches the folder it points to.

1 resizable, non-modal window (size saved as `duplicates`) is reused; a new search cancels the old one, and closing cancels and releases its results. Stop or Esc stops; Esc when idle closes, except while copies are going to the Trash. Menu commands that act on the browser's selection (Move to Trash, Copy to) are off while this window has the keyboard, whatever their keys. Status counts files, then possible sets; stopped results contain only fully compared sets. The walk stays on the root's volume, ignores symlinks, empty files and packages, respects invisible files, and never lists cloud-only folders or reads cloud-only files. It reports cloud-only items, unreadable folders and privacy-guarded folders left out; an empty result says “No duplicates found”.

Files match by size, the first and last 64 KB, then full SHA-256 (up to 128 KB, the first hash covers the whole file). Hard links count once. Sets appear largest savings first in 1 scrolling table: a checkbox header, then Keep radio buttons, file icons, names, folder paths with full-path tooltips and Modified dates. Nothing is ticked initially. Exactly 1 keeper remains: oldest Created, ties by shorter path then path; any copy can become the keeper. Select All Sets and Select None change the checkboxes.

The total says how many copies are ticked and their logical size, with “Copies on the same disk may share space, so the Trash may free less.” **Move N Copies to Trash** is disabled at 0, never the Return default. Before each move, both the keeper and the copy must still match their compared file stamps; a changed or missing keeper protects the whole set. Changed copies stay, with a count in the message. Read-only mode refuses. A volume without a Trash leaves its files in place, with a message; no permanent deletion path. All successful moves share 1 Undo step. A file's right-click offers Show in Filee, Quick Look, Keep This Copy and Copy Path; double-click selects it in Filee's active pane.

The comparison pipeline is ported from Strata Files, MIT, © 2026 Cristian Pufu (`LICENSES/Strata-MIT.txt`, shipped in the app and credited in About).

## 6. Sidebar and drop stack

Sidebar sections (decision 12):

- **Favourites** from `settings.json`. Default: Home (by its own name), Desktop, Documents, Downloads, Applications. ⇧⌘F (**Go > Add or Remove Folder in Favourites**) adds the folder that holds the selection, or removes it when it's already there; a message says which. Dragging a folder to the section adds it too.
  - The favourites show as a tree from the root: each favourite sits under the closest favourite that contains it (Clients under Work, Work under Home). A folder that holds 2 or more favourites without being one shows as a grey branch (`Dropbox`); a chain of them shows as 1 row (`Dropbox/Work`, or `…/T/filee-qa` past 2 folders). Siblings sort by path.
  - A chevron folds and unfolds a favourite. The folded ones are kept in `state.json`.
  - Every favourite has the plain folder icon, never the folder's own icon or logo: asking cloud folders for theirs took about 27 ms of each start (DJ, 24th December 2026).
- **Keyboard**: ⌥⌘F moves the keyboard to Favourites, ⇧⌥⌘F to Locations or Volumes (both in ⇧⌘P and the Go menu). The row of the current folder is selected, else the first row (in Locations, the first disk). ↑↓ move, ←→ fold and unfold, ↩ opens the row in the active pane and gives the keyboard back, Esc or Tab goes back without opening.
- **Volumes**: every mounted volume, with free space (network shares report 0 for the usual value: Filee reads their plain free space) and an eject button on everything under `/Volumes`. ⌘E ejects the selected volume.
  - Each volume has its own icon: a word in its name picks the symbol (vid: film, mus: music note, scan, doc, backup, photo, personal), else its kind (network share, external, internal). Each gets its own colour, the same from launch to launch. `volumeIcons` in `settings.json` sets a symbol or an image file by volume name: `{"Omarchy": "terminal", "Sony": "~/.filee/icons/sony.png"}`. An image file also applies to every volume whose name contains the key ("Sony" matches "SONY ICD").
- **Locations** (DJ, 21st December 2026, Keep list PR 5; Settings > Sidebar, `sidebarLocations`, on by default) replace Volumes: the cloud folders first (every folder in `~/Library/CloudStorage`, iCloud Drive when it's on, and a plain `~/Dropbox` when CloudStorage has no Dropbox), A to Z, then the disks (as Volumes below, with ⏏), then the Trash. No AirDrop row. Only the folder names are read, never what's inside, so no provider's privacy prompt shows. Google Drive, Dropbox, OneDrive and Proton Drive each get their own mark in Phosphor's line style, like Finder's sidebar (DJ, 21st December 2026: Phosphor's own Google Drive and Dropbox logos, and 2 Filee symbols drawn on its grid for OneDrive and Proton Drive); iCloud Drive and every other provider the Phosphor cloud; all in the accent colour (`CloudLocation.symbol`). `locationProviderIcons` (Provider icons in Locations, off by default) uses the icon macOS gives the folder instead. A long name is shortened: "Google Drive" with the account in grey on the right ("GoogleDrive-me@gmail.com"), the full name on hover. A dated copy of iCloud Drive that macOS left in CloudStorage ("iCloudDrive-iCloudDrive (8-2-26 5:34 PM)") shows as "Old iCloud" with its date: it doesn't sync but can hold files, so it isn't hidden. Files dropped on a cloud folder are copied or moved into it; on the Trash, they go to the Trash, and its right-click has Empty Trash…. Off: the disks alone, under Volumes.
- **Recent**: the last 10 folders either pane showed, newest first, 1 list for both panes (`state.json` keeps 30). A folder that's gone is left out (a share under `/Volumes` stays: a stat could hang). The heading's ✕ clears it; right-click Remove from Recent. **Go > Recent Folders** lists the same 10, with Clear Menu, with the section on or off. Settings > Sidebar, `sidebarRecent`.
- **Tags** (DJ, 21st December 2026; `sidebarTags`): Finder's 7 tag colours, in Finder's order and with the names this Mac gives them. A click lists every file with that tag on the whole Mac: a Spotlight search, `tag:Red` (the query language takes `tag:` too, SPEC 7.4). Right-click: Show Them in the Other Pane. Setting tags isn't built yet.
- **Drop stack**: a holding list. ⌃⌘D adds the selection. Drag items out, or use the palette: "Copy stack here", "Move stack here", "Clear stack". The stack survives a restart.

- Drop Stack and Favourites with the mouse (DJ, 15th December 2026): the Drop Stack's title shows its count and, when it holds files, buttons to copy or move them into the active pane's folder and to clear it. A stacked file that was moved or deleted shows greyed, its tooltip says so. Favourites' title has a + that adds the active pane's folder.
The sidebar toggles with ⌘B. Drag its right edge to change its width (160-480 px, default 260, kept in `state.json`). `sidebarFontSize` in `settings.json` sets its text size (default 14 pt); rows and icons scale with it. Above 14 pt a name comes first: the free space, a cloud's account or a section's hint hides when the whole name needs its room.

---

## 7. Search (phases 2 and 3)

The engine follows fsearch's architecture, rewritten in Swift, with the security model of section 7.2.

### 7.1 Scope

- Name index (decision 31): the startup disk and USB disks. NAS shares only when Nic adds them. Firmlinks crossed, mount points not.
- Content index (decisions 32, 33): text and code under `$HOME`, Dropbox in, iCloud Drive out. Phase 3 adds Office and PDF text under `~/Dropbox` and `~/ai`.
- iCloud placeholders are never downloaded (`IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES` off).

### 7.2 Security requirements

| # | Requirement                                                                                                         |
| - | -                                                                                                                   |
| 1 | Deny-list before any content read: `.env*`, `*.pem`, `*.key`, `*.p12`, `id_*`, `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config/gcloud`, keychains, browser databases. User rules on top |
| 2 | No socket. XPC with code-signing requirements both ways. The CLI is a signed client                                  |
| 3 | Every length and offset in an index file is checked against the file size at load. Header checksum. Rebuild on failure |
| 4 | Index files `0600`, folder `0700`                                                                                    |
| 5 | Query text and results are never logged                                                                             |
| 6 | Tests from day 1                                                                                                    |
| 7 | Developer ID signing, hardened runtime, stable bundle id                                                            |

### 7.3 Results

Results show in the active pane as a virtual folder (decision 34). Every file action works on them. The query language follows fsearch: fuzzy by default, `'exact`, `^prefix`, `suffix$`, `!exclude`, and the filters `ext:` `type:` `in:` `size:` `mtime:` `re:` `path:`.

### 7.4 Phase 2a: Spotlight first (DJ, 20th December 2026)

Before any index of Filee's own, disk search asks Spotlight (`NSMetadataQuery`, live). The own index of 7.1 and 7.2 (helper, XPC, CLI) waits until Spotlight proves too slow or too blind.

- Where: the search box takes the path's place in the pane. Mouse: Search in the command bar, Go > Search the Mac…, a folder's right-click Search in This Folder…, a click on the search shown in the path. Keys: ⌥⌘S (⌘F and ⇧⌘F are taken, section 4), or ⌘L and words that aren't a path.
- Results are a tab of their own (decision 34): list or thumbnails, a Where column after the name (the path from the folder searched, "Projects/2026/Q4", whole in its tooltip; from ~ or / for a search of home or the whole Mac, or when 2 searched folders share a name; item 15), the filter, the type filter and every file command work on them. Back and Forward keep searches in the history, Up returns to the folder the search started from, a result's right-click Show in Enclosing Folder opens its folder with it selected. Drops go only onto a folder among the results, never onto the search tab's name.
- Query language (`SearchQuery`, FileeCore): words match names (contains, case and accents ignored; every word must match), `"phrase"`, `'exact`, `^start`, `end$`, `*` and `?`, `!not`; filters `ext:` `type:` `in:` `size:` `modified:` `text:` (content, Spotlight only) `tag:` (a Finder tag, Spotlight only; without `in:` it searches the whole Mac, whatever Settings > Browsing says, as Finder's tags do) `path:` `re:`. Fuzzy matching (7.3) waits for the own index: Spotlight can't. A filter it can't read is named, never guessed.
- Engines: Spotlight, or a breadth-first walk of the folders (`SearchWalker`: no packages, symlinks or other volumes) where Spotlight doesn't look: temporary folders, network shares, by choice in Settings, or Search Without Spotlight when Spotlight found nothing in a folder. The whole Mac is always Spotlight.
- Settings > Browsing > Search: where a search without `in:` looks (the whole Mac, home, the folder it starts from), the engine, the result limit (1,000 to 20,000, default 5,000; the count says "first 5,000 of 12,345").
- Names / Contents (roadmap item 5, DJ, 21st December 2026): a switch beside the open search box. Contents sends every plain word and "phrase" as `text:` (`SearchQuery.contentsText`); name syntax and filters stay. The box opens on Contents again for a search typed that way, with the words shown plain. Contents uses Spotlight's index: a search in a folder it doesn't index (temporary folders, network shares) says so at once, and an empty result explains it and offers Search Names Instead.
- Speed: the 5 ms name-query budget of 1.3 is for the own index. Spotlight's first results take tens to hundreds of ms; the search suite records it (`ms`).
- QA: `qa.py --only search` (Light and Dark shots). Fixtures sit in `$TMPDIR`, so they test the walk; the live Spotlight steps read only `/System/Applications` and run only where Spotlight is on (not on GitHub's runners).

---

## 8. Configuration

`~/.filee/` (`FILEE_HOME` moves it), folder `0700`:

| File               | Content                                                            | Reload |
| -                  | -                                                                  | -      |
| `settings.json`    | Fonts, favourites, jumps, show invisibles, vim keys, default view, corners, colour theme, Size Browser skips | Live   |
| `keybindings.json` | Key overrides, VS Code format                                      | Live   |
| `actions.json`     | Custom actions                                                     | Live   |
| `state.json`       | Window frame, panes, pane split, tabs, views per folder, recent folders, stack, recent servers, the drive bar's last folder per drive | -      |
| `logs/actions.log` | Output of background actions                                       | -      |

**Settings window** (⌘,; items 35, 75 and 76, DJ, 22nd December 2026): 8 sections down the left, each 1 scrolling page with headings: **General** (new tabs, macOS and Finder, folder access, the settings file), **Window** (layout, panes, workspaces), **Sidebar** (layout, sections, favourites), **Look** (theme and colours, text, icons), **Browsing** (folders, search, cloud), **Copies and moves** (name clashes, safety, progress), **Files and menus** (the right-click menu, custom actions editor, opening files) and **Tools and keys** (Compare Panes, Size Browser, keys). It feels instant (DJ, 23rd December 2026: speed wins over memory): the other sections' pages are made ahead, 1 at a time, once the window is up, and a closed window waits 60 s, so opening it again soon shows the same one. After that it is dropped with its pages, so it costs memory only around its use; it opens again on the section and at the size it was left, and words typed in a field or a colour just picked are kept.

- **1 list.** FileeCore's `SettingsCatalog` holds every setting once: its section, heading, name and 1 plain sentence. The pages, the search and the menus read it. A key of `settings.json` that is neither there nor in `fileOnly` (`volumeIcons`, `folderSorts`, and the 2 a sheet remembers by itself) fails a unit test; an entry without a control fails the QA suite.
- **Sentences name the keys as they are now**, read from the key map, so a key changed in Keyboard Shortcuts shows here too.
- **Search** finds the settings themselves, by name, sentence, choices, place and other words for them, each with its place ("Copies and moves › Safety"). A click or ↩ opens the page there and tints the setting for a moment (1.2 s, no fade under Reduce motion). ↓ goes from the field into the list.
- **From a menu to the setting** (item 76): right-click on a sidebar section's title or a tag, the drive bar, the Git branch, a workspace's row, the Transfers panel's gear and the menu bar icon's menu open Settings on that setting (`SettingsWindowController.show(setting:)`).
- **Fewer settings** (item 35's audit): 18 switches that nobody needed are gone and the app does what they did by default (`SettingsCatalog.retired`). A `settings.json` that still has them loads without a word; they leave the file at its next save. A new setting has to earn its place: something visible, or a matter of taste.
- **A mistake in `settings.json`** (23rd December 2026): the settings in use stay (the defaults at launch), a message says what's wrong, and nothing is written over the file until it's fixed. Meanwhile a change in Settings isn't taken: its control goes back, and the window says so under its title.
- The window's own layout goes through the same commands as the View menu and is kept in `state.json`; the rest is `settings.json`, by hand or from here, live both ways. QA suite `settings` draws every section in light and dark, checks each setting against the list, and drives each kind of control.

**Resizable panels** (DJ, 21st December 2026): Settings, Get Info and Batch Rename resize. Settings shows its sections as a list down the left, like System Settings (DJ's pick, 21st December 2026), with a search field on top. The window takes the section's name. The list and each page scroll instead of clipping, its Favourites, Jumps and Location colours lists stretch with the width, and it stops at 700 × 240 (opens at 820 × 560). Get Info stops at 320 × 240, Batch Rename at 760 × 400 (its list of names grows, the fields keep their place). Each keeps the size it was left at in `state.json` (`panelSizes`), clamped to the screen it opens on.

---

## 9. Quality

- `FileeCore` unit tests: listing against FileManager, rename planner (sequence, dates, conflicts, swaps), conflict names, copy and move with progress, undo, zip round trip, keymap parser, fuzzy filter, action command expansion.
- `qa.py` drives the built app with scripted steps (`FILEE_QA`) on fixture folders in `$TMPDIR/filee-qa`. It never touches real folders. Each suite writes a report and screenshots.
- `qa.py --budgets` measures launch, listing, filter and memory against section 1.3.
- `FILEE_READONLY=1` blocks every write: for any run against real folders.

---

## 10. Build and release

- XcodeGen project (`project.yml`), `./build.sh` builds, `./build.sh --install` copies to `/Applications/Filee.app`. It asks a running Filee to quit first and installs nothing while it's still there after 10 s (it may be asking about a copy).
- Bundle id `com.nicolasdeville.filee`. Signed with the identity in `FILEE_SIGN_IDENTITY` (or `.private/signing.env`, git-ignored), hardened runtime, so macOS permission grants survive rebuilds. Without one, `build.sh` signs ad hoc.
- Notarisation: needs a `notarytool` keychain profile (open item 1). Not needed to run locally built builds.
- `./release.sh` (21st December 2026) makes `build/release/Filee-<version>.dmg`, its `.sha256` and `release.json`. With a Developer ID it builds from a clean commit, checks the hardened runtime and timestamp, notarises and staples the app and then the DMG (Filee next to an Applications link), and checks both with `spctl` and `stapler validate`: any failure stops it. Without one it makes `Filee-<version>-adhoc.dmg`, which Gatekeeper blocks on other Macs. `--check` reports what's set up. It never uploads or publishes. CI runs `release_test.py` (fake Apple tools) and an ad hoc release of each build.
- Repo: `github.com/ndeville/filee`, MIT licence. Every change is pushed.

---

### 10.1 Agent interface (24th October 2026)

Filee follows the appee agent interface contract (`~/ai/.claude/skills/appee/references/agent-interface.md`), so NicAI can use it inside a task:

- `filee.py` (Python standard library, Python 3.9), linked at `~/.local/bin/filee`. Every command takes `--json`: 1 JSON document on stdout, `ok`, and `error` plus `hint` on failure. Exit codes: 1 error, 2 usage, 3 refused, 4 the app isn't running.
- `filee describe --json` lists every command with its effect. `filee status --json` gives `running`, `pid`, `version`, `windows`, `active_path`, `selection_count`, `transfers` and `stack`.
- The app writes `~/.filee/run/live.json` (atomic, on a background queue, coalesced per run-loop turn) at launch, on every navigation, tab, selection, drop stack and transfer change, and after every URL action. It sits 1 folder down because `state.json` is taken and Filee reloads its config on any change in `~/.filee` itself. The selection is capped at 200 paths (`selection_count` has the full count).
- A new URL scheme, `filee://`: `reveal?path=`, `new-tab?path=`, `stack-add?path=` (repeatable), `stack-clear` and `show`. Each takes a request id (`rid`) that the app echoes in `last_action`, so a write command reports `confirmed: true` only after the app ran it. Nothing activates unless the URL has `show=1`. The CLI opens URLs with the copy that wrote `live.json` (`bundle_path`), so a QA or build copy never gets them.
- CLI commands: `status`, `selection`, `tabs`, `stack`, `reveal`, `new-tab`, `stack-add`, `stack-clear`, `show`.
- `qa.py --only cli` tests the contract (24 checks), including the selection, a reveal and a stack-add in a running QA instance (the harness `url` op). It never sends a real `filee://` URL.

## 11. Open items

| # | Item                                                                                                     |
| - | -                                                                                                        |
| 1 | Notarisation profile: Nic runs `xcrun notarytool store-credentials filee` once (Apple ID app password)   |
| 2 | Hazel: Nic turns off the 2 red-tag rules (Downloads, Dropbox) once "new today" works for him             |
| 3 | Done 13th October 2026: `NSFileViewer` is Filee, and Hammerspoon moves new Finder windows to Filee (README) |
| 4 | Hazel clean-up of 9 unused folders (decision 52), by Nic                                                 |

---

## 12. Build status (10th October 2026)

Phase 1 is built, signed and installed at `/Applications/Filee.app`.

### 12.1 Measured against the budgets

| Metric                                      | Budget   | Measured                     |
| -                                           | -        | -                            |
| Cold launch to a usable window              | < 300 ms | 140-220 ms                   |
| List a 10,000-file folder                   | < 150 ms | 66-83 ms (11 ms system calls) |
| Filter keystroke, 10,000 files              | < 16 ms  | 7-8 ms                       |
| Footprint idle, 2 panes, 5 tabs             | < 125 MB | 72 MB                        |
| Footprint after a 21,361-file folder, idle  | -        | about 112 MB (peak 190 MB)   |

### 12.2 QA

`swift test`: 23 unit tests. `qa.py`: 5 suites, 51 checks on the real app (browse, filter, ops, rename, budgets), all passing. They cover the 3 views, panes, tabs, history, jumps, invisible files, the filter, copy and move between panes, conflicts, undo and redo, Trash and put back, new folder, zip and extract, duplicate, Edit menu copy, cut and paste, the drop stack, custom actions (from a key, and an external program with the path argument), sequence rename with dates, inline rename, auto-sized columns and image folders opening as thumbnails.

Not covered by automated QA, to check by hand: drag and drop, Quick Look, the command palette's results, Get Info, eject, Empty Trash, the global hotkey, and terminal actions in Ghostty.

### 12.3 Not built yet

- Phase 1.5: Size Browser view (first version: section 3.5; disk-change updates and the worst-case budget check not built), default file viewer switch.
- Phase 2a (Spotlight search, 7.4) built. Phases 2 and 3: Filee's own name and content index, helper, CLI search.
