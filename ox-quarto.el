;;; ox-quarto.el --- Quarto Backend for Org Export Engine -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Jason Gantenberg
;; Author: Jason Gantenberg <jason.gantenberg@gmail.com>
;; Keywords: org, export, quarto

;; OX-QUARTO is licensed under the GNU General Public License version 3,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
;; GNU General Public License for more details.

;; See <https://www.gnu.org/licenses/>.

;;; Commentary:

;; This library implements a Quarto backend for the Org exporter, based on the
;; `md' backend by Nicolas Goaziou. Much of the documentation text is copied
;; from the `md' backend, when applicable.

;;; Code:

(require 'org-macs)
(org-assert-version)

(require 'cl-lib)
(require 'format-spec)
(require 'ob-core)
(require 'ox)
(require 'ox-md)
(require 'ox-publish)
(require 'table)
(require 'oc)

(declare-function xwidget-buffer "xwidget.c" (xwidget))
(declare-function xwidget-webkit-current-session "xwidget" ())
(declare-function xwidget-webkit-goto-uri "xwidget" (xwidget uri))
(declare-function xwidget-webkit-new-session "xwidget" (url))
(defvar xwidget-webkit-last-session-buffer)
(defvar compilation-filter-start)


;;; User-Configurable Variables

(defgroup org-export-quarto nil
  "Options specific to Quarto export backend."
  :tag "Org Quarto"
  :group 'org-export)

(defcustom org-quarto-browser "xdg-open"
  "How to open Quarto output after preview or render.

The value may be:

  a string    the name of a program (e.g. \"xdg-open\", \"firefox\",
              \"chromium\") that is called with the URL as its only
              argument
  `xwidget'   an xwidget-webkit buffer inside Emacs, placed according
              to `org-quarto-output-window-side' and
              `org-quarto-output-window-size'; requires Emacs built
              with xwidgets support
  nil         let `quarto preview' open its own default browser, and
              open no HTML output after `quarto render'

For preview, ox-quarto passes `--no-browser' to Quarto and opens the
\"Browse at\" URL itself, unless this is nil or QUARTO_PREVIEW_ARGS
already contains `--no-browser'.  For render, HTML output is opened
this way only when `org-quarto-open-after-render' is non-nil."
  :group 'org-export-quarto
  :type '(choice (string :tag "Program")
                 (const :tag "xwidget-webkit" xwidget)
                 (const :tag "Let Quarto decide" nil)))

(defcustom org-quarto-open-after-render nil
  "Non-nil means open the output file after `quarto render' succeeds.
HTML output is opened as set by `org-quarto-browser'.  Any other output
\\(PDF, DOCX, ...) is visited in Emacs with whatever mode is already set
up for it (e.g. `pdf-view-mode' from pdf-tools), in a window placed by
`org-quarto-output-window-side' and `org-quarto-output-window-size'.
When a render produces several files, the one chosen by
`org-quarto-output-preferred-format' is opened."
  :group 'org-export-quarto
  :type 'boolean)

(defcustom org-quarto-output-preferred-format nil
  "Which output to open when `quarto render' produces several files.
The value is a file extension such as \"pdf\", \"docx\" or \"html\", or
a list of them in order of preference.  The first preference matching
a created file wins; when none match, or this is nil, the first file
Quarto reports is opened.  Only used when `org-quarto-open-after-render'
is non-nil."
  :group 'org-export-quarto
  :type '(choice (const :tag "First file Quarto reports" nil)
                 (string :tag "Extension")
                 (repeat :tag "Extensions, in order of preference" string)))

(define-obsolete-variable-alias 'org-quarto-xwidget-side
  'org-quarto-output-window-side "2026-10-29")
(define-obsolete-variable-alias 'org-quarto-xwidget-window-size
  'org-quarto-output-window-size "2026-10-29")

(defcustom org-quarto-output-window-side 'right
  "Where to place the output window, relative to the Org window.
Used for the xwidget-webkit window when `org-quarto-browser' is
`xwidget', and for rendered files visited in Emacs (see
`org-quarto-open-after-render')."
  :group 'org-export-quarto
  :type '(choice (const right) (const left) (const above) (const below)))

(defcustom org-quarto-output-window-size 0.5
  "Size of the output window when ox-quarto creates it.
A float between 0 and 1 is a fraction of the Org window; an integer is
a number of columns.  For `above' and `below' placement (see
`org-quarto-output-window-side') this is the window height, in lines
when an integer.  Applies to the same windows as
`org-quarto-output-window-side'."
  :group 'org-export-quarto
  :type '(choice (float :tag "Fraction of Org window")
                 (integer :tag "Columns or lines")))


;;; Define Back-End

(org-export-define-derived-backend 'quarto 'md
  :filters-alist '((:filter-parse-tree . org-md-separate-elements))
  :menu-entry
  '(?Q "Export to Quarto"
       ((?b "To temporary buffer"
            (lambda (a s v b) (org-quarto-export-as-qmd a s v)))
        (?f "To file" (lambda (a s v b) (org-quarto-export-to-qmd a s v)))
        (?o "To file and open"
            (lambda (a s v b)
              (if a (org-quarto-export-to-qmd t s v)
                (org-open-file (org-quarto-export-to-qmd nil s v)))))
        (?p "To file and preview"
            (lambda (a s v b)
              (org-quarto-export-to-qmd-and-preview a s v)))
        (?h "To HTML and preview"
            (lambda (a s v b)
              (org-quarto-export-to-qmd-and-preview-html a s v)))
        (?r "To file and render"
            (lambda (a s v b)
              (org-quarto-export-to-qmd-and-render a s v)))))
  :translate-alist '((entity . org-quarto-entity)
                     (footnote-definition . org-quarto-footnote-definition)
                     (footnote-reference . org-quarto-footnote-reference)
                     (inline-src-block . org-quarto-inline-src-block)
                     (inner-template . org-quarto-inner-template)
                     (link . org-quarto-link)
                     (paragraph . org-quarto-paragraph)
                     (plain-text . org-quarto-plain-text)
                     (special-block . org-quarto-special-block)
                     (src-block . org-quarto-src-block)
                     (subscript . org-quarto-subscript)
                     (superscript . org-quarto-superscript)
                     (table . org-quarto-table)
                     (table-cell . org-quarto-table-cell)
                     (table-row . org-quarto-table-row)
                     (template . org-quarto-template))
  :options-alist `((:quarto-frontmatter "QUARTO_FRONTMATTER" nil nil space)
                   (:quarto-options "QUARTO_OPTIONS" nil nil space)
                   (:quarto-preview-args "QUARTO_PREVIEW_ARGS" nil nil space)
                   (:quarto-render-args "QUARTO_RENDER_ARGS" nil nil space)
                   (:bibliography "BIBLIOGRAPHY" nil nil space)))


;;; Transcoders

;; Entities

(defun org-quarto-entity (entity _contents _info)
  "Transcode an ENTITY object from Org to Quarto Markdown.
Entities that require math mode (e.g. \\beta) are wrapped in inline math
delimiters ($...$).  Other entities fall back to their UTF-8 representation."
  (let ((latex (org-element-property :latex entity))
        (math-p (org-element-property :latex-math-p entity)))
    (if math-p
        (format "$%s$" latex)
      (or (org-element-property :utf-8 entity) latex))))


;;; Utilities

(defmacro org-quarto--with-babel-defaults (&rest body)
  "Evaluate BODY with Babel export defaults suited to Quarto.

Org defaults inline source blocks to `:exports results', so
`org-babel-exp-process-buffer' replaces `src_LANG{code}' with its
evaluated result -- or with nothing at all when evaluation is suppressed
-- while running on `org-export-before-parsing-functions', i.e. before
the parse tree is built.  `org-quarto-inline-src-block' therefore never
sees the element and the code silently vanishes from the .qmd.

Quarto (via knitr or Jupyter) is the intended evaluator here, exactly as
it is for `src-block', so default inline blocks to `:exports code'
instead.  Writing `src_LANG[:exports results]{code}' explicitly still
overrides this and hands evaluation back to Org.

Note: this is a dynamic binding around the export call, so it does not
reach asynchronous exports, which re-run `org-export-as' in a separate
Emacs process.  Customize `org-babel-default-inline-header-args' if you
export asynchronously."
  (declare (indent 0) (debug t))
  `(let ((org-babel-default-inline-header-args
          ;; Prepending is not enough: within one alist `org-babel-merge-params'
          ;; lets the *last* pair for a key win, so drop the original first.
          (cons '(:exports . "code")
                (assq-delete-all
                 :exports (copy-alist org-babel-default-inline-header-args)))))
     ,@body))

(defun org-quarto--check-quarto-binary ()
  "Signal an error if the `quarto' executable cannot be found on PATH."
  (unless (executable-find "quarto")
    (user-error "Cannot find `quarto' executable on PATH")))

(defvar org-quarto--xwidget-buffer nil
  "The xwidget-webkit session buffer ox-quarto reuses for its output.")

(defun org-quarto--output-window (buffer origin)
  "Return a window for output BUFFER, splitting window ORIGIN if needed.
An existing window showing BUFFER is reused; otherwise ORIGIN is split
per `org-quarto-output-window-side' and `org-quarto-output-window-size'."
  (or (and (buffer-live-p buffer)
           (get-buffer-window buffer t))
      (let* ((origin (if (window-live-p origin) origin (selected-window)))
             (side org-quarto-output-window-side)
             (horizontal (memq side '(left right)))
             (total (if horizontal
                        (window-total-width origin)
                      (window-total-height origin)))
             (size (if (floatp org-quarto-output-window-size)
                       (round (* total org-quarto-output-window-size))
                     org-quarto-output-window-size))
             (size (max size (if horizontal window-min-width window-min-height))))
        ;; A negative SIZE sizes the new window rather than ORIGIN.
        (split-window origin (- size) side))))

(defun org-quarto--browse-url-xwidget (url origin)
  "Show URL in an xwidget-webkit window placed relative to window ORIGIN."
  (unless (featurep 'xwidget-internal)
    (user-error "Emacs was not compiled with xwidgets support"))
  (require 'xwidget)
  (let ((window (org-quarto--output-window org-quarto--xwidget-buffer origin)))
    (if (buffer-live-p org-quarto--xwidget-buffer)
        (progn
          (set-window-buffer window org-quarto--xwidget-buffer)
          (with-current-buffer org-quarto--xwidget-buffer
            (xwidget-webkit-goto-uri (xwidget-webkit-current-session) url)))
      ;; The widget takes its pixel size from the selected window.
      (with-selected-window window
        (xwidget-webkit-new-session url)
        (setq org-quarto--xwidget-buffer xwidget-webkit-last-session-buffer)
        (set-window-buffer window org-quarto--xwidget-buffer)))))

(defun org-quarto--open-url (url origin)
  "Open URL according to `org-quarto-browser'.
ORIGIN is the window the export was started from."
  (pcase org-quarto-browser
    ('nil nil)
    ('xwidget (org-quarto--browse-url-xwidget url origin))
    ((and (pred stringp) program)
     (unless (executable-find program)
       (user-error "Cannot find browser program `%s'" program))
     (message "Opening %s with %s" url program)
     (let ((process-connection-type nil))
       (start-process "org-quarto-browser" nil program url)))
    (other (user-error "Invalid `org-quarto-browser': %S" other))))

(defun org-quarto--open-file-in-emacs (file origin)
  "Visit FILE in a window placed relative to window ORIGIN.
A buffer already visiting FILE is reverted, so a re-render is shown
without a \"file changed on disk\" prompt.

The window is created first and selected while FILE is visited:
image-based modes such as `doc-view-mode' and `pdf-view-mode' tie
their display state to the selected window when they start."
  (let* ((buffer (get-file-buffer file))
         (window (org-quarto--output-window buffer origin)))
    (with-selected-window window
      (if buffer
          (progn
            (set-window-buffer window buffer)
            (with-current-buffer buffer
              (revert-buffer t t t)))
        (set-window-buffer window (find-file-noselect file))))))

(defvar-local org-quarto--origin-window nil
  "Window the Quarto export was started from, local to the process buffer.")

(defvar-local org-quarto--url-opened nil
  "Non-nil once the preview URL has been opened, local to the process buffer.")

(defconst org-quarto--browse-at-regexp
  ;; Quarto colours the line, so allow ANSI escapes around the URL.
  "Browse at[[:space:]\e[0-9;m]*\\(https?://[^[:space:]\e]+\\)[[:space:]\e]"
  "Regexp matching the URL `quarto preview' serves its output at.")

(defun org-quarto--preview-filter ()
  "Open the `quarto preview' URL once it appears in the process buffer."
  (unless org-quarto--url-opened
    (save-excursion
      (goto-char (point-min))
      (when (re-search-forward org-quarto--browse-at-regexp nil t)
        (setq org-quarto--url-opened t)
        (org-quarto--open-url (match-string-no-properties 1)
                              org-quarto--origin-window)))))

(defun org-quarto--render-outputs (buffer)
  "Return the existing files listed as `Output created:' in BUFFER, in order."
  (with-current-buffer buffer
    (save-excursion
      (goto-char (point-min))
      (let (files)
        (while (re-search-forward "^Output created: \\(.+\\)$" nil t)
          (let ((file (expand-file-name
                       (string-trim (match-string-no-properties 1)))))
            (when (file-exists-p file)
              (push file files))))
        (nreverse files)))))

(defun org-quarto--preferred-output (files)
  "Pick the file to open from FILES per `org-quarto-output-preferred-format'."
  (or (seq-some (lambda (ext)
                  (seq-find (lambda (f)
                              (string= (downcase (or (file-name-extension f) ""))
                                       (downcase (string-remove-prefix "." ext))))
                            files))
                (ensure-list org-quarto-output-preferred-format))
      (car files)))

(defun org-quarto--render-finish (buffer msg)
  "Open the output listed in BUFFER after `quarto render' finishes.
MSG is the process status message from `compilation-finish-functions'.
HTML goes to `org-quarto--open-url'; anything else is visited in Emacs."
  (when (string-prefix-p "finished" msg)
    (let ((file (org-quarto--preferred-output
                 (org-quarto--render-outputs buffer)))
          (origin (buffer-local-value 'org-quarto--origin-window buffer)))
      (cond ((null file) nil)
            ((string-match-p "\\.html?\\'" file)
             (org-quarto--open-url (concat "file://" file) origin))
            (t (org-quarto--open-file-in-emacs file origin))))))

(defun org-quarto--run-quarto (args buffer-name &optional setup)
  "Run quarto with ARGS in a compilation buffer named BUFFER-NAME.
The buffer is shown in a bottom side window.  SETUP, if non-nil, is
called with no arguments in the compilation buffer after it starts."
  (let* ((origin (selected-window))
         (cmd (mapconcat #'shell-quote-argument (cons "quarto" args) " "))
         (display-buffer-alist
          (cons `(,(regexp-quote buffer-name)
                  (display-buffer-in-side-window)
                  (side . bottom)
                  (window-height . 0.25))
                display-buffer-alist))
         (buffer (compilation-start cmd nil (lambda (_) buffer-name))))
    (with-current-buffer buffer
      (setq org-quarto--origin-window origin)
      (when setup (funcall setup)))
    buffer))

(defun org-quarto--preview (outfile args)
  "Run `quarto preview' on OUTFILE with extra ARGS, opening the result."
  (let ((open-p (and org-quarto-browser
                     (not (member "--no-browser" args)))))
    (org-quarto--run-quarto
     (append (list "preview" (expand-file-name outfile))
             args
             (and open-p '("--no-browser")))
     "*quarto-preview*"
     (and open-p
          (lambda ()
            (add-hook 'compilation-filter-hook
                      #'org-quarto--preview-filter nil t))))))

(defun org-quarto--split-args (args)
  "Split the string ARGS on whitespace, or return nil if it is not a string."
  (and (stringp args) (split-string args "[ \t\n]+" t)))

(defun org-quarto--parse-parameters (params-str)
  "Parse a PARAMS-STR of `:key value' pairs into a plist.
A double-quoted value may contain whitespace.  Values are kept as
written, quotes included, like `org-export-read-attribute' does."
  (when (and params-str (org-string-nw-p params-str))
    (let ((result '())
          (remaining (string-trim params-str)))
      (while (string-match "\\(:[^ \t\n]+\\)\\s-+\\(\"[^\"]*\"\\|[^ \t\n]+\\)" remaining)
        (let ((key (intern (match-string 1 remaining)))
              (val (match-string 2 remaining)))
          (setq result (plist-put result key val))
          (setq remaining (substring remaining (match-end 0)))))
      result)))

(defun org-quarto--build-div-header (block-type id extra-classes attributes)
  "Build a Quarto fenced div header string.
BLOCK-TYPE is the primary class (from the Org block name), except
that the reserved name `_div' adds no class, giving an unnamed div;
with nothing else to put in braces, the header is a bare `:::'.  ID is an
optional element id.  EXTRA-CLASSES is an optional space-separated string
of additional CSS classes.  ATTRIBUTES is the full parsed plist from
#+ATTR_QUARTO: and/or inline parameters, from which key-value pairs
\(excluding :id, :class, and :title) are rendered as key=value
attributes, with values as written (see `org-quarto--attr-value')."
  (let ((parts '()))
    ;; ID
    (when (and id (org-string-nw-p id))
      (push (concat "#" id) parts))
    ;; Primary class from block type (none for the reserved `_div')
    (unless (string= block-type "_div")
      (push (concat "." block-type) parts))
    ;; Extra classes
    (when (and extra-classes (org-string-nw-p extra-classes))
      (dolist (cls (split-string extra-classes "[ \t]+" t))
        (push (concat "." cls) parts)))
    ;; Key-value attributes (skip :id, :class, and :title)
    (let ((plist attributes))
      (while plist
        (let ((key (pop plist))
              (val (pop plist)))
          (unless (memq key '(:id :class :title))
            (push (format "%s=%s" (substring (symbol-name key) 1)
                          (org-quarto--attr-value val))
                  parts)))))
    (if parts
        (concat "::: {" (mapconcat #'identity (nreverse parts) " ") "}")
      ":::")))


;;; Interactive functions

;;;###autoload
(defun org-quarto-convert-region-to-qmd ()
  "Assume the current region has Org syntax, and convert it to Quarto Markdown.
This can be used in any buffer.  For example, you can write an
itemized list in Org syntax in a Markdown buffer and use
this command to convert it."
  (interactive)
  (org-quarto--with-babel-defaults
    (org-export-replace-region-by 'quarto)))

;;;###autoload
(defun org-quarto-export-as-qmd (&optional async subtreep visible-only)
  "Export current buffer to a Quarto Markdown buffer.
See documentation for `org-md-export-as-markdown'."
  (interactive)
  (org-quarto--with-babel-defaults
    (org-export-to-buffer 'quarto "*Org Quarto Export*"
      async subtreep visible-only nil nil (lambda () (text-mode)))))

;;;###autoload
(defun org-quarto-export-to-qmd (&optional async subtreep visible-only)
  "Export current buffer to a Quarto file.
See documentation for `org-md-export-to-markdown'."
  (interactive)
  (let ((outfile (org-export-output-file-name ".qmd" subtreep)))
    (org-quarto--with-babel-defaults
      (org-export-to-file 'quarto outfile async subtreep visible-only))))

;;;###autoload
(defun org-quarto-export-to-qmd-and-preview (&optional async subtreep visible-only)
  "Export the Org file to Quarto and then run `quarto preview'.
Doing so will open HTML output from the QMD file as set by
`org-quarto-browser'."
  (interactive)
  (org-quarto--check-quarto-binary)
  (let* ((outfile (org-quarto-export-to-qmd async subtreep visible-only))
         (info (org-export-get-environment 'quarto)))
    (org-quarto--preview
     outfile (org-quarto--split-args (plist-get info :quarto-preview-args)))))

;;;###autoload
(defun org-quarto-export-to-qmd-and-preview-html (&optional async subtreep visible-only)
  "Export the Org file to Quarto and then run `quarto preview --to html'.
Doing so will open HTML output from the QMD file as set by
`org-quarto-browser', explicitly setting the target format."
  (interactive)
  (org-quarto--check-quarto-binary)
  (let* ((outfile (org-quarto-export-to-qmd async subtreep visible-only))
         (info (org-export-get-environment 'quarto)))
    (org-quarto--preview
     outfile (append '("--to" "html")
                     (org-quarto--split-args
                      (plist-get info :quarto-preview-args))))))

;;;###autoload
(defun org-quarto-export-to-qmd-and-render (&optional async subtreep visible-only)
  "Export the Org file to Quarto and then run `quarto render'.
When `org-quarto-open-after-render' is non-nil, the output is then
opened; see that variable."
  (interactive)
  (org-quarto--check-quarto-binary)
  (let* ((outfile (org-quarto-export-to-qmd async subtreep visible-only))
         (info (org-export-get-environment 'quarto)))
    (org-quarto--run-quarto
     (append (list "render" (expand-file-name outfile))
             (org-quarto--split-args (plist-get info :quarto-render-args)))
     "*quarto-render*"
     (lambda ()
       (when org-quarto-open-after-render
         (add-hook 'compilation-finish-functions
                   #'org-quarto--render-finish nil t))))))


;; Generate YAML frontmatter
(defun org-quarto--wrangle-options (opts-str)
  "Parse a string of KEY:VALUE pairs into a YAML block.
Values may be plain tokens or bracket-enclosed lists like [a, b, c]."
  (if (not (and opts-str (stringp opts-str)))
      ""
    (let ((result-lines '())
          (remaining (string-trim opts-str)))
      (while (string-match
              "\\([^: \t\n]+\\):\\(\\[[^]]*\\]\\|[^ \t\n]+\\)"
              remaining)
        (push (concat (match-string 1 remaining) ": " (match-string 2 remaining))
              result-lines)
        (setq remaining (string-trim-left (substring remaining (match-end 0)))))
      (mapconcat #'identity (nreverse result-lines) "\n"))))

(defun org-quarto--read-file-contents (filename)
  "Read the contents of FILENAME and return them as a string.
Signals a user error if FILENAME does not exist."
  (unless (file-exists-p filename)
    (user-error "QUARTO_FRONTMATTER file not found: %s" filename))
  (with-temp-buffer
    (insert-file-contents filename)
    (buffer-string)))

(defun org-quarto--resolve-frontmatter (value info)
  "Return YAML content from VALUE, which may be a filename or inline YAML.
If VALUE names an existing file, it is resolved relative to the directory of
the input .org file (falling back to `default-directory'), and its contents
are returned.  Otherwise VALUE is returned as inline YAML."
  (let* ((input-file (plist-get info :input-file))
         (base-dir (if input-file
                       (file-name-directory input-file)
                     default-directory))
         (candidate (expand-file-name (string-trim value) base-dir)))
    (if (file-exists-p candidate)
        (org-quarto--read-file-contents candidate)
      value)))

(defun org-quarto--collect-format-opts (info)
  "Return an alist of (FORMAT . OPTS-STR) from QUARTO_FORMAT_OPTIONS keywords.
INFO is the export state plist.  Multiple entries for the same format are
merged with a space separator.  FORMAT is lowercased."
  (let ((result '()))
    (org-element-map (plist-get info :parse-tree) 'keyword
      (lambda (kw)
        (let ((key (org-element-property :key kw))
              (val (org-element-property :value kw)))
          (when (string-match "\\`QUARTO_\\([A-Z0-9][A-Z0-9-]*\\)_OPTIONS\\'" key)
            (let* ((fmt (downcase (match-string 1 key)))
                   (existing (assoc fmt result)))
              (if existing
                  (setcdr existing (concat (cdr existing) " " val))
                (push (cons fmt val) result)))))))
    (nreverse result)))

(defun org-quarto--parse-opts-str-to-alist (opts-str)
  "Parse OPTS-STR of KEY:VALUE pairs into an alist of (KEY . VALUE) strings.
Uses the same tokenization as `org-quarto--wrangle-options'."
  (let ((result '())
        (remaining (string-trim opts-str)))
    (while (string-match
            "\\([^: \t\n]+\\):\\(\\[[^]]*\\]\\|[^ \t\n]+\\)"
            remaining)
      (push (cons (match-string 1 remaining)
                  (match-string 2 remaining))
            result)
      (setq remaining (string-trim-left (substring remaining (match-end 0)))))
    (nreverse result)))

(defun org-quarto--strip-and-parse-format-block (yaml-str)
  "Remove the top-level `format:' block from YAML-STR and parse it.
Returns (STRIPPED-YAML . FMT-ALIST) where STRIPPED-YAML has the
`format:' key and all its nested content removed, and FMT-ALIST is an
alist of (FORMAT-NAME . ((KEY . VALUE) ...)) built from the block.
Block scalar values (indicated by `|' or `>') are preserved verbatim,
including their continuation lines.  Nested mappings are not supported."
  (let ((lines (split-string yaml-str "\n"))
        (state 'top)
        (current-fmt nil)
        (current-key nil)
        (fmt-alist '())
        (stripped '()))
    (cl-flet ((add-opt (key val)
                (let ((entry (assoc current-fmt fmt-alist)))
                  (when entry
                    (setcdr entry (append (cdr entry) (list (cons key val)))))
                  (setq current-key key)
                  (when (string-match "\\`[|>][-+]?\\'" val)
                    (setq state 'in-block-scalar)))))
      (dolist (line lines)
        (pcase state
          ('top
           (if (string-match "\\`format:[[:space:]]*\\'" line)
               (setq state 'in-format)
             (push line stripped)))
          ('in-block-scalar
           (cond
            ;; Blank line or 6+-space continuation: append to current key's value
            ((or (string-match "\\`[[:space:]]*\\'" line)
                 (string-match "\\`      " line))
             (let* ((entry (assoc current-fmt fmt-alist))
                    (key-entry (when entry (assoc current-key (cdr entry)))))
               (when key-entry
                 (setcdr key-entry (concat (cdr key-entry) "\n" line)))))
            ;; 4-space indent: new option, exit block scalar
            ((string-match "\\`    \\([^: \t]+\\):[[:space:]]*\\(.*\\)\\'" line)
             (setq state 'in-format-entry)
             (add-opt (match-string 1 line) (string-trim (match-string 2 line))))
            ;; 2-space indent: new format name, exit block scalar
            ((string-match "\\`  \\([a-zA-Z0-9_-]+\\):[[:space:]]*\\'" line)
             (setq state 'in-format-entry)
             (setq current-fmt (match-string 1 line))
             (setq current-key nil)
             (unless (assoc current-fmt fmt-alist)
               (push (cons current-fmt '()) fmt-alist)))
            ;; Non-indented non-blank: new top-level key
            ((string-match "\\`[^ \t]" line)
             (setq state 'top)
             (setq current-fmt nil)
             (setq current-key nil)
             (push line stripped))))
          ((or 'in-format 'in-format-entry)
           (cond
            ;; Blank line: stay in current state
            ((string-match "\\`[[:space:]]*\\'" line) nil)
            ;; 4-space indent: key-value option under current format
            ((and current-fmt
                  (string-match "\\`    \\([^: \t]+\\):[[:space:]]*\\(.*\\)\\'" line))
             (add-opt (match-string 1 line) (string-trim (match-string 2 line))))
            ;; 2-space indent: format sub-key (format name)
            ((string-match "\\`  \\([a-zA-Z0-9_-]+\\):[[:space:]]*\\'" line)
             (setq current-fmt (match-string 1 line))
             (setq current-key nil)
             (unless (assoc current-fmt fmt-alist)
               (push (cons current-fmt '()) fmt-alist))
             (setq state 'in-format-entry))
            ;; Non-indented non-blank: new top-level key
            ((string-match "\\`[^ \t]" line)
             (setq state 'top)
             (setq current-fmt nil)
             (setq current-key nil)
             (push line stripped)))))))
    (cons (string-trim-right (mapconcat #'identity (nreverse stripped) "\n"))
          (nreverse fmt-alist))))

(defun org-quarto--merge-format-alists (base override)
  "Merge BASE and OVERRIDE format alists; OVERRIDE takes precedence on conflicts.
Both are ((format-name . ((key . value) ...)) ...).
Formats present in only one alist are included unchanged."
  (let ((result (mapcar (lambda (p) (cons (car p) (copy-alist (cdr p)))) base)))
    (dolist (fmt-pair override)
      (let* ((fmt (car fmt-pair))
             (override-opts (cdr fmt-pair))
             (base-entry (assoc fmt result)))
        (if base-entry
            (dolist (opt override-opts)
              (let ((existing (assoc (car opt) (cdr base-entry))))
                (if existing
                    (setcdr existing (cdr opt))
                  (setcdr base-entry (append (cdr base-entry) (list opt))))))
          (push (cons fmt (copy-alist override-opts)) result))))
    result))

(defun org-quarto--format-alist-to-yaml (fmt-alist)
  "Return a YAML `format:' block string from FMT-ALIST.
FMT-ALIST is ((format-name . ((key . value) ...)) ...)."
  (when fmt-alist
    (concat "\nformat:\n"
            (mapconcat
             (lambda (fmt-pair)
               (let ((fmt-name (car fmt-pair))
                     (opts (cdr fmt-pair)))
                 (concat "  " fmt-name ":\n"
                         (mapconcat (lambda (opt)
                                      (concat "    " (car opt) ": "
                                              (string-trim-right (cdr opt))))
                                    opts "\n"))))
             fmt-alist
             "\n")
            "\n")))

(defun org-quarto-yaml-frontmatter (info)
  "Return YAML frontmatter string from INFO for Quarto Markdown export."
  (let ((title (plist-get info :title))
        (subtitle (plist-get info :subtitle))
        (date (plist-get info :date))
        (author (plist-get info :author))
        (bibliography (plist-get info :bibliography))
        (quarto_yml (plist-get info :quarto-frontmatter))
        (quarto_opts (plist-get info :quarto-options)))
    (concat
     "---\n"
     (when (and title
                (plist-get info :with-title))
       (format "title: %s\n" (org-export-data title info)))
     (when (and subtitle
                (plist-get info :with-title))
       (format "subtitle: %s\n" (org-export-data subtitle info)))
     (when (and date
                (plist-get info :with-date))
       (format "date: %s\n" (org-export-data date info)))
     (when (and author
                (plist-get info :with-author))
       (format "author: %s\n" (org-export-data author info)))
     (when bibliography
       (let ((bibs (split-string (if (stringp bibliography) bibliography (org-export-data bibliography info)) "[ \t\n]+" t)))
         (if (= (length bibs) 1)
             (format "bibliography: %s\n" (car bibs))
           (concat "bibliography:\n"
                   (mapconcat (lambda (b) (format "  - %s" b)) bibs "\n")
                   "\n"))))
     ;; Frontmatter YAML and #+QUARTO_<FORMAT>_OPTIONS are merged into a
     ;; single `format:' block.  When both define options for the same
     ;; format+key, the #+QUARTO_<FORMAT>_OPTIONS value takes precedence.
     (let* ((format-opts (org-quarto--collect-format-opts info))
            (org-fmt-alist
             (when format-opts
               (mapcar (lambda (p)
                         (cons (car p)
                               (org-quarto--parse-opts-str-to-alist (cdr p))))
                       format-opts)))
            (raw-fm (when quarto_yml
                      (org-quarto--resolve-frontmatter quarto_yml info)))
            (fm-stripped-parsed (when (and raw-fm org-fmt-alist)
                                  (org-quarto--strip-and-parse-format-block raw-fm)))
            (stripped-fm (cond (fm-stripped-parsed (car fm-stripped-parsed))
                               (t raw-fm)))
            (fm-fmt-alist (when fm-stripped-parsed (cdr fm-stripped-parsed)))
            (merged-fmt (org-quarto--merge-format-alists fm-fmt-alist org-fmt-alist)))
       (concat
        (when (and stripped-fm (org-string-nw-p stripped-fm))
          (format "%s\n" stripped-fm))
        (when quarto_opts
          (concat (org-quarto--wrangle-options quarto_opts) "\n"))
        (org-quarto--format-alist-to-yaml merged-fmt)))
     "---\n\n")))


;; Footnotes

(defvar org-quarto--pending-inline-fn-defs nil
  "Alist of (label . content) for inline footnote definitions pending output.
Populated during transcoding of inline footnotes; consumed and reset by
`org-quarto-template'.")

(defun org-quarto-footnote-reference (footnote-reference contents _info)
  "Transcode a FOOTNOTE-REFERENCE element from Org to Quarto Markdown.
Standard references [fn:ID] become [^ID].  Inline footnotes
[fn:ID: content] emit [^ID] at the reference site and register the
definition for output at end of document via `org-quarto-template'.
Anonymous footnotes [fn:: content] become ^[content]."
  (pcase (org-element-property :type footnote-reference)
    (`standard (format "[^%s]" (org-element-property :label footnote-reference)))
    (`inline
     (let ((label (org-element-property :label footnote-reference)))
       (push (cons label (org-trim contents)) org-quarto--pending-inline-fn-defs)
       (format "[^%s]" label)))
    (_ (format "^[%s]" (org-trim contents)))))

(defun org-quarto-footnote-definition (footnote-definition contents _info)
  "Transcode a FOOTNOTE-DEFINITION element from Org to Quarto Markdown.
[fn:ID] content becomes [^ID]: content."
  (format "[^%s]: %s"
          (org-element-property :label footnote-definition)
          (org-trim contents)))


;; Paragraphs

(defun org-quarto-paragraph (paragraph contents info)
  "Transcode a PARAGRAPH element from Org to Quarto Markdown.
Delegates to `org-md-paragraph', then appends any named inline footnote
definitions that were registered during transcoding of this paragraph's
contents."
  (let ((text (org-md-paragraph paragraph contents info))
        (defs (prog1 (nreverse org-quarto--pending-inline-fn-defs)
                (setq org-quarto--pending-inline-fn-defs nil))))
    (if defs
        (concat text "\n"
                (mapconcat (lambda (pair)
                             (format "[^%s]: %s" (car pair) (cdr pair)))
                           defs "\n")
                "\n")
      text)))


;; Source Blocks

(defun org-quarto-inline-src-block (inline-src-block _contents _info)
  "Transcode an INLINE-SRC-BLOCK element from Org to Quarto Markdown.
Exports src_LANGUAGE[:exports code]{code} as \`language code\`."
  (let ((lang (org-element-property :language inline-src-block))
        (code (org-element-property :value inline-src-block)))
    (format "`%s %s`" (downcase lang) code)))


(defun org-quarto-src-block (src-block _contents info)
  "Transcode a SRC-BLOCK element from Org to Quarto Markdown.
INFO is a plist holding contextual information."
  (let ((lang (org-element-property :language src-block)))
   (concat
    "```{" (downcase lang) "}\n"
    (org-export-format-code-default src-block info)
    "```")))


;; Special Blocks (Quarto fenced divs)

(defun org-quarto-special-block (special-block contents _info)
  "Transcode a SPECIAL-BLOCK element from Org to a Quarto fenced div.
The block type name becomes the primary CSS class.  Additional attributes
can be specified via #+ATTR_QUARTO: or inline parameters on the #+BEGIN_
line.  Inline parameters take precedence over #+ATTR_QUARTO: when both
specify the same key.

The special :title parameter emits a ## heading inside the div (used for
callout titles)."
  (let* ((block-type (org-element-property :type special-block))
         (attr-quarto (org-export-read-attribute :attr_quarto special-block))
         (inline-params (org-quarto--parse-parameters
                         (org-element-property :parameters special-block)))
         ;; Merge: inline params override attr_quarto
         (attributes (let ((merged (copy-sequence attr-quarto)))
                       (cl-loop for (key val) on inline-params by #'cddr
                                do (setq merged (plist-put merged key val)))
                       merged))
         (id (org-quarto--unquote (plist-get attributes :id)))
         (extra-classes (org-quarto--unquote (plist-get attributes :class)))
         (title (org-quarto--unquote (plist-get attributes :title)))
         (header (org-quarto--build-div-header block-type id extra-classes attributes)))
    (concat header "\n"
            ;; Emit title as ## heading if provided
            (when title (concat "## " title "\n"))
            ;; Un-escape \# so that Markdown headings work inside fenced divs.
            ;; org-quarto-plain-text escapes # at line beginnings to prevent
            ;; unintended Markdown headings, but inside a fenced div they are
            ;; intentional (e.g., callout titles).
            (replace-regexp-in-string "\\\\#" "#" contents)
            ":::\n")))


;; Tables

(defun org-quarto-table-cell (_table-cell contents _info)
  "Transcode a TABLE-CELL element into a Markdown pipe table cell."
  (concat " " (org-trim (or contents "")) " |"))

(defun org-quarto--repad-table-row (line col-widths)
  "Pad cells in transcoded table row LINE to widths given by COL-WIDTHS.
Each cell is left-aligned within its column so all pipes are vertically aligned.
Returns the padded row string, or LINE unchanged when cell count mismatches."
  (let* ((raw-cells (split-string (substring line 1) "|"))
         (cells (if (string= "" (car (last raw-cells)))
                    (butlast raw-cells)
                  raw-cells)))
    (if (/= (length cells) (length col-widths))
        line
      (concat "|"
              (mapconcat
               (lambda (i)
                 (let* ((trimmed (string-trim (nth i cells)))
                        (inner   (max 0 (- (nth i col-widths) 2)))
                        (pad     (max 0 (- inner (length trimmed)))))
                   (concat " " trimmed (make-string pad ?\s) " |")))
               (number-sequence 0 (1- (length cells)))
               "")))))

(defun org-quarto--table-col-widths (table)
  "Return a list of column widths for TABLE by parsing the rule row's raw text.
The rule row (e.g. `|------------+------+------+------\\=') is read from the
buffer; each segment between `|' and `+' gives the dash count for that column.
Returns nil if TABLE has no rule row or buffer text is unavailable."
  (let* ((rule-row (cl-find-if
                    (lambda (row)
                      (eq (org-element-property :type row) 'rule))
                    (org-element-contents table)))
         (beg (when rule-row (org-element-property :begin rule-row)))
         (end (when rule-row (org-element-property :end rule-row))))
    (when (and beg end)
      (let* ((raw (string-trim (buffer-substring-no-properties beg end)))
             (segments (split-string raw "[|+]" t)))
        (mapcar (lambda (seg) (max 3 (length seg))) segments)))))

(defun org-quarto--table-sep-row (col-widths align-spec)
  "Build a Markdown pipe table separator row string.
COL-WIDTHS is a list of integers (dash counts from the Org rule row).
ALIGN-SPEC is a string of alignment characters, one per column:
  l = left (:---), r = right (---:), c = center (:---:), other = default (---).
Alignment colons replace dashes so each cell stays at the same total width."
  (let ((aligns (when align-spec (string-to-list align-spec))))
    (concat "|"
            (mapconcat
             (lambda (i)
               (let* ((w (nth i col-widths))
                      (a (when (and aligns (< i (length aligns))) (nth i aligns)))
                      (sep (cond
                            ((eq a ?l) (concat ":" (make-string (max 1 (1- w)) ?-)))
                            ((eq a ?r) (concat (make-string (max 1 (1- w)) ?-) ":"))
                            ((eq a ?c) (concat ":" (make-string (max 1 (- w 2)) ?-) ":"))
                            (t (make-string (max 3 w) ?-)))))
                 (concat sep "|")))
             (number-sequence 0 (1- (length col-widths)))
             ""))))

(defun org-quarto-table-row (table-row contents _info)
  "Transcode a TABLE-ROW element into a Markdown pipe table row.
Rule rows become a fixed placeholder `| --- |' per column; the placeholder
is replaced with proper widths and alignment by `org-quarto-table'."
  (if (eq (org-element-property :type table-row) 'rule)
      (let* ((table (org-element-parent table-row))
             (ncols (length (org-element-contents
                             (cl-find-if
                              (lambda (row)
                                (eq (org-element-property :type row) 'standard))
                              (org-element-contents table))))))
        (concat "|" (apply #'concat (make-list ncols " --- |"))))
    (concat "|" contents)))

(defun org-quarto-table (table contents info)
  "Transcode a TABLE element into a Markdown pipe table.
Only org-type tables are handled; table.el tables fall back to HTML.

#+CAPTION sets the table caption.  #+NAME sets the cross-reference label
\(e.g. `#+NAME: tbl-mytable').  #+ATTR_QUARTO: accepts:
  :align   Alignment string, one character per column (l/r/c/other).
           Colons replace dashes in the separator to indicate alignment.
  :label   Fallback cross-reference label; #+NAME takes precedence.

Multiple #+ATTR_QUARTO: lines are supported and merged."
  (if (not (eq (org-element-property :type table) 'org))
      (org-html-table table contents info)
    (let* ((attr (org-export-read-attribute :attr_quarto table))
           (align-spec (org-quarto--unquote (plist-get attr :align)))
           (label (org-quarto--xref-label
                   (or (org-element-property :name table)
                       (org-quarto--unquote (plist-get attr :label)))))
           (caption (when-let* ((c (org-export-get-caption table)))
                      (org-export-data c info)))
           (col-widths (org-quarto--table-col-widths table))
           (processed
            (if col-widths
                (let ((lines (split-string contents "\n")))
                  (mapconcat
                   #'identity
                   (mapcar (lambda (line)
                             (cond
                              ((string-match-p "^|\\( --- |\\)+" line)
                               (org-quarto--table-sep-row col-widths align-spec))
                              ((string-match-p "^|" line)
                               (org-quarto--repad-table-row line col-widths))
                              (t line)))
                           lines)
                   "\n"))
              contents))
           (caption-line (when (or label caption)
                           (concat "\n: "
                                   (or caption "")
                                   (when label (concat " {#" label "}"))))))
      (concat processed caption-line))))


;; Links

(defconst org-quarto--xref-prefix-regexp
  (rx bos
      (or "fig" "tbl" "lst" "eq" "sec"
          "thm" "lem" "cor" "prp" "cnj" "def" "exm" "exr" "sol" "rem" "alg"
          "tip" "nte" "wrn" "imp" "cau")
      (any "-:"))
  "Regexp matching Quarto cross-reference ID prefixes.
Both the Quarto form (`fig-x') and the Org-style form (`fig:x') match.")

(defun org-quarto--xref-label (name)
  "Return NAME as a Quarto cross-reference label.
A leading `PREFIX:' with a known Quarto prefix (see
`org-quarto--xref-prefix-regexp') becomes `PREFIX-', so `fig:elephant'
becomes `fig-elephant'.  Other names are returned unchanged."
  (if (and name (string-match org-quarto--xref-prefix-regexp name))
      (concat (substring name 0 (1- (match-end 0)))
              "-"
              (substring name (match-end 0)))
    name))

(defun org-quarto--unquote (val)
  "Return VAL as a string without surrounding double quotes, or nil.
`org-export-read-attribute' keeps the quotes a user writes around a
value; strip them where the value is not emitted as an attribute."
  (when val
    (let ((v (if (stringp val) val (format "%s" val))))
      (if (string-match "\\`\"\\(.*\\)\"\\'" v)
          (match-string 1 v)
        v))))

(defun org-quarto--attr-value (val)
  "Format VAL for a Pandoc attribute block, as the user wrote it.
Quoting is left to the user: `:key \"v\"' gives key=\"v\" and `:key v'
gives key=v.  Only an unquoted value containing whitespace or `}',
which would otherwise break the attribute block, is quoted."
  (let ((v (if (stringp val) val (format "%s" val))))
    (if (and (not (string-match-p "\\`\".*\"\\'" v))
             (string-match-p "[ \t\n}]" v))
        (format "\"%s\"" (replace-regexp-in-string "\"" "\\\\\"" v))
      v)))

(defun org-quarto--standalone-image-p (link paragraph)
  "Non-nil when LINK is the only non-blank content of PARAGRAPH."
  (and (eq (org-element-type paragraph) 'paragraph)
       (cl-every (lambda (child)
                   (or (eq child link)
                       (and (stringp child)
                            (not (org-string-nw-p child)))))
                 (org-element-contents paragraph))))

(defun org-quarto--image (link info)
  "Transcode inline image LINK to a Quarto image.
When LINK stands alone in its paragraph, the paragraph's #+CAPTION
becomes the image caption, #+NAME (or :label in #+ATTR_QUARTO:) the
cross-reference id, and remaining #+ATTR_QUARTO: pairs become
attributes, e.g. `![Cap](img.png){#fig-x width=3in}'.  :class adds
classes.  INFO is a plist used as a communication channel."
  (let* ((type (org-element-property :type link))
         (raw-path (org-element-property :path link))
         (path (cond ((not (string= type "file")) (concat type ":" raw-path))
                     ((file-name-absolute-p raw-path) (expand-file-name raw-path))
                     (t raw-path)))
         (paragraph (org-element-parent-element link)))
    (if (not (org-quarto--standalone-image-p link paragraph))
        (format "![](%s)" path)
      (let* ((attr (org-export-read-attribute :attr_quarto paragraph))
             (label (org-quarto--xref-label
                     (or (org-element-property :name paragraph)
                         (org-quarto--unquote (plist-get attr :label)))))
             (caption (when-let* ((c (org-export-get-caption paragraph)))
                        (org-export-data c info)))
             (parts '()))
        (when label (push (concat "#" label) parts))
        (when-let* ((cls (plist-get attr :class)))
          (dolist (c (split-string (format "%s" cls) "[ \t\"]+" t))
            (push (concat "." c) parts)))
        (let ((plist attr))
          (while plist
            (let ((key (pop plist))
                  (val (pop plist)))
              (unless (memq key '(:label :class))
                (push (format "%s=%s" (substring (symbol-name key) 1)
                              (org-quarto--attr-value val))
                      parts)))))
        (concat (format "![%s](%s)" (or caption "") path)
                (when parts
                  (concat "{" (mapconcat #'identity (nreverse parts) " ") "}")))))))

(defun org-quarto-link (link desc info)
  "Transcode LINK and DESC to Quarto format.
Handles org-ref citations, Quarto cross-references and images; falls back to
`org-md-link' for all other link types.  INFO is a plist used as a
communication channel."
  (let ((type (org-element-property :type link))
        (path (org-element-property :path link)))
    (cond
     ((string= type "cite")
      (let* ((clean-path (replace-regexp-in-string "\\&" "" path))
             (keys (split-string clean-path ",")))
        (concat "["
                (mapconcat (lambda (k)
                             (concat "@" (replace-regexp-in-string "^@" "" k)))
                           keys "; ")
                "]")))
     ((and (string= type "fuzzy")
           (string-match-p org-quarto--xref-prefix-regexp path))
      (concat "@" (org-quarto--xref-label path)))
     ((org-export-inline-image-p link org-html-inline-image-rules)
      (org-quarto--image link info))
     (t
      (org-md-link link desc info)))))


;; Plain text

(defun org-quarto-plain-text (text info)
  "Transcode a TEXT string into Markdown format.
TEXT is the string to transcode.  INFO is a plist holding
contextual information. This function is copied from `org-md-plain-text'
and simply removes the activation of smart-quote export."
  ;; The below series of replacements in `text' is order sensitive.
  ;; Protect `, *, _, and \
  (setq text (replace-regexp-in-string "[`*_\\]" "\\\\\\&" text))
  ;; Protect ambiguous #.  This will protect # at the beginning of
  ;; a line, but not at the beginning of a paragraph.  See
  ;; `org-md-paragraph'.
  (setq text (replace-regexp-in-string "\n#" "\n\\\\#" text))
  ;; Protect ambiguous !
  (setq text (replace-regexp-in-string "\\(!\\)\\[" "\\\\!" text nil nil 1))
  ;; Handle special strings, if required.
  (when (plist-get info :with-special-strings)
    (setq text (org-html-convert-special-strings text)))
  ;; Handle break preservation, if required.
  (when (plist-get info :preserve-breaks)
    (setq text (replace-regexp-in-string "[ \t]*\n" "  \n" text)))
  ;; Return value.
  text)


;; Sub- and superscripts

(defun org-quarto--sub-superscript (contents delimiter)
  "Wrap CONTENTS in DELIMITER as a Pandoc sub- or superscript span.
DELIMITER is \"~\" for subscripts or \"^\" for superscripts.  Pandoc
spans of this kind cannot contain unescaped whitespace, so runs of
spaces, tabs and newlines in CONTENTS become `\\ ', and any literal
DELIMITER character is backslash-escaped so it does not close the span.
Backslashes are left alone: CONTENTS has already been escaped by
`org-quarto-plain-text'.  Returns the empty string for empty CONTENTS."
  (let ((text (org-trim (or contents ""))))
    (if (not (org-string-nw-p text))
        ""
      (setq text (replace-regexp-in-string
                  (regexp-quote delimiter) (concat "\\" delimiter) text t t))
      (setq text (replace-regexp-in-string "[ \t\n]+" "\\ " text t t))
      (concat delimiter text delimiter))))

(defun org-quarto-subscript (_subscript contents _info)
  "Transcode a SUBSCRIPT object from Org to Quarto Markdown.
_{x} becomes ~x~, Pandoc's subscript syntax.  Whether a given `_'
construct reaches this transcoder is decided by the `^' export option:
with `^:{}' only the braced form is a subscript, with `^:t' the
brace-less form is too, and with `^:nil' neither is."
  (org-quarto--sub-superscript contents "~"))

(defun org-quarto-superscript (_superscript contents _info)
  "Transcode a SUPERSCRIPT object from Org to Quarto Markdown.
^{x} becomes ^x^, Pandoc's superscript syntax.  See
`org-quarto-subscript' for how the `^' export option selects which
constructs are transcoded."
  (org-quarto--sub-superscript contents "^"))


;; Citations

(defun org-quarto--citation-export (citation style _backend info)
  "Export CITATION object to Quarto format.
STYLE is the citation style.  INFO is the export state."
  (let* ((common-prefix (org-export-data (org-element-property :prefix citation) info))
         (common-suffix (org-export-data (org-element-property :suffix citation) info))
         (style-name (and style (car style)))
         (suppress-author (string= style-name "na"))
         (text-cite (string= style-name "t"))
         (refs (mapconcat (lambda (ref)
                            (let ((key (org-element-property :key ref))
                                  (prefix (org-export-data (org-element-property :prefix ref) info))
                                  (suffix (org-export-data (org-element-property :suffix ref) info)))
                              (concat prefix 
                                      (if suppress-author "-@" "@") 
                                      key 
                                      (if (and text-cite (org-string-nw-p suffix))
                                          (concat " [" suffix "]")
                                        suffix))))
                          (org-element-contents citation)
                          (if text-cite ", " "; "))))
    (if text-cite
        (concat common-prefix refs common-suffix)
      (concat "[" common-prefix refs common-suffix "]"))))

(defun org-quarto--bibliography-export (_keys _files _style _props _backend _info)
  "Export a #+PRINT_BIBLIOGRAPHY: keyword as a Quarto refs div.
Quarto places the generated reference list inside the div with id
`refs' instead of at the end of the document."
  "::: {#refs}\n:::\n")

(org-cite-register-processor 'quarto
  :export-bibliography #'org-quarto--bibliography-export
  :export-citation #'org-quarto--citation-export)

(add-to-list 'org-cite-export-processors '(quarto . (quarto)))


;; Template

(defun org-quarto-inner-template (contents info)
  "Return body of document after Quarto Markdown conversion.
Suppresses the footnote section appended by `org-md-inner-template',
since Quarto handles footnote rendering from the .qmd source.
CONTENTS is the transcoded contents string.  INFO is a plist used as a
communication channel."
  (let ((depth (plist-get info :with-toc)))
    (concat
     (when depth
       (concat (org-md--build-toc info (and (wholenump depth) depth)) "\n"))
     contents)))

(defun org-quarto-template (contents info)
  "Return complete document string after Quarto Markdown conversion.
This function concatenates the YAML frontmatter and the document CONTENTS. INFO
is a plist used as a communication channel."
  (setq org-quarto--pending-inline-fn-defs nil)
  (concat
   (org-quarto-yaml-frontmatter info)
   contents))

(provide 'ox-quarto)

;;; Local variables:
;;; generated-autoload-file: "ox-loaddefs.el"
;;; End:

;;; ox-quarto.el ends here
