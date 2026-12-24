# CLAUDE.md - Filee

Filee is DJ's fork of Nicolas Deville's native macOS file manager ([ndeville/filee](https://github.com/ndeville/filee), MIT): fast like the original, with Windows Explorer's mouse-first workflows on top. `SPEC.md` is the source of truth for what it does and why. Read it before you change behaviour.

The repo is public. Personal paths, scripts and notes live in `.private/` and `CLAUDE.local.md`, both git-ignored. Read `CLAUDE.local.md` when it exists.

## Layout

```
FileeCore/        Swift package, no AppKit: DirectoryLister (getattrlistbulk; FolderReader for size walks), SizeTree, SizeOrder (the Size Browser's order), PrivacyFolders, FileOps and Transfer (copyfile,
                  undo records), Checksum (streaming SHA-256/SHA-1/MD5, cancellable, refuses a file changed mid-read), CopyVerify (SPEC 5.9: CopyVerifier checks a copy against its original before a move deletes it or a Replace trashes the old item; MetadataSnapshot for the fidelity tests), SourceSnapshot (SPEC 5.6: a move to another disk removes only an original that didn't change since its copy began), TerminalScript (the script of a terminal action), SearchSpec (a search tab as Back and Forward keep it), FileMode (Get Info's permission edits), TransferJournal (SPEC 5.6: run/journal records, crash recovery, the quit and eject questions' words), Renamer, Archive (ditto), CustomAction, Config, Fuzzy, NaturalOrder, Keys, SearchQuery (disk search's
                  query language, its Spotlight predicate, LocalMatcher and SearchWalker; SearchContents: the Names / Contents switch's text: rewrite),
                  DuplicateFinder (SPEC 5.11: Find Duplicates, staged hashes, stamped results, keeper/selection and Trash safety),
                  SelectPattern (Select by Pattern: wildcards, regular expressions with a time budget),
                  ColumnFit (the list's Name and Kind widths in a narrow pane), NameCut (a long name under a thumbnail),
                  Grouping (the list's Group By: GroupBy, kind/date/size/tag groups; FileTags reads Finder tags),
                  NetworkVolumes (SPEC 3.10: which paths are on a network drive, from the mount table; SlowFolder: the times and counts of placeholder rows),
                  FolderSort (sort per folder with optional second sort: `FileSortOrder.then` and pure click/menu rules; its own from state.json, else a folderSorts rule, else sortBy),
                  FavouriteTree (the sidebar's favourites nested by path), LocationColours (the Location colours theme: place -> colour, contrast),
                  Navigation (CloudLocation: Locations' cloud folders and names; VolumeMemory: the drive bar's last folder per drive;
                  RecentFolders; FinderTags), FolderAccess (SPEC 3.6: refusal kinds, Grant Access…'s folder, the Files & Folders link),
                  MacOSCompat (what differs per macOS release: the square-corner gate, menu images, Quick Look Markdown),
                  Workspaces (SPEC 3.7: Workspace, WorkspaceList's naming and table-edit rules, MissingFolder's words),
                  Spine (SPEC 3: when the line between the panes offers Copy and Move, and which transfers go from one pane to the other),
                  TransferTitle (the menus' "Copy to <folder>" words for F5 and F6),
                  PanelSlide (SPEC 3: PanelSlide, a reversible 0 to 1 slide by the clock; SidebarFold, open, strip or hidden by window width),
                  SidebarGlass (SPEC 3: the 5 notches of Settings > Look > Glass strength, as the veil's opacity in dark and light),
                  FileDetails (Finder tags and comment writes, the invisible flag, default app Undo), NewItems (New's templates and typed names),
                  PaneCompare (SPEC 3.8: Compare Panes' rules: name keys, marks, counts and actual twin spellings; metadata only),
                  DifferenceMap (SPEC 3.8: cached row positions, merged ticks, an only-here item's neighbour and next/previous differences),
                  MenuIcons (R15: the icon of each right-click menu item, by command id or title; choice lists get none),
                  Arrivals (item 31: monotonic-clock arrival glow state and pure listing diff with partial-download completion),
                  SettingsCatalog (SPEC 8: every setting once, with its section, name, sentence and search words; `fileOnly`, `retired`),
                  KeybindingEditor (item 40: edits keybindings.json as text, comments kept; KeybindingRules: which keys can be recorded, clashes),
                  JSONArrayText (shared byte-based JSONC array scanner/editor for KeybindingEditor and ActionsEditor),
                  ActionsEditor, CommandLineText, ActionCheck (item 41: text-preserving actions.json editor, command splitting and live check),
                  GitStatus (SPEC 3.9: GitRepository finds .git and reads HEAD; GitRunner runs `git status` with the
                  repository's own commands switched off; GitStatus parses it into tags),
                  PathSuggest (SPEC 4.4: the path field's suggestions; PathRowFit: what gives way to the folder's name).
                  ArchiveBrowser (SPEC 5.3: ArchiveCache session snapshots, display paths, locked opening copies and ArchiveRules).
                  Unit tests in FileeCore/Tests.
FileeMac/Sources/ AppKit app. AppDelegate (menus, config, state), BrowserWindow (commands, status bar),
                  Design (SPEC 3, Design rules: Theme.Space, TextSize, Corner, Motion; every fixed size in a view comes from here),
                  Pane (tabs, path field, filter, drive bar), DriveBar (the drives above each pane's tabs, SPEC 3), FolderModel, ListView (Group By headers: GroupHeader rows, never file targets) / ColumnsView / ThumbnailsView,
                  SidebarPanel (SPEC 3: the glass sidebar and its solid fallback; PanelSlides, the frames of the sidebar's and preview's
                  slide; SidebarStrip, what a narrow window shows),
                  DiskColourMenu (SPEC 3, Location colours: Disk Colour in a disk's right-click menu),
                  Sidebar, Palette, PathCrumbs (the clickable path above each pane's files),
                  PathSuggestions (SPEC 4.4: the folder list under the path field, in the window's content view; the field keeps the keys),
                  GitBadges (SPEC 3.9: GitCenter reads each pane's repository in the background; GitBranchView in the path
                  row, GitTagView after a name; views draw their tags again on GitCenter.changed),
                  RenameSheet, InfoPanel,
                  TopBar (the window's NSToolbar: Back/Forward, the folder, capsules of buttons (TopBarButtons) from FileeCore's
                  TopBarLayout, the filter field; greyed by `canRun`, lit by `isOn`, labels from `toolbarLabels`),
                  PreviewPane (the side preview: QLPreviewView and PreviewDetailsView, the label and value rows with Technical details folded),
                  Corners (FileeWindow and FileePanel: square window corners from settings.json, gated by macOS version),
                  MenuImages (macOS 27 menu icons: hidden in the menu bar, shown in right-click menus; `decorate` gives
                  every right-click menu item its icon from FileeCore's MenuIcons: by command, else by title),
                  SlowSteps (SPEC 5.1: Undo, Redo, New Folder with Selection and New from a template as queue jobs when they copy between
                  2 disks; FileeCore's StepWork is what their work reports to), Operations, ActionRunner, QuickLook, HotKey,
                  ArchiveBrowser (SPEC 5.3: the read-only archive bar, path boundaries and locked copies for external apps),
                  FileWatch (FSEvents), Commands (catalog + key map), QAHarness, Profile,
                  ProgressBar (roadmap item 25: a copy's bar, gliding, never ahead of the last report; ProgressQA measures it and the panel's slide),
                  Spine (SPEC 3, The Spine: SpineView over the divider: Copy and Move, the line a copy fills, `map` for marks along it),
                  Toast (messages), TransferPanel (copy and move progress, and the recovery rows after a crash),
                  ClashSheet (SPEC 5.8: the name-clash sheet, both items side by side; Keep Newer, Merge; Transfer's resolveClash),
                  TransferSafety (SPEC 5.6: recovery at launch, Wait/Cancel Copies before quit and eject, unmounts stop transfers),
                  TransferQueueCenter (SPEC 5.7: TransferJob, 1 copy per disk, Pause/Resume/Move Up/Retry, History; rules in
                  FileeCore's TransferQueue: TransferLanes, PauseGate, TransferHistory),
                  MenuBarTransfers (SPEC 5.7: the menu bar icon while transfers run, its ring and its menu; QA shows the real icon only
                  after the op menuBar's "allow"; rules in FileeCore's MenuBarProgress),
                  FolderGrants (SPEC 3.6: Grant Access…, security-scoped bookmarks in state.json `folderGrants`, never Full Disk Access),
                  LiveState (run/live.json for `filee status`: active folder, selection, transfers, last URL action),
                  NetworkFolders (SPEC 3.10: whether previews are off for an item or folder), SubfolderLoad (SPEC 3.10: the background listing of a folder opened in place or in a deeper column, bug 58), PlaceholderRows (the grey bars while a slow folder lists: like GroupHeader rows, never file targets),
                  FileView (what every view offers its pane), RowHover (the tint under the pointer: 1 tracking area per table; rows are `PointedRow`s), ArrivalGlow (item 31: `GlowTint` 2 s CALayer glow, `RowUndoButton`, global purge and occlusion observer), FinderIntegration (Settings' default file viewer, hide Finder's desktop icons, quit Finder),
                  SettingsWindow (⌘,: 8 sections, each page built from FileeCore's SettingsCatalog; `buildControls` gives every setting its
                  control; a page is made when first shown (`page(for:)`) or, once the window is up, ahead of time (`warmNext`; not under QA); 60 s after closing the window is dropped (at once under QA; `shared` makes a new one, so never keep a reference to it); `show(setting:)` opens and tints one, for the menus that lead to it),
                  DuplicatesWindow (SPEC 5.11: 1 reusable non-modal Find Duplicates window, background scan, lazy table rows),
                  SizeView (⌘6 Size Browser: rows from 1 background SizeTree walk, in FileeCore's SizeOrder, SPEC 3.5; `fit` shares out the widths until a column is dragged),
                  DiskSearch (SPEC 7.4: NSMetadataQuery or a folder walk; results are a FolderModel with `search` set,
                  kept in history as SearchSpec.historyKey),
                  Symbols (Icons.symbol: every interface icon, Phosphor or SF Symbols, SPEC 3 Icons),
                  FileActions (Delete Immediately's question, the Share menu, Connect to Server: NetFS mounts; addresses in
                  FileeCore's ServerAddress),
                  CloudBadges (SPEC 3.4.1: CloudStatusCache reads on-screen rows' cloud status in the background; the
                  source is macOS or QA's StubCloudSource; FileeCore's CloudStatus holds the badge and command rules),
                  SelectPatternSheet (Edit > Select by Pattern…, ⌃⌘A: the count as you type, matched off the main thread),
                  Workspaces (SPEC 3.7: save, open, delete with Undo; Window > Workspaces' WorkspacesMenu; the pane's
                  Pane.replaceTabs and workspaceState; gone folders keep their tabs, Pane.modelChanged says why),
                  ComparePanes (SPEC 3.8: CompareSession follows both panes, CompareMarks by path for every view, the
                  compare bar; CompareQA for qa.py's compare suite),
                  DifferenceTicks (item 29, SPEC 3/3.8: one drawing beside the Spine, both-pane reveal, divider drag forwarding;
                  DifferenceTicksQA is qa.py's ticks op),
                  QuickActionsMenu (SPEC 5.10: the right-click Quick Actions submenu by file type, VideoInfoCache for
                  Make Video Smaller's estimates, the video job in the transfer queue; rules and work in FileeCore's
                  QuickActions and QuickActionWork, with QuickFixtures for tests and QA),
                  DetailsEditing (SPEC 5.5: the preview's ▾ rows and comment: tags, default app, permissions; New's one list of
                  items, NewMenu; New > Other…; Hide File. QA keeps default apps in memory and never asks Finder for comments),
                  Accessibility (SPEC 3.11: RowWords, what VoiceOver says for a row, words in FileeCore's RowText; DrawnControls, the
                  elements of views that draw their own buttons; QuietSegments), AccessibilityAudit (QA's check: names, rows,
                  keyboard, contrast on the drawn window),
                  TypeFilterBar (the tab's file-type filter; the families are FileTypeFilter in FileeCore; each button shows the icon of the family's default app over its short word, loaded in the background: 75 ms),
                  KeyboardShortcuts (⌘/, SPEC 4.1: the window with every command's keys, click to record, clash sheet, Undo; keeps menu keys away from the files behind it),
                  ActionSheet (item 41, SPEC 5.4: sheet on Settings to create/edit custom actions with live check, fixes, key recording and preview).
assets/AppIcon.svg The app icon: Path chevrons on indigo (1024 px, full canvas, DJ's final pick, 20th December 2026: don't redraw).
                  assets/app-icon-variants/: dark (the icon's Dark appearance) and graphite. assets/AppIcon-small.svg: simpler
                  chevrons, now only the README header icon (screenshots.py, benchmark.py).
FileeMac/Resources/AppIcon.icon The layered app icon (Icon Composer format: icon.json + 1 SVG per chevron, each a Liquid Glass
                  layer; Default, Dark, Tinted, Clear). Written by app_icon.py from the 2 SVGs above: never by hand.
                  actool compiles it into Assets.car and AppIcon.icns (CFBundleIconName); build.sh rewrites it when an SVG changes.
FileeMac/Resources/Icons/ The interface icons: Phosphor 2.1.1 (MIT) and the 5 Filee symbols as template SVGs, icons.json (SF Symbols
                  name -> icon), LICENSE.txt, filee-titlebar.svg (the title bar's chevrons). Refreshed by icons.py: never by hand.
                  The title bar itself is neutral (`Theme.surface`): the theme follows the macOS accent colour (DJ, 15th December 2026).
app_icon.py       Writes AppIcon.icon from assets/AppIcon.svg and AppIcon-dark.svg (--check: is it up to date).
icons.py          Copies the icons icons.json names from @phosphor-icons/core (npm) and the Filee symbols' SVGs, cleaned (black,
                  no metadata, 16 pt), with each duotone icon's soft layer alone (<icon>-duofill.svg). Also LICENSES/Phosphor-MIT.txt.
assets/nicai/     NicAI Design kit, vendored by nicai_design.py. Never edit by hand.
project.yml       XcodeGen project. The .xcodeproj is generated: don't edit it, don't commit it.
release.sh        A release DMG (SPEC 10): signs, notarises with notarytool (keychain profile `filee`), staples, checks with
                  spctl. Ad hoc until there's a Developer ID. Makes files only, never publishes. release_test.py tests it.
filee.py          The agent CLI (Python standard library, runs on Python 3.9).
qa.py             End-to-end QA on fixture folders in $TMPDIR/filee-qa.
benchmark.py      Filee vs Finder, Path Finder and ForkLift (launch, open a 10,000-file folder, memory, app size). A Swift
                  probe (in the script) times the first files on screen with ScreenCaptureKit and Vision OCR. Writes
                  assets/benchmark/ (results.json, the apps' icons, the README chart in light and dark). Quits and reopens a running Filee.
screenshots.py    README screenshots (assets/screenshots/, light and dark) and the header icon. Builds made-up projects in
                  /Users/Shared/Studio, runs the app read-only with the QA ops demoVolumes, capture and renderView (the type filter close-up, drawn at 3x), captures with
                  screencapture, deletes the folder. Run it again after a visible change.
.private/         Git-ignored, never pushed: signing.env, personal action
                  scripts, the old history bundle, HANDOVER.md (fsearch research), references/.
```

No brand logos ship with the app. Interface icons are Phosphor (MIT, credited in About Filee) and Filee's own symbols, never
SF Symbols called directly: every icon goes through `Icons.symbol` (or `Icons.feature` for Filee's own features), and a new one
is added to `icons.json` and copied in with `icons.py`. Brand logos: none, except Locations' cloud providers (DJ, 21st December 2026: Google Drive, Dropbox, OneDrive, Proton Drive as line marks in Phosphor's style, like Finder's sidebar; `CloudLocation.symbol`) and Apple's own app icons (Preview, Photos, QuickTime Player, TextEdit,
Pages, Numbers, Keynote) used as safe, recognizable fallbacks for the type-filter bar when no real app is
installed for a family — see `FileTypeFilter.bundledFallbackIconName`. Favourites in the sidebar always
have the plain folder icon (DJ, 24th December 2026: no folder logos, they slowed the start); a volume's logo
comes from `volumeIcons` in `settings.json`.

## Commands

```bash
./build.sh                # Release build into build/Filee.app, signed with FILEE_SIGN_IDENTITY (ad hoc without)
./build.sh --install      # also copy it to /Applications/Filee.app (quits a running Filee first)
./build.sh --test         # run the FileeCore unit tests first
./release.sh              # build/release/Filee-<version>.dmg: notarised and stapled with a Developer ID, ad hoc without
./release.sh --check      # what's set up for a notarised release (identity, notary profile); changes nothing
python3 qa_scope.py       # the QA suites this branch needs, and why; --all for every CI suite (see "GitHub checks")
python3 qa_scope_test.py  # tests of the picker and of qa_map.json (1 s)
python3 design_test.py    # the design rules in the code (1 s, no Mac needed)
python3 release_test.py   # release.sh against fake Apple tools (the Developer ID path, without one)
python3 qa.py             # all QA suites (about 2 min); python3 qa.py --only ops
python3 qa.py --only queue  # transfer queue: 1 copy per disk, Pause/Resume/Move Up/Pause All, History, Retry
python3 qa.py --only progress # the copy bar's glide and the panel's slide, sampled on screen, with and without Reduce motion
python3 qa.py --only spine  # Copy and Move on the line between the panes, and the copies that fill it
python3 qa.py --only duplicates # Find Duplicates: selection, Trash safety, Undo, no-Trash volumes, light and dark
python3 qa.py --only menubar # the menu bar icon of copies and moves: when it shows, its menu, Show in Filee, the switch
python3 qa.py --only info   # Get Info: checksums (Calculate, Cancel, clipboard match) and permission edits with Undo
python3 qa.py --only quick  # Quick Actions: which show for which files, each action's new file, the video job in the queue
python3 qa.py --only verify # copy verification: each mode, copies made to differ, a move onto a disk image
python3 qa.py --only workspaces # saved pane setups: menu, sidebar, Settings, gone folders, a disk not connected
python3 qa.py --only undo   # Undo only on the message or copy row it belongs to
python3 qa.py --only arrivals # new arrivals glow once across views, ignore renames and New Folder, per-row and right-click Undo
python3 qa.py --only design # design rules: labels at the shared sizes, motion under Reduce motion, the main views in light and dark
python3 qa.py --only preview # the side preview in Light on a Dark Mac, and the reverse; its rows, Technical details; 1 date and size style
python3 qa.py --only details # the preview's changeable rows: tags, comment, default app, permissions, each with Undo
python3 qa.py --only newfiles # the New menu: PowerPoint, own templates, Other… with any extension
python3 qa.py --only hide   # Hide File and Show File, Copy Name
python3 qa.py --only a11y   # accessibility: names, row words, keyboard and focus rings, 4.5:1 contrast in every view, sheet and Settings pane
python3 qa.py --only tabs   # a tab's × clear of its name at every zoom level, measured on the drawn tabs
python3 qa.py --only panels # sliding sidebar and preview, turned round mid-way, and the strip of a narrow window
python3 qa.py --only textsize  # Settings' text size sliders with mouse events: live, ms a step, the place kept, columns that hide (Mac)
python3 qa.py --only glass  # the glass sidebar: memory, Reduce transparency, real pictures over white, black, stripes and a picture (Mac, unlocked screen)
python3 qa.py --only pathbar # the path row: folder suggestions, Git branch and tags, the folder's name whole
python3 qa.py --only palette # the command palette: Copy, a height that fits the results
python3 qa.py --only rows   # clear rows: names before Kind, sizes never cut, the tint under the pointer, on = a light tint of the accent
python3 qa.py --only slow   # slow folders and network drives: placeholder rows, previews off, Show Preview
python3 qa.py --only ticks # difference ticks: both folders, jumps, groups, views, divider drags and refresh cost
python3 qa.py --only compare # Compare Panes: marks, counts, Select Differences, Differences Only, changes on disk
python3 qa.py --only menuicons # right-click menu icons, each menu shot open (light, dark), Locations' provider marks
python3 qa.py --only shortcuts # Keyboard Shortcuts window: search, record, clash sheet, undo, restore, live reload
python3 qa.py --only customactions # custom actions editor: list, sheet, live checks, fixes, key recording, undo, conflicts, ⌘⌫ safety
python3 qa.py --only search # disk search: folder walk on fixtures; live Spotlight on /System/Applications only where indexing is on
python3 qa.py --only worst # worst-case data (CI: .github/workflows/perf.yml, on main, nightly and by hand): 255-byte, emoji, RTL, NFD and newline names, 2 TB, 1970/2040, loops, 50,000 files
python3 screenshots.py    # README screenshots, light and dark (about 2 min, the window comes to the front)
cd FileeCore && swift test
```

## Rules for this repo

- Push every change: `git add -A && git commit && git push`. This fork's remote (`origin`): `github.com/djspiceroute/filee`. Upstream (`ndeville/filee`) is a separate remote, fetched but never pushed to — see "Syncing with upstream" below.
- Run `swift test` and `python3 qa.py` before a commit. Both must pass.
- Never point a QA run that writes at real folders. `qa.py` builds fixtures. For timing runs on real folders, set `FILEE_READONLY=1`.
- QA runs in the background: it never activates Filee, keeps its window at 1400x900 (not resizable, so Amethyst doesn't tile it), drops real key presses, and uses a private pasteboard. Keep it that way: DJ works while QA runs.
- Never navigate QA to `~/Downloads`, `~/Desktop` or `~/Documents`: macOS asks DJ for permission (TCC).
- `build.sh` reads the signing identity from `$FILEE_SIGN_IDENTITY` or `.private/signing.env`, so a fork signs with its own certificate. The identity isn't secret (every signed app shows it, `codesign -dv`), but it stays out of the code for that reason. What is secret: the certificate's private key, the Apple ID password and the notarisation credentials. Those never go anywhere near the repo.
- Nothing personal in tracked files: no client or employer names, no personal folders or scripts as defaults, no brand logos. Those go in `~/.filee/` or `.private/`.
- Screenshots come from `screenshots.py` only, never from DJ's real Filee: real folders, volumes and favourites must not show. The demo shows fake volumes (`demoVolumes`) for the same reason.
- Builds sign with the identity in `.private/signing.env` when it's there (hardened runtime), else ad hoc. DJ's Mac has no `.private/signing.env` yet (22nd December 2026), so its builds are ad hoc: fine for QA and screenshots, but macOS may ask for folder access again after a rebuild. A stable signature keeps the Files and Folders grants. The bundle id is still upstream's `com.nicolasdeville.filee` (`project.yml`): changing it resets folder grants and the toolbar layout, so leave it unless builds are published.
- The app icon is the Path chevrons on indigo (DJ, 20th December 2026, final): no edelweiss, no name, no NicAI layout. Don't redraw it. The title bar shows the same chevrons as a template symbol, not the icon.
- Every configuration window or panel is resizable, scrolls instead of clipping, has a minimum size, and remembers its size in `state.json` (`panelSizes`, via `AppDelegate.panelSize` and `rememberPanelSize`). Settings lists its 8 sections in a sidebar with a search field (DJ, 21st December 2026: no toolbar tabs, which hid behind »). A new setting: a key in `Settings`, 1 `Item` in `SettingsCatalog`, 1 control in `SettingsWindow.buildControls`; never a new section. Add one only for something visible or a matter of taste (DJ, 22nd December 2026).
- ⌘H goes to the home folder, not Hide Filee (kept from upstream, 13th October 2026): the Hide menu item has no key.
- ⌘↓ selects the last item (kept from upstream, 14th October 2026), not Open: ↩ opens.
- ⌘O opens the path bar, like ⌘L and ⌘G (kept from upstream, 27th October 2026): a folder path opens the folder, a file path selects the file in its folder. ↩ alone opens the selection.
- ⌘I is Get Info (kept from upstream, 24th October 2026). ⌃⌘I, the old key, still works.
- ⌥⌘↑ shows the enclosing folder in the other pane (kept from upstream, 15th October 2026). ⌥⌘← and ⌥⌘→ stay Collapse All and Expand All.
- ⌘0 resets the zoom to the default size (`fontSize`, 14 pt). ⌘B, not ⌘0, toggles the sidebar. Tab names use the file list font and zoom with it.
- ⇧⌘F adds or removes the folder in Favourites and ⌥⌘F goes to Favourites in the sidebar (kept from upstream, whose global App Shortcuts used those keys for Find and Bring All to Front: Filee has neither menu item, so they reach the key map).
- ⌘D and ⌘F are Copy and Paste through upstream's global App Shortcuts (macOS System Settings > Keyboard > App Shortcuts; without them the 2 keys do nothing in Filee) on the **Edit > Copy** and **Edit > Paste** menu titles. Never bind ⌘D or ⌘F in the key map, never rename those menu items.

## GitHub checks

A pull request runs the build, the unit tests, the release script and only the QA suites its files map to (`qa_map.json`, read by `qa_scope.py`; `.github/qa_parallel.sh` runs 3 suites at a time). A push to `main` runs every suite. The run's summary on GitHub lists each file and what it asked for.

- A file that isn't in `qa_map.json` runs everything: that's what shared code (`Pane`, `BrowserWindow`, `Config`, `Transfer`…) should do, so leave it out.
- **A new feature**: add its suite to `full` (or `mac_only` when GitHub's Macs can't run it) and its own files to `files`, with every suite that drives them. Until then its files run everything. `qa_scope_test.py` fails while a suite of `qa.py` isn't in either list, or an entry matches no file.
- `qa.py` is compared suite by suite: new steps run their own suite, a change to the shared runner or fixtures runs everything. Added lines in `QAHarness.swift` run nothing extra; a changed or removed line runs everything.
- A PR can't shrink its own checks: the entries on `main` count too.
- Run the full QA on a Mac before a wave merges, including the `mac_only` suites the summary names: a smaller check can miss a side effect somewhere else.

## Syncing with upstream

`upstream` (`github.com/ndeville/filee`) is fetched, never pushed to. A weekly scheduled GitHub Action (`.github/workflows/sync-upstream.yml`) fetches it and, on new commits, merges into a throwaway branch: a clean merge opens a PR (gated by the existing required `test` check), a conflicting one opens an Issue. It never pushes a merge to `main` on its own.

- Merge, don't rebase: `main` is already pushed and shared.
- `CLAUDE.md`, `README.md`, `CHANGELOG.md` are fork-specific: on conflict, keep the fork's version, fold in only genuinely new upstream content by hand.
- `assets/benchmark/results.json` and the 2 SVGs are this machine's measurements: on conflict, keep the fork's own (`git checkout --ours assets/benchmark/`). Never take upstream's numbers.
- A clean merge doesn't prove the build still works: run `swift test` and `python3 qa.py` after every merge, same as any other commit. Regenerate the Xcode project (`build.sh` does this) rather than trusting a stale one — a merge can add source files `project.yml`'s globs don't yet cover.
- The installed app doesn't update itself (no Sparkle, no notarisation yet): after a sync lands on `main`, `git pull && ./build.sh --test --install`.

Agents (Claude Code and other scripts) drive Filee through the `filee` CLI (`filee.py`, linked at `~/.local/bin/filee` by `build.sh --install`). Every command takes `--json` and prints 1 JSON document; errors carry `ok: false`, `error` and `hint`, with exit codes 1 (error), 2 (usage), 3 (refused) and 4 (Filee isn't running). Writes go through `filee://` URLs opened in the background with the running copy (`open -g -a`) and a request id, and the CLI confirms each one through `~/.filee/run/live.json`, which the app rewrites on every navigation, selection and transfer. Nothing comes to the front unless the command has `--show`.

```bash
filee describe --json                 # every command, with its effect (read or write)
filee status --json                   # running, active_path, selection_count, transfers, stack
filee selection --json                # the selected paths in the active pane
filee reveal ~/Projects/report.pdf --json  # the file selected in its folder, in the active pane
filee new-tab ~/Projects --json       # a new tab in the active pane
filee stack-add a.txt b.txt --json    # add files to the drop stack
filee tabs --json                     # every pane's tabs
```

## Environment variables

| Variable             | Effect                                                               |
| -                    | -                                                                    |
| `FILEE_HOME`         | Config folder instead of `~/.filee`                                  |
| `FILEE_READONLY`     | `1` blocks every file change                                         |
| `FILEE_QA`           | Path to a QA script (JSON steps); see QAHarness                      |
| `FILEE_QA_OUT`       | QA report and screenshots folder                                     |
| `FILEE_QA_KEEP_OPEN` | `1` keeps the app open after the script                              |
| `FILEE_QA_CONFLICT`  | `keepBoth`, `replace` or `skip`: answers name conflicts without a dialog |
| `FILEE_QA_PERF_SCALE` | Multiplies `qa.py`'s time budgets (CI's Perf workflow sets 2; memory limits don't scale) |
| `FILEE_PROFILE`      | `1` logs the time of each listing, sort, view and launch phase       |
| `FILEE_DEBUG_KEYS`   | `1` logs how the key map resolves each key press                     |
| `FILEE_OPEN_TOOL`    | `filee` CLI: the `open` command (QA uses a fake)                     |
| `FILEE_QA_MACOS`     | Under QA only: the macOS version Filee acts on (`27.4`), to test the per-release fallbacks |
| `FILEE_SEARCH_ENGINE` | `spotlight` or `walk`: forces disk search's engine (the whole Mac is always Spotlight) |

## AppKit lessons (don't undo these)

- `Theme.settings` is read on the main thread only: background work gets values passed in, sizes use `Format.sizeStyle`. A QA run
  fails with a `settingsThread` step that names the place.
- Since macOS 14, views don't clip to their bounds. A view that fills `dirtyRect` in `draw(_:)` paints over its neighbours: `ColorView` fills `bounds.intersection(dirtyRect)` and sets `clipsToBounds`.
- `NSOutlineView` can't remove its outline column: add the new columns first, set `outlineTableColumn`, then remove the old ones.
- A column view's table finds its column by index: append the column to `columns` before `reloadData`.
- `String.compare(options:)` and `localizedStandardCompare` cost 250 ms on 10,000 names. Sorting uses `NaturalOrder` keys built once per item; the filter reuses them.
- Column auto-size measures the 150 longest names and a sample of 300 rows for the other columns. Measuring every row cost 77 ms on 10,000 files.
- `getattrlistbulk` packs directory attributes only for folders and file attributes only for files. `ATTR_CMN_ERROR` sits right after the returned-attributes set, before the name.
- Mounted volume names and free space can take 150 ms on network shares: the sidebar loads them in the background.
- Layer colours (`layer.backgroundColor`) are fixed CGColors: they don't follow a theme switch. `RootView.viewDidChangeEffectiveAppearance` sets them again through `appearanceChanged()`. A new layer colour must be added there.
- `NSTableView.style = .sourceList` sets the layer opacity of each row's text and icons to 0.5 in a window that isn't the front
  one (names fell to 2.9:1). The sidebar is `.inset`, which looks the same here: Filee draws its own rows and selection.
- The window uses a full-size content view, a transparent title bar and the top bar as its unified toolbar: a flat strip (`topStrip`) sits under it at y=0 with the title bar's height (`titleBarHeight`, from `contentLayoutRect`, observed), and everything else starts below it. QA screenshots (`cacheDisplay`) draw the theme frame, toolbar included, but not its glass or the traffic lights; the `windowShot` op asks qa.py for `screencapture -l` (needs Screen Recording for the terminal). That takes the window alone, so its glass paints a grey patch that isn't on screen: the glass suite composites the window over its backdrop with ScreenCaptureKit (`COMPOSITE_SOURCE`). A picture taken during a slide stops it for 0.4 s: judge a slide by a step without a "shot".
- The top bar's capsules are plain NSToolbarItems whose view draws its own buttons (`TopBarSegments`): macOS 26 and later draw each NSSegmentedControl and NSButton with a bezel through SwiftUI, and the bar's cost 35 ms of the start and 5 MB. The toolbar puts the glass behind the item by itself (`isBordered`). Its order is autosaved in user defaults, except under QA (`FILEE_QA`), which shares Nic's defaults domain.
- Never draw `NSApp.applicationIconImage` or a raw `NSWorkspace` icon in the window: AppKit decodes its 1024 px representations and the footprint grew 35-65 MB (budgets failed). The top bar uses the chevron symbol (`Icons.titleBarSymbol`, a 1 KB SVG); sidebar icons go through `Icons.small` (a 64 px bitmap).
- Plain keys go to the sidebar while it has the keyboard: `Keymap.handle` steps aside for `SidebarOutline`, else ↩ would open the pane's selection.
- The sidebar outline draws its own chevrons and indents (`SidebarOutline`): `frameOfOutlineCell` is zero and every cell gets the full row width.
- `cacheDisplay` (QA screenshots) draws the inactive pane's 85% alpha as grey. The real window is correct.
- Square windows (`windowCorners`): macOS 26 has no public API. `FileeWindow` and `FileePanel` answer AppKit's private `_cornerMask`
  with a 3 px square image; `_cornerMaskChanged` applies a change live. Overriding `_cornerRadius` on the window does nothing, and
  swapping the theme frame's class crashes (NSDynamicProperties). Every Filee window and panel must use these 2 classes.
  The override is gated by macOS version (`MacOSCompat.squareCornersAllowed`: 26.0 up to, not including, `squareCornersUntested`,
  27.4 today): `WindowCorners.install()` adds `_cornerMask` to the 2 classes at launch with `class_addMethod`, only there and
  only if NSWindow still has the method. Elsewhere there is no override at all (the system's own rounded corners) and Settings greys
  Square with a line saying why. To allow a new macOS: run `qa.py --only macos27` on it, then move `squareCornersUntested` up.
  `macos27-fallback` runs the same checks as on an untested release (`FILEE_QA_MACOS=27.4`, read only under QA).
- macOS 27 hides menu item images unless the app sets `NSMenuItem.preferredImageVisibility`. `MenuImages` sets it on every item as it
  joins a menu (NSMenu's did-add-item notification): hidden in the menu bar's tree, visible anywhere else (right-click and pop-up
  menus). It goes through key-value coding, so the build doesn't need the macOS 27 SDK and does nothing on macOS 26.
- SMB shares report 0 for `volumeAvailableCapacityForImportantUsage` and have no Trash (`trashItem` throws `CocoaError.featureUnsupported`).
  Free space falls back to `volumeAvailableCapacity` (`URL.volumeFreeSpace`); Move to Trash asks before it deletes for good.
- List and column icons go through `Icons.small` (64 px bitmaps); only thumbnails ask for the raw icon (`large: true`). A folder
  with apps, libraries and many file kinds cost 60 MB in decoded raw icons (worst suite, 7th November 2026).
- Layer colours set outside `draw` resolve with the Mac's appearance, not Filee's pinned theme: resolve them inside
  `effectiveAppearance.performAsCurrentDrawingAppearance` and again in `viewDidChangeEffectiveAppearance` (`TabStrip`).
- A row view needs an `identifier`: AppKit keeps every row without one that it ever took out of a table (`_rowViewPurgatory`). Make rows with
  `reusedRow` (`FileRowView.reused(in:)`), and reset them in `prepareForReuse`.
- A name can hold a line break: 1-line labels show `name.singleLine` (⏎), never the raw name.
- `reloadData` in the list loses the selection: `Pane.styleChanged` selects the same paths again (zoom, settings.json).
- `Icons.symbol` images are proxies (`NSImage(size:flipped:drawingHandler:)`, `cacheMode = .never`) that draw the current icon
  set at each redraw: a Settings change only redraws the windows (`Icons.symbolSettingsChanged`), no view sets its image again.
  A duotone feature icon isn't a template (2 colours): `paint` tints each layer through its own bitmap, because `.sourceIn`
  straight into the view would wipe what's under it. `NSButton.symbolConfiguration` does nothing to these images.

## Facts

- 21st December 2026: QA's `memoryBelowMB` checks `AppDelegate.memoryHeld()` (footprint minus malloc's freed-but-kept
  memory: the footprint outside malloc's regions plus malloc's in-use bytes), not the raw footprint. size_allocated - size_in_use
  is not that: it counts freed pages macOS already took back, and read 0 MB. A 2x QA screenshot is a 20 MB bitmap; freed, it stayed in the footprint and failed
  the menus suite at 162-165 MB with 44 MB live (`heap`). The paste-Undo blamed for it cost 0.7 MB.

- 15th December 2026 (DJ's choice): the idle budget with 2 panes and 5 tabs is 125 MB, not 120 MB. The command bar and
  preview measure 119-123 MB right after the 10,000-file folder step (main: 116-118 MB), and the same build moves about 4 MB
  from hour to hour (freed malloc memory). SF Symbols go through `Icons.symbol` (cached): an image per button cost 2-5 MB.
- 10th October 2026, measured with `qa.py`: launch 140-220 ms, 10,000-file folder listed in 66-83 ms (11 ms of system calls), filter keystroke 7-8 ms, 72 MB footprint idle with 2 panes and 5 tabs. Path Finder: 305 MB footprint.
- Real folders, read-only run: a mail export folder on Dropbox (21,361 files) lists in 250 ms (90 ms system calls on Dropbox), filter 54 ms, footprint peaks at 160-190 MB and settles at about 112 MB after leaving it. Freed malloc memory isn't returned by `malloc_zone_pressure_relief`.
- 14th November 2026, `benchmark.py` (folders of 10,000 files, median of 5, ForkLift not installed): launch to files on
  screen 607 ms (Path Finder 4.3 s), open a folder 230 ms (Finder 1.4 s, Path Finder 1.8 s), memory 70 MB (Finder 94 MB,
  Path Finder 172 MB). Measured from the screen (ScreenCaptureKit + Vision OCR), so the probe never slows the app it times.
  Path Finder and ForkLift (Setapp installs) hang at launch, with no window and no menu bar, until Setapp's own daemon
  answers their license check: `benchmark.py` starts Setapp.app first when either is a Setapp install.
- Filee's open time: the open event arrives about 100 ms after `open`, the listing and view take about 110 ms, then about 250 ms
  pass before the next main-queue turn (layout and display of the new rows). That last part is the place to make it faster.
- `~/Dropbox` is now a symlink into `~/Library/CloudStorage/Dropbox` (Dropbox on File Provider, R7 spike, 21st December 2026),
  like Google Drive, OneDrive and Proton Drive. The public ubiquitous URL keys answer for all of them, even with the
  provider's app quit; cloud-only items carry `SF_DATALESS`. Cloud status (SPEC 3.4.1) reads only on-screen rows: 1.7 ms a file.
- Notarisation needs a `notarytool` keychain profile, not set up yet. Local builds run without it.
