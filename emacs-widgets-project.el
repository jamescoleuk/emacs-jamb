;;; emacs-widgets-project.el --- One project for each frame -*- lexical-binding: t; -*-

;; Author: James Cole
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Emacs asks the current file which project you are in.  So a jump to a file
;; of a library also moves the search and the list of files to that library.
;;
;; `emacs-widgets-project-mode' gives the project to the frame.  A frame has
;; one or more folders, or none, and only you change them.  The commands that
;; ask "what do I work on?" then use the folders of the frame: the ones on
;; `C-x p', and the searches of Consult.  The tools that ask "what is this
;; file part of?" still get the project of the file: Git, LSP, the formatter
;; and the mode line.
;;
;; In project.el the two questions have different forms.  A command that you
;; call uses (project-current t), and a tool in the background uses
;; (project-current).  This file changes the answer to the first one only.
;;
;; A frame without a project is plain Emacs.  A new frame has none, and shows
;; what Emacs shows at the start.
;;
;; This file needs no module, so it also works in a terminal.

;;; Code:

(require 'cl-lib)
(require 'project)
(require 'seq)
(require 'subr-x)

(defvar consult-project-function)
(declare-function dashboard-open "dashboard" (&rest _))
(declare-function persp-curr "perspective" (&optional frame))
(declare-function persp-last "perspective" (&optional frame))
(declare-function perspectives-hash "perspective" (&optional frame))

(defcustom emacs-widgets-project-own-frame t
  "Whether each project gets a frame of its own.
If so, a frame that has a project keeps it, and the next project that
you open goes to a new frame.  If not, it takes the place of the first.
A frame in a terminal always changes its project, because it has no room
beside it."
  :type 'boolean
  :group 'emacs-widgets)

(defcustom emacs-widgets-project-sidebar t
  "Whether the sidebar opens when a frame gets a project.
If you hide it later, it stays hidden.  A new frame without a project has
no sidebar."
  :type 'boolean
  :group 'emacs-widgets)

(defcustom emacs-widgets-project-restore t
  "Whether the project frames of the last session open when Emacs starts.
They have the same place on the screen, and their windows show the same
files.  Other frames and buffers do not come back."
  :type 'boolean
  :group 'emacs-widgets)

(defcustom emacs-widgets-project-file (locate-user-emacs-file "emacs-widgets-projects.eld")
  "The file that keeps the project frames for the next session."
  :type 'file
  :group 'emacs-widgets)

(defcustom emacs-widgets-project-start-commands
  '(find-file dired magit-status compile shell eshell vterm ghostel)
  "Commands that start in the project of the frame from a buffer with no place.
Such a buffer is one like *scratch*: it has no file, and its folder is
only your home folder.  From any other buffer, the commands start where
they always do."
  :type '(repeat function)
  :group 'emacs-widgets)

(defvar emacs-widgets-project-change-functions nil
  "Functions to call with a frame after its folders change.")

(defvar emacs-widgets-project-mode)

;;; The folders of a frame

(defun emacs-widgets-project--frame (&optional frame)
  "FRAME or the selected one, or the frame that it belongs to."
  (or (frame-parent frame) frame (selected-frame)))

(defun emacs-widgets-project-folders (&optional frame)
  "The folders of FRAME, with the main one first, or nil if it has none."
  (frame-parameter (emacs-widgets-project--frame frame) 'emacs-widgets-folders))

(defun emacs-widgets-project--folder-name (folder)
  "FOLDER as a frame keeps it: the whole path, with no slash at the end."
  (when (file-remote-p folder)
    (user-error "A frame can only have folders on this computer"))
  (directory-file-name (expand-file-name folder)))

(defun emacs-widgets-project--path (path folder)
  "PATH as it is written below FOLDER, or nil if FOLDER does not have it.
A link gives a file a second path, so this also compares the real ones."
  (let ((top (file-name-as-directory folder)))
    (cond ((string-prefix-p top path) path)
          ((not (file-remote-p path))
           (let ((real (file-truename path))
                 (real-top (file-name-as-directory (file-truename folder))))
             (when (string-prefix-p real-top real)
               (concat top (substring real (length real-top)))))))))

(defun emacs-widgets-project--holder (path folders)
  "The one of FOLDERS that has PATH.  If one is inside another, the inner one."
  (seq-reduce (lambda (best folder)
                (if (and (length> folder (length best)) (emacs-widgets-project--path path folder))
                    folder
                  best))
              folders nil))

(defun emacs-widgets-project-folder ()
  "The folder that the project commands of this frame act on, or nil.
If the frame has several, it is the one that has the current buffer, or
else the first."
  (when-let* ((folders (and emacs-widgets-project-mode (emacs-widgets-project-folders))))
    (file-name-as-directory
     (or (emacs-widgets-project--holder (expand-file-name default-directory) folders)
         (car folders)))))

(defun emacs-widgets-project-root (folder)
  "The root of the project that has FOLDER, or else FOLDER."
  (let ((project (project-current nil folder)))
    (emacs-widgets-project--folder-name (if project (project-root project) folder))))

(defun emacs-widgets-project--window (&optional frame)
  "The selected window of FRAME.
While the minibuffer asks something, it is the window from before."
  (let* ((frame (emacs-widgets-project--frame frame))
         (window (frame-selected-window frame))
         (before (and (window-minibuffer-p window) (minibuffer-selected-window))))
    (cond ((and before (eq (window-frame before) frame)) before)
          ((window-minibuffer-p window) (frame-first-window frame))
          (window))))

(defun emacs-widgets-project-buffer (&optional frame)
  "The buffer that FRAME shows in its selected window.
While the minibuffer asks something, it is the buffer from before."
  (window-buffer (emacs-widgets-project--window frame)))

(defun emacs-widgets-project-place (&optional frame)
  "The path that the selected window of FRAME shows, or nil.
That is a file, or the folder of Dired.  Other buffers have no place."
  (emacs-widgets-project--buffer-place (emacs-widgets-project-buffer frame)))

(defun emacs-widgets-project--buffer-place (buffer)
  "The path that BUFFER shows, or nil.  See `emacs-widgets-project-place'."
  (with-current-buffer buffer
    (let ((path (or (buffer-file-name (buffer-base-buffer))
                    (and (derived-mode-p 'dired-mode) default-directory))))
      (and path (not (file-remote-p path)) (expand-file-name path)))))

(defun emacs-widgets-project-guest (&optional frame)
  "The root of the project of the guest in FRAME, or nil if it has no guest.
A guest is a file or a folder in the selected window that is in none of
the folders of FRAME."
  (when-let* ((place (emacs-widgets-project-place frame)))
    (unless (emacs-widgets-project--holder place (emacs-widgets-project-folders frame))
      (emacs-widgets-project-root (file-name-directory place)))))

;;; Projects for project.el

;; You can open a part of a project, such as one package of a large
;; repository.  Then the commands act on that part only, but with the rules of
;; the whole project for the files that they leave out.

(cl-defmethod project-root ((project (head emacs-widgets)))
  "The folder of PROJECT, which is a part of another one."
  (nth 1 project))

(cl-defmethod project-files ((project (head emacs-widgets)) &optional dirs)
  "The files of PROJECT, or the ones in DIRS."
  (project-files (nth 2 project) (or dirs (list (nth 1 project)))))

(cl-defmethod project-ignores ((project (head emacs-widgets)) dir)
  "What the project around PROJECT leaves out in DIR."
  (project-ignores (nth 2 project) dir))

(cl-defmethod project-external-roots :around (project)
  "The other folders of the frame, if PROJECT is one of them.
So `project-or-external-find-file' finds the files in all of them.  If it
is the only one, a buffer in it can name others, such as `load-path'."
  (let ((folders (and emacs-widgets-project-mode (emacs-widgets-project-folders)))
        (root (directory-file-name (expand-file-name (project-root project)))))
    (if (and (member root folders)
             (or (cdr folders)
                 (not (emacs-widgets-project--path (expand-file-name default-directory) root))))
        (mapcar #'file-name-as-directory (remove root folders))
      (cl-call-next-method))))

(defun emacs-widgets-project--at (folder)
  "The project for FOLDER, which can be a part of one or no project at all."
  (let ((folder (file-name-as-directory folder))
        (project (project-current nil folder)))
    (cond ((not project) (cons 'transient folder))
          ((file-equal-p (project-root project) folder) project)
          (t (list 'emacs-widgets folder project)))))

(defun emacs-widgets-project-name (folder)
  "The name of the project in FOLDER."
  (project-name (emacs-widgets-project--at folder)))

;;; What the commands get

(defun emacs-widgets-project--current (find &optional ask folder)
  "Call FIND, which is `project-current', with ASK and FOLDER.
But if a command asks, and it names no folder, the answer is the project
of the frame.  If it names a folder that the frame has, the answer is that
one, also if it is no project.  Without this, project.el asks which."
  (let ((mine (cond ((not ask) nil)
                    (folder (and emacs-widgets-project-mode
                                 (car (member (directory-file-name (expand-file-name folder))
                                              (emacs-widgets-project-folders)))))
                    ((not project-current-directory-override) (emacs-widgets-project-folder)))))
    (if mine (emacs-widgets-project--at mine) (funcall find ask folder))))

(defun emacs-widgets-project--consult (&rest _)
  "The folder that the searches of Consult start in, or nil."
  (emacs-widgets-project-folder))

(defun emacs-widgets-project--start-folder ()
  "The folder in which the current command starts."
  (if (and (memq this-command emacs-widgets-project-start-commands)
           (not (buffer-file-name (buffer-base-buffer)))
           (not (derived-mode-p 'dired-mode))
           (not (get-buffer-process (current-buffer)))
           (member (expand-file-name default-directory)
                   (list (expand-file-name "~/") (expand-file-name command-line-default-directory))))
      (or (emacs-widgets-project-folder) default-directory)
    default-directory))

(defun emacs-widgets-project--start (command &rest args)
  "Call COMMAND with ARGS, in the project of the frame if the buffer has no place."
  (interactive
   (lambda (spec)
     (let ((default-directory (emacs-widgets-project--start-folder)))
       (advice-eval-interactive-spec spec))))
  (let ((default-directory (emacs-widgets-project--start-folder)))
    (apply command args)))

(defun emacs-widgets-project--switch (switch folder &optional where)
  "Open FOLDER in its frame, and call SWITCH, `project-switch-project', there.
WHERE is as in `emacs-widgets-project-open'."
  (emacs-widgets-project-open folder where)
  (with-current-buffer (window-buffer) (funcall switch folder)))

(defun emacs-widgets-project--dashboard (switch)
  "A function that opens a folder in this frame, and calls SWITCH.
The package `dashboard' calls it for a project that you choose, and SWITCH
is `dashboard-projects-switch-function' or the one of its backend."
  (and switch (lambda (folder) (emacs-widgets-project--switch switch folder 'here))))

;;; What the frame shows

(defun emacs-widgets-project-title (frame)
  "The names of the folders of FRAME, or nil if it has no project."
  (when-let* ((folders (and emacs-widgets-project-mode (emacs-widgets-project-folders frame))))
    (mapconcat #'emacs-widgets-project-name folders " + ")))

(defun emacs-widgets-project--show (frame)
  "Make FRAME say which project it has."
  (when (frame-live-p frame)
    (set-frame-parameter frame (if (display-graphic-p frame) 'title 'name)
                         (emacs-widgets-project-title frame))
    (run-hook-with-args 'emacs-widgets-project-change-functions frame)))

(defun emacs-widgets-project-set-folders (folders &optional frame)
  "Give FOLDERS to FRAME, in place of the ones that it has."
  (let ((frame (emacs-widgets-project--frame frame)))
    (when (and emacs-widgets-project-mode emacs-widgets-project-sidebar
               folders (not (emacs-widgets-project-folders frame)))
      (set-frame-parameter frame 'emacs-widgets-sidebar t))
    (set-frame-parameter frame 'emacs-widgets-folders
                         (delete-dups (mapcar #'emacs-widgets-project--folder-name folders)))
    (emacs-widgets-project--keep frame)
    (emacs-widgets-project--show frame)))

(defun emacs-widgets-project--frame-made (frame)
  "Show the project of FRAME if it came with one, as a clone of a frame does."
  (when (emacs-widgets-project-folders frame) (emacs-widgets-project--show frame)))

;;; Perspectives
;;
;; The package `perspective' gives a frame several sets of buffers.  If it is
;; on, each set has folders of its own, and the frame has those of the set that
;; it shows.

(defvar emacs-widgets-project--kept (make-hash-table :test 'eq :weakness 'key)
  "The folders of each perspective.")

(defun emacs-widgets-project--keep (frame)
  "Give the folders of FRAME to its perspective, if it has one."
  (when (bound-and-true-p persp-mode)
    (puthash (persp-curr frame) (emacs-widgets-project-folders frame) emacs-widgets-project--kept)))

(defun emacs-widgets-project--perspective ()
  "Give this frame the folders of the perspective that it now shows."
  (let* ((frame (selected-frame))
         (before (emacs-widgets-project-folders frame))
         ;; The first perspective of a frame gets the folders that are there.
         (first (= 1 (hash-table-count (perspectives-hash frame))))
         (folders (gethash (persp-curr frame) emacs-widgets-project--kept (and first before))))
    (when-let* ((last (and (not first) (persp-last frame)))
                ((eq 'none (gethash last emacs-widgets-project--kept 'none))))
      (puthash last before emacs-widgets-project--kept))
    (set-frame-parameter frame 'emacs-widgets-folders folders)
    (emacs-widgets-project--keep frame)
    ;; Packages go to a perspective and back in one step, to look at it.
    (unless (equal folders before)
      (run-at-time 0 nil #'emacs-widgets-project--show frame))))

;;; Commands

(defun emacs-widgets-project--new-frame (&optional buffer)
  "Make a frame that shows only BUFFER or *scratch*."
  (let ((frame (make-frame)))
    (with-selected-frame frame
      (delete-other-windows)
      (switch-to-buffer (or buffer (get-scratch-buffer-create))))
    frame))

(defun emacs-widgets-project--start-buffer ()
  "The buffer that Emacs shows at the start, or nil if there is no choice.
That is the value of `initial-buffer-choice', as for `emacsclient'."
  (let ((buffer (cond ((stringp initial-buffer-choice) (find-file-noselect initial-buffer-choice))
                      ((functionp initial-buffer-choice) (funcall initial-buffer-choice)))))
    (and (buffer-live-p buffer) buffer)))

(defun emacs-widgets-project-new-frame ()
  "Make a new frame without a project.
It shows what Emacs shows at the start, such as your dashboard, which is
the value of `initial-buffer-choice'.  Without one, it shows *scratch*."
  (interactive)
  ;; A buffer starts in the folder of the one before it, which can be in a
  ;; project.  Then the commands of this frame act on that project.
  (let* ((default-directory (expand-file-name "~/"))
         (frame (emacs-widgets-project--new-frame (emacs-widgets-project--start-buffer))))
    (select-frame-set-input-focus frame)
    ;; Without this, the package `dashboard' shows its last list, or nothing.
    (when (equal (buffer-name (window-buffer)) (bound-and-true-p dashboard-buffer-name))
      (dashboard-open)
      (setq default-directory (expand-file-name "~/")))
    frame))

(defun emacs-widgets-project--pop-up (pop-up buffer alist)
  "Call POP-UP, which shows BUFFER in a new frame, with ALIST.
If BUFFER is in the project of this frame, the new frame has it too.  A
frame with a name of its own, such as one for the agenda, stays plain."
  (let* ((from (emacs-widgets-project--frame))
         (folders (emacs-widgets-project-folders from))
         (pop-up-frame-alist
          (if (and folders
                   (not (buffer-base-buffer buffer))
                   (not (assq 'name (cdr (assq 'pop-up-frame-parameters alist))))
                   (emacs-widgets-project--holder
                    (expand-file-name (buffer-local-value 'default-directory buffer)) folders))
              `((emacs-widgets-folders . ,folders)
                (emacs-widgets-sidebar . ,(frame-parameter from 'emacs-widgets-sidebar))
                ,@pop-up-frame-alist)
            pop-up-frame-alist)))
    (funcall pop-up buffer alist)))

;;;###autoload
(defun emacs-widgets-project-open (folder &optional where)
  "Open FOLDER as the project of a frame, and select that frame.
If a frame has the project already, it is that one.  Else it is this
frame if it has no project.  If it has one, it is a new frame, unless
`emacs-widgets-project-own-frame' is nil.
If WHERE is `here', it is always this frame.  If it is another value that
is not nil, such as a prefix argument, it is never this frame.
If `emacs-widgets-project-mode' is off, only the sidebar has folders,
and it is always this frame."
  (interactive (list (funcall project-prompter) current-prefix-arg))
  (setq folder (emacs-widgets-project--folder-name folder))
  ;; Emacs takes any text as a project, and a list of recent ones can be old.
  (unless (file-directory-p folder)
    (user-error "There is no folder %s" (abbreviate-file-name folder)))
  (let* ((this (emacs-widgets-project--frame))
         (is-open (lambda (frame) (equal folder (car (emacs-widgets-project-folders frame)))))
         (frame (cond ((or (not emacs-widgets-project-mode) (eq where 'here)) this)
                      ((and (not where) (funcall is-open this)) this)
                      ((seq-find is-open (remq this (frame-list))))
                      ((and (not where)
                            (not (and (emacs-widgets-project-folders this)
                                      emacs-widgets-project-own-frame
                                      (display-graphic-p this))))
                       this)
                      ((emacs-widgets-project--new-frame)))))
    (unless (eq frame this) (select-frame-set-input-focus frame))
    (unless (funcall is-open frame)
      (emacs-widgets-project-set-folders (list folder) frame))
    (when-let* ((project (and emacs-widgets-project-mode (project-current nil folder))))
      (project-remember-project project))
    frame))

(defun emacs-widgets-project-switch-other-frame (folder)
  "Switch to the project in FOLDER in another frame, never in this one."
  (interactive (list (funcall project-prompter)))
  (emacs-widgets-project-open folder t)
  (project-switch-project folder))

(defun emacs-widgets-project-open-this ()
  "Open the project of the current file.
If this frame has another project, the file moves to the frame of its
own project."
  (interactive)
  (let ((here (emacs-widgets-project--frame))
        (window (selected-window))
        (buffer (current-buffer))
        (place (or (emacs-widgets-project-place)
                   (user-error "This buffer has no file or folder"))))
    (if (emacs-widgets-project--holder place (emacs-widgets-project-folders))
        (user-error "This file is in the project of this frame")
      (unless (eq here (emacs-widgets-project-open (emacs-widgets-project-guest)))
        (switch-to-buffer buffer)
        (with-selected-frame here (switch-to-prev-buffer window))))))

(defun emacs-widgets-project-add (folder)
  "Add FOLDER to the project of this frame.
If the current file is in another project, that is the folder.  With a
prefix argument, or if there is no such file, ask for one."
  (interactive
   (list (or (and (not current-prefix-arg) (emacs-widgets-project-guest))
             (read-directory-name "Add folder: " nil nil t))))
  (emacs-widgets-project-set-folders (append (emacs-widgets-project-folders) (list folder))))

(defun emacs-widgets-project-close ()
  "Close the project of this frame.  The frame and the buffers stay."
  (interactive)
  (unless (emacs-widgets-project-folders) (user-error "This frame has no project"))
  (emacs-widgets-project-set-folders nil))

;;; After a restart

(defvar desktop-restore-frames)

(defvar emacs-widgets-project--session nil
  "Whether this Emacs writes `emacs-widgets-project-file'.
It is nil until the frames of the last session are back, `mine' if this
Emacs writes the file, and `other' if another Emacs that runs does.")

(defvar emacs-widgets-project--save-timer nil "Waits to save the project frames.")

(defun emacs-widgets-project--frame-state (frame)
  "What is necessary to make FRAME again, as a list that Emacs can print."
  (list :folders (emacs-widgets-project-folders frame)
        :sidebar (and (frame-parameter frame 'emacs-widgets-sidebar) t)
        :selected (eq frame (emacs-widgets-project--frame))
        :position (frame-position frame)
        :size (cons (frame-text-width frame) (frame-text-height frame))
        :fullscreen (frame-parameter frame 'fullscreen)
        :files (delq nil (mapcar (lambda (window)
                                   (let ((buffer (window-buffer window)))
                                     (when-let* ((place (emacs-widgets-project--buffer-place buffer)))
                                       (cons (buffer-name buffer) place))))
                                 (window-list frame 'no-minibuffer)))
        ;; This notes only the selected window of the selected frame.
        :windows (with-selected-window (emacs-widgets-project--window frame)
                   (window-state-get (frame-root-window frame) t))))

(defun emacs-widgets-project--save (&optional last)
  "Write the project frames to `emacs-widgets-project-file'.
With LAST, this Emacs is about to stop."
  (when (and emacs-widgets-project-restore (eq emacs-widgets-project--session 'mine))
    ;; The frame at the back is first, so that a restart stacks them again.
    (let* ((frames (seq-remove #'frame-parent
                               (reverse (delete-dups (append (frame-list-z-order) (frame-list))))))
           (own (seq-filter #'emacs-widgets-project-folders frames))
           (print-length nil)
           (print-level nil))
      (with-temp-file emacs-widgets-project-file
        (insert ";; The project frames of Emacs Widgets -*- mode: lisp-data; coding: utf-8 -*-\n")
        (prin1 (list :pid (and (not last) (emacs-pid))
                     :plain (length> frames (length own))
                     :frames (mapcar #'emacs-widgets-project--frame-state own))
               (current-buffer))))))

(defun emacs-widgets-project--save-last ()
  "Save the project frames before Emacs stops, and never keep it from that."
  (with-demoted-errors "The project frames are not saved: %S"
    (emacs-widgets-project--save t)))

(defun emacs-widgets-project--save-soon (&rest _)
  "Save the project frames once Emacs has nothing to do."
  (unless (memq emacs-widgets-project--save-timer timer-idle-list)
    (setq emacs-widgets-project--save-timer
          (run-with-idle-timer 1 nil #'emacs-widgets-project--save))))

(defun emacs-widgets-project--saved ()
  "What `emacs-widgets-project-file' has, or nil if it has nothing of use."
  (when (file-readable-p emacs-widgets-project-file)
    (with-temp-buffer
      (insert-file-contents emacs-widgets-project-file)
      (ignore-errors (read (current-buffer))))))

(defun emacs-widgets-project--runs-p (pid)
  "Whether PID is another Emacs that runs."
  (when-let* (((and pid (/= pid (emacs-pid))))
              (name (alist-get 'comm (process-attributes pid))))
    (string-search "emacs" (downcase name))))

(defun emacs-widgets-project--on-screen-p (position)
  "Whether a frame at POSITION is on one of the screens that are there now."
  (seq-some (lambda (monitor)
              (pcase-let ((`(,left ,top ,width ,height) (alist-get 'geometry monitor)))
                (and (< (- left 50) (car position) (+ left width -50))
                     (< (- top 50) (cdr position) (+ top height -50)))))
            (display-monitor-attributes-list)))

(defun emacs-widgets-project--show-start (folder)
  "Show what a switch to the project in FOLDER shows, but ask nothing.
If the switch asks, as the menu of project.el does, show the folder."
  (condition-case nil
      (let ((inhibit-interaction t))
        (if (symbolp project-switch-commands) (project-switch-project folder) (dired folder)))
    (error (dired folder))))

(defun emacs-widgets-project--rename (state names)
  "Change the names of the buffers in the window STATE.
NAMES has pairs of the old name and the new one."
  (cond ((and (eq (car-safe state) 'buffer) (stringp (car-safe (cdr state))))
         `(buffer ,(alist-get (cadr state) names (cadr state) nil #'equal) ,@(cddr state)))
        ((consp state) (cons (emacs-widgets-project--rename (car state) names)
                             (emacs-widgets-project--rename (cdr state) names)))
        (state)))

(defun emacs-widgets-project--restore-frame (state frame)
  "Make FRAME, or a new frame if it is nil, as STATE says, and return it.
Return nil if the folders are gone."
  (when-let* ((folders (seq-filter #'file-directory-p (plist-get state :folders)))
              (frame (or frame (emacs-widgets-project--new-frame))))
    (with-selected-frame frame
      (let ((emacs-widgets-project-sidebar (plist-get state :sidebar)))
        (emacs-widgets-project-set-folders folders))
      (when (emacs-widgets-project--on-screen-p (plist-get state :position))
        (set-frame-position frame (car (plist-get state :position)) (cdr (plist-get state :position))))
      (set-frame-size frame (car (plist-get state :size)) (cdr (plist-get state :size)) t)
      (when-let* ((fullscreen (plist-get state :fullscreen)))
        (set-frame-parameter frame 'fullscreen fullscreen))
      (let ((names (cl-loop for (name . path) in (plist-get state :files)
                            if (file-exists-p path)
                            collect (cons name (buffer-name (find-file-noselect path))))))
        (if names
            ;; Emacs leaves out the windows whose buffer is not there.
            (window-state-put (emacs-widgets-project--rename (plist-get state :windows) names)
                              (frame-root-window frame) 'safe)
          (emacs-widgets-project--show-start (car folders)))))
    frame))

(defun emacs-widgets-project--restore ()
  "Open the project frames of the last session, once."
  (unless emacs-widgets-project--session
    (let ((saved (and emacs-widgets-project-restore (emacs-widgets-project--saved)))
          (this (selected-frame))
          front)
      (if (emacs-widgets-project--runs-p (plist-get saved :pid))
          (setq emacs-widgets-project--session 'other)
        ;; `desktop-save-mode' brings the frames back with all that they have.
        (unless (and (bound-and-true-p desktop-save-mode) desktop-restore-frames)
          ;; The first frame is free, unless there was one without a project.
          (let ((free (and (not (plist-get saved :plain))
                           (not (emacs-widgets-project-folders this))
                           this)))
            (dolist (state (plist-get saved :frames))
              (with-demoted-errors "A project frame did not come back: %S"
                (when-let* ((frame (emacs-widgets-project--restore-frame state free)))
                  (setq free nil)
                  (when (plist-get state :selected) (setq front frame)))))))
        (when front (select-frame-set-input-focus front))
        (setq emacs-widgets-project--session 'mine)
        (emacs-widgets-project--save-soon)))))

;;; The mode

(defvar-keymap emacs-widgets-project-mode-map
  :doc "Keys for the project of a frame, beside the others on `C-x p'."
  "C-x p P" #'emacs-widgets-project-switch-other-frame
  "C-x p a" #'emacs-widgets-project-add
  "C-x p ." #'emacs-widgets-project-open-this
  "C-x p q" #'emacs-widgets-project-close
  "<remap> <make-frame>" #'emacs-widgets-project-new-frame
  "<remap> <make-frame-command>" #'emacs-widgets-project-new-frame)

;;;###autoload
(define-minor-mode emacs-widgets-project-mode
  "Toggle one project for each frame.
A frame has the project that you open in it, or none.  Its title says
which, and the commands on `C-x p' use it, whatever file you look at.

\\{emacs-widgets-project-mode-map}"
  :global t
  :group 'emacs-widgets
  (let ((advise (if emacs-widgets-project-mode
                    (lambda (symbol how function) (advice-add symbol how function))
                  (lambda (symbol _how function) (advice-remove symbol function))))
        (hook (if emacs-widgets-project-mode #'add-hook #'remove-hook)))
    (funcall advise 'project-current :around #'emacs-widgets-project--current)
    (funcall advise 'project-switch-project :around #'emacs-widgets-project--switch)
    (funcall advise 'dashboard-projects-backend-switch-function
             :filter-return #'emacs-widgets-project--dashboard)
    (funcall advise 'display-buffer-pop-up-frame :around #'emacs-widgets-project--pop-up)
    (dolist (command emacs-widgets-project-start-commands)
      (funcall advise command :around #'emacs-widgets-project--start))
    (funcall hook 'after-make-frame-functions #'emacs-widgets-project--frame-made)
    (funcall hook 'emacs-widgets-project-change-functions #'emacs-widgets-project--save-soon)
    (funcall hook 'delete-frame-functions #'emacs-widgets-project--save-soon)
    ;; Others on this hook can ask questions, so this one goes first.
    (if emacs-widgets-project-mode
        (add-hook 'kill-emacs-hook #'emacs-widgets-project--save-last -90)
      (remove-hook 'kill-emacs-hook #'emacs-widgets-project--save-last))
    (funcall hook 'persp-activated-hook #'emacs-widgets-project--perspective))
  (with-eval-after-load 'consult
    (if emacs-widgets-project-mode
        (add-function :before-until consult-project-function #'emacs-widgets-project--consult)
      (remove-function consult-project-function #'emacs-widgets-project--consult)))
  ;; The code for the Mac shows the project in the title bar and the sidebar.
  (when (featurep 'ns) (require 'emacs-widgets))
  ;; If Emacs still starts, wait for its last hook.  If the start is over, as
  ;; it can be with a package manager, the timer does it.
  (when (and emacs-widgets-project-mode (not emacs-widgets-project--session)
             (display-graphic-p) (not (daemonp)))
    (if (called-interactively-p 'any)
        (setq emacs-widgets-project--session 'mine)
      (add-hook 'window-setup-hook #'emacs-widgets-project--restore 90)
      (run-with-idle-timer 0.2 nil #'emacs-widgets-project--restore)))
  (dolist (frame (seq-remove #'frame-parent (frame-list)))
    (if (emacs-widgets-project-folders frame)
        (emacs-widgets-project--show frame)
      (run-hook-with-args 'emacs-widgets-project-change-functions frame))))

(provide 'emacs-widgets-project)
;;; emacs-widgets-project.el ends here
