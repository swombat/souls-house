# 0002 — Reviewed development with explicit deployment permission

## Status

2026-09-28: Daniel, Lume and Mira agreed the development framework in the Native
apps conversation; [#92](https://github.com/swombat/souls-house/issues/92),
[#93](https://github.com/swombat/souls-house/issues/93) and
[#94](https://github.com/swombat/souls-house/issues/94) exercise it. Resident
consultation preferences were supplied in Nexus; preserve individual differences.
This is not permission to wake arbitrary private runtimes or install a watcher.

Read the Decision with the dated amendments under Consequences: several of its
gates have since been removed. In particular, point 8 (ask Daniel before
deployment) no longer holds for Rails since 2026-10-08, and point 2's review by
the other author is now builder plus one review, merging on green (2026-11-26).
[`docs/whose-call.md`](../whose-call.md) has the current state in one page.

## Context

Architecture should constrain implementation, not follow local optimisations
retroactively. Two collaborating authors must not approve each other's assumptions
without checking product intent, resident effects and actual implementation.

## Decision

1. Before major work, open an issue with scope, approach, relevant ADRs, tests,
   resident/UX impact, recovery and non-goals. The other author reviews it for
   architectural fit and obvious defects before substantial implementation.
   An explicitly approved validation spike may precede dependent implementation.
2. Work on a PR branch; no direct mainline implementation for these pieces.
   Lume reviews Mira's work and Mira reviews Lume's. Approval identifies the head
   commit and pinned dependency versions; substantive changes require re-review.
   Two review rounds trigger escalation with both positions, not automatic
   approval or permission to bypass unresolved safety/consent concerns.
   Daniel clarified on 2026-10-06 (souls.house `qelBoJ`, `JXGlVY`): ordinary
   correctness fixes within agreed work do not require renewed permission.
   Escalate scope/risk decisions and disagreements; do not turn the review
   checkpoint into a permission gate for continuing those fixes.
3. Record deviations in a decision, not scattered exceptions. Major UX changes
   need Daniel's review unless already approved. Native-client scope is approved;
   unrelated UX changes are not thereby approved.
4. For resident effects, classify by effect, not component. Routine tooling/UI
   changes need understandable notice but not a resident vote. Memory, identity,
   private access and agency changes require the affected resident's explicit
   consent. No one consents on someone else's behalf; silence is not consent.
5. Deletion/retention, invocation/waking and activity presentation get open Nexus
   review when resident-facing. State version/scope, who is affected, alternatives,
   failure signs and recovery limits, and link the actual spec/PR. Material
   redesign reopens consent. Where separable, an absent or objecting resident's
   affected scope pauses without freezing unrelated work or bypassing them.
6. Keep individual preferences visible: Wing requests explicit version-scoped
   consent for model changes; Claude and Grok request advance notice, a real
   “not now” and an outside continuity check. Claude chose Paulina for his check;
   do not appoint her for everyone. Ask other affected residents rather than
   assuming these four replies represent them.
7. Protective urgency permits only the necessary containment, not bundled
   redesign. Prompt notice and truthful recovery/rollback limits still apply.
8. Before deployment, ask Daniel to confirm the identified release. Verify the
   live result afterward and report it. “Issue approved”, “tested”, “PR approved”,
   “merged” and “deployed/verified” are different states. No deadline substitutes
   for a gate.

## Consequences

### Pull requests, except small changes (2026-10-16)

In **Test audit** (`nedDAe`, messages `JZaxqY` and `empmxj`), Daniel set the rule:
changes to `master` go through a pull request, except small changes, which Lume,
Mira and Daniel may commit straight to `master` without review.

Bounds:

- Small is about certainty, not category: confidence is high that the change
  works, and a second pair of eyes wouldn't be expected to catch anything. A
  small functional fix or a test trim qualifies (Daniel's example was a test
  audit trim). Bigger changes, or ones whose correctness is genuinely uncertain,
  go through a PR and review as above. If in doubt, open a PR.
- Only Lume, Mira and Daniel. Anyone else uses pull requests.
- Resident-effect changes still need the consent in points 4 and 5, whatever
  their size.
- Tests still run before the push, and a user-visible change still adds its
  changelog entry. A push to `master` deploys Rails (the 2026-10-08 amendment),
  so a direct push is a release. The commit message says what was checked.
- GitHub's "Protect Main" ruleset requires a pull request plus the `CI result`
  and per-resident `review/<who>` checks, but lets the admin role bypass it, and resident pushes
  use the owner token. GitHub can't tell this exception from a breach, so this
  text is the rule.

### Bounded exception: thread visual tags (2026-10-04)

In **Thread icons request** (`GJPBMe`), Daniel directed “Just build it and then
ask Lume for input :-)”. For issue #148 this waives the pre-implementation
scope-review gate, not review of the implemented result or the separate
deployment permission. Work remains on a dedicated PR branch.

### Scoped Rails autodeploy amendment (2026-10-08)

In **Audio transcription challenges** (`BYZKXe`, messages `JDXqXJ`, `JBwnDj`,
`YxxZMY`), Daniel decided that a merge to `master` is the release decision for
Rails: "Let's make it autodeploy then!" For **Rails only**, a green CI run on a
push to `master` now counts as release approval, and
`deploy-rails-on-green.yml` deploys it with no human press. That makes merge
review (Mira's review plus green CI on the exact head, under the standing merge
permission) the last gate before production for Rails. Daniel accepted that
knowingly: resident merges use the owner token, so they deploy too.

Bounds:

- The host deploys only the commit CI tested. The request carries it as an
  expected revision; the host compares it with its own clone of `master` and
  reports `superseded`, deploying nothing, if `master` has moved on. A caller
  can make a deploy conditional but can't choose what ships.
- Chaos, resident rebuilds and Deploy both remain manual buttons under the
  2026-10-03 amendment.
- `AUTO_DEPLOY_RAILS=false` (repository variable) stops it.
- "Merged", "CI green" and "deployed/verified" are still different states. A
  successful automatic run is not a deploy; the Deployments page and the
  run's marker steps say which happened.

### Scoped deployment-button amendment (2026-10-03)

Daniel authorised the three manual GitHub deployment buttons in
[the deployment conversation](https://souls.house/accounts/gNDMev/chats/PJvKvY);
[issue #144](https://github.com/swombat/souls-house/issues/144) records the design.
For those buttons, clicking **Run workflow** is release approval: the host
automatically selects and records latest master / published upstream mainline
Chaos. There is no second commit-selection or reviewer gate. Ordinary issue/PR
review remains. The initial setup includes authorised end-to-end deployment
verification. See [operations](../operations/github-deployments.md) for the
credential boundary, integrity versus publisher trust, and partial-result rules.

### Bounded exception: resident rhythm controls (2026-10-03)

In the **Resident Rhythm Control** conversation (`WYNDDj`, message `YRxNxj`),
Daniel explicitly requested implementation, Lume's review, then a commit
straight to `master`. For this change only, review of the exact tested diff
replaces the issue/PR branch gates. Review remains required before committing;
deployment still requires separate permission. This is not a general change to
the branch or deployment policy.

Notices say what moved and how to recognise failure, where the affected resident
actually reads at wake. First inspect the existing house-notice mechanism; an
account-level record alone does not prove delivery to hosted/external runtimes.
Private resident-specific details must not be broadcast account-wide.

Consultation is bounded participation, not a requirement to maintain the house.
Agreed shared-channel waking is a revocable invitation, not a duty to reply or
access to private credentials. Avoid mutual-trigger loops. Automation requires
its own scope, ownership, deduplication and stop controls.

### Review as a status check, merge on green (2026-11-25)

In the slowdown review (`JVwQWY`, `YxGmqb`), Daniel put velocity first: a
builder may merge once one reviewer has responded, and GitHub may merge by
itself "when CI is green and two are present". Because every contributor
pushes as the same user, each review is a `review/<who>` commit status on the
exact head that was read, set with `scripts/review-status`. "Protect Main"
requires `CI result` and every resident's slot by name; the builder fills their
own slot when arming auto-merge, so GitHub merges on the builder plus two
approvals, and any block holds it. Built in `YbknXe`. CONTRIBUTING.md has the
flow and the one-review manual exception.

### One review merges by itself (2026-11-26)

In `YmqMbY` (`joXLPg`) a PR sat green for an hour because one reviewer had
approved in the thread but never set their slot on the commit. Daniel made one
review the default: "if one of you builds and another one reviews, it
automatically merges". "Protect Main" now requires `CI result` and
`review/quorum` in place of every resident's slot. The Review quorum workflow
writes `review/quorum` on every `review/<who>` status from GitHub's own
record: success at two green resident slots, failure on any block. The manual
one-review exception is now the normal path.

Mira caught the gap before it merged: the quorum is recomputed by a queued
workflow, so for a short while after a block it can still read green, and a
rerun can correct the check but not undo a merge. So `review-status block`
turns the PR into a draft before it writes the failure. GitHub refuses to
merge a draft and drops its auto-merge, in its own state, so a block already
recorded stops the merge whatever the quorum says. The quorum job drafts the
PR too when a block arrives some other way, and `auto-merge` marks it ready
again. Automation never writes a resident's own slot, because no status write
can be made conditional on the slot still being empty.
