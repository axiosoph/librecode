# The record TYPED PROTOCOL EVENT contract for node N2 of campaign 9
# (the record schema).
#
# Element 32 [F45]: one entry class with a typed kind, an anchor, a
# subject, and a CLOSED kind-to-payload mapping. [F45] names five further
# kinds the general element subsumes (seed revision, refresh, exchange,
# mode transition, disposition); node-boundaries [B7] rules only two into
# THIS node's closed set -- refusal (every admission refusal is recorded
# as an event rather than an exit code, [AG2]/[AG5]) and dispatch (N5's
# dispatch-contract gate checks its payload later). A third kind is
# refused here rather than silently tolerated, so a later node widening
# this set does so by a deliberate, reviewed change to this file rather
# than this contract already tolerating anything.
#
# Deliberately carries NO `signer` field, unlike party.ncl/policy.ncl and
# entry.ncl/evidence.ncl: authorship of an event is HARNESS-ASSIGNED
# ([AG2] -- "the active agent is the author, deterministically, not
# overridable") rather than testimony a document asserts about itself, so
# there is no signer claim for this shape to carry or to validate.
#
# Usage: nickel export <event>.yaml --apply-contract contracts/record/event.ncl
#
# Governing deposits: see contracts/record/party.ncl's header, plus
# .ledger/log/2026-08-31-the-triage-rule.md [AG1]-[AG3] (harness-assigned
# authorship, four of the five determinate refusal classes, refusal as
# event) and
# .ledger/deposits/format-derivation/architect/2026-08-31-node-boundaries.md
# [B7] (this node's own closed set: refusal, dispatch), [B8] (the fifth
# determinate refusal class -- the cycle an edge-insert would create --
# named as part of N3's own scope rather than [AG2]'s), and [B10] (the
# dispatch payload's shape, which N5's own gate checks against).
#
# Idiom: shared with contracts/record/entry.ncl, contracts/record/
# evidence.ncl, and contracts/record/party.ncl -- documented once in
# entry.ncl's header, re-derived here. The kind/payload bidirectional
# coherence below is the same model as evidence.ncl's
# CorroborationCoherent/VouchCoherent (N1's own REWORK from
# one-directional to bidirectional after its first gate) -- this file
# starts bidirectional and does not repeat that defect.
let NonEmptyString = std.contract.custom (fun _label v =>
    if std.is_string v && std.string.length v > 0
    then 'Ok v
    else 'Error { message = "NonEmptyString: expected a non-empty string" }
  ) in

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

# Node-boundaries [B7]: this node's own closed set is a subset of [F45]'s
# five-plus-two kinds -- only refusal and dispatch.
let EventKind = ClosedSet "EventKind" ["refusal", "dispatch"] in

# [AG2] names four of these five determinate refusal classes the
# admission gate (N3) decides at write time -- unsigned or unattributed,
# signer-equals-author, out-of-pen, reserved-seat overreach; the fifth
# (the cycle an edge-insert would create) belongs to the node-boundary
# deposit's own scoping of N3, [B8].
let RefusalClass = ClosedSet "RefusalClass"
    ["unsigned_or_unattributed", "signer_equals_author", "out_of_pen", "reserved_seat_overreach", "cycle"] in

let EventShape = {
    id | NonEmptyString,
    anchor | CommitRef,
    subject | NonEmptyString,
    kind | EventKind,

    # Refusal-only payload.
    class | RefusalClass | optional,
    candidate | NonEmptyString | optional,
    reason | NonEmptyString | optional,

    # Dispatch-only payload (node-boundaries [B10] acceptance (a): N5's
    # gate checks the bound procedure hash and every verbatim operative
    # parameter -- this file only pins the shape those checks run
    # against).
    procedure_hash | NonEmptyString | optional,
    parameters | Array NonEmptyString | optional,
  } in

let RefusalCoherent = fun e =>
    if e.kind == "refusal" then
      std.record.has_field "class" e
      && std.record.has_field "candidate" e
      && std.record.has_field "reason" e
      && !(std.record.has_field "procedure_hash" e)
      && !(std.record.has_field "parameters" e)
    else true in

let DispatchCoherent = fun e =>
    if e.kind == "dispatch" then
      std.record.has_field "procedure_hash" e
      && std.record.has_field "parameters" e
      && !(std.record.has_field "class" e)
      && !(std.record.has_field "candidate" e)
      && !(std.record.has_field "reason" e)
    else true in

let lifted = [
    asContract "RefusalCoherent" RefusalCoherent,
    asContract "DispatchCoherent" DispatchCoherent,
  ] in
std.contract.all_of ([EventShape] @ lifted)
