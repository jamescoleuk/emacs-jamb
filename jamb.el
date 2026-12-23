;;; jamb.el --- A native Mac file sidebar -*- lexical-binding: t; -*-

;; Copyright (C) 2026 James Cole

;; Author: James Cole
;; Version: 0.4.0
;; Package-Requires: ((emacs "31.1") (sash "0.1.0"))
;; Keywords: files, frames
;; URL: https://github.com/jamescoleuk/emacs-jamb
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; `jamb-toggle' shows the folders of the frame in a native Mac file tree beside
;; the text.  `jamb-focus' makes the keys act on it, and they are the keys of
;; Dired.  See `jamb-map' and `jamb-menu'.
;;
;; The package `sash' keeps the folders of each frame.  If `sash-mode' is on,
;; each frame has a project of its own, and the sidebar shows that.
;;
;; A Swift module puts the tree on the window that holds the frame.  A click
;; cannot call Lisp directly, because Emacs lets a module run Lisp only while
;; Lisp is calling the module.  So Swift writes each click to a pipe, and the
;; pipe's filter queues it as an input event.  The command then runs from the
;; ordinary command loop, as it would from a key.

;;; Code:

(require 'map)
(eval-when-compile (require 'cl-lib))
(require 'seq)
(require 'subr-x)
(require 'sash)

(declare-function jamb--connect "jamb-module" (process))
(declare-function jamb--set "jamb-module" (frame-id json))
(declare-function jamb--perform "jamb-module" (frame-id command count))
(declare-function jamb--list "jamb-module" (frame-id))
(declare-function jamb--mark "jamb-module" (frame-id rows mark))
(declare-function jamb--reveal "jamb-module" (frame-id path))
(declare-function jamb--trash "jamb-module" (path))
(declare-function dired-goto-file "dired" (file))
(declare-function dired-mark-pop-up "dired" (buffer-or-name op-symbol files function &rest args))
(declare-function dired-mark-prompt "dired" (arg files &optional marker-char))
(declare-function dired-rename-file "dired-aux" (file newname ok-if-already-exists))
(declare-function dired-toggle-marks "dired" ())

(defgroup jamb nil
  "A native Mac file sidebar."
  :group 'files
  :prefix "jamb-")

(defconst jamb--directory
  (file-name-directory
   (file-truename
    (concat (file-name-sans-extension (or load-file-name buffer-file-name)) ".el")))
  "The folder of the source, where the module is.
Elpaca loads a compiled copy from another folder, which links to the source.")

;;; Module and channel

(defconst jamb--module-version "0.4.0"
  "The release whose compiled module this code works with.")

(defconst jamb--module-checksum
  "a0dcaa62dfa2e33d77404d3fe6acff90cb088dbc95f9137cb4082333de7163ff"
  "The SHA-256 checksum of that module.  `make stamp' writes it.")

(defun jamb--release-file ()
  "Where the module from the release goes."
  (expand-file-name (format "jamb-module-%s.dylib" jamb--module-version)
                    jamb--directory))

(defun jamb--module-file ()
  "The module to load: your own build if there is one, else the release."
  (let ((built (expand-file-name "jamb-module.dylib" jamb--directory)))
    (if (file-exists-p built) built (jamb--release-file))))

(defun jamb-install-module ()
  "Download the compiled module from its GitHub release.
Keep it only if its checksum is the one in this file."
  (interactive)
  (let ((url (format "https://github.com/jamescoleuk/emacs-jamb/releases/download/v%s/jamb-module.dylib"
                     jamb--module-version))
        (partial (concat (jamb--release-file) ".part")))
    (message "Downloading the jamb module...")
    (unwind-protect
        (with-temp-buffer
          (set-buffer-multibyte nil)
          (unless (eq 0 (call-process "curl" nil t nil "--fail" "--location" "--silent"
                                      "--show-error" "--max-time" "30" "--output" partial url))
            (error "Cannot download the jamb module: %s" (string-trim (buffer-string))))
          (erase-buffer)
          (insert-file-contents-literally partial)
          (unless (equal (secure-hash 'sha256 (current-buffer)) jamb--module-checksum)
            (error "The downloaded jamb module does not match its checksum"))
          (rename-file partial (jamb--release-file) t))
      (when (file-exists-p partial) (delete-file partial)))
    (message "Downloading the jamb module...done")))

(defvar jamb--process nil "The pipe that carries clicks from Swift.")

(defun jamb--start ()
  "Load the module and open its channel, unless that is already done.
Download the module first if it is not here yet."
  (unless (featurep 'ns)
    (user-error "The sidebar needs the GUI Emacs for the Mac"))
  (unless (fboundp 'jamb--connect)
    (unless (file-exists-p (jamb--module-file))
      (jamb-install-module))
    (module-load (jamb--module-file)))
  (unless (process-live-p jamb--process)
    (setq jamb--process
          (make-pipe-process :name "jamb" :buffer nil :noquery t
                             :coding 'utf-8-unix
                             :filter (jamb--line-filter)))
    (jamb--connect jamb--process)))

(defun jamb--line-filter ()
  "A process filter that queues an input event for each whole line of JSON."
  (let ((pending ""))
    (lambda (_process text)
      (let ((lines (split-string (concat pending text) "\n")))
        (setq pending (car (last lines)))
        (dolist (line (butlast lines))
          (let ((event (json-parse-string line :object-type 'alist)))
            (setq unread-command-events
                  (append unread-command-events
                          (list (list 'jamb-event
                                      (jamb--frame (map-elt event 'frame))
                                      event))))))))))

(defun jamb--frame-id (frame)
  "The address of FRAME, by which Swift finds its window."
  (let ((name (prin1-to-string frame)))
    (string-match "0x[[:xdigit:]]+\\(?:>\\'\\)" name)
    (substring name (match-beginning 0) -1)))

(defun jamb--frame (id)
  "The live frame whose address is ID, or nil."
  (seq-find (lambda (frame) (equal (jamb--frame-id frame) id)) (frame-list)))

;;; The folders of a frame

(defvar jamb--hold)

(defun jamb--refresh (frame)
  "Make the sidebar of FRAME show what the frame now has."
  (when (and (frame-live-p frame) (eq (framep frame) 'ns) (not (frame-parent frame))
             (frame-parameter frame 'jamb))
    (jamb--start)
    (jamb--update frame)))

(defvar jamb--timer nil "Waits to update the frames.")

(defun jamb--follow (&rest _)
  "Update the frames once the current command is over."
  (unless (eq (car jamb--hold) (selected-frame))
    (jamb-quit))
  (unless (memq jamb--timer timer-list)
    (setq jamb--timer
          (run-at-time 0 nil (lambda () (mapc #'jamb--refresh (frame-list)))))))

(defun jamb--watch ()
  "Keep the frames up to date from now on."
  (dolist (hook '( window-buffer-change-functions window-selection-change-functions
                   after-set-visited-file-name-hook))
    (add-hook hook #'jamb--follow))
  (add-hook 'after-make-frame-functions #'jamb--refresh))

(defun jamb--project-changed (frame)
  "Show the new folders of FRAME."
  (when (eq (framep frame) 'ns)
    (when sash-mode (jamb--watch))
    (jamb--refresh frame)))

(defcustom jamb-with-project t
  "Whether the sidebar opens when a frame gets a project.
If you hide it later, it stays hidden.  A new frame without a project has
no sidebar."
  :type 'boolean)

(defun jamb--project-opened (frame)
  "Show the sidebar with the first project of FRAME."
  (when (and jamb-with-project (eq (framep frame) 'ns))
    (set-frame-parameter frame 'jamb t)))

(add-hook 'sash-open-functions #'jamb--project-opened)
(add-hook 'sash-change-functions #'jamb--project-changed)
(add-to-list 'sash-frame-parameters 'jamb)

;;; Sidebar

(defcustom jamb-hidden '(".git" ".DS_Store" ".#*" "#*#")
  "Names that the sidebar leaves out, as shell patterns such as \"*.elc\".
The last two are the lock and auto-save files that Emacs makes."
  :type '(repeat string))

(defcustom jamb-width 240
  "How wide a new sidebar is, in pixels.  Drag its edge to change one."
  :type 'natnum)

(defcustom jamb-menu
  '((:label "Open" :symbol "arrow.up.forward" :command jamb-open :needs document)
    (:label "Open in Other Window" :symbol "rectangle.split.2x1"
            :command jamb-open-other-window :needs document)
    (:label "Open in Default App" :symbol "arrow.up.forward.app"
            :command jamb-do-open :needs files)
    separator
    (:label "New File" :symbol "doc.badge.plus" :command jamb-new-file)
    (:label "New Folder" :symbol "folder.badge.plus" :command jamb-new-folder)
    separator
    (:label "Rename" :symbol "pencil" :command jamb-edit-name :needs file)
    (:label "Move To…" :symbol "folder" :command jamb-do-rename :needs files)
    (:label "Copy To…" :symbol "plus.square.on.square" :command jamb-do-copy :needs files)
    (:label "Compress" :symbol "archivebox" :command jamb-do-compress :needs files)
    (:label "Move to Bin" :symbol "trash" :command jamb-trash :needs files)
    separator
    (:label "Reveal in Finder" :symbol "finder" :command jamb-reveal-in-finder)
    (:label "Copy Name" :symbol "character.cursor.ibeam" :command jamb-copy-name)
    (:label "Copy Path" :symbol "document.on.document" :command jamb-copy-path)
    separator
    (:label "Mark" :symbol "checkmark.circle" :items
            ((:label "Mark" :command jamb-mark :needs files)
             (:label "Unmark" :command jamb-unmark :needs files)
             (:label "Unmark All" :command jamb-unmark-all :needs marks)
             (:label "Invert Marks" :command jamb-toggle-marks)
             separator
             (:label "Mark Folders" :command jamb-mark-folders)
             (:label "Mark by Extension…" :command jamb-mark-extension)
             (:label "Mark by Name…" :command jamb-mark-regexp)
             (:label "Mark by Content…" :command jamb-mark-containing)
             separator
             (:label "Flag for Bin" :command jamb-flag :needs files)
             (:label "Move Flagged to Bin" :command jamb-trash-flagged :needs flags)))
    (:label "Tools" :symbol "wrench.and.screwdriver" :items
            ((:label "Shell Command…" :command jamb-do-shell-command)
             (:label "Search…" :command jamb-do-find-regexp)
             (:label "Search and Replace…" :command jamb-do-find-regexp-and-replace)
             (:label "Compare With…" :command jamb-diff :needs document)
             separator
             (:label "Permissions…" :command jamb-do-chmod :needs files)
             (:label "Date…" :command jamb-do-touch :needs files)
             (:label "Symbolic Link In…" :command jamb-do-symlink :needs files)))
    (:label "View" :symbol "eye" :needs top :items
            ((:label "Sort by Date" :command jamb-sort
                     :on jamb--by-date-p)
             (:label "Show Hidden Files" :command jamb-toggle-hidden
                     :on jamb--shows-hidden-p)
             separator
             (:label "Close All Folders" :command jamb-fold-all)
             (:label "Reload" :command jamb-reload)))
    separator
    (:label "Open Folder…" :symbol "folder" :command jamb-open-folder :needs top)
    (:label "Add Folder…" :symbol "plus.circle" :command jamb-add-folder :needs top)
    (:label "Close Folder" :symbol "minus.circle"
            :command jamb-remove-folder :needs top))
  "The menu of the sidebar: plists, and `separator' for a line.
A right-click opens it, and so does `jamb-open-menu'.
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

(defcustom jamb-buttons
  '((:label "New File" :symbol "doc.badge.plus" :command jamb-new-file)
    (:label "New Folder" :symbol "folder.badge.plus" :command jamb-new-folder)
    (:label "More" :symbol "ellipsis" :command jamb-open-menu))
  "Buttons that show while the pointer is over the name of a project.
They have the form of `jamb-menu'.  If this is nil,
there are none."
  :type '(repeat sexp))

(defvar jamb-map)

(defvar jamb--hold nil
  "While the keys act on a sidebar, its frame and the function that ends this.")

(defun jamb--this-frame ()
  "The frame whose sidebar the commands act on."
  (or (frame-parent) (selected-frame)))

(defun jamb--do (command &optional count)
  "Do COMMAND in the sidebar of this frame, COUNT times or once."
  (jamb--perform
   (jamb--frame-id (jamb--this-frame)) command (or count 1)))

;; What it shows

(defun jamb--by-date-p (frame)
  "Whether the sidebar of FRAME sorts its files by date."
  (frame-parameter frame 'jamb-by-date))

(defun jamb--shows-hidden-p (frame)
  "Whether the sidebar of FRAME shows hidden files."
  (frame-parameter frame 'jamb-show-hidden))

(defun jamb--keys (command)
  "The keys of COMMAND in the sidebar, the one that its keymap names first first."
  (nreverse
   (mapcan (lambda (key)
             (if (eq (aref key 0) 'remap) (where-is-internal (aref key 1)) (list key)))
           ;; A list of keymaps keeps the slow search of the global keymap out.
           (where-is-internal command (list jamb-map) nil nil t))))

(defun jamb--key (keys)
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

(defun jamb--item (item frame)
  "ITEM of the menu or the buttons of FRAME as an alist for JSON."
  (if (eq item 'separator)
      (make-hash-table)
    (let* ((label (plist-get item :label))
           (command (plist-get item :command))
           (keys (and command (jamb--keys command)))
           (on (plist-get item :on))
           (items (plist-get item :items)))
      (seq-filter #'cdr
                  `((label . ,label)
                    (symbol . ,(plist-get item :symbol))
                    (help . ,(or (plist-get item :help)
                                 (and keys (format "%s (%s)" label (key-description (car keys))))))
                    (command . ,(and command (symbol-name command)))
                    (key . ,(jamb--key keys))
                    (needs . ,(and (plist-get item :needs) (symbol-name (plist-get item :needs))))
                    (on . ,(and on (funcall on frame) t))
                    (items . ,(and items (jamb--items items frame))))))))

(defun jamb--items (items frame)
  "ITEMS of the menu or the buttons of FRAME as a vector for JSON."
  (vconcat (mapcar (lambda (item) (jamb--item item frame)) items)))

(defun jamb--guest (place)
  "The file or folder PLACE, which is in no folder of the frame, for JSON."
  (let* ((root (sash-root (file-name-directory place)))
         (name (sash-name root))
         (own-frame (and sash-mode sash-own-frame)))
    `((name . ,(file-name-nondirectory (directory-file-name place)))
      (path . ,place)
      (project . ,name)
      (buttons . [((label . ,(format "Add %s to This Frame" name))
                   (symbol . "plus")
                   (command . "sash-add"))
                  ((label . ,(format (if own-frame "Open %s in Its Own Frame" "Open %s") name))
                   (symbol . ,(if own-frame "macwindow.badge.plus" "arrow.forward"))
                   (command . "sash-open-this"))]))))

(defcustom jamb-recent 6
  "How many recent projects a sidebar with no folder offers."
  :type 'natnum)

(defun jamb--welcome (frame)
  "What the sidebar of FRAME offers while the frame has no folder, for JSON."
  (let* ((root (sash-guest frame))
         (recent (seq-filter (lambda (folder)
                               (and (not (file-remote-p folder)) (not (equal folder root))
                                    (file-directory-p folder)))
                             (mapcar (lambda (folder) (directory-file-name (expand-file-name folder)))
                                     (project-known-project-roots)))))
    `((title . ,(if sash-mode "No Project" "No Folder"))
      (buttons . ,(vconcat
                   (and root
                        `(((label . ,(format "Open “%s”" (sash-name root)))
                           (command . "sash-open-this"))))
                   (and sash-mode
                        '(((label . "Open Project…") (command . "project-switch-project"))))
                   '(((label . "Open Folder…") (command . "jamb-open-folder")))))
      (recent . ,(vconcat
                  (mapcar (lambda (folder) `((name . ,(file-name-nondirectory folder)) (path . ,folder)))
                          (seq-take recent jamb-recent)))))))

(defun jamb--place (frame)
  "The last file or folder that FRAME showed, or nil if its buffer is gone."
  (when-let* ((place (sash-place frame)))
    (set-frame-parameter frame 'jamb--place place))
  (let ((place (frame-parameter frame 'jamb--place)))
    (and place (or (directory-name-p place) (get-file-buffer place)) place)))

(defun jamb--update (frame)
  "Make the sidebar of FRAME show its folders and the file in its selected window.
The folders stay when the file is in none of them.  Then the file is a
guest, which shows below the tree."
  (let* ((visible (frame-parameter frame 'jamb))
         (folders (sash-folders frame))
         (place (and visible (jamb--place frame)))
         (holder (and place (sash-holder place folders))))
    (jamb--set
     (jamb--frame-id frame)
     (json-serialize
      `((visible . ,(if visible t :false))
        (width . ,jamb-width)
        (roots . ,(vconcat folders))
        ,@(and holder (not (directory-name-p place))
               `((file . ,(sash-path place holder))))
        ,@(and folders place (not holder) `((guest . ,(jamb--guest place))))
        ,@(and visible (not folders) `((welcome . ,(jamb--welcome frame))))
        (menu . ,(jamb--items jamb-menu frame))
        (buttons . ,(jamb--items jamb-buttons frame))
        (byDate . ,(if (jamb--by-date-p frame) t :false))
        (hidden . ,(if (jamb--shows-hidden-p frame) []
                     (vconcat jamb-hidden))))))))

;;;###autoload
(defun jamb-toggle ()
  "Show or hide a native file tree beside the text of this frame.
It shows the folders of the frame, and it stays there when you go to a
file from elsewhere.  If the frame has no folder, it offers some.  But if
`sash-mode' is off, it opens the project of the file in
the selected window.
`jamb-open-folder' and `jamb-add-folder'
change the folders."
  (interactive)
  (jamb--start)
  (jamb--watch)
  (let* ((frame (jamb--this-frame))
         (visible (not (frame-parameter frame 'jamb))))
    (set-frame-parameter frame 'jamb visible)
    (when (and visible (not sash-mode) (not (sash-folders frame)))
      (sash-set-folders
       (list (or (sash-guest frame)
                 (sash-root
                  (if (file-remote-p default-directory) "~/" default-directory))))
       frame))
    (jamb--update frame)))

;; The button in the title bar

(declare-function jamb--set-button "ext:jamb-module" (frame-id help))

(defvar jamb-button-mode)

(defun jamb--button-update (frame)
  "Give FRAME the sidebar button, or take it away if `jamb-button-mode' is off."
  (when (and (eq (framep frame) 'ns) (not (frame-parent frame)))
    (jamb--set-button (jamb--frame-id frame)
                      (if jamb-button-mode
                          (concat "Show or hide the sidebar"
                                  (when-let* ((key (where-is-internal 'jamb-toggle global-map t)))
                                    (format " (%s)" (key-description key))))
                        ""))))

;;;###autoload
(define-minor-mode jamb-button-mode
  "Toggle a button that shows or hides the sidebar, in every frame.
It is the standard sidebar button of the Mac, beside the window buttons."
  :global t
  (if jamb-button-mode
      (condition-case err
          (progn
            (jamb--start)
            (add-hook 'after-make-frame-functions #'jamb--button-update)
            (mapc #'jamb--button-update (frame-list)))
        (error
         (jamb-button-mode -1)
         (signal (car err) (cdr err))))
    (remove-hook 'after-make-frame-functions #'jamb--button-update)
    (when (fboundp 'jamb--set-button)
      (mapc #'jamb--button-update (frame-list)))))

(defun jamb--show ()
  "Show the sidebar of this frame as it now is."
  (if (frame-parameter (jamb--this-frame) 'jamb)
      (jamb--update (jamb--this-frame))
    (jamb-toggle)))

(defun jamb--switch (parameter)
  "Turn PARAMETER of this frame on or off, and update its sidebar."
  (let ((frame (jamb--this-frame)))
    (set-frame-parameter frame parameter (not (frame-parameter frame parameter)))
    (jamb--update frame)
    (frame-parameter frame parameter)))

(defun jamb-sort ()
  "Sort the files in the sidebar by date, or by name again."
  (interactive)
  (message "Sorted by %s" (if (jamb--switch 'jamb-by-date)
                              "date" "name")))

(defun jamb-toggle-hidden ()
  "Show the files that `jamb-hidden' leaves out, or hide them."
  (interactive)
  (message "Hidden files %s" (if (jamb--switch 'jamb-show-hidden)
                                 "shown" "left out")))

;; Folders

(defun jamb--read-folder (prompt)
  "Ask for a folder with PROMPT."
  (jamb--ask #'read-directory-name prompt nil nil t))

;;;###autoload
(defun jamb-open-folder (folder)
  "Show only FOLDER in the sidebar.
If `sash-mode' is on, FOLDER is then also the project of
the frame, see `sash-open'."
  (interactive (list (jamb--read-folder "Open folder: ")))
  (sash-open folder)
  (jamb--show))

;;;###autoload
(defun jamb-add-folder (folder)
  "Show FOLDER in the sidebar of this frame, below the folders that are there."
  (interactive (list (jamb--read-folder "Add folder: ")))
  (sash-add folder)
  (jamb--show))

(defun jamb-remove-folder (folder)
  "Take FOLDER out of the sidebar of this frame.  Its files stay as they are."
  (interactive
   (let ((folders (or (sash-folders) (user-error "The sidebar has no folder")))
         (selected (and jamb--hold
                        (directory-file-name (jamb--selected)))))
     (list (cond ((not selected) (completing-read "Close folder: " folders nil t))
                 ((member selected folders) selected)
                 (t (user-error "Go to the folder at the top to close it"))))))
  (sash-set-folders
   (remove (directory-file-name (expand-file-name folder)) (sash-folders))))

(defun jamb--open-recent (folder)
  "Open FOLDER, a recent project, in this frame."
  (if sash-mode
      (progn (sash-open folder 'here)
             (project-switch-project folder))
    (jamb-open-folder folder)))

;; Keys
;;
;; Emacs always has the keyboard.  While the keys act on the sidebar, its keymap
;; is in front of the others.  Any command from elsewhere takes it away again.

(defmacro jamb--define-commands (&rest commands)
  "Define a command for each of COMMANDS, which are (NAME ACTION COUNT DOC).
COUNT is 1, or -1 for a command that goes back.  The prefix argument
multiplies it."
  `(progn
     ,@(mapcar (pcase-lambda (`(,name ,action ,count ,doc))
                 `(defun ,name (&optional n)
                    ,doc
                    (interactive "p")
                    (jamb--do ,action (* ,count (or n 1)))))
               commands)))

(jamb--define-commands
 (jamb-next "move" 1 "Select the next row in the sidebar.")
 (jamb-previous "move" -1 "Select the previous row in the sidebar.")
 (jamb-page-down "page-down" 1 "Move down one page in the sidebar.")
 (jamb-page-up "page-up" 1 "Move up one page in the sidebar.")
 (jamb-first "first" 1 "Select the first row in the sidebar.")
 (jamb-last "last" 1 "Select the last row in the sidebar.")
 (jamb-enter "enter" 1 "Open the selected folder, or go into it if it is open.")
 (jamb-leave "leave" 1 "Close the selected folder, or go to the folder above.")
 (jamb-up "up" 1 "Go to the folder above.")
 (jamb-toggle-folder "toggle" 1 "Open or close the selected folder.")
 (jamb-fold "fold" 1 "Close the folder that you are in, or open it again.")
 (jamb-fold-all "fold-all" 1 "Close all the folders.")
 (jamb-unmark-all "unmark-all" 1 "Take away all marks, also in closed folders.")
 (jamb-edit-name "rename" 1 "Edit the name of the selected file or folder in its row.")
 (jamb-new-file "new-file" 1 "Create a file in the selected folder.")
 (jamb-new-folder "new-folder" 1 "Create a folder in the selected folder.")
 (jamb-reload "reload" 1 "Read the files in the sidebar again.")
 (jamb-open-menu "menu" 1 "Open the menu of the sidebar on the selected row."))

(defun jamb--rows ()
  "The rows of the sidebar, from the top.
Each is an alist with `path', and with `mark', `root' and `selected' if
they apply.  The path of a folder ends in a slash."
  (json-parse-string (jamb--list
                      (jamb--frame-id (jamb--this-frame)))
                     :object-type 'alist :array-type 'list :false-object nil))

(defun jamb--at (rows)
  "The number of the selected row in ROWS."
  (or (seq-position rows t (lambda (row _) (alist-get 'selected row)))
      (user-error "Nothing is selected in the sidebar")))

(defun jamb--selected ()
  "The path selected in the sidebar.  The path of a folder ends in a slash."
  (let ((rows (jamb--rows)))
    (alist-get 'path (nth (jamb--at rows) rows))))

(defun jamb--ask (function &rest arguments)
  "Call FUNCTION with ARGUMENTS to ask the user something.
The keys do not act on the sidebar until there is an answer."
  (let ((held jamb--hold))
    (jamb-quit)
    (unwind-protect (apply function arguments)
      (when held (jamb--grab)))))

;; Moving

(defun jamb--seek (test n)
  "Select the Nth row after this one that TEST accepts, or before it if N < 0."
  (let* ((rows (jamb--rows))
         (at (jamb--at rows))
         (numbers (seq-keep (lambda (cell) (and (funcall test (car cell)) (cdr cell)))
                            (seq-map-indexed #'cons rows)))
         (there (if (< n 0)
                    (nth (- -1 n) (reverse (seq-filter (lambda (number) (< number at)) numbers)))
                  (nth (1- n) (seq-filter (lambda (number) (> number at)) numbers)))))
    (if there (jamb--do "move" (- there at))
      (user-error "No such row"))))

(defmacro jamb--define-seeks (&rest pairs)
  "Define commands from PAIRS, which are (NEXT PREVIOUS WHAT TEST).
WHAT names the rows that TEST, a form that can use `row', accepts."
  `(progn
     ,@(mapcan (pcase-lambda (`(,next ,previous ,what ,test))
                 `((defun ,next (n)
                     ,(format "Go to the next %s in the sidebar." what)
                     (interactive "p")
                     (jamb--seek (lambda (row) ,test) n))
                   (defun ,previous (n)
                     ,(format "Go to the previous %s in the sidebar." what)
                     (interactive "p")
                     (jamb--seek (lambda (row) ,test) (- n)))))
               pairs)))

(jamb--define-seeks
 (jamb-next-folder jamb-previous-folder
                                    "folder" (directory-name-p (alist-get 'path row)))
 (jamb-next-marked jamb-previous-marked
                                    "marked file" (alist-get 'mark row))
 (jamb-next-root jamb-previous-root
                                  "folder at the top" (alist-get 'root row)))

(defun jamb-goto-file (file)
  "Select FILE in the sidebar and open the folders above it."
  (interactive
   (list (jamb--ask
          #'read-file-name "Goto file: " (jamb--selected-folder) nil t)))
  (or (jamb--reveal (jamb--frame-id (jamb--this-frame))
                                     (directory-file-name (expand-file-name file)))
      (user-error "The sidebar does not show %s" file)))

;; Marks

(defun jamb--set-marks (mark numbers)
  "Give MARK to the rows with NUMBERS, or take their marks away if it is nil."
  (jamb--mark
   (jamb--frame-id (jamb--this-frame)) (json-serialize (vconcat numbers)) (or mark "")))

(defun jamb--mark-next (mark n)
  "Give MARK to the next N files and go past them.
If N is negative, go back over the files and give it to those."
  (let ((at (jamb--at (jamb--rows))))
    (jamb--set-marks
     mark (if (< n 0) (number-sequence (max 0 (+ at n)) (1- at)) (number-sequence at (+ at n -1))))
    (jamb--do "move" n)))

(defun jamb-mark (n)
  "Mark the selected file, or the next N files."
  (interactive "p")
  (jamb--mark-next "*" n))

(defun jamb-flag (n)
  "Flag the selected file, or the next N files, to move to the Bin.
\\<jamb-map>\\[jamb-trash-flagged] then moves them."
  (interactive "p")
  (jamb--mark-next "D" n))

(defun jamb-unmark (n)
  "Take the mark away from the selected file, or from the next N files."
  (interactive "p")
  (jamb--mark-next nil n))

(defun jamb-unmark-backward (n)
  "Go back to the previous file, or over N files, and take the marks away."
  (interactive "p")
  (jamb--mark-next nil (- n)))

(defun jamb-toggle-marks ()
  "Mark the files that have no mark, and unmark the marked ones."
  (interactive)
  (let ((rows (seq-map-indexed #'cons (jamb--rows))))
    (pcase-dolist (`(,old ,new) '((nil "*") ("*" nil)))
      (jamb--set-marks
       new (seq-keep (pcase-lambda (`(,row . ,number)) (and (equal (alist-get 'mark row) old) number))
                     rows)))))

(defun jamb--mark-if (mark unmark test)
  "Give MARK to each file whose path TEST accepts, or take it away if UNMARK."
  (let ((numbers (seq-keep (pcase-lambda (`(,row . ,number))
                             (and (not (alist-get 'root row)) (funcall test (alist-get 'path row)) number))
                           (seq-map-indexed #'cons (jamb--rows)))))
    (jamb--set-marks (if unmark nil mark) numbers)
    (message "%d %s" (length numbers) (if unmark "unmarked" (if (equal mark "D") "flagged" "marked")))))

(defmacro jamb--define-marks (&rest commands)
  "Define commands from COMMANDS, which are (NAME MARK WHAT TEST [PROMPT]).
TEST is a form that can use `path', and `answer' if there is a PROMPT."
  `(progn
     ,@(mapcar (pcase-lambda (`(,name ,mark ,what ,test ,prompt))
                 `(defun ,name (,@(and prompt '(answer)) &optional unmark)
                    ,(format "%s %s that the sidebar shows.\nWith a prefix argument UNMARK, unmark them."
                             (if (equal mark "D") "Flag" "Mark") what)
                    (interactive ,(if prompt
                                      `(list (jamb--ask #'read-string ,prompt)
                                             current-prefix-arg)
                                    "P"))
                    (jamb--mark-if ,mark unmark (lambda (path) ,test))))
               commands)))

(defun jamb--name (path)
  "The name of the file or folder at PATH."
  (file-name-nondirectory (directory-file-name path)))

(jamb--define-marks
 (jamb-mark-folders "*" "the folders" (directory-name-p path))
 (jamb-mark-executables
  "*" "the programs" (and (not (directory-name-p path)) (file-executable-p path)))
 (jamb-mark-links
  "*" "the symbolic links" (file-symlink-p (directory-file-name path)))
 (jamb-mark-all "*" "all the files" (stringp path))
 (jamb-mark-extension
  "*" "the files with an extension"
  (equal (file-name-extension path) (string-remove-prefix "." answer)) "Mark files with extension: ")
 (jamb-mark-regexp
  "*" "the files with a name that matches a regexp"
  (string-match-p answer (jamb--name path)) "Mark files (regexp): ")
 (jamb-mark-containing
  "*" "the files with text that matches a regexp"
  (and (file-regular-p path) (file-readable-p path)
       (with-temp-buffer (insert-file-contents path) (re-search-forward answer nil t)))
  "Mark files containing (regexp): ")
 (jamb-flag-regexp
  "D" "the files with a name that matches a regexp"
  (string-match-p answer (jamb--name path)) "Flag for deletion (regexp): ")
 (jamb-flag-backups "D" "the backup files" (backup-file-name-p path))
 (jamb-flag-auto-saves
  "D" "the auto-save files" (auto-save-file-name-p (file-name-nondirectory path))))

;; Files

(defvar jamb--choice nil
  "How the menu chose the current command, or nil if it did not.
It is `one' if the command acts on the selected file and not on the
marked ones, and `all' if it does not matter.  A choice from a menu is
clear, so the command does not ask whether to do it.")

(defun jamb--files (&optional arg)
  "The paths a command acts on: the marked files, or else the selected one.
As in Dired, a number ARG means the next ARG files, any other ARG means
the selected file, and files in closed folders do not count."
  (let* ((rows (jamb--rows))
         (at (jamb--at rows)))
    (mapcar (lambda (row) (directory-file-name (alist-get 'path row)))
            (cond ((and (integerp arg) (< arg 0)) (seq-subseq rows (max 0 (+ at arg)) at))
                  ((integerp arg) (seq-take (nthcdr at rows) arg))
                  ((and (not arg) (not (eq jamb--choice 'one))
                        (seq-filter (lambda (row) (equal (alist-get 'mark row) "*")) rows)))
                  (t (list (nth at rows)))))))

(defun jamb--refuse-roots (files)
  "Signal an error if one of FILES is a folder at the top of the sidebar."
  (when (seq-intersection files (sash-folders))
    (user-error (substitute-command-keys "This is a whole folder of the sidebar.  \
\\<jamb-map>\\[jamb-remove-folder] closes it and keeps its files"))))

(defun jamb--selected-folder ()
  "The selected folder, or the folder of the selected file."
  (file-name-directory (jamb--selected)))

(defun jamb--visit (function path)
  "Give the keys back to the text and call FUNCTION, which shows a file, on PATH."
  (jamb-quit)
  ;; A click can come while the minibuffer waits for an answer.
  (when (window-minibuffer-p) (select-window (minibuffer-selected-window)))
  (funcall function path))

(defun jamb-open (&optional function)
  "Open the selected file, or open or close the selected folder.
FUNCTION shows the file.  Without it, that is `find-file'."
  (interactive)
  (let ((path (jamb--selected)))
    (if (directory-name-p path)
        (jamb--do "toggle")
      (jamb--visit (or function #'find-file) path))))

(defun jamb-open-other-window ()
  "Open the selected file in another window."
  (interactive)
  (jamb-open #'find-file-other-window))

(defun jamb-display ()
  "Show the selected file in another window, and stay in the sidebar."
  (interactive)
  (let ((path (jamb--selected)))
    (unless (directory-name-p path)
      (display-buffer (find-file-noselect path) '(nil (inhibit-same-window . t))))))

(defun jamb-find-file ()
  "Ask for a file, from the selected folder on, and open or create it."
  (interactive)
  (let ((default-directory (jamb--selected-folder)))
    (jamb-quit)
    (call-interactively #'find-file)))

(defun jamb--trash-files (files)
  "Move FILES to the Bin after the user agrees."
  (require 'dired)
  (jamb--refuse-roots files)
  (let ((names (mapcar #'jamb--name files)))
    (when (or jamb--choice
              (jamb--ask
               #'dired-mark-pop-up nil 'delete names #'y-or-n-p
               (format "Move %s to the Bin? " (dired-mark-prompt nil names))))
      (dolist (file files)
        ;; A folder takes the files below it along.
        (when (or (file-exists-p file) (file-symlink-p file)) (jamb--trash-path file)))
      (when (cdr files) (message "Moved %d files to the Bin" (length files)))
      (jamb--do "reload"))))

(defun jamb-trash (&optional arg)
  "Move the marked files, or else the selected one, to the Bin.
With a number ARG, move the next ARG files instead."
  (interactive "P")
  (jamb--trash-files (jamb--files arg)))

(defun jamb-trash-flagged ()
  "Move the files flagged for deletion to the Bin."
  (interactive)
  (jamb--trash-files
   (or (seq-keep (lambda (row) (and (equal (alist-get 'mark row) "D")
                                    (directory-file-name (alist-get 'path row))))
                 (jamb--rows))
       (user-error "No files are flagged for deletion"))))

(defun jamb-copy-name (&optional arg)
  "Copy the names of the marked files, or else of the selected one.
With ARG zero, copy the whole paths.  With \\[universal-argument], copy
the paths below the folder at the top of the sidebar."
  (interactive "P")
  (let* ((roots (sash-folders))
         (names (mapcar (lambda (file)
                          (cond ((eql arg 0) file)
                                ((consp arg)
                                 (file-relative-name
                                  file (seq-find (lambda (root) (file-in-directory-p file root)) roots)))
                                (t (file-name-nondirectory file))))
                        (jamb--files (and (integerp arg) (/= arg 0) arg))))
         (text (mapconcat (if (cdr names) #'shell-quote-argument #'identity) names " ")))
    (kill-new text)
    (message "%s" text)))

(defun jamb-copy-path ()
  "Copy the whole paths of the marked files, or else of the selected one."
  (interactive)
  (jamb-copy-name 0))

(defun jamb-reveal-in-finder ()
  "Show the marked files, or else the selected one, in the Finder."
  (interactive)
  (apply #'call-process "open" nil 0 nil "-R" (jamb--files)))

;; Commands of Dired

(defun jamb--read-target (prompt folder _operation arg files &rest _)
  "Ask for a folder with the window of the Mac, for a command from the menu.
PROMPT, FOLDER, ARG and FILES are as in `dired-mark-read-file-name'."
  (read-directory-name (format prompt (dired-mark-prompt arg files)) folder nil t))

(defvar dired-mode-hook)
(defvar dired-no-confirm)
(defvar dired-after-readin-hook)
(defvar dired-before-readin-hook)

(defun jamb--dired-buffer (files)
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

(defun jamb--call-dired (command stay arg)
  "Call COMMAND of Dired on the files that ARG selects.
If STAY, the keys act on the sidebar again afterwards."
  (require 'dired-x)
  (require 'dired-aux)
  (let ((files (jamb--files arg))
        (current-prefix-arg (and (not (integerp arg)) arg)))
    (when (string-match-p "rename\\|upcase\\|downcase" (symbol-name command))
      (jamb--refuse-roots files))
    (unless stay (jamb-quit))
    (let ((buffer (jamb--dired-buffer files)))
      (unwind-protect
          (jamb--ask
           (lambda ()
             (with-current-buffer buffer
               (if (not jamb--choice)
                   (call-interactively command)
                 (cl-letf (((symbol-function 'dired-mark-read-file-name)
                            #'jamb--read-target)
                           (dired-no-confirm t))
                   (call-interactively command))))))
        (when (buffer-live-p buffer) (kill-buffer buffer))
        (jamb--do "reload")))))

(defmacro jamb--define-dired (stay &rest commands)
  "Define a sidebar command for each of COMMANDS, which belong to Dired.
STAY says whether the keys go on acting on the sidebar afterwards."
  `(progn
     ,@(mapcar (lambda (command)
                 `(defun ,(intern (concat "jamb-"
                                          (string-remove-prefix "dired-" (symbol-name command))))
                      (&optional arg)
                    ,(format "Call `%s' on the marked files or this one.
With a number ARG, call it on the next ARG files instead." command)
                    (interactive "P")
                    (jamb--call-dired ',command ,stay arg)))
               commands)))

(jamb--define-dired
 t
 dired-do-copy dired-do-rename dired-do-symlink dired-do-relsymlink dired-do-hardlink
 dired-do-chmod dired-do-chgrp dired-do-chown dired-do-touch dired-do-compress dired-do-compress-to
 dired-do-print dired-do-load dired-do-byte-compile dired-do-open dired-show-file-type
 dired-do-shell-command dired-do-async-shell-command browse-url-of-dired-file
 dired-do-copy-regexp dired-do-rename-regexp dired-do-symlink-regexp dired-do-relsymlink-regexp
 dired-do-hardlink-regexp dired-upcase dired-downcase)

(jamb--define-dired
 nil
 dired-view-file dired-diff dired-do-find-marked-files dired-do-find-regexp
 dired-do-find-regexp-and-replace dired-do-info dired-do-man)

(defun jamb-quit ()
  "Give the keys back to the text."
  (interactive)
  (when jamb--hold (funcall (cdr jamb--hold))))

(defvar-keymap jamb-map
  :doc "Keys that act on the sidebar.  They are the keys of Dired."
  :suppress t
  ;; Moving
  "n" #'jamb-next
  "C-n" #'jamb-next
  "SPC" #'jamb-next
  "<down>" #'jamb-next
  "p" #'jamb-previous
  "C-p" #'jamb-previous
  "S-SPC" #'jamb-previous
  "<up>" #'jamb-previous
  "C-v" #'jamb-page-down
  "<next>" #'jamb-page-down
  "M-v" #'jamb-page-up
  "<prior>" #'jamb-page-up
  "M-<" #'jamb-first
  "<home>" #'jamb-first
  "M->" #'jamb-last
  "<end>" #'jamb-last
  ">" #'jamb-next-folder
  "<" #'jamb-previous-folder
  "M-}" #'jamb-next-marked
  "M-{" #'jamb-previous-marked
  "C-M-n" #'jamb-next-root
  "C-M-p" #'jamb-previous-root
  "^" #'jamb-up
  "C-M-u" #'jamb-up
  "j" #'jamb-goto-file
  ;; Folders
  "C-f" #'jamb-enter
  "<right>" #'jamb-enter
  "C-M-d" #'jamb-enter
  "i" #'jamb-enter
  "C-b" #'jamb-leave
  "<left>" #'jamb-leave
  "TAB" #'jamb-toggle-folder
  "$" #'jamb-fold
  "M-$" #'jamb-fold-all
  "k" #'jamb-remove-folder
  "<remap> <dired>" #'jamb-open-folder
  "<remap> <dired-other-window>" #'jamb-add-folder
  ;; Opening
  "RET" #'jamb-open
  "e" #'jamb-open
  "f" #'jamb-open
  "a" #'jamb-open
  "o" #'jamb-open-other-window
  "C-o" #'jamb-display
  "v" #'jamb-view-file
  "E" #'jamb-do-open
  "W" #'jamb-browse-url-of-dired-file
  "F" #'jamb-do-find-marked-files
  "<remap> <find-file>" #'jamb-find-file
  ;; Marks
  "m" #'jamb-mark
  "d" #'jamb-flag
  "u" #'jamb-unmark
  "DEL" #'jamb-unmark-backward
  "U" #'jamb-unmark-all
  "t" #'jamb-toggle-marks
  "~" #'jamb-flag-backups
  "#" #'jamb-flag-auto-saves
  "* m" #'jamb-mark
  "* u" #'jamb-unmark
  "* DEL" #'jamb-unmark-backward
  "* !" #'jamb-unmark-all
  "* t" #'jamb-toggle-marks
  "* s" #'jamb-mark-all
  "* /" #'jamb-mark-folders
  "* *" #'jamb-mark-executables
  "* @" #'jamb-mark-links
  "* ." #'jamb-mark-extension
  "* %" #'jamb-mark-regexp
  "* C-n" #'jamb-next-marked
  "* C-p" #'jamb-previous-marked
  "% m" #'jamb-mark-regexp
  "% g" #'jamb-mark-containing
  "% d" #'jamb-flag-regexp
  ;; Files
  "D" #'jamb-trash
  "x" #'jamb-trash-flagged
  "+" #'jamb-new-folder
  "_" #'jamb-new-file
  "<remap> <read-only-mode>" #'jamb-edit-name
  "w" #'jamb-copy-name
  "C" #'jamb-do-copy
  "R" #'jamb-do-rename
  "S" #'jamb-do-symlink
  "Y" #'jamb-do-relsymlink
  "H" #'jamb-do-hardlink
  "M" #'jamb-do-chmod
  "G" #'jamb-do-chgrp
  "O" #'jamb-do-chown
  "T" #'jamb-do-touch
  "Z" #'jamb-do-compress
  "c" #'jamb-do-compress-to
  "P" #'jamb-do-print
  "L" #'jamb-do-load
  "B" #'jamb-do-byte-compile
  "I" #'jamb-do-info
  "N" #'jamb-do-man
  "!" #'jamb-do-shell-command
  "X" #'jamb-do-shell-command
  "&" #'jamb-do-async-shell-command
  "A" #'jamb-do-find-regexp
  "Q" #'jamb-do-find-regexp-and-replace
  "=" #'jamb-diff
  "y" #'jamb-show-file-type
  "% C" #'jamb-do-copy-regexp
  "% R" #'jamb-do-rename-regexp
  "% r" #'jamb-do-rename-regexp
  "% S" #'jamb-do-symlink-regexp
  "% Y" #'jamb-do-relsymlink-regexp
  "% H" #'jamb-do-hardlink-regexp
  "% u" #'jamb-upcase
  "% l" #'jamb-downcase
  ;; The sidebar
  "g" #'jamb-reload
  "l" #'jamb-reload
  "s" #'jamb-sort
  "C-x M-o" #'jamb-toggle-hidden
  "?" #'jamb-open-menu
  "h" #'jamb-help
  "q" #'jamb-quit
  "C-g" #'jamb-quit)

(defun jamb-help ()
  "List the keys that act on the sidebar."
  (interactive)
  (describe-keymap 'jamb-map))

(defun jamb--keep-p ()
  "Whether the keys go on acting on the sidebar after `this-command'."
  (or (memq this-command '( undefined ignore digit-argument negative-argument
                            universal-argument universal-argument-more
                            jamb-focus jamb-run))
      (and (not (memq this-command '(jamb-help jamb-quit)))
           (where-is-internal this-command (list jamb-map) t nil t))))

(defun jamb--grab ()
  "Make the keys act on the sidebar of this frame.
If the minibuffer waits for an answer, it keeps the keys."
  (unless (or jamb--hold (active-minibuffer-window))
    (let ((frame (jamb--this-frame)))
      (jamb--do "focus")
      ;; A question can come at any time, and its answer is not for the sidebar.
      (add-hook 'minibuffer-setup-hook #'jamb-quit)
      (setq jamb--hold
            (cons frame
                  (set-transient-map
                   jamb-map #'jamb--keep-p
                   (lambda ()
                     (setq jamb--hold nil)
                     (remove-hook 'minibuffer-setup-hook #'jamb-quit)
                     (when (frame-live-p frame)
                       (with-selected-frame frame (jamb--do "unfocus"))))))))))

;;;###autoload
(defun jamb-focus ()
  "Make the keys act on the sidebar of this frame, or stop that.
It shows the sidebar first if it is hidden.  A click in the sidebar does
the same.  The keys are:

\\{jamb-map}
Any other command works as usual and gives the keys back to the text."
  (interactive)
  (if jamb--hold
      (jamb-quit)
    (unless (frame-parameter (jamb--this-frame) 'jamb)
      (jamb-toggle))
    (unless (sash-folders)
      (user-error (substitute-command-keys "No folder is open.  \\[project-switch-project] opens a project")))
    (jamb--grab)))

;; Requests from the mouse and from the name field

(defun jamb--trash-path (path)
  "Move PATH to the Bin and kill the buffers that show it.
A buffer with changes that are not saved stays."
  (let ((buffers (seq-filter (lambda (buffer)
                               (when-let* ((file (buffer-file-name buffer)))
                                 (or (equal file path)
                                     (string-prefix-p (file-name-as-directory path) file))))
                             (buffer-list))))
    (jamb--trash path)
    (dolist (buffer buffers)
      (unless (buffer-modified-p buffer) (kill-buffer buffer)))
    (message "Moved %s to the Bin" (file-name-nondirectory path))))

(defun jamb-run (event)
  "Do what EVENT, from the sidebar, asks for in its frame."
  (interactive "e")
  (pcase-let ((`(,_ ,frame ,(map action path to only)) event))
    (when (frame-live-p frame)
      ;; This brings Emacs to the front, so do it only if there is a need.
      (unless (eq frame (selected-frame)) (select-frame-set-input-focus frame))
      (unwind-protect
          (pcase-exhaustive action
            ("focus" (jamb--grab))
            ("show" (jamb--visit #'find-file path) (jamb--grab))
            ("open" (jamb--visit #'find-file path))
            ("new-file" (make-empty-file path t) (jamb--visit #'find-file path))
            ("new-folder" (make-directory path t))
            ("rename" (require 'dired-aux) (dired-rename-file path to nil))
            ("project" (jamb--open-recent path))
            ("run" (call-interactively (setq this-command (intern path))))
            ("command"
             (jamb--grab)
             (let ((jamb--choice (if (eq only t) 'one 'all)))
               (call-interactively (intern path)))))
        ;; The command can select another frame.
        (when (frame-parameter (jamb--this-frame) 'jamb)
          (jamb--do "reload"))))))

(keymap-global-set "<jamb-event>" #'jamb-run)

;; The frames can have projects before this package is there.
(when sash-mode
  (jamb--watch)
  (jamb--follow))

(provide 'jamb)
;;; jamb.el ends here
