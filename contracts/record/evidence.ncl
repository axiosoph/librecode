# The record EVIDENCE contract for node N1 of campaign 9 (the record
# schema).
#
# Element 1 [F5]-[F8]: evidence is an INDEPENDENTLY SIGNED ENTRY naming its
# target, never a field on the entry it backs -- so this file validates a
# free-standing evidence document, structurally unrelated to entry.ncl
# beyond sharing its target's id space (a cross-entry property this node
# does not check -- see t/record-schema-tests.lisp's header). Multiple
# evidence items may target one entry; that is the ordinary case, not an
# exception.
#
# Usage: nickel export <evidence>.yaml --apply-contract contracts/record/evidence.ncl
#
# Governing deposits: see contracts/record/entry.ncl's header -- the same
# set governs both files. Idiom (closed-set string contracts over plain
# YAML strings, the `asContract` named-predicate lift, chained `let ... in`
# bindings rather than one comma-separated block -- nickel 1.14's `let` is
# not mutually recursive within a single block) is also shared and
# documented there once rather than twice.
let NonEmptyString = std.contract.custom (fun _label v =>
    if std.is_string v && std.string.length v > 0
    then 'Ok v
    else 'Error { message = "NonEmptyString: expected a non-empty string" }
  ) in

# The check anchor, the vouch anchor, and (in entry.ncl) the entry anchor
# are three distinct fields sharing this one shape -- element 27 [F40].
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

# Element 2 [F9]: exactly two species. An observation is testimony, hence
# a vouch, never a third species -- an artifact's own declaration never
# closes it.
let SpeciesValue = ClosedSet "EvidenceSpecies" ["corroboration", "vouch"] in

# -- Element 4 [F12]: machine-invokable, an argument vector the harness
# can execute, never prose describing what was done.
let CommandArgv = std.contract.custom (fun _label v =>
    if std.is_array v && std.array.all (fun x => std.is_string x) v
    then 'Ok v
    else 'Error { message = "CommandArgv: command must be a machine-invokable argument vector (Array String), not prose" }
  ) in

# -- Element 5 [F13]: the expected result, covering EXIT STATUS -- an
# absence established by a non-zero exit is itself a legitimate finding,
# so exit_code is not constrained to zero.
let ExpectedResult = {
    exit_code | Number,
  } in

# -- The check, elements 4-8 [F12]-[F16]: command, expected result,
# anchor, invocation root, and the ran flag -- all five mandatory on
# corroboration evidence.
let Check = {
    command | CommandArgv,
    expected | ExpectedResult,
    anchor | CommitRef,
    root | NonEmptyString,
    ran | Bool,
  } in

let EvidenceShape = {
    id | NonEmptyString,
    signer | NonEmptyString,
    target | NonEmptyString,
    species | SpeciesValue,

    # Corroboration-only.
    check | Check | optional,

    # Vouch-only: the vouch's own anchor (distinct from a corroboration's
    # check.anchor and from the backed entry's own anchor), the mandatory
    # signature, the optional observation method, and optional polarity
    # (element 33 [F46], on a vouch targeting a question).
    anchor | CommitRef | optional,
    signature | NonEmptyString | optional,
    observed_via | Array NonEmptyString | optional,
    polarity | Bool | optional,
  } in

# -- Elements 2, 4-8 [F9], [F12]-[F16]: a corroboration carries its check
# AND refuses every vouch-only field (anchor, signature, observed_via,
# polarity) -- bidirectional, the model being entry.ncl's own
# CloserCoherent. One-directional was the defect: a vouch's fields leaking
# onto a corroboration (or vice versa) previously validated silently.
let CorroborationCoherent = fun ev =>
    if ev.species == "corroboration" then
      std.record.has_field "check" ev
      && !(std.record.has_field "anchor" ev)
      && !(std.record.has_field "signature" ev)
      && !(std.record.has_field "observed_via" ev)
      && !(std.record.has_field "polarity" ev)
    else true in

# -- Element 10 [F18] and element 27 [F40]: a vouch carries its own anchor
# and a mandatory signature, AND refuses `check` -- a vouch is testimony,
# never a re-runnable command; the two species are mutually exclusive on
# which fields they admit.
let VouchCoherent = fun ev =>
    if ev.species == "vouch" then
      std.record.has_field "anchor" ev
      && std.record.has_field "signature" ev
      && !(std.record.has_field "check" ev)
    else true in

let lifted = [
    asContract "CorroborationCoherent" CorroborationCoherent,
    asContract "VouchCoherent" VouchCoherent,
  ] in
std.contract.all_of ([EvidenceShape] @ lifted)
