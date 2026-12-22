# Emacs widgets

This package puts native Mac controls around a GUI Emacs window. Emacs still draws the text area. The first widget is a toolbar in the title bar.

## What you need

- A Mac with Apple silicon and macOS 26 or later.
- Emacs 31 or later, built with `--with-ns` and `--with-modules`. The `emacs-plus@31` build has both.

You do not need Xcode. The compiled Swift module is in this repository.

## Install

With Elpaca and `use-package`:

```elisp
(use-package emacs-widgets
  :ensure (:host github :repo "jamescoleuk/emacs-widgets" :protocol ssh)
  :demand t
  :custom
  (emacs-widgets-toolbar-items
   '((find-file :label "Open" :symbol "folder" :command find-file :help "Open a file")
     space
     (buffers :label "Buffers" :symbol "square.on.square" :command switch-to-buffer)))
  :config
  (emacs-widgets-toolbar-mode 1))
```

The repository is private, so the Mac needs an SSH key that can read it.

## Set up the toolbar

`emacs-widgets-toolbar-items` holds the buttons, in order. Each button is a key and these properties:

| Property | Meaning |
| --- | --- |
| `:label` | The text of the button |
| `:symbol` | The name of an icon from Apple's SF Symbols app |
| `:command` | The command to run |
| `:help` | The tooltip, or a function that returns it |
| `:tint` | A colour for the icon, as `"#RRGGBB"` |
| `:status` | A function that returns properties to lay over the others, for anything that changes |

A `:status` function usually returns `:badge`. A badge is a number, a short text, or `t` for a plain dot. Call `emacs-widgets-toolbar-refresh` when a status changes.

The word `space` between two buttons starts a new group.

Set `emacs-widgets-toolbar-display` to `icon`, `label` or `both`.

To give the title bar the same colour as the page, add `(ns-transparent-titlebar . t)` to `default-frame-alist`.

## Change the Swift code

This part needs Xcode.

1. Change the code in `Sources/EmacsWidgets`.
2. Run `make`.
3. Restart Emacs, because Emacs cannot unload a module.
4. Commit the new `emacs-widgets-module.dylib` together with the code. An install uses the committed file, not the code.

`Sources/CEmacsModule` holds the C header from Emacs that the module is built against.

## Limits

- The buttons do not respond while Emacs is busy, because both share one thread.
- The module reads one private field of the Emacs window to match it to a frame. A future Emacs can rename that field. The toolbar then reports an error.
