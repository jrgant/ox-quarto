;;; ox-quarto-snippets.el --- Yasnippet snippets for ox-quarto -*- lexical-binding: t; -*-

;;; Commentary:

;; Optional yasnippet snippets for inserting Quarto fenced divs as Org
;; special blocks (callouts, conditional content, layout columns,
;; tabsets, figure panels, theorem-type divs and proofs, plus
;; Reveal.js columns, notes, incremental lists, fragments, stacks,
;; fit text and asides).  All keys start with `<q' (e.g. `<qcallout',
;; `<qtabset'); type the key and press TAB.
;;
;; Usage:
;;
;;   (with-eval-after-load 'yasnippet
;;     (require 'ox-quarto-snippets))
;;
;; This file does not make yasnippet a dependency of ox-quarto: it
;; only registers the snippet directory once yasnippet is loaded.

;;; Code:

(defconst ox-quarto-snippets-dir
  (expand-file-name "snippets"
                    (file-name-directory
                     (or load-file-name buffer-file-name)))
  "Directory holding the ox-quarto yasnippet snippets.")

(defvar yas-snippet-dirs)
(declare-function yas-load-directory "yasnippet" (top-level-dir &optional use-jit interactive))

;;;###autoload
(defun ox-quarto-snippets-initialize ()
  "Add the ox-quarto snippet directory to yasnippet and load it.
Loads eagerly (no JIT), so the snippets are available at once even
in Org buffers whose `yas-minor-mode' was enabled before this ran."
  (add-to-list 'yas-snippet-dirs ox-quarto-snippets-dir t)
  (yas-load-directory ox-quarto-snippets-dir))

(with-eval-after-load 'yasnippet
  (ox-quarto-snippets-initialize))

(provide 'ox-quarto-snippets)

;;; ox-quarto-snippets.el ends here
