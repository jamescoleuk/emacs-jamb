# Jamb

Jamb is a native Mac file sidebar for Emacs. It shows the folders of a frame in a real Mac file tree beside the text. The jamb is the side of a window.

![An Emacs window with a native Mac file tree on the left and a toolbar in the title bar](screenshots/sidebar.png)

macOS draws the tree, so it follows the light or dark look of the window. The toolbar in the picture is [Lintel](https://github.com/jamescoleuk/emacs-lintel).

## Requirements

- A Mac with Apple silicon and macOS 26 or later.
- Emacs 31.1 or later, built with `--with-ns` and `--with-modules`. The `emacs-plus@31` formula for Homebrew has both.

You do not need Xcode.

## Install

Jamb needs [Sash](https://github.com/jamescoleuk/emacs-sash), which keeps the folders of each frame. Install Sash first. With the package manager that comes with Emacs, put this in your `init.el`:

```elisp
(use-package sash
  :vc (:url "https://github.com/jamescoleuk/emacs-sash" :rev :newest))

(use-package jamb
  :vc (:url "https://github.com/jamescoleuk/emacs-jamb" :rev :newest)
  :demand t
  :bind (("C-c t t" . jamb-toggle)
         ("C-c t f" . jamb-focus)))
```

With Elpaca, replace the two `:vc` lines with these:

```elisp
  :ensure (:host github :repo "jamescoleuk/emacs-sash")
  :ensure (:host github :repo "jamescoleuk/emacs-jamb")
```

Then restart Emacs.

The package has a part in Swift, which is a compiled module. A module is a file of machine code that Emacs loads into itself. The first time you show the sidebar, the package downloads the module from the GitHub release. If the SHA-256 checksum matches the one in `jamb.el`, the package loads the module. If not, it deletes the file and reports an error. To run your own build instead, see [Build the module](#build-the-module).

## Show it

`M-x jamb-toggle` shows or hides a tree of files beside the text. The first time, it opens the project that `project.el` finds for the file in the selected window. Each frame has its own sidebar, so two frames can show two projects.

When you change to another file, the sidebar selects it. If the file is in none of the folders, the tree stays as it is. A card below the tree then shows the file and its project. One button on the card adds that project to the sidebar, and the other one opens it.

Click a file to show it, and click two times to go to its text. Click a folder to open or close it. When the pointer is over the name of the project, three buttons show: New File, New Folder and More.

If you rename a file or a folder, the buffers that show its files follow it. Text that you did not save stays in the buffer. If you move a file to the Bin, its buffer closes, unless it has text that you did not save.

## Use the menu

Right-click a row to open the menu. The More button and the `?` key open it too. It is an ordinary menu of the Mac, and it shows the key of each command, so you can learn the keys there.

The keys also work while the menu is open. For example, `m` marks the file, `C-n` and `C-p` move, and `C-g` closes the menu.

The first line names what the menu acts on. If you right-click a marked file, that is all the marked files. If you right-click another row, that is this row alone. The menu shows only what fits the row. For example, Sort by Date, Open Folder and Close Folder are in the menu of the project name.

A choice from the menu is clear, so Move to Bin and Compress do not ask first. Move To, Copy To and Open Folder ask with the folder window of macOS.

If you use [Casual](https://github.com/kickingvegas/casual), its menus are often on `C-o`. This gives the sidebar the same key:

```elisp
(keymap-set jamb-map "C-o" #'jamb-open-menu)
```

To change the menu or the buttons, set `jamb-menu` or `jamb-buttons`. If you do not want buttons, set the second to `nil`.

## Choose the folders

Only you change the folders of a sidebar. These commands act on the current frame:

| Command | Result |
| --- | --- |
| `jamb-open-folder` | Show only this folder. |
| `jamb-add-folder` | Show this folder below the ones that are there. |
| `jamb-remove-folder` | Close a folder. Its files stay on the disk. |

From the keyboard, the first two ask in the minibuffer. If you close the last folder, the sidebar offers your recent projects.

## Use the keyboard

A click in the sidebar makes the keys act on it, and so does `M-x jamb-focus`. The selected row then has the accent colour of your Mac. One click on a file shows it, and the keys stay in the sidebar. Two clicks on a file, or `RET`, take you to the text.

The keys are the keys of Dired, with the same prefix arguments:

| Key | Action |
| --- | --- |
| `n`, `p`, `SPC`, `<`, `>`, `^`, `j` | Go to a row, to a folder, to the folder above, or to a file by name. |
| `RET`, `o`, `C-o`, `v` | Open, open in another window, show, or view the file. |
| `m`, `u`, `U`, `t`, `DEL`, `* /`, `* .`, `% m`, `% g` | Mark files and take marks away. |
| `d`, `x`, `D` | Flag files, move the flagged ones to the Bin, move files to the Bin. |
| `C`, `R`, `S`, `H`, `M`, `O`, `T`, `Z` | Copy, rename or move, link, change the mode or owner, touch, compress. |
| `!`, `&`, `A`, `Q`, `=` | Run a shell command, search, replace, compare. |
| `w`, `0 w` | Copy the name, or the whole path. |
| `+`, `C-x C-f`, `C-x C-q` | Create a folder, open or create a file, edit the name in its row. |
| `$`, `M-$`, `s`, `g`, `C-x M-o` | Close a folder, close all, sort by date, read again, show hidden names. |
| `q`, `C-g` | Go back to the text. |
| `?`, `h` | Open the menu, list all the keys. |

If files are marked, a command acts on them. If not, it acts on the selected file. Files in closed folders do not count. The commands for files are the commands of Dired itself, so they ask the same questions.

Some keys belong to the tree. `C-f` and `C-b` open and close a folder, and `TAB` does both. `C-M-n` and `C-M-p` go between the folders at the top. `_` creates a file in its row.

Commands that open a folder in Dired open it in the sidebar. `C-x d` shows only that folder, and `C-x 4 d` adds it. `k` closes a folder at the top.

Any other command works as usual and gives the keys back to the text. For example, `C-x b` and `C-s` act on the text.

The keys are in `jamb-map`, an ordinary keymap. To change one, use `keymap-set`:

```elisp
(keymap-set jamb-map "j" #'jamb-next)
```

## Change the look of the sidebar

Drag the edge of the sidebar to change its width. `jamb-width` is the width of a new one. `jamb-hidden` is the list of names to leave out:

```elisp
  :custom
  (jamb-hidden '(".git" ".DS_Store" ".#*" "#*#" "node_modules" "*.elc"))
```

To show the sidebar from a toolbar, add this button to the `lintel-items` of [Lintel](https://github.com/jamescoleuk/emacs-lintel):

```elisp
(sidebar :label "Sidebar" :symbol "sidebar.leading" :command jamb-toggle)
```

## Show the project of the frame

If you turn on `sash-mode`, each frame has a project of its own, and the sidebar shows that. When a frame gets a project, the sidebar opens. If you hide it, it stays hidden. If you do not want it to open, set `jamb-with-project` to `nil`.

## Limits

- The sidebar does not respond while Emacs is busy, because both use the same thread.
- The sidebar shows only files on this Mac. A file on another computer has no card.
- While the sidebar is on, functions that give the position of a frame on the screen, such as `frame-edges`, do not count its width.
- The package reads one private field of the Emacs window to find the window of a frame. If a later Emacs renames that field, the sidebar reports an error.

## Build the module

This part needs Xcode.

1. Change the code in `Sources/Jamb`.
2. Run `make` in the folder of the package. This writes `jamb-module.dylib`, which the package uses in place of the release.
3. Restart Emacs, because Emacs cannot unload a module.

`Sources/CEmacsModule` holds the C header from Emacs that the module needs.

## Publish a release

1. Set the new version in `jamb.el`, in the `Version` line and in `jamb--module-version`.
2. Run `make stamp`. This builds the module and writes its checksum into `jamb.el`.
3. Commit `jamb.el`.
4. Create the release from the same build, before you push the commit:

   ```bash
   gh release create v0.3.0 jamb-module.dylib --draft
   ```

5. Push the commit, then publish the draft on GitHub.

## If you used Emacs Widgets

Until version 0.2.0, Jamb and Lintel were one package with the name `emacs-widgets`. The names in your configuration change like this:

| Old name | New name |
| --- | --- |
| `emacs-widgets-sidebar-…` | `jamb-…` |
| `emacs-widgets-toolbar-…` | `lintel-…` |

## Its fellows

Jamb is a part of [Emacs Mac Frame](https://github.com/jamescoleuk/emacs-mac-frame), a set of native Mac controls around Emacs. The others are:

- [Lintel](https://github.com/jamescoleuk/emacs-lintel): a toolbar in the title bar.
- [Sill](https://github.com/jamescoleuk/emacs-sill): a status bar in place of the mode lines.
- [Sash](https://github.com/jamescoleuk/emacs-sash): one project for each frame.

## Licence

GPL-3.0 or later. See [LICENSE](LICENSE).
