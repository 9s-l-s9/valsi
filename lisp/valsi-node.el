;;; valsi-node.el --- Typed node model for Valsi artifacts -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Samuel Schmidt
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The transport-neutral node model that is the AAP contract (server side).
;;
;; A parse of any artifact is a tree of `valsi-node' structs overlaid on the
;; buffer.  Every node keeps its buffer region (BEG/END), so views and edits
;; round-trip losslessly.  Unrecognized text is kept as a `prose' node -- a
;; parse never rejects or rewrites (the descriptive-grammar invariant).
;;
;; The struct is deliberately shaped to serialize cleanly to JSON (see
;; `valsi-node-to-plist'): keep it elisp-free in shape so a wire protocol can
;; carry it unchanged.

;;; Code:

(require 'cl-lib)

(cl-defstruct (valsi-node (:constructor valsi-node-create)
                         (:constructor valsi-node--make
                                       (type beg end confidence recognizer props children))
                         (:copier valsi-node-copy))
  "A typed node overlaid on an artifact buffer.
TYPE is a symbol (e.g. `task', `group', `prose').  BEG/END are buffer
positions.  CONFIDENCE is `exact' or `loose'.  RECOGNIZER is the symbol of
the recognizer that produced the node (provenance).  PROPS is a plist of
typed fields.  CHILDREN is a list of `valsi-node'."
  (type 'prose)
  (beg nil)
  (end nil)
  (confidence 'exact)
  (recognizer nil)
  (props nil)
  (children nil))

;;;; Property access

(defsubst valsi-node-prop (node key &optional default)
  "Return property KEY from NODE's plist, or DEFAULT."
  (if default
      (let ((val (plist-member (valsi-node-props node) key)))
        (if val (cadr val) default))
    (plist-get (valsi-node-props node) key)))

(defun valsi-node-put (node key value)
  "Set property KEY to VALUE on NODE and return NODE."
  (setf (valsi-node-props node)
        (plist-put (valsi-node-props node) key value))
  node)

(defvar valsi-node--child-tails nil
  "Parse-local table of child-list heads and tails, keyed by parent node.
Bound by `valsi-parse-in-content'; never retained in the node model.")

(defvar valsi-node--index-cache (make-hash-table :test #'eq :weakness 'key)
  "Weak cache mapping root `valsi-node' objects to position-lookup indices.")

(defun valsi-node--invalidate-indices ()
  "Clear cached position-lookup indices after a tree mutation."
  (when (> (hash-table-count valsi-node--index-cache) 0)
    (clrhash valsi-node--index-cache)))

(defun valsi-node-add-child (node child)
  "Append CHILD to NODE's children and return NODE.
During parsing, remember each parent's last cons to avoid walking siblings
for every append.  The children remain in document order throughout."
  (let* ((children (valsi-node-children node))
         (cached (and valsi-node--child-tails
                      (gethash node valsi-node--child-tails)))
         (tail (if (and cached (eq (car cached) children)
                        (null (cdr (cdr cached))))
                   (cdr cached)
                 (last children)))
         (cell (list child)))
    (if tail (setcdr tail cell)
      (setf (valsi-node-children node) cell))
    (if valsi-node--child-tails
        (puthash node (cons (valsi-node-children node) cell)
                 valsi-node--child-tails)
      (valsi-node--invalidate-indices)))
  node)

;;;; Region helpers

(defun valsi-node-text (node &optional buffer)
  "Return the buffer text spanned by NODE (from BUFFER or current)."
  (with-current-buffer (or buffer (current-buffer))
    (buffer-substring-no-properties
     (max (point-min) (valsi-node-beg node))
     (min (point-max) (valsi-node-end node)))))

(defsubst valsi-node-contains-p (node pos)
  "Return non-nil if POS falls within NODE's region."
  (let ((beg (valsi-node-beg node))
        (end (valsi-node-end node)))
    (and beg end (<= beg pos) (< pos end))))

;;;; Walking / querying

(defun valsi-node-walk (node fn &optional depth)
  "Call FN with each node in NODE's subtree, depth-first (pre-order).
FN receives (NODE DEPTH)."
  (let ((depth (or depth 0)))
    (funcall fn node depth)
    (dolist (child (valsi-node-children node))
      (valsi-node-walk child fn (1+ depth)))))

(defun valsi-node-collect (node pred)
  "Return a flat list of nodes in NODE's subtree satisfying PRED."
  (let (acc)
    (valsi-node-walk node (lambda (n _d) (when (funcall pred n) (push n acc))))
    (nreverse acc)))

(defun valsi-node-of-type (node type)
  "Return all nodes of TYPE (symbol or list of symbols) in NODE's subtree."
  (let (acc)
    (if (listp type)
        (let ((stack (list node)))
          (while stack
            (let ((n (pop stack)))
              (when (memq (valsi-node-type n) type)
                (push n acc))
              (let ((children (valsi-node-children n)))
                (when children
                  (setq stack (append children stack)))))))
      (let ((stack (list node)))
        (while stack
          (let ((n (pop stack)))
            (when (eq (valsi-node-type n) type)
              (push n acc))
            (let ((children (valsi-node-children n)))
              (when children
                (setq stack (append children stack))))))))
    (nreverse acc)))

(defun valsi-node--build-index (root)
  "Build a sorted position-lookup index (NODES BEGS ENDS PREV-COVER) for ROOT.
NODES is sorted by BEG ascending, preserving pre-order on ties.  PREV-COVER[i]
is the largest index j < i whose END exceeds ENDS[i], or -1."
  (let ((stack (list root))
        (entries nil)
        (prev-beg most-negative-fixnum)
        (ordered t))
    (while stack
      (let* ((n (pop stack))
             (beg (valsi-node-beg n))
             (end (valsi-node-end n))
             (children (valsi-node-children n)))
        (when (and beg end)
          (when (< beg prev-beg) (setq ordered nil))
          (setq prev-beg beg)
          (push n entries))
        (when children
          (setq stack (append children stack)))))
    (setq entries (nreverse entries))
    (unless ordered
      (let ((idx 0))
        (setq entries
              (mapcar #'car
                      (sort (mapcar (lambda (n)
                                      (prog1 (cons n idx) (setq idx (1+ idx))))
                                    entries)
                            (lambda (a b)
                              (let ((ba (valsi-node-beg (car a)))
                                    (bb (valsi-node-beg (car b))))
                                (or (< ba bb)
                                    (and (= ba bb) (< (cdr a) (cdr b)))))))))))
    (let* ((nodes (vconcat entries))
           (len (length nodes))
           (begs (make-vector len 0))
           (ends (make-vector len 0))
           (prev-cover (make-vector len -1))
           (end-stack nil))
      (dotimes (i len)
        (let* ((n (aref nodes i))
               (b (valsi-node-beg n))
               (e (valsi-node-end n)))
          (aset begs i b)
          (aset ends i e)
          (while (and end-stack (<= (aref ends (car end-stack)) e))
            (pop end-stack))
          (aset prev-cover i (if end-stack (car end-stack) -1))
          (push i end-stack)))
      (vector nodes begs ends prev-cover))))

(defun valsi-node--index (root)
  "Return the cached position-lookup index for ROOT."
  (or (gethash root valsi-node--index-cache)
      (puthash root (valsi-node--build-index root) valsi-node--index-cache)))

(defun valsi-node--upper-bound (begs pos)
  "Return the largest index in BEGS with value <= POS, or -1."
  (let ((lo 0)
        (hi (1- (length begs)))
        (ans -1))
    (while (<= lo hi)
      (let ((mid (ash (+ lo hi) -1)))
        (if (<= (aref begs mid) pos)
            (setq ans mid lo (1+ mid))
          (setq hi (1- mid)))))
    ans))

(defun valsi-node-at (root pos)
  "Return the innermost node in ROOT covering POS, or nil."
  (when root
    (let* ((index (valsi-node--index root))
           (nodes (aref index 0))
           (begs (aref index 1))
           (ends (aref index 2))
           (prev-cover (aref index 3))
           (i (valsi-node--upper-bound begs pos))
           found)
      (while (and (>= i 0) (not found))
        (if (< pos (aref ends i))
            (setq found (aref nodes i))
          (setq i (aref prev-cover i))))
      found)))

(defun valsi-node-at-line (root pos types)
  "Return the node of one of TYPES whose region covers POS in ROOT.
Prefers the node whose BEG is nearest at-or-before POS."
  (when root
    (let* ((types (if (listp types) types (list types)))
           (index (valsi-node--index root))
           (nodes (aref index 0))
           (begs (aref index 1))
           (ends (aref index 2))
           (prev-cover (aref index 3))
           (i (valsi-node--upper-bound begs pos))
           found)
      (while (and (>= i 0) (not found))
        (if (< pos (aref ends i))
            (let ((n (aref nodes i)))
              (if (memq (valsi-node-type n) types)
                  (setq found n)
                (setq i (1- i))))
          (setq i (aref prev-cover i))))
      found)))

;;;; Transforms (offset<->buffer translation, copying, rehydration)

(defun valsi-node--shift-1 (node delta)
  "Shift NODE and its descendants by DELTA without closure overhead."
  (let ((beg (valsi-node-beg node))
        (end (valsi-node-end node)))
    (when beg (setf (valsi-node-beg node) (+ beg delta)))
    (when end (setf (valsi-node-end node) (+ end delta))))
  (dolist (child (valsi-node-children node))
    (valsi-node--shift-1 child delta)))

(defun valsi-node-shift (node delta)
  "Add DELTA to BEG/END throughout NODE's subtree and return NODE.
Used at the client boundary to translate document offsets to buffer positions."
  (when node
    (valsi-node--invalidate-indices)
    (unless (zerop delta)
      (valsi-node--shift-1 node delta)))
  node)

(defun valsi-node-deep-copy (node &optional delta)
  "Return a deep copy of NODE: fresh structs and child lists.
When DELTA is non-nil, add DELTA to every copied node's BEG and END.
PROPS plists are shared (values are treated as immutable and never mutated);
only BEG/END are mutated by callers, and those are per-struct slots."
  (when node
    (let ((copy (valsi-node-copy node)))
      (when (and delta (not (zerop delta)))
        (let ((beg (valsi-node-beg copy))
              (end (valsi-node-end copy)))
          (when beg (setf (valsi-node-beg copy) (+ beg delta)))
          (when end (setf (valsi-node-end copy) (+ end delta)))))
      (let ((children (valsi-node-children node)))
        (when children
          (setf (valsi-node-children copy)
                (if delta
                    (mapcar (lambda (c) (valsi-node-deep-copy c delta)) children)
                  (mapcar #'valsi-node-deep-copy children)))))
      copy)))

(defun valsi-node-from-plist (pl)
  "Rehydrate a node tree from a serialized plist PL (see `valsi-node-to-plist').
Best-effort inverse for a text transport; scalar prop value types are not
restored (a stdio transport needs a type-preserving codec -- see valsi-proto)."
  (valsi-node-create
   :type (intern (plist-get pl :type))
   :beg (plist-get pl :beg)
   :end (plist-get pl :end)
   :confidence (intern (or (plist-get pl :confidence) "exact"))
   :recognizer (let ((r (plist-get pl :recognizer))) (and r (intern r)))
   :props (plist-get pl :props)
   :children (mapcar #'valsi-node-from-plist
                     (append (plist-get pl :children) nil))))

;;;; JSON serialization (the wire shape)

(defun valsi-node-to-plist (node)
  "Return NODE as a JSON-ready plist tree (positions as integers)."
  (list :type (symbol-name (valsi-node-type node))
        :beg (valsi-node-beg node)
        :end (valsi-node-end node)
        :confidence (symbol-name (valsi-node-confidence node))
        :recognizer (and (valsi-node-recognizer node)
                         (symbol-name (valsi-node-recognizer node)))
        :props (valsi-node--props-to-json (valsi-node-props node))
        :children (vconcat (mapcar #'valsi-node-to-plist
                                   (valsi-node-children node)))))

(defun valsi-node--props-to-json (props)
  "Coerce PROPS plist into a JSON-friendly plist (deep-sanitized values)."
  (let (out)
    (while props
      (setq out (plist-put out (car props)
                           (valsi-node--json-sanitize (cadr props))))
      (setq props (cddr props)))
    out))

(defun valsi-node--json-sanitize (v)
  "Recursively coerce V into a JSON-friendly value.
Symbols become strings, dotted pairs and lists become vectors."
  (cond
   ((null v) :json-null)
   ((symbolp v) (symbol-name v))
   ((numberp v) v)
   ((stringp v) v)
   ((vectorp v) (vconcat (mapcar #'valsi-node--json-sanitize v)))
   ((consp v)
    (if (and (cdr v) (not (consp (cdr v))))
        ;; dotted pair (a . b) -> [a b]
        (vector (valsi-node--json-sanitize (car v))
                (valsi-node--json-sanitize (cdr v)))
      (vconcat (mapcar #'valsi-node--json-sanitize v))))
   (t (format "%s" v))))

(provide 'valsi-node)
;;; valsi-node.el ends here
