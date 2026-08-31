;;; -*- Mode: Lisp; Syntax: Common-Lisp; indent-tabs-mode: nil; coding: utf-8; Show-Trailing-Whitespace: t -*-
;;;
;;; record-parties-tests.lisp -- Red-first acceptance suite for node N2 of
;;; campaign 9: the record schema's party, policy, and event types.
;;;
;;; Governing deposits, read before authoring a single fixture:
;;;   .ledger/deposits/format-derivation/architect/2026-08-31-format-elements.md
;;;     [F19] party declaration, [F21] lineage declaration, [F22]
;;;     correlation-class policy, [F23] delegation, [F45] typed protocol
;;;     event, [F20] no compelled field
;;;   .ledger/deposits/format-derivation/architect/2026-08-31-node-boundaries.md [B7]
;;;   .ledger/log/2026-08-31-admission-policy.md [AD1]-[AD4] (the four
;;;     reserved seats, the pen, delegation)
;;;   .ledger/log/2026-08-30-two-ledgers.md [Y7] (lineage as signed policy,
;;;     fixed per evaluation)
;;;   .ledger/log/2026-08-31-the-triage-rule.md [AG1]-[AG3] (harness-assigned
;;;     authorship, the five determinate refusal classes, refusal as event)
;;;   .ledger/log/2026-08-31-critical-path-clear.md (party-index is a
;;;     derived view, out of scope for N2 -- no fixture here)
;;;
;;; RED-FIRST: contracts/record/party.ncl, contracts/record/policy.ncl, and
;;; contracts/record/event.ncl do not exist yet -- authoring them is the
;;; implementer's half of this node, never this file's. Every test below is
;;; therefore expected to fail against current HEAD for exactly one
;;; mechanical reason: `nickel export --apply-contract` cannot open a
;;; contract file that does not exist ("error: when opening contract file
;;; ... No such file or directory"). GENUINE-CONTRACT-REFUSAL-P below
;;; distinguishes that unimplemented-capability signal from an actual
;;; contract refusal, so a FAIL fixture never launders into a false green
;;; merely because there is nothing yet to apply -- the same discriminator
;;; t/record-schema-tests.lisp (node N1) already uses, re-derived locally
;;; per that file's own stated reason for not importing it.
;;;
;;; This file declares no dependency on librecode-runner/-meta/-model, for
;;; the same reason record-schema-tests.lisp does not: it drives the
;;; `nickel` CLI directly against three standalone contracts. It is
;;; registered in librecode-test.asd (the "t" module's components and the
;;; test-op's result list) per this node's own standing directive that
;;; registration is the test-worker's surface and is not optional.
;;;
;;; SCHEMA DESIGN NOTE: party.ncl, policy.ncl, and event.ncl do not exist,
;;; so this suite PINS their field names -- derived field-by-field from the
;;; dispatch's seven ruling items and the format elements they paraphrase,
;;; never invented for convenience. Where a name is genuinely undetermined
;;; by any ruling, that is stated as a judgment call below and in this
;;; node's return; the implementer may rename with a corresponding fixture
;;; update, but the STRUCTURAL property under test is what is ruled.
;;;
;;; Concrete shape pinned by these fixtures:
;;;
;;;   party.ncl validates a FREESTANDING document -- structurally unrelated
;;;   to entry.ncl beyond sharing the signer/anchor primitives (the model is
;;;   evidence.ncl's own relationship to entry.ncl, stated in its header).
;;;   Every document carries id, signer, anchor, and a `class` discriminator
;;;   closed to {party, lineage, delegation}, each BIDIRECTIONALLY coherent
;;;   (requires its own fields, refuses the other two classes' fields -- the
;;;   model is evidence.ncl's own CorroborationCoherent/VouchCoherent, which
;;;   N1 had to REWORK from one-directional to bidirectional after its first
;;;   gate; this suite starts bidirectional and does not repeat that defect):
;;;     party:      name, key, pen (Array String, the entry classes this
;;;                 party may write), override_key (optional, a key
;;;                 DISTINCT from `key` -- dispatch item 7, never a boolean
;;;                 field per [F20]'s "must not be duplicated as a boolean").
;;;     lineage:    parties (Array String, exactly two), independent (Bool)
;;;                 -- [F21]/[Y7]: testimony, never configuration; the
;;;                 signer thereby enters the standing set of every closure
;;;                 leaning on the declaration.
;;;     delegation: delegate, scope (Array String), via (optional String,
;;;                 the antecedent link's id in a delegation chain --
;;;                 acceptance (c)).
;;;   Plus one standalone shape sharing the same id/signer/anchor triple but
;;;   no `class` field: the reserved-seat registry (dispatch item 6, N2's
;;;   own authoring obligation, not a numbered format element) -- `seats`,
;;;   an array of {name (closed to the four ruled seats: seeds, admission,
;;;   comprehension, independence), holder (optional String -- present and
;;;   FIXED for the three named-holder seats, absent for independence,
;;;   which is held dynamically by whichever party signs a given lineage
;;;   declaration)}.
;;;
;;;   policy.ncl validates the correlation-class policy (element 13 [F22]),
;;;   a DISTINCT freestanding document from party.ncl's lineage class --
;;;   their admission paths differ (testimony vs. a seed closing by the
;;;   entolor's vouch), which is why merging them is refused rather than
;;;   collapsing them into one class with two shapes. id, signer, anchor,
;;;   evaluation_anchor (the record state the classes are FIXED for --
;;;   [Y7]: "a class learned live from the record lets a closed artifact
;;;   un-close as the record grows"), classes (a non-empty Array of {name,
;;;   members: Array String}).
;;;
;;;   event.ncl validates the typed protocol event (element 32 [F45]): id,
;;;   anchor, subject -- deliberately NO signer, since authorship of an
;;;   event is harness-assigned ([AG2]) rather than testimony a document
;;;   asserts about itself -- and kind, closed HERE to exactly the two
;;;   kinds dispatch item 5 rules mandatory for this node: {refusal,
;;;   dispatch}. [F45] names five further kinds the general element
;;;   subsumes (seed revision, refresh, exchange, mode transition,
;;;   disposition); none is in this node's scope or this closed set, and a
;;;   third kind is refused rather than silently tolerated. Each kind's
;;;   payload is BIDIRECTIONALLY coherent, the same model as party.ncl's
;;;   class coherence above:
;;;     refusal:  class (closed to the five determinate classes named at
;;;               [AG2]: unsigned_or_unattributed, signer_equals_author,
;;;               out_of_pen, reserved_seat_overreach, cycle), candidate,
;;;               reason.
;;;     dispatch: procedure_hash, parameters (Array String) -- the fields
;;;               N5's dispatch-contract gate (node-boundaries [B10]) will
;;;               check for a bound hash and verbatim operative parameters;
;;;               N2 only pins the shape those checks run against.
;;;
;;; OUT OF N2'S SCOPE, deliberately untested here (see this node's return
;;; for the full accounting):
;;;   - Cross-document admission properties: the self-vouch bar (comparing
;;;     an entry's signer against a vouch's signer), out-of-pen refusal
;;;     (comparing a party's declared pen against the class of the entry it
;;;     wrote), reserved-seat overreach (comparing a seat claim against the
;;;     registry), and delegation-chain resolution (walking `via` edges to
;;;     confirm every link is admissible) -- every one of these requires
;;;     looking beyond a single document, which a per-file Nickel contract
;;;     cannot do; they belong to the admission gate (N3), never to
;;;     party.ncl/policy.ncl/event.ncl in isolation. This suite DOES verify
;;;     that a two-link delegation chain's `via` field names its
;;;     antecedent's `id` verbatim (acceptance (c)'s "every link is named"),
;;;     since that is a property of the chain's own authored content, not a
;;;     graph resolution.
;;;   - The lineage declaration's second form: [F21] states two alternative
;;;     shapes joined by "or" -- asserting two parties independent (tested
;;;     here), OR declaring one party's own model family and lineage. Only
;;;     the pairwise-independence form is fixture-covered; the single-party
;;;     model-family form is a genuine gap, named rather than guessed at,
;;;     since node-boundaries [B7]'s own acceptance criteria for N2 name
;;;     only the pairwise form the correlation partition consumes.
;;;   - Cryptographic signature verification and override-key
;;;     verification-in-use (whether a given vouch was actually signed with
;;;     the override key) -- both are check-runner/admission-gate
;;;     territory (N4/N3); this suite pins only that the override key is a
;;;     second, distinct, named credential at the schema level.
;;;   - The party-index -- ruled a derived view instantiating nothing
;;;     ([AM1]); no element and no fixture here, matching N1's own
;;;     precedent.
;;;   - Reserved-seat registry CONTENT correctness beyond the three
;;;     fixed-holder seats' literal names (human/nrd, agent/mnemon) -- this
;;;     suite pins the shape and one wrong-holder near-miss for SEEDS; it
;;;     does not exhaustively fixture every possible wrong holder for every
;;;     seat, which would be combinatorial rather than structural.
;;;

(defpackage #:librecode-test.record-parties
  (:use #:cl #:fiveam)
  (:export #:record-parties-suite))
(in-package #:librecode-test.record-parties)

(def-suite record-parties-suite
  :description "Red-first acceptance suite for the record schema (node N2): party, policy, and event contracts.")
(in-suite record-parties-suite)

;;; ============================================================================
;;; Path plumbing -- relative to the SYSTEM's own source directory, never to
;;; the current working directory or to *compile-file-truename*/
;;; *load-truename*, which resolve into ASDF's fasl cache once this suite is
;;; loaded through asdf:test-op rather than by direct load. This is the
;;; defect N1's own suite recorded against itself when it was verified red
;;; by direct load rather than through `just test`: a load-truename path
;;; resolves correctly under direct load and wrongly once run through the
;;; test system, so every test would IO-error rather than fail with
;;; diagnostics -- asdf:system-source-directory is stable across both.
;;; ============================================================================

(defparameter *repo-root*
  (asdf:system-source-directory :librecode-test))

(defparameter *this-directory*
  (merge-pathnames (make-pathname :directory '(:relative "t")) *repo-root*))

(defparameter *party-fixtures-directory*
  (merge-pathnames (make-pathname :directory '(:relative "fixtures" "record" "party")) *this-directory*))

(defparameter *event-fixtures-directory*
  (merge-pathnames (make-pathname :directory '(:relative "fixtures" "record" "event")) *this-directory*))

(defparameter *party-contract*
  (merge-pathnames "contracts/record/party.ncl" *repo-root*))

(defparameter *policy-contract*
  (merge-pathnames "contracts/record/policy.ncl" *repo-root*))

(defparameter *event-contract*
  (merge-pathnames "contracts/record/event.ncl" *repo-root*))

;;; ============================================================================
;;; The nickel-invocation helper and the pass/fail/refusal-reason
;;; discriminator -- re-derived locally rather than imported from
;;; t/record-schema-tests.lisp (that file is out of this node's declared
;;; surface) or from src/meta/gate.lisp (wired to campaign-DAG error
;;; conditions this suite has no business signaling). Same idea as N1's own
;;; version: a small local substring-matching discriminator.
;;; ============================================================================

(defun nickel-export (fixtures-directory fixture-filename contract-path)
  "Run `nickel export <fixture> --apply-contract <contract>` with
*repo-root* as the invocation root (element 7's own requirement, applied
reflexively to how this suite itself invokes the tool), returning (values
exit-code stdout stderr)."
  (let ((fixture-path (merge-pathnames fixture-filename fixtures-directory)))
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
unreadable, or itself malformed Nickel source."
  (and (/= 0 exit-code)
       (not (contract-file-missing-p stderr))))

(defun check-pass (fixtures-directory fixture-filename contract-path)
  "Assert the fixture validates cleanly (exit 0) against CONTRACT-PATH."
  (multiple-value-bind (exit-code stdout stderr)
      (nickel-export fixtures-directory fixture-filename contract-path)
    (declare (ignore stdout))
    (is (= 0 exit-code)
        "~A: expected nickel export to exit 0, got ~A~%stderr:~%~A"
        fixture-filename exit-code stderr)))

(defun check-fail (fixtures-directory fixture-filename contract-path expected-rule)
  "Assert the fixture is GENUINELY refused by CONTRACT-PATH for the
EXPECTED-RULE specifically -- non-zero exit, not merely a
missing-contract-file error masquerading as a refusal, AND the
diagnostic actually names the rule that was supposed to fire.
A bare non-zero exit is not the property under test: a fixture typo'd so
badly it never reaches the rule this test names would still 'pass' this
check under a status-only assertion, and this project's own record
carries two prior instances of exactly that conflation (a probe read by
status that was actually malformed; a contract whose refusal reason was
the only thing distinguishing a regression from a wrong-shaped input).
EXPECTED-RULE is matched as a verbatim substring of nickel's own stderr
-- the contract's `asContract` name plus \" violated\", nickel's own
\"extra field(s) ...\" / \"missing definition for ...\" text, or a
ClosedSet's \"<Name>: \\\"<value>\\\" is not an admitted value\" --
whichever diagnostic the fixture's own comment says should fire."
  (multiple-value-bind (exit-code stdout stderr)
      (nickel-export fixtures-directory fixture-filename contract-path)
    (declare (ignore stdout))
    (is (genuine-contract-refusal-p exit-code stderr)
        "~A: expected a genuine contract refusal (non-zero exit, not a missing-contract-file error), got exit ~A~%stderr:~%~A"
        fixture-filename exit-code stderr)
    (is (search expected-rule stderr)
        "~A: expected the diagnostic to name rule ~S, got exit ~A~%stderr:~%~A"
        fixture-filename expected-rule exit-code stderr)))

(defun party-pass (filename) (check-pass *party-fixtures-directory* filename *party-contract*))
(defun party-fail (filename expected-rule) (check-fail *party-fixtures-directory* filename *party-contract* expected-rule))
(defun policy-pass (filename) (check-pass *party-fixtures-directory* filename *policy-contract*))
(defun policy-fail (filename expected-rule) (check-fail *party-fixtures-directory* filename *policy-contract* expected-rule))
(defun event-pass (filename) (check-pass *event-fixtures-directory* filename *event-contract*))
(defun event-fail (filename expected-rule) (check-fail *event-fixtures-directory* filename *event-contract* expected-rule))

(defun fixture-contains-p (fixtures-directory filename substring)
  "True iff FILENAME's raw text contains SUBSTRING verbatim -- used to
verify a delegation chain's `via` field actually names its antecedent
link's own id, a property of the fixture's authored CONTENT that a
per-file contract's pass/fail verdict alone does not distinguish from an
unrelated string in the same field."
  (search substring
          (uiop:read-file-string (merge-pathnames filename fixtures-directory))))

;;; ============================================================================
;;; PARTY -- the party declaration (element 11 [F19]): name, key, pen.
;;; ============================================================================

(test t-party-declaration-basic-pass
  "A minimal party declaration: class=party, name, key, pen."
  (party-pass "party-declaration-basic-pass.yaml"))

(test t-party-declaration-missing-pen-fail
  "Element 11 [F19]: pen mandatory -- the admission gate's out-of-pen
refusal has nothing to test an entry's class against without it."
  (party-fail "party-declaration-missing-pen-fail.yaml" "PartyCoherent violated"))

;;; ============================================================================
;;; PARTY -- the override key (dispatch item 7): a key DISTINCT from the
;;; party's ordinary key, never a boolean discriminator ([F20]).
;;; ============================================================================

(test t-party-declaration-with-override-key-pass
  "A party declaration naming a second, distinct override_key."
  (party-pass "party-declaration-with-override-key-pass.yaml"))

(test t-party-declaration-override-key-not-distinct-fail
  "override_key equal to key is not a second credential -- refused."
  (party-fail "party-declaration-override-key-not-distinct-fail.yaml" "OverrideKeyDistinct violated"))

(test t-party-declaration-with-compelled-field-fail
  "[F20]: the free-versus-compelled discriminator must NOT be duplicated
as a boolean field -- an otherwise-valid party declaration carrying an
extra `compelled` field is refused as an unknown field."
  (party-fail "party-declaration-with-compelled-field-fail.yaml" "extra field `compelled`"))

;;; ============================================================================
;;; LINEAGE -- the lineage declaration (element 12 [F21], testimony per
;;; [Y7]): exactly two named parties, asserted independent.
;;; ============================================================================

(test t-lineage-declaration-pass
  "class=lineage naming exactly two parties and an independence
assertion."
  (party-pass "lineage-declaration-pass.yaml"))

(test t-lineage-declaration-missing-parties-fail
  "Element 12 [F21]: parties mandatory -- a lineage declaration naming no
parties asserts nothing about anyone's independence."
  (party-fail "lineage-declaration-missing-parties-fail.yaml" "LineageCoherent violated"))

(test t-lineage-declaration-wrong-party-count-fail
  "Element 12 [F21]: \"two named parties\" -- exactly two; a three-way
list is refused."
  (party-fail "lineage-declaration-wrong-party-count-fail.yaml" "LineagePartyCountExactlyTwo violated"))

(test t-lineage-declaration-duplicate-party-fail
  "The independence seat's own ruling names two DISTINCT parties -- a
lineage declaration naming the SAME party twice is one party counted
twice, not two correlated parties, and is undetectable downstream from
any count once admitted. This is the maximal case of the distinctness
omission, not an edge case: checked separately from
LineagePartyCountExactlyTwo, which a same-party pair also satisfies."
  (party-fail "lineage-declaration-duplicate-party-fail.yaml" "LineagePartiesDistinct violated"))

;;; ============================================================================
;;; DELEGATION -- the delegation entry (element 14 [F23]): delegate, scope,
;;; and a chain of two links with every link named (acceptance (c)).
;;; ============================================================================

(test t-delegation-single-link-pass
  "The root link of a two-link chain: delegate and scope, no `via`."
  (party-pass "delegation-single-link-pass.yaml"))

(test t-delegation-chain-link-two-pass
  "Acceptance (c): a delegation chain of two links validates with every
link named. The second link's own fixture validates against party.ncl,
AND its `via` field verifiably names the first link's id verbatim -- a
property of the chain's authored content, not merely two independently
valid documents."
  (party-pass "delegation-chain-link-two-pass.yaml")
  (is (fixture-contains-p *party-fixtures-directory*
                           "delegation-chain-link-two-pass.yaml"
                           "2026-08-31-record-parties:D1")
      "the second delegation link's `via` field must name the first link's id (2026-08-31-record-parties:D1) verbatim"))

(test t-delegation-missing-delegate-fail
  "Element 14 [F23]: delegate mandatory."
  (party-fail "delegation-missing-delegate-fail.yaml" "DelegationCoherent violated"))

(test t-delegation-missing-scope-fail
  "Element 14 [F23]: scope mandatory -- without it a delegation would
admit a vouch on the delegator's behalf for any class whatsoever."
  (party-fail "delegation-missing-scope-fail.yaml" "DelegationCoherent violated"))

;;; ============================================================================
;;; RESERVED-SEAT REGISTRY -- authored here (dispatch item 6): four seats
;;; by name, three with a FIXED holder.
;;; ============================================================================

(test t-seat-registry-pass
  "All four reserved seats: seeds and comprehension held by the entolor
(human/nrd), admission held by the mnemon alone (agent/mnemon),
independence held by none (dynamic, per lineage declaration)."
  (party-pass "seat-registry-pass.yaml"))

(test t-seat-registry-wrong-holder-fail
  "[AD2]: SEEDS closes only by the entolor's vouch -- naming any other
party as its holder is the reserved-seat-overreach shape N3 must later
refuse; this registry entry is refused at its own source."
  (party-fail "seat-registry-wrong-holder-fail.yaml" "SeatHolderFixed violated"))

(test t-seat-registry-unknown-seat-fail
  "Exactly four reserved seats are ruled by name ([AD2]) -- a fifth is not
an admitted value."
  (party-fail "seat-registry-unknown-seat-fail.yaml" "SeatName: \"oracle\" is not an admitted value"))

(test t-seat-registry-duplicate-seat-fail
  "[AD2]: four reserved seats by NAME -- a registry naming the same seat
twice is the same distinctness omission as the lineage declaration's
duplicate-party fixture, one class over: it would let one seat's claim
be read as two entries in the registry."
  (party-fail "seat-registry-duplicate-seat-fail.yaml" "SeatNamesDistinct violated"))

;;; ============================================================================
;;; CORRELATION-CLASS POLICY -- element 13 [F22]: a DISTINCT class from
;;; lineage, validated by policy.ncl rather than party.ncl.
;;; ============================================================================

(test t-correlation-class-policy-pass
  "evaluation_anchor plus a non-empty classes array."
  (policy-pass "correlation-class-policy-pass.yaml"))

(test t-correlation-class-policy-missing-evaluation-anchor-fail
  "Element 13 [F22] / [Y7]: evaluation_anchor mandatory -- without it the
classes are not fixed to any record state and a closure computed against
this policy could un-close as the record grows."
  (policy-fail "correlation-class-policy-missing-evaluation-anchor-fail.yaml" "missing definition for `evaluation_anchor`"))

(test t-correlation-class-policy-empty-classes-fail
  "A policy naming zero classes partitions nothing -- refused."
  (policy-fail "correlation-class-policy-empty-classes-fail.yaml" "ClassesNonEmpty violated"))

(test t-correlation-class-policy-zero-member-class-fail
  "The identical reasoning ClassesNonEmpty applies to the whole policy,
one level down: a named class carrying zero members partitions nothing
either, and policy.ncl must refuse it on the same ground rather than
admitting it because the top-level `classes` array is itself non-empty."
  (policy-fail "correlation-class-policy-zero-member-class-fail.yaml" "AllClassesMembersNonEmpty violated"))

;;; ============================================================================
;;; LINEAGE vs. CORRELATION-CLASS POLICY -- acceptance (a): "separately
;;; representable and a fixture merging them fails." [F22]: "may NOT be
;;; merged with element 12" since their admission paths differ.
;;; ============================================================================

(test t-lineage-policy-merge-fails-both-contracts
  "One fixture carrying both a lineage declaration's fields and a
correlation-class policy's fields is refused by BOTH contracts -- by
party.ncl for the policy-only fields it does not admit on a lineage
document, and by policy.ncl for the lineage-only fields it does not admit
on a policy document."
  (party-fail "lineage-policy-merge-fail.yaml" "extra fields `evaluation_anchor`, `classes`")
  (policy-fail "lineage-policy-merge-fail.yaml" "extra fields `class`, `parties`, `independent`"))

;;; ============================================================================
;;; EVENT -- the typed protocol event (element 32 [F45]): id, anchor,
;;; subject, kind closed here to {refusal, dispatch} (dispatch item 5).
;;; ============================================================================

(test t-event-refusal-full-pass
  "kind=refusal with its class/candidate/reason payload."
  (event-pass "event-refusal-full-pass.yaml"))

(test t-event-dispatch-full-pass
  "kind=dispatch with its procedure_hash/parameters payload."
  (event-pass "event-dispatch-full-pass.yaml"))

(test t-event-missing-subject-fail
  "Element 32 [F45]: subject mandatory on every typed protocol event."
  (event-fail "event-missing-subject-fail.yaml" "missing definition for `subject`"))

(test t-event-kind-invalid-fail
  "[F45] names five further kinds the general element subsumes, but
node-boundaries [B7] rules only refusal and dispatch into THIS node's
closed set -- a third kind is refused rather than silently tolerated."
  (event-fail "event-kind-invalid-fail.yaml" "EventKind: \"seed_revision\" is not an admitted value"))

;;; ============================================================================
;;; EVENT -- refusal payload (dispatch item 5, [AG2]'s five determinate
;;; classes).
;;; ============================================================================

(test t-event-refusal-missing-class-fail
  "class mandatory on a refusal event -- without it the record shows a
refusal but not which determinate class triggered it."
  (event-fail "event-refusal-missing-class-fail.yaml" "RefusalCoherent violated"))

(test t-event-refusal-class-invalid-fail
  "The five determinate refusal classes are closed ([AG2]) -- a sixth is
not an admitted value."
  (event-fail "event-refusal-class-invalid-fail.yaml" "RefusalClass: \"malformed_yaml\" is not an admitted value"))

;;; ============================================================================
;;; EVENT -- dispatch payload (node-boundaries [B10] acceptance (a)).
;;; ============================================================================

(test t-event-dispatch-missing-procedure-hash-fail
  "procedure_hash mandatory on a dispatch event -- N5's dispatch gate
refuses a dispatch omitting the bound procedure hash, so the shape must
carry the field for that gate to have anything to check."
  (event-fail "event-dispatch-missing-procedure-hash-fail.yaml" "DispatchCoherent violated"))

;;; ============================================================================
;;; EVENT -- kind/payload coherence is BIDIRECTIONAL (acceptance (b)),
;;; mirroring evidence.ncl's own species coherence and its N1 REWORK.
;;; ============================================================================

(test t-event-refusal-with-dispatch-fields-fail
  "A refusal event carrying dispatch-only fields (procedure_hash,
parameters) is refused even though its own refusal-only fields are all
present and valid."
  (event-fail "event-refusal-with-dispatch-fields-fail.yaml" "RefusalCoherent violated"))

(test t-event-dispatch-with-refusal-fields-fail
  "The other direction: a dispatch event carrying refusal-only fields
(class, candidate, reason) is refused."
  (event-fail "event-dispatch-with-refusal-fields-fail.yaml" "DispatchCoherent violated"))

;;; ============================================================================
;;; Coverage sanity: the fixture inventory this suite depends on has not
;;; silently shrunk -- the same regression guard t/record-schema-tests.lisp
;;; carries on its own directory (t-fixture-inventory-count), applied here
;;; to this node's two fixture directories.
;;; ============================================================================

(test t-fixture-inventory-count
  "t/fixtures/record/party/ carries exactly 22 fixtures (5 party-*, 4
lineage-*, 4 delegation-*, 4 seat-*, 4 correlation-class-policy-*, 1
lineage-policy-merge-fail -- the REWORK's three added distinctness/
non-emptiness fixtures included) and t/fixtures/record/event/ carries
exactly 9 event-*.yaml."
  (let ((party-files (directory (merge-pathnames "*.yaml" *party-fixtures-directory*)))
        (event-files (directory (merge-pathnames "*.yaml" *event-fixtures-directory*))))
    (is (= 22 (length party-files))
        "expected 22 fixture files in ~A, found ~A" *party-fixtures-directory* (length party-files))
    (is (= 9 (length event-files))
        "expected 9 fixture files in ~A, found ~A" *event-fixtures-directory* (length event-files))))
