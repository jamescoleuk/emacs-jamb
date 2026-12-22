;;; emacs-widgets.el --- Native Mac widgets around an Emacs frame -*- lexical-binding: t; -*-

;; Author: James Cole
;; URL: https://github.com/jamescoleuk/emacs-widgets
;; Version: 0.1.0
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

(defconst emacs-widgets--module-version "0.1.0"
  "The release whose compiled module this code works with.")

(defconst emacs-widgets--module-checksum
  "ab37d60f204bf60d44e920a005cc65ffe9613e096b6681b2f408924f6d6eb4cf"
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
                          (list (list 'emacs-widgets-toolbar
                                      (emacs-widgets--frame (map-elt event 'frame))
                                      (intern (map-elt event 'item))))))))))))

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
  (pcase-let* ((`(,_ ,frame ,key) event)
               (command (plist-get (alist-get key emacs-widgets-toolbar-items) :command)))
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

(provide 'emacs-widgets)
;;; emacs-widgets.el ends here
