# ScratchNote

A tiny native macOS scratchpad that pops over everything with **⌥N** and hides again with **⌥N**.
Vim mode, live Markdown, a minimal dark design. Notes are plain `.md` files, saved automatically.

- Opens instantly over any app (even full-screen), without stealing focus from it
- Vim mode: motions, operators, text objects, visual mode, counts, `kj` to leave insert
- Live Markdown: the cursor line stays raw, every other line is rendered with its syntax hidden
- Several notes, each a plain `.md` file: `⌘N` starts one, `⌘L` lists them all
- A simple config file, no account, no network

Requires macOS 13 (Ventura) or later. Universal binary (Apple Silicon and Intel).

## Install

### Homebrew

```bash
brew tap newtowned/scratchnote https://github.com/Newtowned/ScratchNote
brew trust newtowned/scratchnote
brew install --cask scratchnote
```

`brew trust` is needed once: Homebrew 7 only loads casks from third-party taps you trust.
Update with `brew upgrade --cask scratchnote`.

### Direct download

1. Download `ScratchNote-x.y.z.zip` from the [latest release](https://github.com/Newtowned/ScratchNote/releases/latest).
2. Unzip it and move `ScratchNote.app` to `/Applications`.
3. The app is not notarized, so clear the quarantine flag once before opening it:

```bash
xattr -dr com.apple.quarantine /Applications/ScratchNote.app
```

### Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/Newtowned/ScratchNote.git
cd ScratchNote
./build.sh install
```

## Usage

Press **⌥N** to show or hide the note. `⌘W` or a click outside also hides it.
The note saves as you type; `⌘S` (or `:w`) saves it right away and shows "Saved" bottom left.
A pencil icon in the menu bar has: open the note, new note, show the file in Finder, edit the config, launch at login, quit.

### Notes

Every `.md` file in `~/Library/Application Support/ScratchNote/` is a note (change the folder with `notes_dir`).
Notes are saved as you type, and **⌥N** reopens the one you used last.

| | |
|---|---|
| `⌘N` or `:new` | Start a new note. The current one is kept; a new note gets its file once you type in it, and a note left empty is removed. |
| `⌘L` or `:list` / `:ls` | List all notes, newest first. `j` `k` or arrows to move, `gg` `G`, `Enter` to open, `Esc` to go back. |
| `⌘S` or `:w` | Save right away (shows "Saved"). |

New notes are named after the time they were created, like `2026-12-10 21.04.md`; the list shows each note's first line as its title.

### Vim

The note opens in INSERT mode. `Esc` or `kj` goes to NORMAL. The current mode shows bottom right.

| | |
|---|---|
| Motions | `h j k l w b e W B E 0 ^ $ gg G { } f F t T ; ,` with counts |
| Insert | `i a I A o O s S C` |
| Operators | `d c y` + motion, `dd cc yy`, `D Y x X r J ~ p P` |
| Text objects | `iw aw i" a" i' i( a( i[ i{ i<` … |
| Visual | `v V`, then `d y c x ~ u U o p` |
| Undo | `u`, `Ctrl-R` |
| Command line | `:w` save, `:q` hide, `:wq` / `:x` save and hide, `:new` new note, `:ls` list notes |

Yanks go to the system clipboard, and `p` pastes what you copied elsewhere.
`⌘C ⌘V ⌘X ⌘A ⌘Z` work too.

### Markdown

The line with the cursor stays raw, with its syntax dimmed. Move to another line and it is rendered, markers hidden.
Supported: headings, `**bold**`, `*italic*`, `~~strike~~`, `` `code` ``, fenced code blocks, `[links](url)`, lists, `- [ ]` / `- [x]` tasks, `> quotes`, `---`.

## Configuration

`~/.config/scratchnote/config.toml`, created on first launch (menu bar → **Edit Config…**). It is re-read every time the note opens, so no restart is needed. Problems in the file show in orange at the bottom left of the note.

```toml
hotkey = "option+n"            # modifiers (cmd, option, ctrl, shift) + key
vim = true
start_mode = "insert"          # or "normal"
insert_escape = "kj"           # "" = Escape only
insert_escape_timeout = 300    # ms
font = ""                      # empty = SF Mono
font_size = 14
line_spacing = 1.3
accent = "system"              # or a hex color like "#7AA2F7"
width = 640
height = 400
markdown = true
close_on_click_outside = true
notes_dir = "~/Library/Application Support/ScratchNote"   # every .md file here is a note
```

Older configs with `note_path` still work: its folder becomes the notes folder.

## Uninstall

```bash
brew uninstall --cask scratchnote          # add --zap to also delete the note and config
```

Without Homebrew: quit it from the menu bar and delete `/Applications/ScratchNote.app`.

## Development

```bash
./test.sh                  # vim engine, Markdown parser and config tests
./build.sh install         # build and install locally
./release.sh 1.0.1         # tests, universal build, GitHub release, Homebrew cask update
```

## License

MIT
