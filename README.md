| ⌥⌘F | Search notes & tasks |
# ClayMore

A lightning-fast notes + kanban app for macOS.
Open it, start typing — the cursor is already in your note.

![ClayMore](docs/screenshot.png)

- **Native** Swift + AppKit. No Electron, no web views, no dependencies.
- **Small**: the whole app is ~600 KB.
- **Fast**: first frame in ~185 ms on a cold launch, and reopening is instant (it stays running when you close the window).
- **Local**: everything is stored as plain files on your Mac. No account, no network access.

## Install

Requires macOS 13 (Ventura) or later. Works on Apple Silicon and Intel Macs.

### Option 1 — Download

1. Download `ClayMore.zip` from the [latest release](https://github.com/canberkyigit/ClayMore/releases/latest).
2. Unzip it and drag **ClayMore.app** into your **Applications** folder.
3. Open it. Because ClayMore isn't notarized by Apple, macOS blocks the first launch:
   - Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to the ClayMore message. You only need to do this once.
   - Or, from Terminal: `xattr -dr com.apple.quarantine /Applications/ClayMore.app`

### Option 2 — Build from source

Building on your own Mac skips the Gatekeeper prompt entirely.

```bash
xcode-select --install          # Xcode Command Line Tools, if you don't have them
git clone https://github.com/canberkyigit/ClayMore.git
cd ClayMore
./build.sh install              # builds and copies ClayMore.app to /Applications
```

To update later: `git pull && ./build.sh install`.

## Features

**Board**
- Three columns: Todo, In Progress, Done. Drag cards between them.
- Each task has a name, an optional description, and a priority (shown as a colored stripe).
- *Mark all done* at the top of Done moves every task there (only those the search shows, if you're searching). ⌘Z puts them back.
- Done clears itself: tasks go to the archive after 7 days there. Turn it off in the menu: *Archive → Archive Done Tasks After 7 Days*.
- A description with a checklist shows how much of it is done, like 3/5.
- Archive finished work: right-click the Done column → *Archive All Done Tasks*. It's in the archive's *Tasks* tab.

**Notes**
- A list of notes next to a plain-text editor. A note's first line is its title.
- Autosaves as you type. A new note joins the list once it has a title; empty notes disappear when you leave them.
- Deleting a note (⌫ in the list, or right-click) asks nothing: it moves to the archive, and ⌘Z brings it back.
- Pin notes to the top of the list (right-click → *Pin to Top*).
- Lists continue on Return: `-item`, `- item`, `* item`, `1. item`, `- [ ] item`. Return on an empty item ends the list.
- Checklists: click the box of a `- [ ] item` line to tick it, in notes and in task descriptions. It's still plain text: `- [x] item`.
- Links (`https://…`, `www.…`) become clickable: ⌘-click opens one, a plain click edits it like any text.

**Images in notes**
- Paste a copied image or screenshot with **⌘V**, drop one on the line you want, or right-click a line → *Insert Image…* (**⇧⌘I**). It goes below that line.
- Large images are scaled down to fit, and only loaded as large as they're shown; the file itself isn't changed. Point at one and drag the dot on its corner to resize it (double-click the dot for the automatic size). Double-click the image to open it full size.
- The note stays plain text: images are kept in `notes/images/`, and the text refers to them as `![](images/….png)`, or `![|300](images/….png)` once resized to 300 points wide.

**Files**
- Drop any other file on the window or the Dock icon to open it as a note, whatever its extension. Files that aren't text open as a hex dump. The original file isn't changed.
- **⌘S** saves the open note as a file anywhere on your Mac. Its images go in an `images` folder next to it.

**Images on tasks**
- Drop an image on a card, select the card and paste one, or right-click → *Add Image…*. The card shows a preview; open the card to see it in full, resize or delete it.
- Dropped on an empty part of a column, an image becomes a new card.

**Archive**
- The button at the top right opens the archive: deleted notes, and deleted or archived tasks, with a preview. *Restore* puts one back where it came from; *Delete* there is permanent.
- The search box searches the archive while it's open. Esc closes it.

**Workspaces**
- Keep work and personal things apart: each workspace has its own board, notes and archive. The button left of the archive shows which one is open; click it to switch, or to add, rename or delete one. **⌘1**–**⌘9** switch directly.
- What you already have is the first workspace, *Main*. Rename it as you like.
- Right-click a note or a card → *Move to Workspace*. Its images go along.
- Deleting a workspace asks first and moves its folder to the Trash. The first one can't be deleted.
- ⌘Z doesn't reach back past a switch; what you deleted is still in that workspace's archive.

**Notes ↔ tasks**
- Drag a note onto a column to turn it into a task (first line → name, the rest → description, images included). The note is kept.
- Drag a card onto the note list to turn it into a note: its title becomes the first line, then an empty line and the description. The card leaves the board; ⌘Z brings it back.
- Select several lines, right-click → *Create N Tasks, One per Line*: each becomes a card in Todo. An image goes with the line above it.
- Select text in a note and press **⌘T** (or right-click → *Create Task*) to add it to Todo.
- Right-click a note → *Show in Finder*: notes are plain .txt files.

**Everywhere**
- Right-click a note or a card → *Info* shows when it was created and last edited.
- Drag the bar between the board and the notes all the way to one side to hide that side: ClayMore becomes just a notes app, or just a board. Drag in from the same window edge, or click there, to bring it back; a glowing line marks the hidden side, blue on the left for the board and red on the right for the notes. With both open, a gold one runs between them. ⌘N / ⌘B and ⇧⌘N / ⌘J also bring back the side they need.
- **⌃⌥C** brings ClayMore to the front from any app — or hides it.
- **Search** at the top filters notes (title and text) and cards as you type. It ignores case and accents, so `isik` finds “Işık”. Each note shows the line that matches below its title. What matches in other workspaces and in the archives is listed below the notes; click it to go there. ↩ opens the first matching note, ↓ jumps to the results, esc clears. **⌥⌘F** jumps there.
- Every time the window opens, the cursor is in your note, ready to type. After you close the window or quit, it opens on a fresh note; the previous one is saved in the list.
- **ClayMore → Launch at Login** starts it hidden when your Mac starts, so even the first open of the day is instant.
- Follows the system light/dark appearance.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌃⌥C (global) | Show / hide ClayMore |
| ⌘N | New task |
| ⇧⌘N | New note |
| ⌘J / ⌘B | Jump to notes / board |
| ⌘T | Create a task from the selected note text |
| ⇧⌘A | Open / close the archive |
| ⌘1 – ⌘9 | Switch to a workspace |
| ⇧⌘I | Insert an image |
| ⌘S | Save the open note as a file |
| ⌘F | Find in note |
| ⌘+ / ⌘− / ⌘0 | Note text size |

In the **"Add task" field**: ↩ adds the task, ⌘↩ adds it and opens it to write a description.

On a **selected card**:

| Key | Action |
|---|---|
| ↩ or double-click | Edit |
| ⌫ | Delete: moves to the archive (⌘Z to undo) |
| ⌘← / ⌘→ | Move to the previous / next column |
| ← → ↑ ↓ | Move between columns and cards |

## Your data

Everything lives in `~/Library/Application Support/ClayMore/`:

| File | Contents |
|---|---|
| `board.json` | Tasks |
| `notes.json` | Note list (titles, order, pins) |
| `notes/*.txt` | One plain-text file per note |
| `notes/images/` | Images in notes |
| `archive.json` | Archived and deleted tasks |
| `archived-notes.json` | Which notes are deleted (their text stays in `notes/`) |
| `workspaces.json` | Names of the workspaces, and which one is open |
| `workspaces/<id>/` | Every workspace but the first, each with the files above |

Notes are ordinary `.txt` files, so you can open them with any editor. Time Machine backs this folder up like the rest of your home folder.

If something can't be saved, say because the disk is full, a warning stays at the bottom of the window and ClayMore keeps trying; it asks before quitting with unsaved changes. A note that can't be read is never taken for a blank one, and a list that can't be read is kept as `….unreadable-….json` instead of being written over.

## Development

```bash
./build.sh          # build/ClayMore.app for this Mac
./build.sh install  # build and copy to /Applications
./build.sh dist     # universal (Apple Silicon + Intel) build + build/ClayMore.zip
./build.sh debug    # build with the dev hooks in Sources/DebugHooks.swift
./build.sh test     # build and run the tests in Tests/
```

The app is a handful of files in `Sources/`, built directly with `swiftc` — no Xcode project. Views are laid out by hand and cards are drawn directly rather than built from subviews, which keeps launch and scrolling fast.

The tests drive the real views and store against a throwaway data folder, so they never touch your notes. Each suite (`save`, `search`, `ux`, `tasks`, `recovery`, `checklists`, `board`, `speed`, `files`, `images`, `archive`, `click`, `workspaces`, `safety`, `elsewhere`) runs in its own process; the last seven launch the full app, so its window flashes up and takes focus for a moment.
