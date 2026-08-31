# The record ENTRY contract for node N1 of campaign 9 (the record schema).
#
# Validates ONE entry document -- shape plus the structural coherence rules
# a single entry can decide on its own. Cross-entry properties (global
# acyclicity, discharge-target-typing against another document, id
# uniqueness, the register checksum, tag-taxonomy membership) are explicitly
# out of this node's scope -- see t/record-schema-tests.lisp's header for the
# full accounting -- and belong to the admission gate (N3) or the query
# engine (N7), never to this file.
#
# Usage: nickel export <entry>.yaml --apply-contract contracts/record/entry.ncl
#
# Governing deposits (read before changing a field name or a closed set):
#   .ledger/deposits/format-derivation/architect/2026-08-31-format-elements.md
#   .ledger/deposits/format-derivation/architect/2026-08-31-axis-rederivation.md
#   .ledger/log/2026-08-31-admission-policy.md
#   .ledger/log/2026-08-31-the-observation-regrade.md
#   .ledger/log/2026-08-31-critical-path-clear.md [AM1]-[AM3]
#
# Idiom, shared with contracts/record/evidence.ncl: every fixture in this
# node is authored YAML, so a closed-set field always arrives as a plain
# string, never a Nickel enum tag -- a bare `[| 'a, 'b |]` contract rejects
# every string YAML can produce, so closed sets here are custom string-
# membership contracts instead. `asContract` lifts a bare boolean predicate
# into a contract that carries the predicate's own name in its failure
# message, so a refusal always names the rule it broke rather than
# surfacing a generic type error. Bindings chain through nested `let ... in`
# rather than a single comma-separated `let` block: nickel 1.14's `let`
# bindings are NOT mutually recursive within one block (confirmed by spike:
# a later binding referencing an earlier one in the same block reports the
# earlier name unbound), so each definition below opens its own `let`.
let NonEmptyString = std.contract.custom (fun _label v =>
    if std.is_string v && std.string.length v > 0
    then 'Ok v
    else 'Error { message = "NonEmptyString: expected a non-empty string" }
  ) in

# A git commit anchoring an entry, a check, or a vouch to a record state --
# element 27 [F40]: three anchors, never collapsed into one field, but all
# three share this one shape.
let CommitRef = std.contract.custom (fun _label v =>
    if std.is_string v && std.string.is_match "^[0-9a-f]{7,40}$" v
    then 'Ok v
    else 'Error { message = "CommitRef: expected a 7-40 char lowercase hex commit hash" }
  ) in

let asContract = fun name pred =>
    std.contract.custom (fun _label value =>
      if pred value then 'Ok value else 'Error { message = "%{name} violated" }
    ) in

let ClosedSet = fun name values => std.contract.custom (fun _label v =>
    if std.is_string v && std.array.any (fun x => x == v) values
    then 'Ok v
    else 'Error { message = "%{name}: \"%{v}\" is not an admitted value" }
  ) in

# Element 24 [F37].
let KindValue = ClosedSet "EntryKind" ["claim", "question", "directive"] in

# Every grade token this format admits, across all three kinds -- one
# closed set (F37: "kind is multiplexed with the asserted grade ... the
# decoding is total"). The kind/grade PAIRING is a separate rule
# (KindGradeCoherent below), so an invalid token and a valid-but-mismatched
# pairing are two distinct, separately diagnosed refusals.
let GradeValue = ClosedSet "EntryGrade"
    ["proved", "cited", "synthesis", "dispatchable", "routed", "frontier", "residual", "directive"] in

# Element 28 [F41] / [AM2]: exactly four registers stand.
let RegisterKind = ClosedSet "RegisterKind" ["kategoric", "synegoric", "allegoric", "paregoric"] in

# Element 31, forced by the axis re-derivation [A11]/[A12]: a liveness
# holder or an accepted expiry.
let CureKind = ClosedSet "CureKind" ["holder", "expiry"] in

# Element 20 [F31]: corpus or external, and nothing else.
let RefType = ClosedSet "RefType" ["corpus", "external"] in

# -- Element 20 [F31]: every edge target carries a reference type.
let Edge = {
    target | NonEmptyString,
    ref_type | RefType,
    role | NonEmptyString | optional,
  } in

# -- Element 28 [F41] / [AM2]: the register. Four values, each imposing a
# required companion field -- a backing edge, the party spoken for, the
# interpretive target, the pain addressed. All four companions are
# declared here (each optional at the shape level, so the closed record
# accepts whichever the entry's own kind supplies); RegisterCompanionPresent
# is what makes exactly the right one mandatory per kind.
let RegisterShape = {
    kind | RegisterKind,
    backing | NonEmptyString | optional,
    on_behalf_of | NonEmptyString | optional,
    interpretive_target | NonEmptyString | optional,
    pain_addressed | NonEmptyString | optional,
  } in
let RegisterCompanionPresent = fun r =>
    if r.kind == "kategoric" then std.record.has_field "backing" r
    else if r.kind == "synegoric" then std.record.has_field "on_behalf_of" r
    else if r.kind == "allegoric" then std.record.has_field "interpretive_target" r
    else std.record.has_field "pain_addressed" r in
let Register = std.contract.all_of [RegisterShape, asContract "RegisterCompanionPresent" RegisterCompanionPresent] in

# -- The cure field: naming a holder-kind cure with no holder named is
# indistinguishable from naming none at all, so the named cure requires
# its companion.
let CureShape = {
    kind | CureKind,
    holder | NonEmptyString | optional,
    expiry | NonEmptyString | optional,
  } in
let CureCompanionPresent = fun c =>
    if c.kind == "holder" then std.record.has_field "holder" c
    else std.record.has_field "expiry" c in
let Cure = std.contract.all_of [CureShape, asContract "CureCompanionPresent" CureCompanionPresent] in

# -- Element 26 [F39]: a typed designation of kind and optional name.
# `kind`'s own admitted value set is not ruled by any element this node
# covers -- only its presence/absence coherence with the entry's own kind
# is -- so it stays a NonEmptyString rather than a closed set invented for
# this node (see this node's return for the judgment call).
let Closer = {
    kind | NonEmptyString,
    name | NonEmptyString | optional,
  } in

let EntryShape = {
    id | NonEmptyString,
    signer | NonEmptyString,
    anchor | CommitRef,
    kind | KindValue,
    grade | GradeValue,
    register | Register,
    tags | Array NonEmptyString | optional,
    cure | Cure | optional,
    closer | Closer | optional,
    derives_from | Array Edge | optional,
    discharges | Array Edge | optional,
    supersedes | Array Edge | optional,
  } in

# -- Elements 24+25 [F37]: kind and grade decode as ONE coherent pair,
# never two independently-valid fields that happen to disagree.
let KindGradeCoherent = fun e =>
    if e.kind == "claim" then
      std.array.any (fun g => g == e.grade) ["proved", "cited", "synthesis"]
    else if e.kind == "question" then
      std.array.any (fun g => g == e.grade) ["dispatchable", "routed", "frontier", "residual"]
    else
      e.grade == "directive" in

# -- Element 26 [F39]: closer mandatory iff kind=question, forbidden
# otherwise.
let CloserCoherent = fun e =>
    if e.kind == "question" then std.record.has_field "closer" e
    else !(std.record.has_field "closer" e) in

# -- Top-level ruling item 5 (a directive closes by authority and may not
# bear a closure edge) and the recording grammar (a question is
# discharged, it never discharges): both collapse into one rule, since
# only a claim ever carries `discharges`.
let DischargesOnlyOnClaim = fun e =>
    !(std.record.has_field "discharges" e) || e.kind == "claim" in

# -- Element 16 [F26]: the derivation edge, mandatory on every synthesis
# claim -- "the structural shape of a hallucination" when absent.
let DerivesFromMandatoryOnSynthesis = fun e =>
    e.grade != "synthesis"
    || (std.record.has_field "derives_from" e && std.array.length e.derives_from > 0) in

let lifted = [
    asContract "KindGradeCoherent" KindGradeCoherent,
    asContract "CloserCoherent" CloserCoherent,
    asContract "DischargesOnlyOnClaim" DischargesOnlyOnClaim,
    asContract "DerivesFromMandatoryOnSynthesis" DerivesFromMandatoryOnSynthesis,
  ] in
std.contract.all_of ([EntryShape] @ lifted)
