# Emacs Widgets

Emacs Widgets puts native Mac controls around a GUI Emacs window. It has a toolbar for the title bar and a sidebar for files. Emacs still draws the text area.

![An Emacs window with a native Mac file tree on the left and a toolbar in the title bar](screenshots/sidebar.png)

The widgets use SF Symbols, the icon set from Apple. macOS draws the buttons, the badges and the file tree, so they follow the light or dark look of the window.

## Requirements

- A Mac with Apple silicon and macOS 26 or later.
- Emacs 31 or later, built with `--with-ns` and `--with-modules`. The `emacs-plus@31` formula for Homebrew has both.

You do not need Xcode.

## Install

With the package manager that comes with Emacs, put this in your `init.el`:

```elisp
(use-package emacs-widgets
  :vc (:url "https://github.com/jamescoleuk/emacs-widgets" :rev :newest)
  :demand t
  :bind (("C-c t t" . emacs-widgets-sidebar-toggle)
         ("C-c t f" . emacs-widgets-sidebar-focus))
  :config
  (emacs-widgets-toolbar-mode 1))
```

With Elpaca, replace the `:vc` line with this one:

```elisp
  :ensure (:host github :repo "jamescoleuk/emacs-widgets")
```

Then restart Emacs.

The package has a part in Swift, which is a compiled module. A module is a file of machine code that Emacs loads into itself. The first time you show a widget, the package downloads the module from the GitHub release. If the SHA-256 checksum matches the one in `emacs-widgets.el`, the package loads the module. If not, it deletes the file and reports an error. To run your own build instead, see [Build the module](#build-the-module).

## The sidebar

`M-x emacs-widgets-sidebar-toggle` shows or hides a tree of files beside the text. The first time, it opens the project that `project.el` finds for the file in the selected window. Each frame has its own sidebar, so two frames can show two projects.

When you change to another file, the sidebar selects it. If the file is in none of the folders, the tree stays as it is. A card below the tree then shows the file and its project. One button on the card adds that project to the sidebar, and the other one opens it.

Click a file to show it, and click two times to go to its text. Click a folder to open or close it. When the pointer is over the name of the project, three buttons show: New File, New Folder and More.

If you rename a file or a folder, the buffers that show its files follow it. Text that you did not save stays in the buffer. If you move a file to the Bin, its buffer closes, unless it has text that you did not save.

### Use the menu

Right-click a row to open the menu. The More button and the `?` key open it too. It is an ordinary menu of the Mac, and it shows the key of each command, so you can learn the keys there.

The keys also work while the menu is open. For example, `m` marks the file, `C-n` and `C-p` move, and `C-g` closes the menu.

The first line names what the menu acts on. If you right-click a marked file, that is all the marked files. If you right-click another row, that is this row alone. The menu shows only what fits the row. For example, Sort by Date, Open Folder and Close Folder are in the menu of the project name.

A choice from the menu is clear, so Move to Bin and Compress do not ask first. Move To, Copy To and Open Folder ask with the folder window of macOS.

If you use [Casual](https://github.com/kickingvegas/casual), its menus are often on `C-o`. This gives the sidebar the same key:

```elisp
(keymap-set emacs-widgets-sidebar-map "C-o" #'emacs-widgets-sidebar-open-menu)
```

To change the menu or the buttons, set `emacs-widgets-sidebar-menu` or `emacs-widgets-sidebar-buttons`. If you do not want buttons, set the second to `nil`.

### Choose the folders

Only you change the folders of a sidebar. These commands act on the current frame:

| Command | Result |
| --- | --- |
| `emacs-widgets-sidebar-open-folder` | Show only this folder. |
| `emacs-widgets-sidebar-add-folder` | Show this folder below the ones that are there. |
| `emacs-widgets-sidebar-remove-folder` | Close a folder. Its files stay on the disk. |

From the keyboard, the first two ask in the minibuffer. If you close the last folder, the sidebar offers your recent projects.

### Use the keyboard

A click in the sidebar makes the keys act on it, and so does `M-x emacs-widgets-sidebar-focus`. The selected row then has the accent colour of your Mac. One click on a file shows it, and the keys stay in the sidebar. Two clicks on a file, or `RET`, take you to the text.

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

The keys are in `emacs-widgets-sidebar-map`, an ordinary keymap. To change one, use `keymap-set`:

```elisp
(keymap-set emacs-widgets-sidebar-map "j" #'emacs-widgets-sidebar-next)
```

### Change the look of the sidebar

Drag the edge of the sidebar to change its width. `emacs-widgets-sidebar-width` is the width of a new one. `emacs-widgets-sidebar-hidden` is the list of names to leave out:

```elisp
  :custom
  (emacs-widgets-sidebar-hidden '(".git" ".DS_Store" ".#*" "#*#" "node_modules" "*.elc"))
```

To show the sidebar from the toolbar, add this button to `emacs-widgets-toolbar-items`:

```elisp
(sidebar :label "Sidebar" :symbol "sidebar.leading" :command emacs-widgets-sidebar-toggle)
```

## One project for each frame

Emacs finds a project from the file that you look at. So if you go to a file of a library, the search and the list of files also go to that library.

`emacs-widgets-project-mode` gives the project to the frame instead. A frame has the project that you open in it, or none, and only you change it. To turn the mode on, add this to your `init.el`:

```elisp
(emacs-widgets-project-mode 1)
```

If the frame has a project, its name is the title of the window, and the buffer is in the line below. If the frame has none, the title is the buffer. A frame without a project works as Emacs does without this mode.

| Key | Action |
| --- | --- |
| `C-x p p` | Open a project. If this frame has one, the new one gets its own frame. If a frame has it already, go to that frame. |
| `C-x p P` | Open a project in another frame, and never in this one. |
| `C-x p a` | Add the project of the current file to this frame. With `C-u`, ask for a folder. |
| `C-x p .` | Open the project of the current file. If that is in another frame, the file goes there. |
| `C-x p q` | Close the project of this frame. The buffers stay. |

When a frame gets a project, the sidebar opens. If you hide it, it stays hidden. If you do not want it to open, set `emacs-widgets-project-sidebar` to `nil`.

A new frame from `C-x 5 2` or `s-n` has no project and no sidebar. It shows what Emacs shows at the start, which is the value of `initial-buffer-choice`. If that is the buffer of the package [dashboard](https://github.com/emacs-dashboard/emacs-dashboard), the list in it is up to date.

A project that you choose in the dashboard opens in the frame that you are in. That is also so if the frame has another project, or if another frame has this one.

If you open a file in a new frame, for example with `C-x 5 f`, the frame shows the file. If the file is in the project of the frame that you came from, the new frame has that project too. It has a sidebar if the first frame has one.

If you want `C-x p p` to change the project of the frame in place, set `emacs-widgets-project-own-frame` to `nil`.

### After a restart

When Emacs starts, the frames that had a project come back. They have the same place on the screen, and their windows show the same files. A window that showed something else, such as a terminal, does not come back. If a frame showed no file, it shows what `C-x p p` shows.

Emacs keeps the list in `emacs-widgets-project-file`. Only the first Emacs that you start uses it. These frames do not come back:

- Frames without a project.
- Frames in a terminal, or of an Emacs that you start with `--daemon`.
- The projects of the perspectives that the frame did not show.

If you use `desktop-save-mode`, it brings back the frames instead. If you want no frames back, set `emacs-widgets-project-restore` to `nil`.

### What uses the project

These use the project of the frame:

- The sidebar and the title.
- The commands on `C-x p`, such as `C-x p f` and `C-x p g`. If the frame has several folders, they use the one with the current file, or else the first. `C-x p F` and `C-x p G` use all of them.
- The searches of [Consult](https://github.com/minad/consult).
- Commands such as `find-file`, `magit-status` and `shell`, if you call them from a buffer like `*scratch*`. The list is in `emacs-widgets-project-start-commands`.

Git, LSP, the formatter and the mode line still use the project of the file.

If you use [perspective](https://github.com/nex3/perspective-el), each perspective has its own project. When you switch to another perspective, the frame shows the project of that one.

In a terminal, the name of the frame in the mode line is the project. A new project takes the place of the one before.

## The toolbar

![A native Mac toolbar in the title bar: grouped icon buttons, and a red badge on the mail button](screenshots/toolbar.png)

`emacs-widgets-toolbar-mode` puts the toolbar on every frame. The next three sections cover its buttons, badges and look.

## Choose the buttons

Set `emacs-widgets-toolbar-items` to a list of buttons, in order. Put this in the `use-package` form, before `:config`:

```elisp
  :custom
  (emacs-widgets-toolbar-items
   '((find-file :label "Open" :symbol "folder" :command find-file :help "Open a file")
     (buffers :label "Buffers" :symbol "square.on.square" :command switch-to-buffer)
     space
     (agenda :label "Agenda" :symbol "calendar" :command org-agenda-list)))
```

Each button is a name of your choice, then these properties:

| Property | Meaning |
| --- | --- |
| `:label` | The text of the button. |
| `:symbol` | The name of an icon from the SF Symbols app, which is a free download from Apple. |
| `:command` | The command that a click runs. |
| `:help` | The tooltip, or a function that returns it. |
| `:tint` | A colour for the icon, as `"#RRGGBB"`. |
| `:status` | A function that returns properties to use in place of the ones here. |

The word `space` between two buttons starts a new group.

A click runs the command in the frame that you clicked. A prefix argument works too: press `C-u`, then click.

## Show a badge

A badge is the small red mark on a button. Use `:status` for a badge that changes, for example a count of unread mail:

```elisp
(defun my/mail-status ()
  "The unread count, if there is any unread mail."
  (when (> my/unread-count 0)
    (list :badge my/unread-count)))
```

Then add `:status my/mail-status` to the button. A badge is a number, a short text, or `t` for a plain dot.

The toolbar does not watch your data. When the count changes, call `emacs-widgets-toolbar-refresh`.

## Change the look

Set `emacs-widgets-toolbar-display` to `icon`, `label` or `both`. This is `both`:

![The same toolbar with a label under each icon](screenshots/labels.png)

To give the title bar the colour of the page, add this to your `early-init.el`:

```elisp
(add-to-list 'default-frame-alist '(ns-transparent-titlebar . t))
```

If the window is too narrow for all the buttons, macOS moves the rest into a menu.

![A narrow window with a menu for the other buttons](screenshots/narrow.png)

## Limits

- The widgets do not respond while Emacs is busy, because both use the same thread.
- The sidebar shows only files on this Mac. A file on another computer has no card, and it cannot be in the project of a frame.
- While the sidebar is on, functions that give the position of a frame on the screen, such as `frame-edges`, do not count its width.
- The package reads one private field of the Emacs window to find the window of a frame. If a later Emacs renames that field, the widgets report an error.
- `emacs-widgets-toolbar-mode` turns `tool-bar-mode` off, because a window has room for one toolbar.

## How it works

Emacs is already a Mac app, so its window accepts any standard Mac toolbar. The Swift module finds the window of each frame and gives it a new toolbar. Lisp sends the list of buttons to the module as JSON.

For the sidebar, the module moves the Emacs view into a split view, beside the file tree. Emacs keeps its view as large as the space that holds it, so the text makes room.

Emacs always has the keyboard, also while the keys act on the sidebar. Emacs reads each key, finds its command in the keymap of the sidebar, and the command tells the module what to do.

A click cannot run Lisp directly, because Emacs lets a module run Lisp only while Lisp calls the module. The module therefore writes each click to a pipe. Emacs reads the pipe and queues the click as an input event, so the command runs as it does from a key.

## Build the module

This part needs Xcode.

1. Change the code in `Sources/EmacsWidgets`.
2. Run `make` in the folder of the package. This writes `emacs-widgets-module.dylib`, which the package uses in place of the release.
3. Restart Emacs, because Emacs cannot unload a module.

`Sources/CEmacsModule` holds the C header from Emacs that the module needs.

## Publish a release

1. Set the new version in `emacs-widgets.el`, in the `Version` line and in `emacs-widgets--module-version`.
2. Run `make stamp`. This builds the module and writes its checksum into `emacs-widgets.el`.
3. Commit `emacs-widgets.el`.
4. Create the release from the same build, before you push the commit:

   ```bash
   gh release create v0.2.0 emacs-widgets-module.dylib --draft
   ```

5. Push the commit, then publish the draft on GitHub.

## Licence

GPL-3.0 or later. See [LICENSE](LICENSE).
