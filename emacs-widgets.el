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
;; `emacs-widgets-sidebar-toggle' shows the files of the current project in a
;; native tree beside the text.
;;
;; A click cannot call Lisp directly, because Emacs lets a module run Lisp only
;; while Lisp is calling the module.  So Swift writes each click to a pipe, and
;; the pipe's filter queues it as an input event.  The command then runs from
;; the ordinary command loop, as it would from a key.

;;; Code:

(require 'map)
(require 'seq)

(declare-function emacs-widgets--connect "emacs-widgets-module" (process))
(declare-function emacs-widgets--toolbar-set "emacs-widgets-module" (frame-id json))
(declare-function emacs-widgets--toolbar-remove "emacs-widgets-module" (frame-id))
(declare-function emacs-widgets--sidebar-set "emacs-widgets-module" (frame-id json))
(declare-function emacs-widgets--sidebar-perform "emacs-widgets-module" (frame-id command count))
(declare-function emacs-widgets--sidebar-selection "emacs-widgets-module" (frame-id))
(declare-function emacs-widgets--trash "emacs-widgets-module" (path))
(declare-function dired-rename-file "dired-aux" (file newname ok-if-already-exists))
(declare-function project-root "project" (project))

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
  "e15972ce6e73a58093ecc107fc3215ba9b89f31a32220a5c82a6b77452e6438c"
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

;;; Sidebar

(defcustom emacs-widgets-sidebar-hidden '(".git" ".DS_Store" ".#*" "#*#")
  "Names that the sidebar leaves out, as shell patterns such as \"*.elc\".
The last two are the lock and auto-save files that Emacs makes."
  :type '(repeat string))

(defcustom emacs-widgets-sidebar-width 240
  "How wide a new sidebar is, in pixels.  Drag its edge to change one."
  :type 'natnum)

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

(defun emacs-widgets--sidebar-place (frame)
  "The project and the file of FRAME, as (ROOT . FILE).
FILE is nil in Dired.  The whole value is nil if the buffer in the
selected window has no local folder of its own."
  (with-current-buffer (window-buffer (frame-selected-window frame))
    (let* ((file (buffer-file-name (buffer-base-buffer)))
           (folder (cond (file (file-name-directory file))
                         ((derived-mode-p 'dired-mode) default-directory))))
      (when (and folder (not (file-remote-p folder)))
        (cons (emacs-widgets--sidebar-root folder)
              (and file (expand-file-name file)))))))

(defun emacs-widgets--sidebar-root (folder)
  "The root of the project that holds FOLDER, or else FOLDER."
  (let ((project (project-current nil folder)))
    (directory-file-name (expand-file-name (if project (project-root project) folder)))))

(defun emacs-widgets--sidebar-roots (frame)
  "The folders in the sidebar of FRAME: the ones you chose, or its project."
  (or (frame-parameter frame 'emacs-widgets-sidebar-folders)
      (list (car (or (frame-parameter frame 'emacs-widgets--sidebar-place)
                     (emacs-widgets--sidebar-place frame)
                     (list (emacs-widgets--sidebar-root default-directory)))))))

(defun emacs-widgets--sidebar-update (frame)
  "Make the sidebar of FRAME show its folders and the file in its selected window."
  (let ((visible (frame-parameter frame 'emacs-widgets-sidebar)))
    (when-let* ((place (and visible (emacs-widgets--sidebar-place frame))))
      (set-frame-parameter frame 'emacs-widgets--sidebar-place place))
    (let ((file (cdr (frame-parameter frame 'emacs-widgets--sidebar-place))))
      (emacs-widgets--sidebar-set
       (emacs-widgets--frame-id frame)
       (json-serialize
        `((visible . ,(if visible t :false))
          (width . ,emacs-widgets-sidebar-width)
          (roots . ,(vconcat (emacs-widgets--sidebar-roots frame)))
          (pinned . ,(if (frame-parameter frame 'emacs-widgets-sidebar-folders) t :false))
          ,@(and file `((file . ,file)))
          (hidden . ,(vconcat emacs-widgets-sidebar-hidden))))))))

(defvar emacs-widgets--sidebar-timer nil "Waits to update the sidebars.")

(defun emacs-widgets--sidebar-follow (&rest _)
  "Update the sidebars once the current command is over."
  (unless (eq (car emacs-widgets--sidebar-hold) (selected-frame))
    (emacs-widgets-sidebar-quit))
  (unless (memq emacs-widgets--sidebar-timer timer-list)
    (setq emacs-widgets--sidebar-timer
          (run-at-time 0 nil (lambda ()
                               (dolist (frame (frame-list))
                                 (when (frame-parameter frame 'emacs-widgets-sidebar)
                                   (emacs-widgets--sidebar-update frame))))))))

;;;###autoload
(defun emacs-widgets-sidebar-toggle ()
  "Show or hide a native file tree beside the text of this frame.
It shows the project of the file in the selected window, and follows it.
To choose the folders yourself, use `emacs-widgets-sidebar-open-folder'
and `emacs-widgets-sidebar-add-folder'."
  (interactive)
  (emacs-widgets--start)
  (let ((frame (emacs-widgets--sidebar-frame)))
    (set-frame-parameter frame 'emacs-widgets-sidebar
                         (not (frame-parameter frame 'emacs-widgets-sidebar)))
    (emacs-widgets--sidebar-update frame))
  (add-hook 'window-buffer-change-functions #'emacs-widgets--sidebar-follow)
  (add-hook 'window-selection-change-functions #'emacs-widgets--sidebar-follow)
  (add-hook 'after-set-visited-file-name-hook #'emacs-widgets--sidebar-follow))

(defun emacs-widgets--sidebar-show ()
  "Show the sidebar of this frame as it now is."
  (if (frame-parameter (emacs-widgets--sidebar-frame) 'emacs-widgets-sidebar)
      (emacs-widgets--sidebar-update (emacs-widgets--sidebar-frame))
    (emacs-widgets-sidebar-toggle)))

;; Folders

(defun emacs-widgets--sidebar-choose (folders)
  "Show FOLDERS in the sidebar of this frame, or follow the project if nil."
  (set-frame-parameter (emacs-widgets--sidebar-frame) 'emacs-widgets-sidebar-folders folders)
  (emacs-widgets--sidebar-show))

(defun emacs-widgets--sidebar-read-folder (prompt)
  "Ask for a folder with PROMPT."
  (emacs-widgets--sidebar-ask #'read-directory-name prompt nil nil t))

(defun emacs-widgets--sidebar-folder (folder)
  "FOLDER as the sidebar writes it: the whole path, with no slash at the end."
  (when (file-remote-p folder)
    (user-error "The sidebar shows only folders on this Mac"))
  (directory-file-name (expand-file-name folder)))

;;;###autoload
(defun emacs-widgets-sidebar-open-folder (folder)
  "Show only FOLDER in the sidebar of this frame.
The sidebar then stays there when you change to another project."
  (interactive (list (emacs-widgets--sidebar-read-folder "Open folder: ")))
  (emacs-widgets--sidebar-choose (list (emacs-widgets--sidebar-folder folder))))

;;;###autoload
(defun emacs-widgets-sidebar-add-folder (folder)
  "Show FOLDER in the sidebar of this frame, below the folders that are there."
  (interactive (list (emacs-widgets--sidebar-read-folder "Add folder: ")))
  (let ((folder (emacs-widgets--sidebar-folder folder))
        (folders (emacs-widgets--sidebar-roots (emacs-widgets--sidebar-frame))))
    (emacs-widgets--sidebar-choose
     (if (member folder folders) folders (append folders (list folder))))))

(defun emacs-widgets-sidebar-remove-folder (folder)
  "Take FOLDER out of the sidebar of this frame.  Its files stay as they are.
After the last one, the sidebar follows the project again."
  (interactive
   (let* ((folders (or (frame-parameter (emacs-widgets--sidebar-frame) 'emacs-widgets-sidebar-folders)
                       (user-error "The sidebar follows the project, so you have no folder to remove")))
          (selected (and emacs-widgets--sidebar-hold (emacs-widgets--sidebar-selected))))
     (list (or (and selected
                    ;; If one folder is inside another, the longest path is the nearest.
                    (car (sort (seq-filter (lambda (folder)
                                             (string-prefix-p (file-name-as-directory folder) selected))
                                           folders)
                               :key #'length :reverse t)))
               (completing-read "Remove folder: " folders nil t)))))
  (emacs-widgets--sidebar-choose
   (remove (emacs-widgets--sidebar-folder folder)
           (frame-parameter (emacs-widgets--sidebar-frame) 'emacs-widgets-sidebar-folders))))

(defun emacs-widgets-sidebar-follow-project ()
  "Show the project of the current file in the sidebar, and follow it."
  (interactive)
  (emacs-widgets--sidebar-choose nil))

;; Keys
;;
;; Emacs always has the keyboard.  `emacs-widgets-sidebar-focus' puts a keymap
;; in front of the others, and any command from elsewhere takes it away again.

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
 (emacs-widgets-sidebar-toggle-folder "toggle" 1 "Open or close the selected folder.")
 (emacs-widgets-sidebar-rename "rename" 1 "Edit the name of the selected file or folder.")
 (emacs-widgets-sidebar-new-file "new-file" 1 "Create a file in the selected folder.")
 (emacs-widgets-sidebar-new-folder "new-folder" 1 "Create a folder in the selected folder.")
 (emacs-widgets-sidebar-reload "reload" 1 "Read the files in the sidebar again."))

(defun emacs-widgets--sidebar-selected ()
  "The path selected in the sidebar.  The path of a folder ends in a slash."
  (or (emacs-widgets--sidebar-selection
       (emacs-widgets--frame-id (emacs-widgets--sidebar-frame)))
      (user-error "Nothing is selected in the sidebar")))

(defun emacs-widgets--sidebar-ask (function &rest arguments)
  "Call FUNCTION with ARGUMENTS to ask the user something.
The keys do not act on the sidebar until there is an answer."
  (let ((held emacs-widgets--sidebar-hold))
    (emacs-widgets-sidebar-quit)
    (unwind-protect (apply function arguments)
      (when held (emacs-widgets-sidebar-focus)))))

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

(defun emacs-widgets-sidebar-trash ()
  "Move the selected file or folder to the Bin."
  (interactive)
  (let ((path (directory-file-name (emacs-widgets--sidebar-selected))))
    (when (member path (emacs-widgets--sidebar-roots (emacs-widgets--sidebar-frame)))
      (user-error "This is a whole folder of the sidebar.  To take it out, use %s"
                  (substitute-command-keys "\\<emacs-widgets-sidebar-map>\\[emacs-widgets-sidebar-remove-folder]")))
    (when (emacs-widgets--sidebar-ask
           #'y-or-n-p (format "Move %s to the Bin? " (file-name-nondirectory path)))
      (emacs-widgets--sidebar-trash path)
      (emacs-widgets--sidebar-do "reload"))))

(defun emacs-widgets-sidebar-copy-path ()
  "Copy the path of the selected file or folder."
  (interactive)
  (let ((path (directory-file-name (emacs-widgets--sidebar-selected))))
    (kill-new path)
    (message "%s" path)))

(defun emacs-widgets-sidebar-quit ()
  "Give the keys back to the text."
  (interactive)
  (when emacs-widgets--sidebar-hold (funcall (cdr emacs-widgets--sidebar-hold))))

(defvar-keymap emacs-widgets-sidebar-map
  :doc "Keys that act on the sidebar after `emacs-widgets-sidebar-focus'."
  :suppress t
  "n" #'emacs-widgets-sidebar-next
  "C-n" #'emacs-widgets-sidebar-next
  "<down>" #'emacs-widgets-sidebar-next
  "p" #'emacs-widgets-sidebar-previous
  "C-p" #'emacs-widgets-sidebar-previous
  "<up>" #'emacs-widgets-sidebar-previous
  "C-v" #'emacs-widgets-sidebar-page-down
  "<next>" #'emacs-widgets-sidebar-page-down
  "M-v" #'emacs-widgets-sidebar-page-up
  "<prior>" #'emacs-widgets-sidebar-page-up
  "M-<" #'emacs-widgets-sidebar-first
  "<home>" #'emacs-widgets-sidebar-first
  "M->" #'emacs-widgets-sidebar-last
  "<end>" #'emacs-widgets-sidebar-last
  "C-f" #'emacs-widgets-sidebar-enter
  "<right>" #'emacs-widgets-sidebar-enter
  "C-b" #'emacs-widgets-sidebar-leave
  "<left>" #'emacs-widgets-sidebar-leave
  "^" #'emacs-widgets-sidebar-leave
  "TAB" #'emacs-widgets-sidebar-toggle-folder
  "RET" #'emacs-widgets-sidebar-open
  "f" #'emacs-widgets-sidebar-open
  "o" #'emacs-widgets-sidebar-open-other-window
  "C-o" #'emacs-widgets-sidebar-display
  "R" #'emacs-widgets-sidebar-rename
  "N" #'emacs-widgets-sidebar-new-file
  "+" #'emacs-widgets-sidebar-new-folder
  "D" #'emacs-widgets-sidebar-trash
  "w" #'emacs-widgets-sidebar-copy-path
  "g" #'emacs-widgets-sidebar-reload
  "O" #'emacs-widgets-sidebar-open-folder
  "i" #'emacs-widgets-sidebar-add-folder
  "k" #'emacs-widgets-sidebar-remove-folder
  "P" #'emacs-widgets-sidebar-follow-project
  "?" #'emacs-widgets-sidebar-help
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
           (where-is-internal this-command (list emacs-widgets-sidebar-map) t))))

;;;###autoload
(defun emacs-widgets-sidebar-focus ()
  "Make the keys act on the sidebar of this frame, or stop that.
It shows the sidebar first if it is hidden.  The keys are:

\\{emacs-widgets-sidebar-map}
Any other command works as usual and gives the keys back to the text."
  (interactive)
  (if emacs-widgets--sidebar-hold
      (emacs-widgets-sidebar-quit)
    (let ((frame (emacs-widgets--sidebar-frame)))
      (unless (frame-parameter frame 'emacs-widgets-sidebar)
        (emacs-widgets-sidebar-toggle))
      (emacs-widgets--sidebar-do "focus")
      (setq emacs-widgets--sidebar-hold
            (cons frame
                  (set-transient-map
                   emacs-widgets-sidebar-map #'emacs-widgets--sidebar-keep-p
                   (lambda ()
                     (setq emacs-widgets--sidebar-hold nil)
                     (when (frame-live-p frame)
                       (with-selected-frame frame (emacs-widgets--sidebar-do "unfocus"))))))))))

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
  (pcase-let ((`(,_ ,frame ,(map action path to)) event))
    (when (frame-live-p frame)
      (select-frame-set-input-focus frame)
      (unwind-protect
          (pcase-exhaustive action
            ("open" (emacs-widgets--sidebar-visit #'find-file path))
            ("new-file" (make-empty-file path t) (emacs-widgets--sidebar-visit #'find-file path))
            ("new-folder" (make-directory path t))
            ("rename" (require 'dired-aux) (dired-rename-file path to nil))
            ("trash" (emacs-widgets--sidebar-trash path))
            ("open-folder" (call-interactively #'emacs-widgets-sidebar-open-folder))
            ("add-folder" (call-interactively #'emacs-widgets-sidebar-add-folder))
            ("remove-folder" (emacs-widgets-sidebar-remove-folder path))
            ("follow-project" (emacs-widgets-sidebar-follow-project)))
        (emacs-widgets--sidebar-do "reload")))))

(keymap-global-set "<emacs-widgets-sidebar>" #'emacs-widgets-sidebar-run)

(provide 'emacs-widgets)
;;; emacs-widgets.el ends here
