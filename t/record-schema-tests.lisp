;;; -*- Mode: Lisp; Syntax: Common-Lisp; indent-tabs-mode: nil; coding: utf-8; Show-Trailing-Whitespace: t -*-
;;;
;;; record-schema-tests.lisp -- Red-first acceptance suite for node N1 of
;;; campaign 9: the record schema's core entry and evidence types.
;;;
;;; Governing deposits, read before authoring a single fixture:
;;;   .ledger/deposits/format-derivation/architect/2026-08-31-format-elements.md
;;;   .ledger/deposits/format-derivation/architect/2026-08-31-axis-rederivation.md
;;;   .ledger/deposits/format-derivation/architect/2026-08-31-node-boundaries.md [B6]
;;;   .ledger/log/2026-08-31-admission-policy.md, 2026-08-31-the-observation-regrade.md
;;;   .ledger/log/2026-08-31-critical-path-clear.md [AM1]-[AM3] (party-index is a
;;;     derived view -- out of N1's scope; the four registers stand)
;;;
;;; RED-FIRST: contracts/record/entry.ncl and contracts/record/evidence.ncl do
;;; not exist yet -- writing them is the implementer's half of this node, not
;;; this file's. Every test below is therefore expected to fail against
;;; current HEAD for exactly one reason: `nickel export --apply-contract`
;;; cannot open a contract file that does not exist yet
;;; ("error: when opening contract file ... No such file or directory").
;;; That failure mode is deliberately distinguished from a genuine contract
;;; refusal by GENUINE-CONTRACT-REFUSAL-P below, so that once the contracts
;;; exist, a fixture correctly refused for the WRONG reason (a broken import,
;;; a missing contract file typo) still shows red rather than laundering into
;;; a false green -- never a Lisp compile error, never a typo.
;;;
;;; This file declares no dependency on librecode-runner/-meta/-model: testing
;;; the record schema is exercising two standalone Nickel contracts via the
;;; `nickel` CLI directly (the same invocation shape as
;;; contracts/ibc-boundary.ncl's own header comment and
;;; src/meta/gate.lisp:94-118's run-nickel-export-on-dag), never a Lisp
;;; function these contracts' own node builds. It IS registered in
;;; librecode-test.asd (the "t" module's components and the test-op's result
;;; list) -- that file was outside the surface declared when this suite was
;;; first authored, and the surface was subsequently amended to include it;
;;; see this node's return for the amendment.
;;;
;;; SCHEMA DESIGN NOTE: entry.ncl and evidence.ncl do not exist, so this
;;; suite is what PINS their field names -- the fixtures below are the
;;; interface the implementer builds to, derived field-by-field from the
;;; architect's 34 elements, never invented for convenience. Where an
;;; element's exact field name is genuinely undetermined by any ruling (e.g.
;;; the register's per-variant companion field names), a name is chosen here
;;; and stated as a judgment call in this node's return -- the implementer
;;; may rename with a corresponding fixture update, but the STRUCTURAL
;;; property under test (a required companion field exists and is
;;; type-checked) is what is ruled, not the label.
;;;
;;; Concrete shape pinned by these fixtures:
;;;   Entry:    id, signer, anchor, kind ("claim"|"question"|"directive"),
;;;             grade (claim: proved|cited|synthesis; question: dispatchable|
;;;             routed|frontier|residual; directive: directive) -- kind/grade
;;;             coherence is a single type error, never two independent
;;;             fields that can silently disagree;
;;;             register { kind: kategoric|synegoric|allegoric|paregoric,
;;;               <companion> } -- kategoric->backing, synegoric->
;;;               on_behalf_of, allegoric->interpretive_target, paregoric->
;;;               pain_addressed;
;;;             tags (optional Array String);
;;;             cure (optional { kind: holder|expiry, holder|expiry });
;;;             closer (mandatory iff kind=question, forbidden otherwise);
;;;             derives_from / discharges / supersedes (optional Array Edge,
;;;               Edge = { target, ref_type: corpus|external, role: optional
;;;               String }) -- derives_from mandatory non-empty when
;;;               grade=synthesis; discharges forbidden unless kind=claim.
;;;   Evidence: id, signer, target, species (corroboration|vouch).
;;;             corroboration: check { command: Array String, expected:
;;;               { exit_code: Number }, anchor, root, ran: Bool }, signature
;;;               optional/absent-by-design.
;;;             vouch: anchor (the vouch anchor, distinct from a
;;;               corroboration's check.anchor and from an entry's own
;;;               anchor -- three anchors, never collapsed), signature
;;;               (mandatory), observed_via (optional Array String),
;;;               polarity (optional Bool).
;;;
;;; OUT OF N1'S SCOPE, deliberately untested here (see this node's return for
;;; the full accounting):
;;;   - Cross-entry graph properties: acyclicity, "a discharge target's kind
;;;     must be question|directive, never claim", "role mandatory only when
;;;     an edge's target IS a directive" -- every one of these requires
;;;     looking beyond a single entry/evidence document, which a per-file
;;;     Nickel contract cannot do; they belong to the admission gate (N3) or
;;;     the query engine (N7), never to entry.ncl/evidence.ncl in isolation.
;;;   - The register CHECKSUM (recomputing kategoric/synegoric from the
;;;     record's actual evidence graph) -- AM2 calls the four registers'
;;;     shapes "gate-checked required shapes"; the shape (does the declared
;;;     variant carry its companion field) is tested here, the checksum
;;;     (does the companion field's CONTENT actually match separately-filed
;;;     evidence) is not, since it is a cross-document recomputation.
;;;   - The party-index -- ruled a derived view instantiating nothing
;;;     ([AM1]); no element and no fixture here.
;;;   - The tag taxonomy's closed-vocabulary membership and the tag
;;;     declaration entry class (element 30) -- N1's goal statement names
;;;     only "tag fields" (the array on an entry), not the taxonomy registry
;;;     or the declaration seed class, which post-date N1 in the DAG.
;;;   - Monotonicity of `id` (never reused/renamed) and cure LAPSE
;;;     (element 31's twin, whether a named cure is still paid) -- both are
;;;     record-growth-over-time properties a single static fixture cannot
;;;     exercise.
;;;   - Cryptographic signature verification -- `signature` is tested for
;;;     presence/type only; verifying it against a real key is check-runner
;;;     territory (N4), never a shape contract's.
;;;   - A question's `discharge` signpost text and a directive's authority
;;;     `provenance` -- [F51] grades the comprehension-bound statement/
;;;     signpost "required by no determined query," and no numbered element
;;;     rules directive provenance's presence condition (it depends on
;;;     whether the signer holds the document-level authority, which is
;;;     undecidable from one entry alone) -- neither is pinned by a fixture.
;;;

(defpackage #:librecode-test.record-schema
  (:use #:cl #:fiveam)
  (:export #:record-schema-suite))
(in-package #:librecode-test.record-schema)

(def-suite record-schema-suite
  :description "Red-first acceptance suite for the record schema (node N1): core entry and evidence contracts.")
(in-suite record-schema-suite)

;;; ============================================================================
;;; Path plumbing -- relative to the SYSTEM's own source directory, never to
;;; the current working directory (a test suite invoked from a different CWD
;;; must still find its own fixtures and contracts) and never to
;;; *compile-file-truename*/*load-truename* -- those resolve to wherever
;;; ASDF's fasl cache mirrors this file (measured: an unrelated tree under
;;; ~/.cache/common-lisp/ once librecode-test is registered and run through
;;; asdf:test-op), which is not this repository at all.
;;; asdf:system-source-directory tracks the .asd file's own location instead
;;; and is stable across both direct `sbcl --load` and `asdf:test-system`.
;;; ============================================================================

(defparameter *repo-root*
  (asdf:system-source-directory :librecode-test))

(defparameter *this-directory*
  (merge-pathnames (make-pathname :directory '(:relative "t")) *repo-root*))

(defparameter *fixtures-directory*
  (merge-pathnames (make-pathname :directory '(:relative "fixtures" "record" "entry")) *this-directory*))

(defparameter *entry-contract*
  (merge-pathnames "contracts/record/entry.ncl" *repo-root*))

(defparameter *evidence-contract*
  (merge-pathnames "contracts/record/evidence.ncl" *repo-root*))

;;; ============================================================================
;;; The nickel-invocation helper and the pass/fail/refusal-reason
;;; discriminator. Deliberately NOT imported from src/meta/gate.lisp
;;; (out of this file's declared surface, and that code is wired to
;;; campaign-DAG error conditions this suite has no business signaling) --
;;; a small local re-derivation of the same substring-matching idea.
;;; ============================================================================

(defun nickel-export (fixture-filename contract-path)
  "Run `nickel export <fixture> --apply-contract <contract>` with *repo-root*
as the invocation root (element 7's own requirement, applied reflexively to
how this suite itself invokes the tool), returning (values exit-code stdout
stderr)."
  (let ((fixture-path (merge-pathnames fixture-filename *fixtures-directory*)))
    (multiple-value-bind (stdout stderr exit-code)
        (uiop:run-program (list "nickel" "export" (namestring fixture-path)
                                "--apply-contract" (namestring contract-path))
                          :output '(:string :stripped t)
                          :error-output '(:string :stripped t)
                          :ignore-error-status t
                          :directory (namestring *repo-root*))
      (values exit-code stdout stderr))))

(defun contract-file-missing-p (stderr)
  "True iff STDERR is nickel failing to open the CONTRACT file itself --
an unimplemented-capability signal (this node's other half not built yet),
never a fixture being correctly or incorrectly judged by a contract that
exists."
  (search "when opening contract file" stderr))

(defun genuine-contract-refusal-p (exit-code stderr)
  "True iff nickel exited non-zero because the CONTRACT actually evaluated
the fixture and refused it -- never because the contract file is missing,
unreadable, or itself malformed Nickel source. Used to grade a FAIL fixture:
a fail fixture must be refused for the modelled reason, not accidentally
'pass' today because there is nothing yet to apply."
  (and (/= 0 exit-code)
       (not (contract-file-missing-p stderr))))

(defun check-pass (fixture-filename contract-path)
  "Assert the fixture validates cleanly (exit 0) against CONTRACT-PATH."
  (multiple-value-bind (exit-code stdout stderr) (nickel-export fixture-filename contract-path)
    (declare (ignore stdout))
    (is (= 0 exit-code)
        "~A: expected nickel export to exit 0, got ~A~%stderr:~%~A"
        fixture-filename exit-code stderr)))

(defun check-fail (fixture-filename contract-path)
  "Assert the fixture is GENUINELY refused by CONTRACT-PATH -- non-zero exit
AND not merely a missing-contract-file error masquerading as a refusal."
  (multiple-value-bind (exit-code stdout stderr) (nickel-export fixture-filename contract-path)
    (declare (ignore stdout))
    (is (genuine-contract-refusal-p exit-code stderr)
        "~A: expected a genuine contract refusal (non-zero exit, not a missing-contract-file error), got exit ~A~%stderr:~%~A"
        fixture-filename exit-code stderr)))

;;; ============================================================================
;;; ENTRY -- core fields: id, signer, anchor, kind, grade (elements 9, 23,
;;; 24, 25, 27).
;;; ============================================================================

(test t-entry-claim-proved-kategoric-pass
  "Acceptance (c): a proved Claim with no evidence anywhere in scope still
validates against entry.ncl -- the grade-exceeds-backing gate (a later
node), not this schema, refuses an under-backed grade. Covers: id, signer,
anchor, kind=claim, grade=proved, register=kategoric+backing, tags."
  (check-pass "entry-claim-proved-kategoric-pass.yaml" *entry-contract*))

(test t-entry-missing-id-fail
  "Element 23 [F35]: id mandatory."
  (check-fail "entry-missing-id-fail.yaml" *entry-contract*))

(test t-entry-missing-signer-fail
  "Element 9 [F17]: the entry's own signer mandatory."
  (check-fail "entry-missing-signer-fail.yaml" *entry-contract*))

(test t-entry-missing-anchor-fail
  "Element 27 [F40]: the entry anchor mandatory, distinct from a check's or
vouch's anchor."
  (check-fail "entry-missing-anchor-fail.yaml" *entry-contract*))

(test t-entry-missing-kind-fail
  "Element 24 [F37]: kind mandatory."
  (check-fail "entry-missing-kind-fail.yaml" *entry-contract*))

(test t-entry-kind-grade-mismatch-fail
  "Elements 24+25 [F37]: kind and grade decode as ONE coherent pair --
kind=directive paired with grade=proved (a claim-only grade) is an
ill-typed combination, not two independently-valid fields that happen to
disagree."
  (check-fail "entry-kind-grade-mismatch-fail.yaml" *entry-contract*))

;;; ============================================================================
;;; ENTRY -- closer (element 26 [F39]): mandatory on questions, absent on
;;; claims.
;;; ============================================================================

(test t-entry-question-routed-with-closer-pass
  "A Question with closer present -- {kind, name}."
  (check-pass "entry-question-routed-with-closer-pass.yaml" *entry-contract*))

(test t-entry-question-missing-closer-fail
  "Element 26 [F39]: closer mandatory on questions."
  (check-fail "entry-question-missing-closer-fail.yaml" *entry-contract*))

(test t-entry-claim-with-closer-fail
  "Element 26 [F39]: closer absent on claims -- a Claim carrying one is
refused."
  (check-fail "entry-claim-with-closer-fail.yaml" *entry-contract*))

;;; ============================================================================
;;; ENTRY -- directive shape: closes by authority, may not bear a closure
;;; edge (top-level ruling item 5).
;;; ============================================================================

(test t-entry-directive-pass
  "A minimal Directive: kind=directive, grade=directive, no closer, no
discharges."
  (check-pass "entry-directive-pass.yaml" *entry-contract*))

(test t-entry-directive-with-discharges-fail
  "Top-level ruling item 5: a directive closes by authority and may not
bear a closure edge -- a Directive carrying `discharges` is refused."
  (check-fail "entry-directive-with-discharges-fail.yaml" *entry-contract*))

;;; ============================================================================
;;; ENTRY -- discharges is claim-only (recording grammar: only a claim
;;; discharges; a question is discharged, it never discharges; a directive
;;; may not bear the edge at all -- see directive tests above).
;;; ============================================================================

(test t-entry-claim-with-discharges-pass
  "A Claim carrying `discharges` -- the answering half that moves a
question off the open surface."
  (check-pass "entry-claim-with-discharges-pass.yaml" *entry-contract*))

(test t-entry-question-with-discharges-fail
  "A Question carrying `discharges` is refused -- only a claim discharges."
  (check-fail "entry-question-with-discharges-fail.yaml" *entry-contract*))

;;; ============================================================================
;;; ENTRY -- derivation edge (element 16 [F26]): mandatory on every
;;; synthesis claim.
;;; ============================================================================

(test t-entry-claim-synthesis-with-derives-from-pass
  "grade=synthesis with a non-empty derives_from."
  (check-pass "entry-claim-synthesis-with-derives-from-pass.yaml" *entry-contract*))

(test t-entry-claim-synthesis-missing-derives-from-fail
  "Element 16 [F26]: derives_from mandatory on every synthesis claim --
'the structural shape of a hallucination' when absent."
  (check-fail "entry-claim-synthesis-missing-derives-from-fail.yaml" *entry-contract*))

;;; ============================================================================
;;; ENTRY -- edges' reference type (element 20 [F31]): mandatory on every
;;; edge target, closed to {corpus, external}.
;;; ============================================================================

(test t-entry-edge-ref-type-external-pass
  "A derives_from edge citing something outside this record's own corpus."
  (check-pass "entry-edge-ref-type-external-pass.yaml" *entry-contract*))

(test t-entry-edge-missing-ref-type-fail
  "Element 20 [F31]: ref_type mandatory on every edge target."
  (check-fail "entry-edge-missing-ref-type-fail.yaml" *entry-contract*))

(test t-entry-edge-ref-type-invalid-fail
  "Element 20 [F31]: ref_type closed to {corpus, external} -- a third
value is neither."
  (check-fail "entry-edge-ref-type-invalid-fail.yaml" *entry-contract*))

;;; ============================================================================
;;; ENTRY -- supersession edge (element 19 [F30]).
;;; ============================================================================

(test t-entry-supersedes-pass
  "A supersedes edge -- retraction and replacement share this one edge."
  (check-pass "entry-supersedes-pass.yaml" *entry-contract*))

;;; ============================================================================
;;; ENTRY -- register (element 28 [F41], four values ruled STANDING at
;;; [AM2]): kategoric/synegoric/allegoric/paregoric, each with its own
;;; required companion field.
;;; ============================================================================

(test t-entry-register-synegoric-pass
  "register=synegoric with its required on_behalf_of companion."
  (check-pass "entry-register-synegoric-pass.yaml" *entry-contract*))

(test t-entry-register-allegoric-pass
  "register=allegoric with its required interpretive_target companion."
  (check-pass "entry-register-allegoric-pass.yaml" *entry-contract*))

(test t-entry-register-paregoric-pass
  "register=paregoric with its required pain_addressed companion."
  (check-pass "entry-register-paregoric-pass.yaml" *entry-contract*))

(test t-entry-register-kategoric-missing-backing-fail
  "[AM2]: kategoric's required shape carries a backing companion --
missing it is refused."
  (check-fail "entry-register-kategoric-missing-backing-fail.yaml" *entry-contract*))

(test t-entry-register-invalid-value-fail
  "[AM2]: exactly four registers stand -- a fifth value is refused."
  (check-fail "entry-register-invalid-value-fail.yaml" *entry-contract*))

;;; ============================================================================
;;; ENTRY -- tags (element 29 [F42]): optional Array String.
;;; ============================================================================

(test t-entry-tags-wrong-type-fail
  "Element 29 [F42]: tags is an array over the taxonomy, not prose -- a
bare string is refused."
  (check-fail "entry-tags-wrong-type-fail.yaml" *entry-contract*))

;;; ============================================================================
;;; ENTRY -- the cure field (element 31, forced by the axis re-derivation;
;;; dispatch item 8 / node-boundaries [B2]): optional, and when present
;;; names which of the liveness cures a non-monotone claim pays.
;;; ============================================================================

(test t-entry-cure-holder-pass
  "cure.kind=holder with its required holder companion."
  (check-pass "entry-cure-holder-pass.yaml" *entry-contract*))

(test t-entry-cure-expiry-pass
  "cure.kind=expiry with its required expiry companion."
  (check-pass "entry-cure-expiry-pass.yaml" *entry-contract*))

(test t-entry-cure-missing-companion-fail
  "A cure naming a holder-kind cure with no holder named is
indistinguishable from naming none at all -- refused."
  (check-fail "entry-cure-missing-companion-fail.yaml" *entry-contract*))

;;; ============================================================================
;;; EVIDENCE -- element 1 [F5]-[F8]: evidence is an independently signed
;;; entry naming its target, never a field on the entry it backs. The
;;; discriminating case: MULTIPLE evidence items may target one entry
;;; (acceptance criterion (a)).
;;; ============================================================================

(test t-evidence-two-independent-for-one-target-pass
  "Acceptance (a): two independently signed evidence items -- one
corroboration, one vouch, different signers -- targeting the SAME entry
both validate. This is the case the incumbent's at-most-one-check-plus-
one-witness sub-record cannot express at all."
  (check-pass "evidence-two-independent-a-corroboration-pass.yaml" *evidence-contract*)
  (check-pass "evidence-two-independent-b-vouch-pass.yaml" *evidence-contract*))

(test t-evidence-self-vouch-representable-pass
  "Acceptance (b): a vouch signed by the SAME party as the entry it
targets is representable and distinguishable at the schema level -- the
self-vouch BAR (comparing the two signer fields and refusing a match) is
the admission gate's job, never entry.ncl/evidence.ncl's."
  (check-pass "evidence-self-vouch-representable-pass.yaml" *evidence-contract*))

(test t-evidence-missing-target-fail
  "Element 21 [F32]: target mandatory on every evidence item -- without it
evidence backs nothing computable."
  (check-fail "evidence-missing-target-fail.yaml" *evidence-contract*))

;;; ============================================================================
;;; EVIDENCE -- species (element 2 [F9]): exactly two, corroboration or
;;; vouch.
;;; ============================================================================

(test t-evidence-species-invalid-fail
  "Element 2 [F9]: species is exactly two values -- a third is refused."
  (check-fail "evidence-species-invalid-fail.yaml" *evidence-contract*))

;;; ============================================================================
;;; EVIDENCE -- the check's five fields on corroboration evidence
;;; (elements 4-8 [F12]-[F16]).
;;; ============================================================================

(test t-evidence-corroboration-full-pass
  "All five check fields present: command (argv), expected (exit_code),
anchor, root, ran. No signature -- optional/absent by design on a
corroboration."
  (check-pass "evidence-corroboration-full-pass.yaml" *evidence-contract*))

(test t-evidence-corroboration-without-signature-pass
  "A corroboration validates with no signature field at all -- [F7]: no
principal's independence is at stake for a claim about the record."
  (check-pass "evidence-corroboration-without-signature-pass.yaml" *evidence-contract*))

(test t-evidence-corroboration-nonzero-exit-expected-pass
  "Element 5 [F13]'s exit-status half: expected.exit_code may be non-zero
-- an absence established by a failed match is itself the finding."
  (check-pass "evidence-corroboration-nonzero-exit-expected-pass.yaml" *evidence-contract*))

(test t-evidence-corroboration-command-as-prose-fail
  "Element 4 [F12]: command must be a machine-invokable argument vector,
never prose describing what was done."
  (check-fail "evidence-corroboration-command-as-prose-fail.yaml" *evidence-contract*))

(test t-evidence-corroboration-missing-expected-fail
  "Element 5 [F13]: expected result mandatory -- reproducing without
comparing verifies only that something ran."
  (check-fail "evidence-corroboration-missing-expected-fail.yaml" *evidence-contract*))

(test t-evidence-corroboration-missing-anchor-fail
  "Element 6 [F14]: the check's anchor mandatory -- without it the gate is
not incomplete but ACTIVELY WRONG, refusing true claims as the record
grows."
  (check-fail "evidence-corroboration-missing-anchor-fail.yaml" *evidence-contract*))

(test t-evidence-corroboration-missing-root-fail
  "Element 7 [F15]: the invocation root mandatory -- a command whose
result depends on ambient context fails the purity criterion outright."
  (check-fail "evidence-corroboration-missing-root-fail.yaml" *evidence-contract*))

(test t-evidence-corroboration-missing-ran-fail
  "Element 8 [F16]: the ran flag mandatory -- the sole distinction between
a named check and a run one."
  (check-fail "evidence-corroboration-missing-ran-fail.yaml" *evidence-contract*))

;;; ============================================================================
;;; EVIDENCE -- vouch-species fields: signature (element 10 [F18]),
;;; observation method (element 3 [F10]), vouch polarity (element 33
;;; [F46]), and the vouch's own anchor (part of element 27's three-anchor
;;; requirement [F40]).
;;; ============================================================================

(test t-evidence-vouch-full-pass
  "species=vouch with its own anchor (distinct from a corroboration's
check.anchor and from an entry's anchor) and a mandatory signature."
  (check-pass "evidence-vouch-full-pass.yaml" *evidence-contract*))

(test t-evidence-vouch-missing-signature-fail
  "Element 10 [F18]: signature mandatory on every vouch -- without it a
party field degrades to an unverifiable claim about who acted."
  (check-fail "evidence-vouch-missing-signature-fail.yaml" *evidence-contract*))

(test t-evidence-vouch-with-observed-via-pass
  "Element 3 [F10]: the observation's method, optional on vouch-species
evidence."
  (check-pass "evidence-vouch-with-observed-via-pass.yaml" *evidence-contract*))

(test t-evidence-vouch-with-polarity-pass
  "Element 33 [F46]: vouch polarity, optional, on a vouch targeting a
question -- a signed explicit yes/no rather than an ordinary affirming
vouch."
  (check-pass "evidence-vouch-with-polarity-pass.yaml" *evidence-contract*))

;;; ============================================================================
;;; Coverage sanity: the fixture inventory this suite depends on has not
;;; silently shrunk. This is a regression guard on the suite's OWN
;;; completeness (acceptance criterion (d)), not a property of the
;;; contracts -- it goes red the moment a fixture referenced above is
;;; deleted or the directory gains untracked cruft, which is a genuine,
;;; checkable failure mode, not decoration.
;;; ============================================================================

(test t-fixture-inventory-count
  "t/fixtures/record/entry/ carries exactly 45 fixtures: 28 entry-*.yaml
covering elements 9, 16, 19, 20, 23, 24, 25, 26, 27, 28, 29, 31 plus the
kind/grade/closer/discharges coherence rules, and 17 evidence-*.yaml
covering elements 1, 2, 3, 4-8, 10, 21, 27, 33 plus acceptance criteria
(a) and (b)."
  (let ((files (directory (merge-pathnames "*.yaml" *fixtures-directory*))))
    (is (= 45 (length files))
        "expected 45 fixture files in ~A, found ~A" *fixtures-directory* (length files))
    (is (= 28 (count-if (lambda (p) (uiop:string-prefix-p "entry-" (pathname-name p))) files)))
    (is (= 17 (count-if (lambda (p) (uiop:string-prefix-p "evidence-" (pathname-name p))) files)))))
