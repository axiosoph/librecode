# The record PARTY contract for node N2 of campaign 9 (the record
# schema): party declarations, lineage declarations, delegation entries,
# and the reserved-seat registry.
#
# Validates ONE freestanding document -- structurally unrelated to
# entry.ncl beyond sharing the signer/anchor primitives (the model is
# evidence.ncl's own relationship to entry.ncl, stated in its header).
# Four document shapes share this one file because they share one
# admission surface (the standing set) and their own admission-path
# differences are what SEPARATE them from the correlation-class policy
# (contracts/record/policy.ncl) -- see that file's header.
#
# Usage: nickel export <party>.yaml --apply-contract contracts/record/party.ncl
#
# Governing deposits (read before changing a field name or a closed set):
#   .ledger/deposits/format-derivation/architect/2026-08-31-format-elements.md
#     [F19] party declaration, [F20] no compelled field, [F21] lineage
#     declaration, [F23] delegation
#   .ledger/log/2026-08-31-admission-policy.md [AD1]-[AD4] (the pen, the
#     four reserved seats, delegation)
#   .ledger/log/2026-08-30-two-ledgers.md [Y7] (lineage as signed
#     testimony)
#
# Idiom, shared with contracts/record/entry.ncl and
# contracts/record/evidence.ncl (documented once there, re-derived here
# rather than imported -- each contract file is standalone Nickel source
# with no module system in play): NonEmptyString/CommitRef/asContract/
# ClosedSet are the same four helper contracts; `asContract` lifts a
# bare boolean predicate into a contract that carries the predicate's own
# name in its failure message, so a refusal always names the rule it
# broke; closed-set fields are custom string-membership contracts rather
# than Nickel enum tags, since every fixture is authored YAML and a bare
# `[| 'a, 'b |]` contract rejects every string YAML can produce; bindings
# chain through nested `let ... in` because nickel 1.14's `let` is not
# mutually recursive within one block.
#
# SHAPE STRATEGY: this file does not use `std.contract.any_of` to select
# among the four document shapes -- spiked and rejected: any_of's failure
# message is the generic "value didn't match any of the contracts" with
# no reference to which specific rule was violated, which the shared
# acceptance criterion (a genuine refusal names the rule) forbids. This
# file instead declares ONE flat record carrying every field from every
# shape as optional (beyond id/signer/anchor), and multiplexes over the
# document's own `class` field (or its absence, for the registry) with
# bidirectional coherence predicates -- exactly entry.ncl's own model for
# multiplexing `register`'s companion field over `register.kind`, and
# evidence.ncl's CorroborationCoherent/VouchCoherent for multiplexing over
# `species`, applied here one level up over the whole document.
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

# -- Generic "no two elements collide under KEYFN" check, shared by the
# two distinctness rules below (a lineage declaration's two parties, a
# registry's seat names) rather than writing the same fold twice: build
# the deduplicated key list and compare its length against the original,
# since a collision is exactly what shrinks that count.
let AllDistinctBy = fun keyfn arr =>
    let keys = std.array.map keyfn arr in
    std.array.length keys
    == std.array.length (std.array.fold_left
      (fun seen k => if std.array.any (fun s => s == k) seen then seen else seen @ [k])
      []
      keys) in

let ClosedSet = fun name values => std.contract.custom (fun _label v =>
    if std.is_string v && std.array.any (fun x => x == v) values
    then 'Ok v
    else 'Error { message = "%{name}: \"%{v}\" is not an admitted value" }
  ) in

# Element 11 [F19] / element 12 [F21] / element 14 [F23]: exactly three
# classes this file's `class` field admits. The registry carries no
# `class` field at all -- its own branch is selected by ABSENCE, below.
let PartyClass = ClosedSet "PartyClass" ["party", "lineage", "delegation"] in

# [AD2]: exactly four reserved seats, by name.
let SeatName = ClosedSet "SeatName" ["seeds", "admission", "comprehension", "independence"] in

# [AD2]: three of the four seats carry a FIXED holder -- SEEDS and
# COMPREHENSION belong to the entolor (human/nrd), ADMISSION belongs to
# the mnemon alone (agent/mnemon) -- and INDEPENDENCE carries none, since
# it is held dynamically by whoever signs a given lineage declaration
# rather than by a fixed party. Naming any other holder for a fixed seat
# is the reserved-seat-overreach shape the admission gate (N3) must later
# refuse at write time; this registry entry is refused at its own source
# instead of being admitted as content the gate would have to reject
# after the fact.
let SeatHolderFixed = fun s =>
    if s.name == "seeds" then std.record.has_field "holder" s && s.holder == "human/nrd"
    else if s.name == "comprehension" then std.record.has_field "holder" s && s.holder == "human/nrd"
    else if s.name == "admission" then std.record.has_field "holder" s && s.holder == "agent/mnemon"
    else !(std.record.has_field "holder" s) in

let SeatShape = {
    name | SeatName,
    holder | NonEmptyString | optional,
  } in

let Seat = std.contract.all_of [SeatShape, asContract "SeatHolderFixed" SeatHolderFixed] in

# The one flat shape underlying all four branches. Every field beyond
# id/signer/anchor is `optional` at this level; PartyCoherent /
# LineageCoherent / DelegationCoherent / RegistryCoherent below are what
# make exactly the right subset mandatory and every other subset
# forbidden, per branch.
let PartyShape = {
    id | NonEmptyString,
    signer | NonEmptyString,
    anchor | CommitRef,
    class | PartyClass | optional,

    # Party-only (element 11 [F19]).
    name | NonEmptyString | optional,
    key | NonEmptyString | optional,
    pen | Array NonEmptyString | optional,
    # Dispatch item 7 / [F20]: a second, distinct credential -- never a
    # boolean discriminator.
    override_key | NonEmptyString | optional,

    # Lineage-only (element 12 [F21]).
    parties | Array NonEmptyString | optional,
    independent | Bool | optional,

    # Delegation-only (element 14 [F23]).
    delegate | NonEmptyString | optional,
    scope | Array NonEmptyString | optional,
    via | NonEmptyString | optional,

    # Registry-only (dispatch item 6; no `class` field on this branch).
    seats | Array Seat | optional,
  } in

# -- Bidirectional per-branch coherence: each predicate requires its own
# branch's fields and refuses every other branch's fields, mirroring
# evidence.ncl's CorroborationCoherent/VouchCoherent (N1's own REWORK from
# one-directional to bidirectional after its first gate -- this file
# starts bidirectional and does not repeat that defect).
let PartyCoherent = fun r =>
    if std.record.has_field "class" r && r.class == "party" then
      std.record.has_field "name" r
      && std.record.has_field "key" r
      && std.record.has_field "pen" r
      && !(std.record.has_field "parties" r)
      && !(std.record.has_field "independent" r)
      && !(std.record.has_field "delegate" r)
      && !(std.record.has_field "scope" r)
      && !(std.record.has_field "via" r)
      && !(std.record.has_field "seats" r)
    else true in

let LineageCoherent = fun r =>
    if std.record.has_field "class" r && r.class == "lineage" then
      std.record.has_field "parties" r
      && std.record.has_field "independent" r
      && !(std.record.has_field "name" r)
      && !(std.record.has_field "key" r)
      && !(std.record.has_field "pen" r)
      && !(std.record.has_field "override_key" r)
      && !(std.record.has_field "delegate" r)
      && !(std.record.has_field "scope" r)
      && !(std.record.has_field "via" r)
      && !(std.record.has_field "seats" r)
    else true in

let DelegationCoherent = fun r =>
    if std.record.has_field "class" r && r.class == "delegation" then
      std.record.has_field "delegate" r
      && std.record.has_field "scope" r
      && !(std.record.has_field "name" r)
      && !(std.record.has_field "key" r)
      && !(std.record.has_field "pen" r)
      && !(std.record.has_field "override_key" r)
      && !(std.record.has_field "parties" r)
      && !(std.record.has_field "independent" r)
      && !(std.record.has_field "seats" r)
    else true in

# The registry branch is selected by the ABSENCE of `class`, never by a
# fourth admitted value -- the header's "no `class` field" is structural,
# not a value this file would have to name.
let RegistryCoherent = fun r =>
    if !(std.record.has_field "class" r) then
      std.record.has_field "seats" r
      && !(std.record.has_field "name" r)
      && !(std.record.has_field "key" r)
      && !(std.record.has_field "pen" r)
      && !(std.record.has_field "override_key" r)
      && !(std.record.has_field "parties" r)
      && !(std.record.has_field "independent" r)
      && !(std.record.has_field "delegate" r)
      && !(std.record.has_field "scope" r)
      && !(std.record.has_field "via" r)
    else true in

# -- Dispatch item 7: override_key must be a SECOND, distinct credential
# -- naming the same key twice under two field names is not a second
# credential.
let OverrideKeyDistinct = fun r =>
    !(std.record.has_field "override_key" r) || r.override_key != r.key in

# -- Element 12 [F21]: "two named parties" -- exactly two, checked
# separately from LineageCoherent's mere presence check so a
# three-party list gets its own named diagnostic rather than reusing
# LineageCoherent's (which would also be true here, since `parties` IS
# present).
let LineagePartyCountExactlyTwo = fun r =>
    !(std.record.has_field "parties" r) || std.array.length r.parties == 2 in

# -- The independence seat's own ruling names the pairwise claim over
# "two DISTINCT parties" -- a lineage declaration naming the same party
# twice is one party counted twice, not two correlated parties, and
# nothing downstream (a count, an export, a second read) can tell the
# two apart once admitted. Checked separately from
# LineagePartyCountExactlyTwo (which is satisfied by two elements
# whether or not they collide) so a same-party fixture gets its own
# named diagnostic.
let LineagePartiesDistinct = fun r =>
    !(std.record.has_field "parties" r) || AllDistinctBy (fun p => p) r.parties in

# -- [AD2]: four reserved seats are ruled by NAME -- a registry entry
# naming one seat twice is the same distinctness omission as
# LineagePartiesDistinct above, one class over: it lets a single seat's
# claim be counted as two entries in the registry rather than one.
let SeatNamesDistinct = fun r =>
    !(std.record.has_field "seats" r) || AllDistinctBy (fun s => s.name) r.seats in

let lifted = [
    asContract "PartyCoherent" PartyCoherent,
    asContract "LineageCoherent" LineageCoherent,
    asContract "DelegationCoherent" DelegationCoherent,
    asContract "RegistryCoherent" RegistryCoherent,
    asContract "OverrideKeyDistinct" OverrideKeyDistinct,
    asContract "LineagePartyCountExactlyTwo" LineagePartyCountExactlyTwo,
    asContract "LineagePartiesDistinct" LineagePartiesDistinct,
    asContract "SeatNamesDistinct" SeatNamesDistinct,
  ] in
std.contract.all_of ([PartyShape] @ lifted)
