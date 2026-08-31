# The record CORRELATION-CLASS POLICY contract for node N2 of campaign 9
# (the record schema).
#
# Element 13 [F22]: a DISTINCT entry class from party.ncl's lineage
# declaration -- their admission paths differ (a lineage declaration is
# testimony entering a standing set; this policy is a SEED closing only
# by the entolor's vouch with synegore review), which is why it is a
# separate document class rather than a second shape folded into
# party.ncl. Deliberately validated by its own contract file rather than
# merged into party.ncl's flat shape: a fixture carrying both this
# policy's fields and a lineage declaration's fields must be refused by
# BOTH files (acceptance (a)) -- each file simply does not declare the
# other's fields, so the closed-record shape refuses them as unknown
# without any bespoke merge-detection rule.
#
# Usage: nickel export <policy>.yaml --apply-contract contracts/record/policy.ncl
#
# Governing deposits: see contracts/record/party.ncl's header for [F19]-
# [F23]; this file's own ruling is [F22] plus
# .ledger/log/2026-08-30-two-ledgers.md [Y7] ("correlation classes are
# fixed per evaluation as signed policy, because a class learned live
# from the record lets a closed artifact un-close as the record grows").
#
# Idiom: shared with contracts/record/entry.ncl, contracts/record/
# evidence.ncl, and contracts/record/party.ncl -- documented once in
# entry.ncl's header, re-derived here.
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

# -- A named correlation class: a label and the parties it partitions
# together.
let CorrelationClass = {
    name | NonEmptyString,
    members | Array NonEmptyString,
  } in

let PolicyShape = {
    id | NonEmptyString,
    signer | NonEmptyString,
    anchor | CommitRef,
    # [F22] / [Y7]: the record state the classes are FIXED for -- distinct
    # from `anchor` (this document's own signing anchor) because the two
    # answer different questions: when was this policy signed, versus at
    # what record state are its classes evaluated.
    evaluation_anchor | CommitRef,
    classes | Array CorrelationClass,
  } in

# -- A policy naming zero classes partitions nothing, the same
# "structural shape of a hallucination" entry.ncl's
# DerivesFromMandatoryOnSynthesis names for a synthesis claim with no
# derivation edge, applied here to a seed carrying no content at all.
let ClassesNonEmpty = fun p => std.array.length p.classes > 0 in

# -- The identical reasoning one level down: a named class with zero
# members partitions nothing either -- it is the same "carries no
# content" shape ClassesNonEmpty refuses for the whole policy, applied
# to one of its own elements instead of to the top-level array.
let AllClassesMembersNonEmpty = fun p =>
    std.array.all (fun c => std.array.length c.members > 0) p.classes in

let lifted = [
    asContract "ClassesNonEmpty" ClassesNonEmpty,
    asContract "AllClassesMembersNonEmpty" AllClassesMembersNonEmpty,
  ] in
std.contract.all_of ([PolicyShape] @ lifted)
