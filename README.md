<div align="center">

<img src="assets/screenshots/icon.png" width="128" height="128" alt="Filee app icon: 3 white chevrons on indigo">

<h1>Filee</h1>

<p><strong>A fast, native file manager for macOS, built for the mouse as much as the keyboard.</strong><br>
2 panes, a clickable path, a full right-click menu, a transfer queue that survives a crash, and no third-party packages.</p>

<p>
<img src="https://img.shields.io/badge/macOS-26%2B-111111?logo=apple&logoColor=white" alt="macOS 26 or later">
<img src="https://img.shields.io/badge/Apple%20silicon-native-111111" alt="Native on Apple silicon">
<img src="https://img.shields.io/badge/Swift%206-AppKit-F05138?logo=swift&logoColor=white" alt="Swift 6 and AppKit">
<img src="https://img.shields.io/badge/dependencies-0-2ea44f" alt="No dependencies">
<a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-4b4fc4" alt="MIT licence"></a>
</p>

<p>
<a href="#about-this-fork">About this fork</a> ·
<a href="#features">Features</a> ·
<a href="#build-and-install">Build and install</a> ·
<a href="#daily-keys">Daily keys</a> ·
<a href="#configuration">Configuration</a> ·
<a href="#credits-and-licence">Credits and licence</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/hero-dark.png">
  <img src="assets/screenshots/hero-light.png" alt="Filee with 2 panes: a project folder as a tree list on the left, photos as thumbnails on the right, and the sidebar with favourites, locations, volumes and the drop stack">
</picture>

</div>

## About this fork

This is a fork of [Filee by Nicolas Deville](https://github.com/ndeville/filee), a keyboard-first Mac file manager he built to replace Path Finder. This fork keeps its fast core (folder listing, copies, tabs, the palette) and takes it in another direction: Windows Explorer's spatial clarity and mouse-driven workflows on top of native macOS speed. Every command has a button, a menu item or a drag, not only a key.

This fork is developed independently. Nicolas Deville hasn't reviewed or endorsed it, and he isn't responsible for it: send questions and issues about this version here, not upstream. Changes made in the fork are listed in [CHANGELOG.md](CHANGELOG.md).

## Why Filee

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/benchmark/benchmark-dark.svg">
  <img src="assets/benchmark/benchmark-light.svg" alt="Benchmark on folders of 10,000 files, Apple M2 Pro, macOS 27.2.1, median of 5 runs. Launch: Filee 607 ms, Path Finder 4.3 s, Finder always running. Open a folder: Filee 230 ms, Finder 1.4 s, Path Finder 1.8 s. Memory: Filee 70 MB, Finder 94 MB, Path Finder 172 MB. App size: Filee 2.4 MB, Finder 31.4 MB, Path Finder 83 MB. ForkLift not installed on this machine.">
</picture>

`benchmark.py` measured these numbers on an Apple M2 Pro running macOS 27.2.1, opening each app on folders of 10,000 files and reading the screen with OCR to find the moment the first files show. It never touches the apps it measures. To measure on your Mac, run `python3 benchmark.py`.

- Filee reads folders with `getattrlistbulk`, copies with `copyfile` (an instant clone on APFS) and draws with AppKit.
- No third-party packages, no telemetry. It only uses the network when you connect to a server.
- It never deletes a file for good unless you ask it to: files go to the Trash, and a move removes its original only once the copy is whole.

## Features

### Browse

- **2 panes, each with its own tabs, history and view.** Drag the divider to resize them (a double-click makes them equal), Swap Panes exchanges them, and a 1-pane layout is a click away.
- **4 views, remembered per folder:** a tree list that expands folders in place, Miller columns, thumbnails from 64 to 384 px, and the **Size Browser**, which shows where the space in a folder went, largest first, computed in the background.
- **A path you can click and drop on.** Each folder in the path is a button, its ▾ lists the folders beside it, a right-click gives its menu, and a file dropped on it moves or copies there. A click on the path turns it into a text field for a paste, which suggests folders as you type, recent ones first.
- **Git at a glance:** inside a repository the path bar shows the branch, and changed files carry a small tag (M, A, U). Read only, worked out in the background, with a switch in Settings.
- **The drive bar** above each pane lists every mounted drive: a click goes back to the last folder you used on it, a drop copies onto it, ⏏ ejects it.
- **Sort per folder:** each folder keeps its own sort (up to 2 columns: Shift-click a second heading or use View > Then Sort By), Downloads opens newest first, and Sort By says where a folder's sort comes from.
- **Group By** in the list: by kind, date modified, size or Finder tag, under headers you can fold.
- **Compare Panes:** marks what's only in one pane, newer, older or different, with counts, Select Differences and Differences Only. Metadata only, never a sync.
- **Workspaces:** save both panes' tabs, views and layout under a name and open them again from the sidebar or the Window menu. Folders that moved or disks that aren't connected keep their tabs and say why.
- **Side preview:** a live Quick Look of the selected file with its kind, size, dates, dimensions, type and permissions.
- **Get Info** (⌘I): size and size on disk, dates, kind, where a download came from, tags, permissions you can change (with Undo), and SHA-256, SHA-1 and MD5 checksums that you can match against the clipboard.
- **Change details from the preview:** Finder tags, the comment, the default app and permissions, each with Undo.
- **New today:** a dot marks every file added to its folder today.
- **New arrivals glow once:** items that arrive by copy, move, download or another app glow softly for 2 s when first seen on screen, and offer **Undo** on hover (and in right-click) while still the next undo step.

### Find

- **Type to filter.** Type any letters and the folder narrows to fuzzy matches. The filter field in the top bar does the same.
- **Disk search** through Spotlight, with a query language (`ext:pdf modified:<7d in:~/Projects`), and a Names / Contents switch that looks inside files. Results are a tab: every file command works on them.
- **File-type filter on each tab:** PDF, PowerPoint, Word, Excel, Markdown, video or images, each button showing the icon of the app that opens that type on your Mac, with a short label.
- **Select by Pattern** (⌃⌘A): wildcards or a regular expression, with the count as you type, and Invert Selection.
- **Command palette** (⇧⌘P): every command with its key, your custom actions, favourites, recent folders and the files in the folder.

### Work with files

- **A right-click menu for everything:** Open With, Copy Path, New (folder, text file, blank Word, Excel or PowerPoint file, your own templates, any extension), Hide or Show File, Share, Copy to the other pane, Stage in Drop Stack, and an icon on every item.
- **Quick Actions by file type:** shrink or combine PDFs, convert, resize or remove the location from photos, and make a video smaller (1080p, 720p or 480p, with the estimated size). Only the actions that work on every selected file show.
- **A transfer queue:** 1 copy per disk at a time, copies to other disks alongside, with Pause, Resume, Move Up, Pause All, and a History tab that can Retry only what failed. An icon in the menu bar shows the progress while Filee is hidden.
- **A name-clash sheet** that shows both items side by side, with Skip, Keep Both, Keep Newer, Replace, and Merge for 2 folders.
- **Copy verification** (optional): a move to another disk is checked by checksum before the original goes.
- **Crash recovery:** if Filee quits mid-copy, the next launch shows what stopped and offers Resume or Remove Partial Copy. Quit and eject wait for running copies, or cancel them cleanly.
- **Drop stack:** collect files from several folders, then copy or move them all to 1 place, or drag them out.
- **Undo and redo** for rename, move, copy, new folder, Move to Trash and permission changes. The message after each one offers Undo.
- **Batch rename** with a live preview: sequences, find and replace with regular expressions, capture dates, case changes.
- **Zips open like folders:** double-click one to browse it read-only, preview files and copy them out; Extract All unpacks it next to the zip. Compress makes one.
- Delete Immediately (asks first), Connect to Server (SMB, AFP, NFS, FTP), and a terminal in the current folder.

### Sidebar and locations

- **Favourites as a tree**, with folder logos: put a `.filee-icon.svg` or `.filee-icon.png` in a folder and the sidebar shows it.
- **Locations:** iCloud Drive, Google Drive, Dropbox, OneDrive and Proton Drive with their own marks, and a badge on each cloud file that says whether it's synced, in the cloud only, uploading or in conflict. Download Now and Remove Download in the right-click menu.
- **Volumes** with free space and eject, **Recent folders**, **Finder tags** and **Workspaces**.
- **Per-folder access:** Filee never asks for Full Disk Access. A folder macOS keeps private shows a calm note and a Grant Access… button for just that folder.

### Look and feel

- **The top bar** is the window's own toolbar: Back and Forward, the folder, then capsules for views, sort, file actions, the drop stack and panes. Every button greys out when it can't run, names its command in its tooltip, and can show a label. Customize Toolbar rearranges it.
- **Light and dark** follow macOS, and the theme follows your macOS accent colour. Or pin a theme with ⌃⌘L.
- **Find Duplicates** in a folder or disk: choose the copy to keep, then move the others to the Trash with 1 Undo. Changed files stay safe; cloud-only files are left out.
- **Icons** from Phosphor, with Filee's own features in duotone accent. Optional **location colours** tint each pane by the place it shows.
- **Zoom** the file list and tabs with ⌘+ and ⌘-, your own fonts, square or rounded corners, and a global hotkey (⌃⌥⌘F).
- **Every key is yours:** `keybindings.json` uses the VS Code format.

### Custom actions

Run any program or script on the selection from a key, the palette or the right-click menu. Edit them in **Settings > Files and menus > Your own actions** (or **Filee > Custom Actions…**), with live checks and a preview, or edit `~/.filee/actions.json` by hand:

```json
{
  "name": "Optimise image (1920 px)",
  "command": ["/usr/bin/sips", "-Z", "1920", "{path}"],
  "extensions": ["jpg", "jpeg", "png", "heic"],
  "mode": "background",
  "each": true,
  "key": "ctrl+cmd+o"
}
```

`{path}`, `{paths}`, `{dir}`, `{name}` and `{stem}` fill in the selection. Commands run without a shell unless the action asks for one, and Filee never runs an action on its own.

## Screenshots

<table>
<tr>
<td width="50%" valign="top">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/palette-dark.png">
  <img src="assets/screenshots/palette-light.png" alt="The command palette with the commands that match copy, and their keys">
</picture>
<p align="center"><b>Command palette</b><br>⇧⌘P finds any command, folder or file.</p>
</td>
<td width="50%" valign="top">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/filter-dark.png">
  <img src="assets/screenshots/filter-light.png" alt="A folder of 81 files filtered to 6 invoices as the user types">
</picture>
<p align="center"><b>Type to filter</b><br>81 files down to 6 in 11 keystrokes.</p>
</td>
</tr>
<tr>
<td width="50%" valign="top">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/rename-dark.png">
  <img src="assets/screenshots/rename-light.png" alt="The batch rename sheet: 12 photos renamed with their capture date and a sequence number">
</picture>
<p align="center"><b>Batch rename</b><br>Capture dates and numbers, with a live preview.</p>
</td>
<td width="50%" valign="top">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/transfer-dark.png">
  <img src="assets/screenshots/transfer-light.png" alt="A copy in progress, with the file name, bytes copied and a progress bar">
</picture>
<p align="center"><b>Transfers</b><br>Every copy and move, with Pause and Cancel.</p>
</td>
</tr>
</table>

## Build and install

Filee has no download yet: you build it from source.

Requirements:

- macOS 26 or later on Apple silicon.
- Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- `rsvg-convert` (`brew install librsvg`), only to rebuild the app icon after you change its SVG.

To build Filee and copy it to `/Applications`, run:

```bash
./build.sh --install
open /Applications/Filee.app
```

Without a signing identity, `build.sh` signs the app ad hoc. It runs, but macOS asks again for folder access after each rebuild. To sign with your own Developer ID certificate, set the identity before you build (or put the line in `.private/signing.env`, which git ignores):

```bash
export FILEE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
```

### Make a release DMG

```bash
./release.sh --check   # what's set up: identity, notary profile
./release.sh           # build/release/Filee-<version>.dmg
```

With a Developer ID and a `notarytool` keychain profile, the DMG is signed, notarised and stapled. Without one, `release.sh` makes `Filee-<version>-adhoc.dmg`, which runs on your Mac but which Gatekeeper blocks on others. The script only makes files; it never uploads anything.

### Make Filee the default file viewer

To make "Reveal in Finder" in other apps open Filee, run `defaults write -g NSFileViewer com.nicolasdeville.filee` (the bundle id the project still uses). To go back, run `defaults delete -g NSFileViewer`. Settings > General has the same switch.

## Daily keys

Every one of these is also a button, a menu item or a right-click.

| Key             | Does                                 | Key           | Does                          |
| -               | -                                    | -             | -                             |
| Type letters    | Filter the folder (Esc clears)       | ⇧⌘P           | Command palette               |
| ↩               | Open                                 | ⌘↑ / ⌘↓       | Enclosing folder / last item  |
| Tab             | Switch pane                          | ⌘O, ⌘G or ⌘L  | Type or paste a path          |
| ⌘1 / ⌘2         | Single / dual pane                   | ⌘3 ⌘4 ⌘5 ⌘6   | Thumbnails / columns / list / sizes |
| ⌘C / ⌘X / ⌘V    | Copy / cut / paste files             | F5 / F6       | Copy / move to the other pane |
| ⌘R              | Rename (several: batch rename)       | ⇧⌘N           | New folder                    |
| ⌘⌫              | Move to Trash (⌘Z puts back)         | Space         | Quick Look                    |
| ⌘I              | Get Info                             | ⌥⌘S           | Search                        |
| ⌃⌘A             | Select by Pattern                    | ⌥⌘L           | Transfers                     |
| ⌘K              | Connect to Server                    | ⌃⌘T           | Terminal here                 |
| ⌘B              | Show or hide the sidebar             | ⌘+ / ⌘- / ⌘0  | Bigger / smaller / default    |
| ⌃⌘L             | Switch light or dark theme           | ⌘E            | Eject the volume              |

The full list is in **Help > Keyboard Shortcuts…** (`⌘/`), in the palette and in `SPEC.md` section 4.2.

## Configuration

Settings (⌘,) has 8 sections, and its search field finds each setting by name. Everything is also in `~/.filee/`, and Filee reloads the first 3 files when you save them.

| File               | Holds                                                                     |
| -                  | -                                                                         |
| `settings.json`    | Fonts, favourites, jumps, columns, views, sorts, colours, icons, corners  |
| `keybindings.json` | Your keys, in the VS Code format, on top of the defaults                  |
| `actions.json`     | Custom actions (also edited in Settings > Files and menus)                |
| `state.json`       | Windows, tabs, views and sorts per folder, workspaces, the drop stack     |

## Agent interface

Scripts and AI agents can drive Filee through the `filee` CLI (`filee.py`; `build.sh --install` links it at `~/.local/bin/filee`). Every command takes `--json` and prints 1 JSON document. Writes go through `filee://` URLs to the running app in the background, and nothing comes to the front unless the command has `--show`.

```bash
filee describe --json                      # every command, with its effect (read or write)
filee status --json                        # active folder, selection, transfers, stack
filee reveal ~/Projects/report.pdf --json  # select a file in its folder
filee new-tab ~/Projects --json            # a new tab in the active pane
```

## Develop

`SPEC.md` is the specification. `CLAUDE.md` holds the layout, the rules and the AppKit lessons, for you and for Claude Code.

```bash
cd FileeCore && swift test    # unit tests
python3 qa.py                 # end-to-end QA on fixture folders, about 2 minutes
python3 qa.py --only queue    # 1 suite (see CLAUDE.md for the list)
```

`qa.py` drives the real app in the background on folders it creates in `$TMPDIR/filee-qa`. It never touches your files and never takes the keyboard. `python3 screenshots.py` makes the screenshots above again from made-up projects, and `python3 benchmark.py` redraws the benchmark chart.

## Credits and licence

- **Original project:** [Filee](https://github.com/ndeville/filee) by Nicolas Deville, who wrote the core this fork builds on. [The story behind Filee](https://notes.nicolasdeville.com/nicai/filee/) is his.
- **Icons:** [Phosphor](https://phosphoricons.com) 2.1.1, MIT licence, in [LICENSES/Phosphor-MIT.txt](LICENSES/Phosphor-MIT.txt).
- **Blank PowerPoint file:** from [python-pptx](https://github.com/scanny/python-pptx), MIT licence, in [LICENSES/python-pptx-MIT.txt](LICENSES/python-pptx-MIT.txt).
- **Git status, path suggestions and Find Duplicates:** adapted from [Strata Files](https://github.com/cristipufu/strata-files) by Cristian Pufu, MIT licence, in [LICENSES/Strata-MIT.txt](LICENSES/Strata-MIT.txt).
- **Licence:** MIT. Copyright © 2026 Nicolas Deville, and the contributors to this fork. See [LICENSE](LICENSE).

Filee is not affiliated with Apple, Google, Dropbox, Microsoft or Proton. Their names appear only to say which cloud folders Filee can show.
