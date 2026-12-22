# Emacs Widgets

Emacs Widgets puts native Mac controls around a GUI Emacs window. The first widget is a toolbar in the title bar. Emacs still draws the text area.

![An Emacs window with a native Mac toolbar in the title bar: grouped icon buttons, and a red badge on the mail button](screenshots/toolbar.png)

The toolbar that comes with Emacs shows old bitmap icons in a Mac toolbar. This one uses SF Symbols, the icon set from Apple, and macOS draws the buttons, the groups and the badges.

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
  :config
  (emacs-widgets-toolbar-mode 1))
```

With Elpaca, replace the `:vc` line with this one:

```elisp
  :ensure (:host github :repo "jamescoleuk/emacs-widgets")
```

Then restart Emacs.

The package has a part in Swift, which is a compiled module. A module is a file of machine code that Emacs loads into itself. The first time you turn on the toolbar, the package downloads the module from the GitHub release. If the SHA-256 checksum matches the one in `emacs-widgets.el`, the package loads the module. If not, it deletes the file and reports an error. To run your own build instead, see [Build the module](#build-the-module).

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

- The buttons do not respond while Emacs is busy, because both use the same thread.
- The package reads one private field of the Emacs window to find the window of a frame. If a later Emacs renames that field, the toolbar reports an error.
- The mode turns `tool-bar-mode` off, because a window has room for one toolbar.

## How it works

Emacs is already a Mac app, so its window accepts any standard Mac toolbar. The Swift module finds the window of each frame and gives it a new toolbar. Lisp sends the list of buttons to the module as JSON.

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
