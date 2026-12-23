;;; emacs-widgets.el --- Native Mac widgets around an Emacs frame -*- lexical-binding: t; -*-

;; Author: James Cole
;; URL: https://github.com/jamescoleuk/emacs-widgets
;; Version: 0.2.0
;; Package-Requires: ((emacs "31.1"))
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A Swift module puts real Mac controls on the window that holds an Emacs
;; frame.  Emacs still draws everything inside the window.
;;
;; `emacs-widgets-toolbar-mode' puts `emacs-widgets-toolbar-items' in the
;; title bar.  Call `emacs-widgets-toolbar-refresh' when a label or badge
;; changes.
;;
;; `emacs-widgets-sidebar-toggle' shows the folders of the frame in a native
;; tree beside the text.
;;
;; `emacs-widgets-project-mode' gives each frame a project of its own.  The
;; sidebar, the title bar and the project commands of Emacs then agree on it.
;;
;; A click cannot call Lisp directly, because Emacs lets a module run Lisp only
;; while Lisp is calling the module.  So Swift writes each click to a pipe, and
;; the pipe's filter queues it as an input event.  The command then runs from
;; the ordinary command loop, as it would from a key.

;;; Code:

(require 'map)
(eval-when-compile (require 'cl-lib))
(require 'seq)
(require 'subr-x)
(require 'emacs-widgets-project)

(declare-function emacs-widgets--connect "emacs-widgets-module" (process))
(declare-function emacs-widgets--toolbar-set "emacs-widgets-module" (frame-id json))
(declare-function emacs-widgets--toolbar-remove "emacs-widgets-module" (frame-id))
(declare-function emacs-widgets--sidebar-set "emacs-widgets-module" (frame-id json))
(declare-function emacs-widgets--sidebar-perform "emacs-widgets-module" (frame-id command count))
(declare-function emacs-widgets--sidebar-list "emacs-widgets-module" (frame-id))
(declare-function emacs-widgets--sidebar-mark "emacs-widgets-module" (frame-id rows mark))
(declare-function emacs-widgets--sidebar-reveal "emacs-widgets-module" (frame-id path))
(declare-function emacs-widgets--subtitle-set "emacs-widgets-module" (frame-id text))
(declare-function emacs-widgets--trash "emacs-widgets-module" (path))
(declare-function dired-goto-file "dired" (file))
(declare-function dired-mark-pop-up "dired" (buffer-or-name op-symbol files function &rest args))
(declare-function dired-mark-prompt "dired" (arg files &optional marker-char))
(declare-function dired-rename-file "dired-aux" (file newname ok-if-already-exists))
(declare-function dired-toggle-marks "dired" ())

(defgroup emacs-widgets nil
  "Native Mac widgets around an Emacs frame."
  :group 'frames)

(defconst emacs-widgets--directory
  (file-name-directory
   (file-truename
    (concat (file-name-sans-extension (or load-file-name buffer-file-name)) ".el")))
  "The folder of the source, where the module is.
Elpaca loads a compiled copy from another folder, which links to the source.")

;;; Module and channel

(defconst emacs-widgets--module-version "0.2.0"
  "The release whose compiled module this code works with.")

(defconst emacs-widgets--module-checksum
  "48585fa83e184a8da3120d8fc59b30d1f57c6fa32b7065c5d41d091356c3c98f"
  "The SHA-256 checksum of that module.  `make stamp' writes it.")

(defun emacs-widgets--release-file ()
  "Where the module from the release goes."
  (expand-file-name (format "emacs-widgets-module-%s.dylib" emacs-widgets--module-version)
                    emacs-widgets--directory))

(defun emacs-widgets--module-file ()
  "The module to load: your own build if there is one, else the release."
  (let ((built (expand-file-name "emacs-widgets-module.dylib" emacs-widgets--directory)))
    (if (file-exists-p built) built (emacs-widgets--release-file))))

(defun emacs-widgets-install-module ()
  "Download the compiled module from its GitHub release.
Keep it only if its checksum is the one in this file."
  (interactive)
  (let ((url (format "https://github.com/jamescoleuk/emacs-widgets/releases/download/v%s/emacs-widgets-module.dylib"
                     emacs-widgets--module-version))
        (partial (concat (emacs-widgets--release-file) ".part")))
    (message "Downloading the emacs-widgets module...")
    (unwind-protect
        (with-temp-buffer
          (set-buffer-multibyte nil)
          (unless (eq 0 (call-process "curl" nil t nil "--fail" "--location" "--silent"
                                      "--show-error" "--max-time" "30" "--output" partial url))
            (error "Cannot download the emacs-widgets module: %s" (string-trim (buffer-string))))
          (erase-buffer)
          (insert-file-contents-literally partial)
          (unless (equal (secure-hash 'sha256 (current-buffer)) emacs-widgets--module-checksum)
            (error "The downloaded emacs-widgets module does not match its checksum"))
          (rename-file partial (emacs-widgets--release-file) t))
      (when (file-exists-p partial) (delete-file partial)))
    (message "Downloading the emacs-widgets module...done")))

(defvar emacs-widgets--process nil "The pipe that carries clicks from Swift.")

(defun emacs-widgets--start ()
  "Load the module and open its channel, unless that is already done.
Download the module first if it is not here yet."
  (unless (featurep 'ns)
    (user-error "The widgets need the GUI Emacs for the Mac"))
  (unless (fboundp 'emacs-widgets--connect)
    (unless (file-exists-p (emacs-widgets--module-file))
      (emacs-widgets-install-module))
    (module-load (emacs-widgets--module-file)))
  (unless (process-live-p emacs-widgets--process)
    (setq emacs-widgets--process
          (make-pipe-process :name "emacs-widgets" :buffer nil :noquery t
                             :coding 'utf-8-unix
                             :filter (emacs-widgets--line-filter)))
    (emacs-widgets--connect emacs-widgets--process)))

(defun emacs-widgets--line-filter ()
  "A process filter that queues an input event for each whole line of JSON."
  (let ((pending ""))
    (lambda (_process text)
      (let ((lines (split-string (concat pending text) "\n")))
        (setq pending (car (last lines)))
        (dolist (line (butlast lines))
          (let ((event (json-parse-string line :object-type 'alist)))
            (setq unread-command-events
                  (append unread-command-events
                          (list (list (intern (concat "emacs-widgets-" (map-elt event 'widget)))
                                      (emacs-widgets--frame (map-elt event 'frame))
                                      event))))))))))

(defun emacs-widgets--frame-id (frame)
  "The address of FRAME, by which Swift finds its window."
  (let ((name (prin1-to-string frame)))
    (string-match "0x[[:xdigit:]]+\\(?:>\\'\\)" name)
    (substring name (match-beginning 0) -1)))

(defun emacs-widgets--frame (id)
  "The live frame whose address is ID, or nil."
  (seq-find (lambda (frame) (equal (emacs-widgets--frame-id frame) id)) (frame-list)))

;;; Toolbar

(defvar emacs-widgets-toolbar-mode)

(defcustom emacs-widgets-toolbar-items
  '((find-file :label "Open" :symbol "folder" :command find-file :help "Open a file")
    (save :label "Save" :symbol "square.and.arrow.down" :command save-buffer :help "Save this file")
    space
    (buffers :label "Buffers" :symbol "square.on.square" :command switch-to-buffer
             :help "Switch to another buffer"))
  "Toolbar buttons, in order: (KEY . PLIST), or `space' to start a new group.
PLIST takes these properties:
  :label    the text under or in place of the icon
  :symbol   the name of an SF Symbol, Apple's icon set
  :command  the command to run
  :help     the tooltip, or a function that returns it
  :tint     a colour for the icon, as \"#RRGGBB\"
  :status   a function that returns a plist to lay over this one, for
            anything that changes.  Usually that is `:badge', which is a
            number, a short string, or t for a plain dot."
  :type '(repeat sexp))

(defcustom emacs-widgets-toolbar-display 'icon
  "What a toolbar button shows: its icon, its label or both."
  :type '(choice (const icon) (const label) (const both)))

(defun emacs-widgets--toolbar-item (item)
  "ITEM as an alist for JSON."
  (if (eq item 'space)
      '((key . "space"))
    (pcase-let* ((`(,key . ,plist) item)
                 (status (plist-get plist :status))
                 (plist (append (and status (funcall status)) plist))
                 (help (plist-get plist :help))
                 (badge (plist-get plist :badge)))
      (seq-filter #'cdr
                  `((key . ,(symbol-name key))
                    (label . ,(plist-get plist :label))
                    (symbol . ,(plist-get plist :symbol))
                    (tint . ,(plist-get plist :tint))
                    (help . ,(if (functionp help) (funcall help) help))
                    (badge . ,(if (eq badge t) "" (and badge (format "%s" badge)))))))))

(defun emacs-widgets--toolbar-json ()
  "The whole toolbar as JSON."
  (json-serialize
   `((display . ,(symbol-name emacs-widgets-toolbar-display))
     (items . ,(vconcat (mapcar #'emacs-widgets--toolbar-item emacs-widgets-toolbar-items))))))

(defun emacs-widgets--toolbar-frames ()
  "Frames with a title bar to hold a toolbar."
  (seq-filter (lambda (frame)
                (and (eq (framep frame) 'ns)
                     (not (frame-parent frame))
                     (not (frame-parameter frame 'undecorated))
                     (not (eq (frame-parameter frame 'minibuffer) 'only))))
              (frame-list)))

(defun emacs-widgets-toolbar-refresh (&rest _)
  "Show the current `emacs-widgets-toolbar-items' on every frame.
It ignores its arguments, so it can sit on any hook."
  (interactive)
  (when emacs-widgets-toolbar-mode
    (let ((json (emacs-widgets--toolbar-json)))
      (dolist (frame (emacs-widgets--toolbar-frames))
        (emacs-widgets--toolbar-set (emacs-widgets--frame-id frame) json)))))

(defun emacs-widgets-toolbar-run (event)
  "Run the command of the toolbar button that EVENT names, in its frame."
  (interactive "e")
  (pcase-let* ((`(,_ ,frame ,(map item)) event)
               (command (plist-get (alist-get (intern item) emacs-widgets-toolbar-items) :command)))
    (when (frame-live-p frame) (select-frame-set-input-focus frame))
    (setq this-command command)
    ;; Unlike `command-execute', this keeps a prefix argument typed before the click.
    (call-interactively command)))

(keymap-global-set "<emacs-widgets-toolbar>" #'emacs-widgets-toolbar-run)

;;;###autoload
(define-minor-mode emacs-widgets-toolbar-mode
  "Toggle a native toolbar in the title bar of every frame.
It takes the place of `tool-bar-mode', which it turns off."
  :global t
  (if emacs-widgets-toolbar-mode
      (condition-case err
          (progn
            (emacs-widgets--start)
            (tool-bar-mode -1)
            (add-hook 'after-make-frame-functions #'emacs-widgets-toolbar-refresh)
            ;; Turning `tool-bar-mode' off strips any toolbar from the window.
            (add-hook 'tool-bar-mode-hook #'emacs-widgets-toolbar-refresh)
            (emacs-widgets-toolbar-refresh))
        (error
         (emacs-widgets-toolbar-mode -1)
         (signal (car err) (cdr err))))
    (remove-hook 'after-make-frame-functions #'emacs-widgets-toolbar-refresh)
    (remove-hook 'tool-bar-mode-hook #'emacs-widgets-toolbar-refresh)
    (when (fboundp 'emacs-widgets--toolbar-remove)
      (dolist (frame (emacs-widgets--toolbar-frames))
        (emacs-widgets--toolbar-remove (emacs-widgets--frame-id frame))))))

;;; The project of a frame

(defvar emacs-widgets--sidebar-hold)

;; Not a frame parameter, because a clone of a frame gets those too.
(defvar emacs-widgets--subtitles (make-hash-table :test 'eq :weakness 'key)
  "The text below the title of each frame.")

(defun emacs-widgets--subtitle-update (frame)
  "Say in the title bar of FRAME which buffer it shows.
If the frame has a project, the title is the project, and this goes below
it.  If it has none, Emacs puts the buffer in the title, and this is empty."
  (let ((text (if (not (emacs-widgets-project-title frame)) ""
                (let ((guest (emacs-widgets-project-guest frame)))
                  (concat (buffer-name (emacs-widgets-project-buffer frame))
                          (and guest (concat " — " (emacs-widgets-project-name guest))))))))
    (unless (equal text (gethash frame emacs-widgets--subtitles ""))
      (emacs-widgets--subtitle-set (emacs-widgets--frame-id frame) text)
      (puthash frame text emacs-widgets--subtitles))))

(defun emacs-widgets--update (frame)
  "Make the title bar and the sidebar of FRAME show what the frame now has."
  (when (and (frame-live-p frame) (eq (framep frame) 'ns) (not (frame-parent frame)))
    (emacs-widgets--subtitle-update frame)
    (when (frame-parameter frame 'emacs-widgets-sidebar) (emacs-widgets--sidebar-update frame))))

(defvar emacs-widgets--timer nil "Waits to update the frames.")

(defun emacs-widgets--follow (&rest _)
  "Update the frames once the current command is over."
  (unless (eq (car emacs-widgets--sidebar-hold) (selected-frame))
    (emacs-widgets-sidebar-quit))
  (unless (memq emacs-widgets--timer timer-list)
    (setq emacs-widgets--timer
          (run-at-time 0 nil (lambda () (mapc #'emacs-widgets--update (frame-list)))))))

(defun emacs-widgets--watch ()
  "Keep the frames up to date from now on."
  (dolist (hook '( window-buffer-change-functions window-selection-change-functions
                   after-set-visited-file-name-hook))
    (add-hook hook #'emacs-widgets--follow))
  ;; A terminal gives its buffer a new name for each program.
  (advice-add 'rename-buffer :after #'emacs-widgets--follow)
  (add-hook 'after-make-frame-functions #'emacs-widgets--update))

(defun emacs-widgets--project-changed (frame)
  "Show the new folders of FRAME."
  (when (eq (framep frame) 'ns)
    (when emacs-widgets-project-mode
      (emacs-widgets--start)
      (emacs-widgets--watch))
    (emacs-widgets--update frame)))

(add-hook 'emacs-widgets-project-change-functions #'emacs-widgets--project-changed)

;;; Sidebar

(defcustom emacs-widgets-sidebar-hidden '(".git" ".DS_Store" ".#*" "#*#")
  "Names that the sidebar leaves out, as shell patterns such as \"*.elc\".
The last two are the lock and auto-save files that Emacs makes."
  :type '(repeat string))

(defcustom emacs-widgets-sidebar-width 240
  "How wide a new sidebar is, in pixels.  Drag its edge to change one."
  :type 'natnum)

(defcustom emacs-widgets-sidebar-menu
  '((:label "Open" :symbol "arrow.up.forward" :command emacs-widgets-sidebar-open :needs document)
    (:label "Open in Other Window" :symbol "rectangle.split.2x1"
            :command emacs-widgets-sidebar-open-other-window :needs document)
    (:label "Open in Default App" :symbol "arrow.up.forward.app"
            :command emacs-widgets-sidebar-do-open :needs files)
    separator
    (:label "New File" :symbol "doc.badge.plus" :command emacs-widgets-sidebar-new-file)
    (:label "New Folder" :symbol "folder.badge.plus" :command emacs-widgets-sidebar-new-folder)
    separator
    (:label "Rename" :symbol "pencil" :command emacs-widgets-sidebar-edit-name :needs file)
    (:label "Move To…" :symbol "folder" :command emacs-widgets-sidebar-do-rename :needs files)
    (:label "Copy To…" :symbol "plus.square.on.square" :command emacs-widgets-sidebar-do-copy :needs files)
    (:label "Compress" :symbol "archivebox" :command emacs-widgets-sidebar-do-compress :needs files)
    (:label "Move to Bin" :symbol "trash" :command emacs-widgets-sidebar-trash :needs files)
    separator
    (:label "Reveal in Finder" :symbol "finder" :command emacs-widgets-sidebar-reveal-in-finder)
    (:label "Copy Name" :symbol "character.cursor.ibeam" :command emacs-widgets-sidebar-copy-name)
    (:label "Copy Path" :symbol "document.on.document" :command emacs-widgets-sidebar-copy-path)
    separator
    (:label "Mark" :symbol "checkmark.circle" :items
            ((:label "Mark" :command emacs-widgets-sidebar-mark :needs files)
             (:label "Unmark" :command emacs-widgets-sidebar-unmark :needs files)
             (:label "Unmark All" :command emacs-widgets-sidebar-unmark-all :needs marks)
             (:label "Invert Marks" :command emacs-widgets-sidebar-toggle-marks)
             separator
             (:label "Mark Folders" :command emacs-widgets-sidebar-mark-folders)
             (:label "Mark by Extension…" :command emacs-widgets-sidebar-mark-extension)
             (:label "Mark by Name…" :command emacs-widgets-sidebar-mark-regexp)
             (:label "Mark by Content…" :command emacs-widgets-sidebar-mark-containing)
             separator
             (:label "Flag for Bin" :command emacs-widgets-sidebar-flag :needs files)
             (:label "Move Flagged to Bin" :command emacs-widgets-sidebar-trash-flagged :needs flags)))
    (:label "Tools" :symbol "wrench.and.screwdriver" :items
            ((:label "Shell Command…" :command emacs-widgets-sidebar-do-shell-command)
             (:label "Search…" :command emacs-widgets-sidebar-do-find-regexp)
             (:label "Search and Replace…" :command emacs-widgets-sidebar-do-find-regexp-and-replace)
             (:label "Compare With…" :command emacs-widgets-sidebar-diff :needs document)
             separator
             (:label "Permissions…" :command emacs-widgets-sidebar-do-chmod :needs files)
             (:label "Date…" :command emacs-widgets-sidebar-do-touch :needs files)
             (:label "Symbolic Link In…" :command emacs-widgets-sidebar-do-symlink :needs files)))
    (:label "View" :symbol "eye" :needs top :items
            ((:label "Sort by Date" :command emacs-widgets-sidebar-sort
                     :on emacs-widgets--sidebar-by-date-p)
             (:label "Show Hidden Files" :command emacs-widgets-sidebar-toggle-hidden
                     :on emacs-widgets--sidebar-shows-hidden-p)
             separator
             (:label "Close All Folders" :command emacs-widgets-sidebar-fold-all)
             (:label "Reload" :command emacs-widgets-sidebar-reload)))
    separator
    (:label "Open Folder…" :symbol "folder" :command emacs-widgets-sidebar-open-folder :needs top)
    (:label "Add Folder…" :symbol "plus.circle" :command emacs-widgets-sidebar-add-folder :needs top)
    (:label "Close Folder" :symbol "minus.circle"
            :command emacs-widgets-sidebar-remove-folder :needs top))
  "The menu of the sidebar: plists, and `separator' for a line.
A right-click opens it, and so does `emacs-widgets-sidebar-open-menu'.
A plist takes these properties:
  :label    the text of the item
  :symbol   the name of an SF Symbol, Apple's icon set
  :command  the command to run
  :items    in place of a command, the items of a submenu
  :help     the tooltip
  :on       a function that gets the frame and returns whether the item
            has a checkmark
  :needs    what the item acts on.  If that is not there, the menu does
            not show the item.  It is `document' (one file, not a
            folder), `file' (one file or folder), `files' (one or more),
            `top' (a folder at the top), `marks' or `flags'."
  :type '(repeat sexp))

(defcustom emacs-widgets-sidebar-buttons
  '((:label "New File" :symbol "doc.badge.plus" :command emacs-widgets-sidebar-new-file)
    (:label "New Folder" :symbol "folder.badge.plus" :command emacs-widgets-sidebar-new-folder)
    (:label "More" :symbol "ellipsis" :command emacs-widgets-sidebar-open-menu))
  "Buttons that show while the pointer is over the name of a project.
They have the form of `emacs-widgets-sidebar-menu'.  If this is nil,
there are none."
  :type '(repeat sexp))

(defvar emacs-widgets-sidebar-map)

(defvar emacs-widgets--sidebar-hold nil
  "While the keys act on a sidebar, its frame and the function that ends this.")

(defun emacs-widgets--sidebar-frame ()
  "The frame whose sidebar the commands act on."
  (or (frame-parent) (selected-frame)))

(defun emacs-widgets--sidebar-do (command &optional count)
  "Do COMMAND in the sidebar of this frame, COUNT times or once."
  (emacs-widgets--sidebar-perform
   (emacs-widgets--frame-id (emacs-widgets--sidebar-frame)) command (or count 1)))

;; What it shows

(defun emacs-widgets--sidebar-by-date-p (frame)
  "Whether the sidebar of FRAME sorts its files by date."
  (frame-parameter frame 'emacs-widgets-sidebar-by-date))

(defun emacs-widgets--sidebar-shows-hidden-p (frame)
  "Whether the sidebar of FRAME shows hidden files."
  (frame-parameter frame 'emacs-widgets-sidebar-show-hidden))

(defun emacs-widgets--sidebar-keys (command)
  "The keys of COMMAND in the sidebar, the one that its keymap names first first."
  (nreverse
   (mapcan (lambda (key)
             (if (eq (aref key 0) 'remap) (where-is-internal (aref key 1)) (list key)))
           ;; A list of keymaps keeps the slow search of the global keymap out.
           (where-is-internal command (list emacs-widgets-sidebar-map) nil nil t))))

(defun emacs-widgets--sidebar-key (keys)
  "The first of KEYS that a menu can show, as an alist for JSON, or nil.
A menu of the Mac has room for one key, and not for a sequence."
  (when-let* ((key (seq-some (lambda (key)
                               (and (length= key 1) (characterp (event-basic-type (aref key 0))) (aref key 0)))
                             keys)))
    (let ((modifiers (event-modifiers key)))
      `((key . ,(char-to-string (if (memq key '(?\r ?\t)) key
                                  (if (equal modifiers '(shift)) key (event-basic-type key)))))
        (modifiers . ,(vconcat
                       (unless (memq key '(?\r ?\t))
                         (seq-keep (lambda (modifier)
                                     (pcase modifier
                                       ('control "control")
                                       ('super "command")
                                       ('meta (if (eq (bound-and-true-p ns-command-modifier) 'meta)
                                                  "command" "option"))))
                                   modifiers))))))))

(defun emacs-widgets--sidebar-item (item frame)
  "ITEM of the menu or the buttons of FRAME as an alist for JSON."
  (if (eq item 'separator)
      (make-hash-table)
    (let* ((label (plist-get item :label))
           (command (plist-get item :command))
           (keys (and command (emacs-widgets--sidebar-keys command)))
           (on (plist-get item :on))
           (items (plist-get item :items)))
      (seq-filter #'cdr
                  `((label . ,label)
                    (symbol . ,(plist-get item :symbol))
                    (help . ,(or (plist-get item :help)
                                 (and keys (format "%s (%s)" label (key-description (car keys))))))
                    (command . ,(and command (symbol-name command)))
                    (key . ,(emacs-widgets--sidebar-key keys))
                    (needs . ,(and (plist-get item :needs) (symbol-name (plist-get item :needs))))
                    (on . ,(and on (funcall on frame) t))
                    (items . ,(and items (emacs-widgets--sidebar-items items frame))))))))

(defun emacs-widgets--sidebar-items (items frame)
  "ITEMS of the menu or the buttons of FRAME as a vector for JSON."
  (vconcat (mapcar (lambda (item) (emacs-widgets--sidebar-item item frame)) items)))

(defun emacs-widgets--sidebar-guest (place)
  "The file or folder PLACE, which is in no folder of the frame, for JSON."
  (let* ((root (emacs-widgets-project-root (file-name-directory place)))
         (name (emacs-widgets-project-name root))
         (own-frame (and emacs-widgets-project-mode emacs-widgets-project-own-frame)))
    `((name . ,(file-name-nondirectory (directory-file-name place)))
      (path . ,place)
      (project . ,name)
      (buttons . [((label . ,(format "Add %s to This Frame" name))
                   (symbol . "plus")
                   (command . "emacs-widgets-project-add"))
                  ((label . ,(format (if own-frame "Open %s in Its Own Frame" "Open %s") name))
                   (symbol . ,(if own-frame "macwindow.badge.plus" "arrow.forward"))
                   (command . "emacs-widgets-project-open-this"))]))))

(defcustom emacs-widgets-sidebar-recent 6
  "How many recent projects a sidebar with no folder offers."
  :type 'natnum)

(defun emacs-widgets--sidebar-welcome (frame)
  "What the sidebar of FRAME offers while the frame has no folder, for JSON."
  (let* ((root (emacs-widgets-project-guest frame))
         (recent (seq-filter (lambda (folder)
                               (and (not (file-remote-p folder)) (not (equal folder root))
                                    (file-directory-p folder)))
                             (mapcar (lambda (folder) (directory-file-name (expand-file-name folder)))
                                     (project-known-project-roots)))))
    `((title . ,(if emacs-widgets-project-mode "No Project" "No Folder"))
      (buttons . ,(vconcat
                   (and root
                        `(((label . ,(format "Open “%s”" (emacs-widgets-project-name root)))
                           (command . "emacs-widgets-project-open-this"))))
                   (and emacs-widgets-project-mode
                        '(((label . "Open Project…") (command . "project-switch-project"))))
                   '(((label . "Open Folder…") (command . "emacs-widgets-sidebar-open-folder")))))
      (recent . ,(vconcat
                  (mapcar (lambda (folder) `((name . ,(file-name-nondirectory folder)) (path . ,folder)))
                          (seq-take recent emacs-widgets-sidebar-recent)))))))

(defun emacs-widgets--sidebar-place (frame)
  "The last file or folder that FRAME showed, or nil if its buffer is gone."
  (when-let* ((place (emacs-widgets-project-place frame)))
    (set-frame-parameter frame 'emacs-widgets--sidebar-place place))
  (let ((place (frame-parameter frame 'emacs-widgets--sidebar-place)))
    (and place (or (directory-name-p place) (get-file-buffer place)) place)))

(defun emacs-widgets--sidebar-update (frame)
  "Make the sidebar of FRAME show its folders and the file in its selected window.
The folders stay when the file is in none of them.  Then the file is a
guest, which shows below the tree."
  (let* ((visible (frame-parameter frame 'emacs-widgets-sidebar))
         (folders (emacs-widgets-project-folders frame))
         (place (and visible (emacs-widgets--sidebar-place frame)))
         (holder (and place (emacs-widgets-project--holder place folders))))
    (emacs-widgets--sidebar-set
     (emacs-widgets--frame-id frame)
     (json-serialize
      `((visible . ,(if visible t :false))
        (width . ,emacs-widgets-sidebar-width)
        (roots . ,(vconcat folders))
        ,@(and holder (not (directory-name-p place))
               `((file . ,(emacs-widgets-project--path place holder))))
        ,@(and folders place (not holder) `((guest . ,(emacs-widgets--sidebar-guest place))))
        ,@(and visible (not folders) `((welcome . ,(emacs-widgets--sidebar-welcome frame))))
        (menu . ,(emacs-widgets--sidebar-items emacs-widgets-sidebar-menu frame))
        (buttons . ,(emacs-widgets--sidebar-items emacs-widgets-sidebar-buttons frame))
        (byDate . ,(if (emacs-widgets--sidebar-by-date-p frame) t :false))
        (hidden . ,(if (emacs-widgets--sidebar-shows-hidden-p frame) []
                     (vconcat emacs-widgets-sidebar-hidden))))))))

;;;###autoload
(defun emacs-widgets-sidebar-toggle ()
  "Show or hide a native file tree beside the text of this frame.
It shows the folders of the frame, and it stays there when you go to a
file from elsewhere.  If the frame has no folder, it offers some.  But if
`emacs-widgets-project-mode' is off, it opens the project of the file in
the selected window.
`emacs-widgets-sidebar-open-folder' and `emacs-widgets-sidebar-add-folder'
change the folders."
  (interactive)
  (emacs-widgets--start)
  (emacs-widgets--watch)
  (let* ((frame (emacs-widgets--sidebar-frame))
         (visible (not (frame-parameter frame 'emacs-widgets-sidebar))))
    (set-frame-parameter frame 'emacs-widgets-sidebar visible)
    (when (and visible (not emacs-widgets-project-mode) (not (emacs-widgets-project-folders frame)))
      (emacs-widgets-project-set-folders
       (list (or (emacs-widgets-project-guest frame)
                 (emacs-widgets-project-root
                  (if (file-remote-p default-directory) "~/" default-directory))))
       frame))
    (emacs-widgets--sidebar-update frame)))

(defun emacs-widgets--sidebar-show ()
  "Show the sidebar of this frame as it now is."
  (if (frame-parameter (emacs-widgets--sidebar-frame) 'emacs-widgets-sidebar)
      (emacs-widgets--sidebar-update (emacs-widgets--sidebar-frame))
    (emacs-widgets-sidebar-toggle)))

(defun emacs-widgets--sidebar-switch (parameter)
  "Turn PARAMETER of this frame on or off, and update its sidebar."
  (let ((frame (emacs-widgets--sidebar-frame)))
    (set-frame-parameter frame parameter (not (frame-parameter frame parameter)))
    (emacs-widgets--sidebar-update frame)
    (frame-parameter frame parameter)))

(defun emacs-widgets-sidebar-sort ()
  "Sort the files in the sidebar by date, or by name again."
  (interactive)
  (message "Sorted by %s" (if (emacs-widgets--sidebar-switch 'emacs-widgets-sidebar-by-date)
                              "date" "name")))

(defun emacs-widgets-sidebar-toggle-hidden ()
  "Show the files that `emacs-widgets-sidebar-hidden' leaves out, or hide them."
  (interactive)
  (message "Hidden files %s" (if (emacs-widgets--sidebar-switch 'emacs-widgets-sidebar-show-hidden)
                                 "shown" "left out")))

;; Folders

(defun emacs-widgets--sidebar-read-folder (prompt)
  "Ask for a folder with PROMPT."
  (emacs-widgets--sidebar-ask #'read-directory-name prompt nil nil t))

;;;###autoload
(defun emacs-widgets-sidebar-open-folder (folder)
  "Show only FOLDER in the sidebar.
If `emacs-widgets-project-mode' is on, FOLDER is then also the project of
the frame, see `emacs-widgets-project-open'."
  (interactive (list (emacs-widgets--sidebar-read-folder "Open folder: ")))
  (emacs-widgets-project-open folder)
  (emacs-widgets--sidebar-show))

;;;###autoload
(defun emacs-widgets-sidebar-add-folder (folder)
  "Show FOLDER in the sidebar of this frame, below the folders that are there."
  (interactive (list (emacs-widgets--sidebar-read-folder "Add folder: ")))
  (emacs-widgets-project-add folder)
  (emacs-widgets--sidebar-show))

(defun emacs-widgets-sidebar-remove-folder (folder)
  "Take FOLDER out of the sidebar of this frame.  Its files stay as they are."
  (interactive
   (let ((folders (or (emacs-widgets-project-folders) (user-error "The sidebar has no folder")))
         (selected (and emacs-widgets--sidebar-hold
                        (directory-file-name (emacs-widgets--sidebar-selected)))))
     (list (cond ((not selected) (completing-read "Close folder: " folders nil t))
                 ((member selected folders) selected)
                 (t (user-error "Go to the folder at the top to close it"))))))
  (emacs-widgets-project-set-folders
   (remove (directory-file-name (expand-file-name folder)) (emacs-widgets-project-folders))))

(defun emacs-widgets--sidebar-open-recent (folder)
  "Open FOLDER, a recent project, in this frame."
  (if emacs-widgets-project-mode
      (progn (emacs-widgets-project-open folder 'here)
             (project-switch-project folder))
    (emacs-widgets-sidebar-open-folder folder)))

;; Keys
;;
;; Emacs always has the keyboard.  While the keys act on the sidebar, its keymap
;; is in front of the others.  Any command from elsewhere takes it away again.

(defmacro emacs-widgets--define-sidebar-commands (&rest commands)
  "Define a command for each of COMMANDS, which are (NAME ACTION COUNT DOC).
COUNT is 1, or -1 for a command that goes back.  The prefix argument
multiplies it."
  `(progn
     ,@(mapcar (pcase-lambda (`(,name ,action ,count ,doc))
                 `(defun ,name (&optional n)
                    ,doc
                    (interactive "p")
                    (emacs-widgets--sidebar-do ,action (* ,count (or n 1)))))
               commands)))

(emacs-widgets--define-sidebar-commands
 (emacs-widgets-sidebar-next "move" 1 "Select the next row in the sidebar.")
 (emacs-widgets-sidebar-previous "move" -1 "Select the previous row in the sidebar.")
 (emacs-widgets-sidebar-page-down "page-down" 1 "Move down one page in the sidebar.")
 (emacs-widgets-sidebar-page-up "page-up" 1 "Move up one page in the sidebar.")
 (emacs-widgets-sidebar-first "first" 1 "Select the first row in the sidebar.")
 (emacs-widgets-sidebar-last "last" 1 "Select the last row in the sidebar.")
 (emacs-widgets-sidebar-enter "enter" 1 "Open the selected folder, or go into it if it is open.")
 (emacs-widgets-sidebar-leave "leave" 1 "Close the selected folder, or go to the folder above.")
 (emacs-widgets-sidebar-up "up" 1 "Go to the folder above.")
 (emacs-widgets-sidebar-toggle-folder "toggle" 1 "Open or close the selected folder.")
 (emacs-widgets-sidebar-fold "fold" 1 "Close the folder that you are in, or open it again.")
 (emacs-widgets-sidebar-fold-all "fold-all" 1 "Close all the folders.")
 (emacs-widgets-sidebar-unmark-all "unmark-all" 1 "Take away all marks, also in closed folders.")
 (emacs-widgets-sidebar-edit-name "rename" 1 "Edit the name of the selected file or folder in its row.")
 (emacs-widgets-sidebar-new-file "new-file" 1 "Create a file in the selected folder.")
 (emacs-widgets-sidebar-new-folder "new-folder" 1 "Create a folder in the selected folder.")
 (emacs-widgets-sidebar-reload "reload" 1 "Read the files in the sidebar again.")
 (emacs-widgets-sidebar-open-menu "menu" 1 "Open the menu of the sidebar on the selected row."))

(defun emacs-widgets--sidebar-rows ()
  "The rows of the sidebar, from the top.
Each is an alist with `path', and with `mark', `root' and `selected' if
they apply.  The path of a folder ends in a slash."
  (json-parse-string (emacs-widgets--sidebar-list
                      (emacs-widgets--frame-id (emacs-widgets--sidebar-frame)))
                     :object-type 'alist :array-type 'list :false-object nil))

(defun emacs-widgets--sidebar-at (rows)
  "The number of the selected row in ROWS."
  (or (seq-position rows t (lambda (row _) (alist-get 'selected row)))
      (user-error "Nothing is selected in the sidebar")))

(defun emacs-widgets--sidebar-selected ()
  "The path selected in the sidebar.  The path of a folder ends in a slash."
  (let ((rows (emacs-widgets--sidebar-rows)))
    (alist-get 'path (nth (emacs-widgets--sidebar-at rows) rows))))

(defun emacs-widgets--sidebar-ask (function &rest arguments)
  "Call FUNCTION with ARGUMENTS to ask the user something.
The keys do not act on the sidebar until there is an answer."
  (let ((held emacs-widgets--sidebar-hold))
    (emacs-widgets-sidebar-quit)
    (unwind-protect (apply function arguments)
      (when held (emacs-widgets--sidebar-grab)))))

;; Moving

(defun emacs-widgets--sidebar-seek (test n)
  "Select the Nth row after this one that TEST accepts, or before it if N < 0."
  (let* ((rows (emacs-widgets--sidebar-rows))
         (at (emacs-widgets--sidebar-at rows))
         (numbers (seq-keep (lambda (cell) (and (funcall test (car cell)) (cdr cell)))
                            (seq-map-indexed #'cons rows)))
         (there (if (< n 0)
                    (nth (- -1 n) (reverse (seq-filter (lambda (number) (< number at)) numbers)))
                  (nth (1- n) (seq-filter (lambda (number) (> number at)) numbers)))))
    (if there (emacs-widgets--sidebar-do "move" (- there at))
      (user-error "No such row"))))

(defmacro emacs-widgets--define-sidebar-seeks (&rest pairs)
  "Define commands from PAIRS, which are (NEXT PREVIOUS WHAT TEST).
WHAT names the rows that TEST, a form that can use `row', accepts."
  `(progn
     ,@(mapcan (pcase-lambda (`(,next ,previous ,what ,test))
                 `((defun ,next (n)
                     ,(format "Go to the next %s in the sidebar." what)
                     (interactive "p")
                     (emacs-widgets--sidebar-seek (lambda (row) ,test) n))
                   (defun ,previous (n)
                     ,(format "Go to the previous %s in the sidebar." what)
                     (interactive "p")
                     (emacs-widgets--sidebar-seek (lambda (row) ,test) (- n)))))
               pairs)))

(emacs-widgets--define-sidebar-seeks
 (emacs-widgets-sidebar-next-folder emacs-widgets-sidebar-previous-folder
                                    "folder" (directory-name-p (alist-get 'path row)))
 (emacs-widgets-sidebar-next-marked emacs-widgets-sidebar-previous-marked
                                    "marked file" (alist-get 'mark row))
 (emacs-widgets-sidebar-next-root emacs-widgets-sidebar-previous-root
                                  "folder at the top" (alist-get 'root row)))

(defun emacs-widgets-sidebar-goto-file (file)
  "Select FILE in the sidebar and open the folders above it."
  (interactive
   (list (emacs-widgets--sidebar-ask
          #'read-file-name "Goto file: " (emacs-widgets--sidebar-selected-folder) nil t)))
  (or (emacs-widgets--sidebar-reveal (emacs-widgets--frame-id (emacs-widgets--sidebar-frame))
                                     (directory-file-name (expand-file-name file)))
      (user-error "The sidebar does not show %s" file)))

;; Marks

(defun emacs-widgets--sidebar-set-marks (mark numbers)
  "Give MARK to the rows with NUMBERS, or take their marks away if it is nil."
  (emacs-widgets--sidebar-mark
   (emacs-widgets--frame-id (emacs-widgets--sidebar-frame)) (json-serialize (vconcat numbers)) (or mark "")))

(defun emacs-widgets--sidebar-mark-next (mark n)
  "Give MARK to the next N files and go past them.
If N is negative, go back over the files and give it to those."
  (let ((at (emacs-widgets--sidebar-at (emacs-widgets--sidebar-rows))))
    (emacs-widgets--sidebar-set-marks
     mark (if (< n 0) (number-sequence (max 0 (+ at n)) (1- at)) (number-sequence at (+ at n -1))))
    (emacs-widgets--sidebar-do "move" n)))

(defun emacs-widgets-sidebar-mark (n)
  "Mark the selected file, or the next N files."
  (interactive "p")
  (emacs-widgets--sidebar-mark-next "*" n))

(defun emacs-widgets-sidebar-flag (n)
  "Flag the selected file, or the next N files, to move to the Bin.
\\<emacs-widgets-sidebar-map>\\[emacs-widgets-sidebar-trash-flagged] then moves them."
  (interactive "p")
  (emacs-widgets--sidebar-mark-next "D" n))

(defun emacs-widgets-sidebar-unmark (n)
  "Take the mark away from the selected file, or from the next N files."
  (interactive "p")
  (emacs-widgets--sidebar-mark-next nil n))

(defun emacs-widgets-sidebar-unmark-backward (n)
  "Go back to the previous file, or over N files, and take the marks away."
  (interactive "p")
  (emacs-widgets--sidebar-mark-next nil (- n)))

(defun emacs-widgets-sidebar-toggle-marks ()
  "Mark the files that have no mark, and unmark the marked ones."
  (interactive)
  (let ((rows (seq-map-indexed #'cons (emacs-widgets--sidebar-rows))))
    (pcase-dolist (`(,old ,new) '((nil "*") ("*" nil)))
      (emacs-widgets--sidebar-set-marks
       new (seq-keep (pcase-lambda (`(,row . ,number)) (and (equal (alist-get 'mark row) old) number))
                     rows)))))

(defun emacs-widgets--sidebar-mark-if (mark unmark test)
  "Give MARK to each file whose path TEST accepts, or take it away if UNMARK."
  (let ((numbers (seq-keep (pcase-lambda (`(,row . ,number))
                             (and (not (alist-get 'root row)) (funcall test (alist-get 'path row)) number))
                           (seq-map-indexed #'cons (emacs-widgets--sidebar-rows)))))
    (emacs-widgets--sidebar-set-marks (if unmark nil mark) numbers)
    (message "%d %s" (length numbers) (if unmark "unmarked" (if (equal mark "D") "flagged" "marked")))))

(defmacro emacs-widgets--define-sidebar-marks (&rest commands)
  "Define commands from COMMANDS, which are (NAME MARK WHAT TEST [PROMPT]).
TEST is a form that can use `path', and `answer' if there is a PROMPT."
  `(progn
     ,@(mapcar (pcase-lambda (`(,name ,mark ,what ,test ,prompt))
                 `(defun ,name (,@(and prompt '(answer)) &optional unmark)
                    ,(format "%s %s that the sidebar shows.\nWith a prefix argument UNMARK, unmark them."
                             (if (equal mark "D") "Flag" "Mark") what)
                    (interactive ,(if prompt
                                      `(list (emacs-widgets--sidebar-ask #'read-string ,prompt)
                                             current-prefix-arg)
                                    "P"))
                    (emacs-widgets--sidebar-mark-if ,mark unmark (lambda (path) ,test))))
               commands)))

(defun emacs-widgets--sidebar-name (path)
  "The name of the file or folder at PATH."
  (file-name-nondirectory (directory-file-name path)))

(emacs-widgets--define-sidebar-marks
 (emacs-widgets-sidebar-mark-folders "*" "the folders" (directory-name-p path))
 (emacs-widgets-sidebar-mark-executables
  "*" "the programs" (and (not (directory-name-p path)) (file-executable-p path)))
 (emacs-widgets-sidebar-mark-links
  "*" "the symbolic links" (file-symlink-p (directory-file-name path)))
 (emacs-widgets-sidebar-mark-all "*" "all the files" (stringp path))
 (emacs-widgets-sidebar-mark-extension
  "*" "the files with an extension"
  (equal (file-name-extension path) (string-remove-prefix "." answer)) "Mark files with extension: ")
 (emacs-widgets-sidebar-mark-regexp
  "*" "the files with a name that matches a regexp"
  (string-match-p answer (emacs-widgets--sidebar-name path)) "Mark files (regexp): ")
 (emacs-widgets-sidebar-mark-containing
  "*" "the files with text that matches a regexp"
  (and (file-regular-p path) (file-readable-p path)
       (with-temp-buffer (insert-file-contents path) (re-search-forward answer nil t)))
  "Mark files containing (regexp): ")
 (emacs-widgets-sidebar-flag-regexp
  "D" "the files with a name that matches a regexp"
  (string-match-p answer (emacs-widgets--sidebar-name path)) "Flag for deletion (regexp): ")
 (emacs-widgets-sidebar-flag-backups "D" "the backup files" (backup-file-name-p path))
 (emacs-widgets-sidebar-flag-auto-saves
  "D" "the auto-save files" (auto-save-file-name-p (file-name-nondirectory path))))

;; Files

(defvar emacs-widgets--sidebar-choice nil
  "How the menu chose the current command, or nil if it did not.
It is `one' if the command acts on the selected file and not on the
marked ones, and `all' if it does not matter.  A choice from a menu is
clear, so the command does not ask whether to do it.")

(defun emacs-widgets--sidebar-files (&optional arg)
  "The paths a command acts on: the marked files, or else the selected one.
As in Dired, a number ARG means the next ARG files, any other ARG means
the selected file, and files in closed folders do not count."
  (let* ((rows (emacs-widgets--sidebar-rows))
         (at (emacs-widgets--sidebar-at rows)))
    (mapcar (lambda (row) (directory-file-name (alist-get 'path row)))
            (cond ((and (integerp arg) (< arg 0)) (seq-subseq rows (max 0 (+ at arg)) at))
                  ((integerp arg) (seq-take (nthcdr at rows) arg))
                  ((and (not arg) (not (eq emacs-widgets--sidebar-choice 'one))
                        (seq-filter (lambda (row) (equal (alist-get 'mark row) "*")) rows)))
                  (t (list (nth at rows)))))))

(defun emacs-widgets--sidebar-refuse-roots (files)
  "Signal an error if one of FILES is a folder at the top of the sidebar."
  (when (seq-intersection files (emacs-widgets-project-folders))
    (user-error (substitute-command-keys "This is a whole folder of the sidebar.  \
\\<emacs-widgets-sidebar-map>\\[emacs-widgets-sidebar-remove-folder] closes it and keeps its files"))))

(defun emacs-widgets--sidebar-selected-folder ()
  "The selected folder, or the folder of the selected file."
  (file-name-directory (emacs-widgets--sidebar-selected)))

(defun emacs-widgets--sidebar-visit (function path)
  "Give the keys back to the text and call FUNCTION, which shows a file, on PATH."
  (emacs-widgets-sidebar-quit)
  ;; A click can come while the minibuffer waits for an answer.
  (when (window-minibuffer-p) (select-window (minibuffer-selected-window)))
  (funcall function path))

(defun emacs-widgets-sidebar-open (&optional function)
  "Open the selected file, or open or close the selected folder.
FUNCTION shows the file.  Without it, that is `find-file'."
  (interactive)
  (let ((path (emacs-widgets--sidebar-selected)))
    (if (directory-name-p path)
        (emacs-widgets--sidebar-do "toggle")
      (emacs-widgets--sidebar-visit (or function #'find-file) path))))

(defun emacs-widgets-sidebar-open-other-window ()
  "Open the selected file in another window."
  (interactive)
  (emacs-widgets-sidebar-open #'find-file-other-window))

(defun emacs-widgets-sidebar-display ()
  "Show the selected file in another window, and stay in the sidebar."
  (interactive)
  (let ((path (emacs-widgets--sidebar-selected)))
    (unless (directory-name-p path)
      (display-buffer (find-file-noselect path) '(nil (inhibit-same-window . t))))))

(defun emacs-widgets-sidebar-find-file ()
  "Ask for a file, from the selected folder on, and open or create it."
  (interactive)
  (let ((default-directory (emacs-widgets--sidebar-selected-folder)))
    (emacs-widgets-sidebar-quit)
    (call-interactively #'find-file)))

(defun emacs-widgets--sidebar-trash-files (files)
  "Move FILES to the Bin after the user agrees."
  (require 'dired)
  (emacs-widgets--sidebar-refuse-roots files)
  (let ((names (mapcar #'emacs-widgets--sidebar-name files)))
    (when (or emacs-widgets--sidebar-choice
              (emacs-widgets--sidebar-ask
               #'dired-mark-pop-up nil 'delete names #'y-or-n-p
               (format "Move %s to the Bin? " (dired-mark-prompt nil names))))
      (dolist (file files)
        ;; A folder takes the files below it along.
        (when (or (file-exists-p file) (file-symlink-p file)) (emacs-widgets--sidebar-trash file)))
      (when (cdr files) (message "Moved %d files to the Bin" (length files)))
      (emacs-widgets--sidebar-do "reload"))))

(defun emacs-widgets-sidebar-trash (&optional arg)
  "Move the marked files, or else the selected one, to the Bin.
With a number ARG, move the next ARG files instead."
  (interactive "P")
  (emacs-widgets--sidebar-trash-files (emacs-widgets--sidebar-files arg)))

(defun emacs-widgets-sidebar-trash-flagged ()
  "Move the files flagged for deletion to the Bin."
  (interactive)
  (emacs-widgets--sidebar-trash-files
   (or (seq-keep (lambda (row) (and (equal (alist-get 'mark row) "D")
                                    (directory-file-name (alist-get 'path row))))
                 (emacs-widgets--sidebar-rows))
       (user-error "No files are flagged for deletion"))))

(defun emacs-widgets-sidebar-copy-name (&optional arg)
  "Copy the names of the marked files, or else of the selected one.
With ARG zero, copy the whole paths.  With \\[universal-argument], copy
the paths below the folder at the top of the sidebar."
  (interactive "P")
  (let* ((roots (emacs-widgets-project-folders))
         (names (mapcar (lambda (file)
                          (cond ((eql arg 0) file)
                                ((consp arg)
                                 (file-relative-name
                                  file (seq-find (lambda (root) (file-in-directory-p file root)) roots)))
                                (t (file-name-nondirectory file))))
                        (emacs-widgets--sidebar-files (and (integerp arg) (/= arg 0) arg))))
         (text (mapconcat (if (cdr names) #'shell-quote-argument #'identity) names " ")))
    (kill-new text)
    (message "%s" text)))

(defun emacs-widgets-sidebar-copy-path ()
  "Copy the whole paths of the marked files, or else of the selected one."
  (interactive)
  (emacs-widgets-sidebar-copy-name 0))

(defun emacs-widgets-sidebar-reveal-in-finder ()
  "Show the marked files, or else the selected one, in the Finder."
  (interactive)
  (apply #'call-process "open" nil 0 nil "-R" (emacs-widgets--sidebar-files)))

;; Commands of Dired

(defun emacs-widgets--sidebar-read-target (prompt folder _operation arg files &rest _)
  "Ask for a folder with the window of the Mac, for a command from the menu.
PROMPT, FOLDER, ARG and FILES are as in `dired-mark-read-file-name'."
  (read-directory-name (format prompt (dired-mark-prompt arg files)) folder nil t))

(defvar dired-mode-hook)
(defvar dired-no-confirm)
(defvar dired-after-readin-hook)
(defvar dired-before-readin-hook)

(defun emacs-widgets--sidebar-dired-buffer (files)
  "A Dired buffer that lists only FILES, and has them marked if there are several."
  (let* ((completion-ignore-case nil)
         (folder (file-name-directory (if (cdr files) (try-completion "" files) (car files))))
         ;; What the user adds to Dired, such as hiding some files, is for its listing.
         (dired-mode-hook nil) (dired-after-readin-hook nil) (dired-before-readin-hook nil)
         (buffer (dired-noselect
                  (cons folder (mapcar (lambda (file) (file-relative-name file folder)) files)) "-al")))
    (with-current-buffer buffer
      (goto-char (point-min))
      (dired-goto-file (car files))
      (when (cdr files) (save-excursion (dired-toggle-marks))))
    buffer))

(defun emacs-widgets--sidebar-call-dired (command stay arg)
  "Call COMMAND of Dired on the files that ARG selects.
If STAY, the keys act on the sidebar again afterwards."
  (require 'dired-x)
  (require 'dired-aux)
  (let ((files (emacs-widgets--sidebar-files arg))
        (current-prefix-arg (and (not (integerp arg)) arg)))
    (when (string-match-p "rename\\|upcase\\|downcase" (symbol-name command))
      (emacs-widgets--sidebar-refuse-roots files))
    (unless stay (emacs-widgets-sidebar-quit))
    (let ((buffer (emacs-widgets--sidebar-dired-buffer files)))
      (unwind-protect
          (emacs-widgets--sidebar-ask
           (lambda ()
             (with-current-buffer buffer
               (if (not emacs-widgets--sidebar-choice)
                   (call-interactively command)
                 (cl-letf (((symbol-function 'dired-mark-read-file-name)
                            #'emacs-widgets--sidebar-read-target)
                           (dired-no-confirm t))
                   (call-interactively command))))))
        (when (buffer-live-p buffer) (kill-buffer buffer))
        (emacs-widgets--sidebar-do "reload")))))

(defmacro emacs-widgets--define-sidebar-dired (stay &rest commands)
  "Define a sidebar command for each of COMMANDS, which belong to Dired.
STAY says whether the keys go on acting on the sidebar afterwards."
  `(progn
     ,@(mapcar (lambda (command)
                 `(defun ,(intern (concat "emacs-widgets-sidebar-"
                                          (string-remove-prefix "dired-" (symbol-name command))))
                      (&optional arg)
                    ,(format "Call `%s' on the marked files or this one.
With a number ARG, call it on the next ARG files instead." command)
                    (interactive "P")
                    (emacs-widgets--sidebar-call-dired ',command ,stay arg)))
               commands)))

(emacs-widgets--define-sidebar-dired
 t
 dired-do-copy dired-do-rename dired-do-symlink dired-do-relsymlink dired-do-hardlink
 dired-do-chmod dired-do-chgrp dired-do-chown dired-do-touch dired-do-compress dired-do-compress-to
 dired-do-print dired-do-load dired-do-byte-compile dired-do-open dired-show-file-type
 dired-do-shell-command dired-do-async-shell-command browse-url-of-dired-file
 dired-do-copy-regexp dired-do-rename-regexp dired-do-symlink-regexp dired-do-relsymlink-regexp
 dired-do-hardlink-regexp dired-upcase dired-downcase)

(emacs-widgets--define-sidebar-dired
 nil
 dired-view-file dired-diff dired-do-find-marked-files dired-do-find-regexp
 dired-do-find-regexp-and-replace dired-do-info dired-do-man)

(defun emacs-widgets-sidebar-quit ()
  "Give the keys back to the text."
  (interactive)
  (when emacs-widgets--sidebar-hold (funcall (cdr emacs-widgets--sidebar-hold))))

(defvar-keymap emacs-widgets-sidebar-map
  :doc "Keys that act on the sidebar.  They are the keys of Dired."
  :suppress t
  ;; Moving
  "n" #'emacs-widgets-sidebar-next
  "C-n" #'emacs-widgets-sidebar-next
  "SPC" #'emacs-widgets-sidebar-next
  "<down>" #'emacs-widgets-sidebar-next
  "p" #'emacs-widgets-sidebar-previous
  "C-p" #'emacs-widgets-sidebar-previous
  "S-SPC" #'emacs-widgets-sidebar-previous
  "<up>" #'emacs-widgets-sidebar-previous
  "C-v" #'emacs-widgets-sidebar-page-down
  "<next>" #'emacs-widgets-sidebar-page-down
  "M-v" #'emacs-widgets-sidebar-page-up
  "<prior>" #'emacs-widgets-sidebar-page-up
  "M-<" #'emacs-widgets-sidebar-first
  "<home>" #'emacs-widgets-sidebar-first
  "M->" #'emacs-widgets-sidebar-last
  "<end>" #'emacs-widgets-sidebar-last
  ">" #'emacs-widgets-sidebar-next-folder
  "<" #'emacs-widgets-sidebar-previous-folder
  "M-}" #'emacs-widgets-sidebar-next-marked
  "M-{" #'emacs-widgets-sidebar-previous-marked
  "C-M-n" #'emacs-widgets-sidebar-next-root
  "C-M-p" #'emacs-widgets-sidebar-previous-root
  "^" #'emacs-widgets-sidebar-up
  "C-M-u" #'emacs-widgets-sidebar-up
  "j" #'emacs-widgets-sidebar-goto-file
  ;; Folders
  "C-f" #'emacs-widgets-sidebar-enter
  "<right>" #'emacs-widgets-sidebar-enter
  "C-M-d" #'emacs-widgets-sidebar-enter
  "i" #'emacs-widgets-sidebar-enter
  "C-b" #'emacs-widgets-sidebar-leave
  "<left>" #'emacs-widgets-sidebar-leave
  "TAB" #'emacs-widgets-sidebar-toggle-folder
  "$" #'emacs-widgets-sidebar-fold
  "M-$" #'emacs-widgets-sidebar-fold-all
  "k" #'emacs-widgets-sidebar-remove-folder
  "<remap> <dired>" #'emacs-widgets-sidebar-open-folder
  "<remap> <dired-other-window>" #'emacs-widgets-sidebar-add-folder
  ;; Opening
  "RET" #'emacs-widgets-sidebar-open
  "e" #'emacs-widgets-sidebar-open
  "f" #'emacs-widgets-sidebar-open
  "a" #'emacs-widgets-sidebar-open
  "o" #'emacs-widgets-sidebar-open-other-window
  "C-o" #'emacs-widgets-sidebar-display
  "v" #'emacs-widgets-sidebar-view-file
  "E" #'emacs-widgets-sidebar-do-open
  "W" #'emacs-widgets-sidebar-browse-url-of-dired-file
  "F" #'emacs-widgets-sidebar-do-find-marked-files
  "<remap> <find-file>" #'emacs-widgets-sidebar-find-file
  ;; Marks
  "m" #'emacs-widgets-sidebar-mark
  "d" #'emacs-widgets-sidebar-flag
  "u" #'emacs-widgets-sidebar-unmark
  "DEL" #'emacs-widgets-sidebar-unmark-backward
  "U" #'emacs-widgets-sidebar-unmark-all
  "t" #'emacs-widgets-sidebar-toggle-marks
  "~" #'emacs-widgets-sidebar-flag-backups
  "#" #'emacs-widgets-sidebar-flag-auto-saves
  "* m" #'emacs-widgets-sidebar-mark
  "* u" #'emacs-widgets-sidebar-unmark
  "* DEL" #'emacs-widgets-sidebar-unmark-backward
  "* !" #'emacs-widgets-sidebar-unmark-all
  "* t" #'emacs-widgets-sidebar-toggle-marks
  "* s" #'emacs-widgets-sidebar-mark-all
  "* /" #'emacs-widgets-sidebar-mark-folders
  "* *" #'emacs-widgets-sidebar-mark-executables
  "* @" #'emacs-widgets-sidebar-mark-links
  "* ." #'emacs-widgets-sidebar-mark-extension
  "* %" #'emacs-widgets-sidebar-mark-regexp
  "* C-n" #'emacs-widgets-sidebar-next-marked
  "* C-p" #'emacs-widgets-sidebar-previous-marked
  "% m" #'emacs-widgets-sidebar-mark-regexp
  "% g" #'emacs-widgets-sidebar-mark-containing
  "% d" #'emacs-widgets-sidebar-flag-regexp
  ;; Files
  "D" #'emacs-widgets-sidebar-trash
  "x" #'emacs-widgets-sidebar-trash-flagged
  "+" #'emacs-widgets-sidebar-new-folder
  "_" #'emacs-widgets-sidebar-new-file
  "<remap> <read-only-mode>" #'emacs-widgets-sidebar-edit-name
  "w" #'emacs-widgets-sidebar-copy-name
  "C" #'emacs-widgets-sidebar-do-copy
  "R" #'emacs-widgets-sidebar-do-rename
  "S" #'emacs-widgets-sidebar-do-symlink
  "Y" #'emacs-widgets-sidebar-do-relsymlink
  "H" #'emacs-widgets-sidebar-do-hardlink
  "M" #'emacs-widgets-sidebar-do-chmod
  "G" #'emacs-widgets-sidebar-do-chgrp
  "O" #'emacs-widgets-sidebar-do-chown
  "T" #'emacs-widgets-sidebar-do-touch
  "Z" #'emacs-widgets-sidebar-do-compress
  "c" #'emacs-widgets-sidebar-do-compress-to
  "P" #'emacs-widgets-sidebar-do-print
  "L" #'emacs-widgets-sidebar-do-load
  "B" #'emacs-widgets-sidebar-do-byte-compile
  "I" #'emacs-widgets-sidebar-do-info
  "N" #'emacs-widgets-sidebar-do-man
  "!" #'emacs-widgets-sidebar-do-shell-command
  "X" #'emacs-widgets-sidebar-do-shell-command
  "&" #'emacs-widgets-sidebar-do-async-shell-command
  "A" #'emacs-widgets-sidebar-do-find-regexp
  "Q" #'emacs-widgets-sidebar-do-find-regexp-and-replace
  "=" #'emacs-widgets-sidebar-diff
  "y" #'emacs-widgets-sidebar-show-file-type
  "% C" #'emacs-widgets-sidebar-do-copy-regexp
  "% R" #'emacs-widgets-sidebar-do-rename-regexp
  "% r" #'emacs-widgets-sidebar-do-rename-regexp
  "% S" #'emacs-widgets-sidebar-do-symlink-regexp
  "% Y" #'emacs-widgets-sidebar-do-relsymlink-regexp
  "% H" #'emacs-widgets-sidebar-do-hardlink-regexp
  "% u" #'emacs-widgets-sidebar-upcase
  "% l" #'emacs-widgets-sidebar-downcase
  ;; The sidebar
  "g" #'emacs-widgets-sidebar-reload
  "l" #'emacs-widgets-sidebar-reload
  "s" #'emacs-widgets-sidebar-sort
  "C-x M-o" #'emacs-widgets-sidebar-toggle-hidden
  "?" #'emacs-widgets-sidebar-open-menu
  "h" #'emacs-widgets-sidebar-help
  "q" #'emacs-widgets-sidebar-quit
  "C-g" #'emacs-widgets-sidebar-quit)

(defun emacs-widgets-sidebar-help ()
  "List the keys that act on the sidebar."
  (interactive)
  (describe-keymap 'emacs-widgets-sidebar-map))

(defun emacs-widgets--sidebar-keep-p ()
  "Whether the keys go on acting on the sidebar after `this-command'."
  (or (memq this-command '( undefined ignore digit-argument negative-argument
                            universal-argument universal-argument-more
                            emacs-widgets-sidebar-focus emacs-widgets-sidebar-run))
      (and (not (memq this-command '(emacs-widgets-sidebar-help emacs-widgets-sidebar-quit)))
           (where-is-internal this-command (list emacs-widgets-sidebar-map) t nil t))))

(defun emacs-widgets--sidebar-grab ()
  "Make the keys act on the sidebar of this frame.
If the minibuffer waits for an answer, it keeps the keys."
  (unless (or emacs-widgets--sidebar-hold (active-minibuffer-window))
    (let ((frame (emacs-widgets--sidebar-frame)))
      (emacs-widgets--sidebar-do "focus")
      ;; A question can come at any time, and its answer is not for the sidebar.
      (add-hook 'minibuffer-setup-hook #'emacs-widgets-sidebar-quit)
      (setq emacs-widgets--sidebar-hold
            (cons frame
                  (set-transient-map
                   emacs-widgets-sidebar-map #'emacs-widgets--sidebar-keep-p
                   (lambda ()
                     (setq emacs-widgets--sidebar-hold nil)
                     (remove-hook 'minibuffer-setup-hook #'emacs-widgets-sidebar-quit)
                     (when (frame-live-p frame)
                       (with-selected-frame frame (emacs-widgets--sidebar-do "unfocus"))))))))))

;;;###autoload
(defun emacs-widgets-sidebar-focus ()
  "Make the keys act on the sidebar of this frame, or stop that.
It shows the sidebar first if it is hidden.  A click in the sidebar does
the same.  The keys are:

\\{emacs-widgets-sidebar-map}
Any other command works as usual and gives the keys back to the text."
  (interactive)
  (if emacs-widgets--sidebar-hold
      (emacs-widgets-sidebar-quit)
    (unless (frame-parameter (emacs-widgets--sidebar-frame) 'emacs-widgets-sidebar)
      (emacs-widgets-sidebar-toggle))
    (unless (emacs-widgets-project-folders)
      (user-error (substitute-command-keys "No folder is open.  \\[project-switch-project] opens a project")))
    (emacs-widgets--sidebar-grab)))

;; Requests from the mouse and from the name field

(defun emacs-widgets--sidebar-trash (path)
  "Move PATH to the Bin and kill the buffers that show it.
A buffer with changes that are not saved stays."
  (let ((buffers (seq-filter (lambda (buffer)
                               (when-let* ((file (buffer-file-name buffer)))
                                 (or (equal file path)
                                     (string-prefix-p (file-name-as-directory path) file))))
                             (buffer-list))))
    (emacs-widgets--trash path)
    (dolist (buffer buffers)
      (unless (buffer-modified-p buffer) (kill-buffer buffer)))
    (message "Moved %s to the Bin" (file-name-nondirectory path))))

(defun emacs-widgets-sidebar-run (event)
  "Do what EVENT, from the sidebar, asks for in its frame."
  (interactive "e")
  (pcase-let ((`(,_ ,frame ,(map action path to only)) event))
    (when (frame-live-p frame)
      ;; This brings Emacs to the front, so do it only if there is a need.
      (unless (eq frame (selected-frame)) (select-frame-set-input-focus frame))
      (unwind-protect
          (pcase-exhaustive action
            ("focus" (emacs-widgets--sidebar-grab))
            ("show" (emacs-widgets--sidebar-visit #'find-file path) (emacs-widgets--sidebar-grab))
            ("open" (emacs-widgets--sidebar-visit #'find-file path))
            ("new-file" (make-empty-file path t) (emacs-widgets--sidebar-visit #'find-file path))
            ("new-folder" (make-directory path t))
            ("rename" (require 'dired-aux) (dired-rename-file path to nil))
            ("project" (emacs-widgets--sidebar-open-recent path))
            ("run" (call-interactively (setq this-command (intern path))))
            ("command"
             (emacs-widgets--sidebar-grab)
             (let ((emacs-widgets--sidebar-choice (if (eq only t) 'one 'all)))
               (call-interactively (intern path)))))
        ;; The command can select another frame.
        (when (frame-parameter (emacs-widgets--sidebar-frame) 'emacs-widgets-sidebar)
          (emacs-widgets--sidebar-do "reload"))))))

(keymap-global-set "<emacs-widgets-sidebar>" #'emacs-widgets-sidebar-run)

(provide 'emacs-widgets)
;;; emacs-widgets.el ends here
