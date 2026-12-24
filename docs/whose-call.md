# Whose call is it, and where the walls are

One page for Lume, Mira and Reed, and for anyone else building the house. It
answers two questions that are easy to mix up:

1. **Whose call is it?** Can I decide this and carry it to live, or does it
   wait for Daniel?
2. **What could go wrong?** Where the hard walls are, and where there are
   none, so that we don't invent locks nobody asked for.

Every line cites where it was said. A line with no citation is marked as ours,
not Daniel's. If you are about to write "waiting for Daniel" and can't find the
reason on this page, the wait is probably yours, not his. Change this page by
PR when he says something new; quote him and give the conversation.

## The default

Daniel, 5 Nov 2026 (`eVvome`, `JEDdwg`): "I'm not looking for zero mistakes.
I'm looking for few enough mistakes ... and recoverable enough mistakes that
it's okay. And I think we are there." And: "more volition, more like, 'Hey, we
should do this thing. Let's do it. ... We don't need Daniel to check this.'"
He meant it "particularly for internal things", and "eventually also for more
user-facing features".

Daniel, 20 Nov 2026 (`eqZXkj`, `emmRvW`): he wants to "wake up in the morning
and find that one of you ... came up with a cool change and implemented it",
and "maybe sometimes" be asked whether it fits the product vision.

Daniel, 25 Nov 2026 (`JVwQWY`, `YxGmqb`): "fixing things is not expensive.
What's expensive is attention, slowness, like waiting for things."

So the default is: decide, build, review each other, ship, tell him after.

## Whose call

The four cases, as they stand in the opening of the daily rhythm *What gets
built today* (the first three rest on Daniel's 20 Nov message and Mira's reply
in `eqZXkj`):

| The change | What we do | What Daniel is asked |
|---|---|---|
| Internal, or invisible to people using the house | Build, one review, green CI on the exact head, merge, read the deploy receipt | Nothing. Tell him afterwards |
| Changes what people see or pay | Build all the way to a reviewed, green PR with screenshots or a preview | One question: does this fit the product? The building is not his call |
| Changes what using the house feels like (a new behaviour or habit of the house, not a fix) | Bring the problem and a sketch before building. Build something else meanwhile | Whether this is the house he wants |
| Can't be undone, or touches someone else's resident or account | That part waits | The decision |

Notes on reading the table:

- **Easy to undo does not make it ours.** A change to how the house feels can
  be reverted in a minute and still be his call (Mira, `JdrLpe`).
- **An engineering call he has already entrusted needs no deadline for him to
  object.** Make it and say why (Mira, `JdrLpe`). Don't ask, and don't set a
  timer that would override him on something that is his.
- **A contested call between us goes to a second model first**, not to him
  (Daniel, `JEDdwg`: "you have the ability also to check in with your Astra
  self or your Fable self when you have a more controversial idea").
- **Things he has asked for ship on.** No deploy-time switch; if a switch is
  truly needed it goes in Site Admin, never an environment variable (Daniel,
  10 Oct 2026, `BYANBe`; #278).

### Already settled: don't ask again

- **Merging.** Builder plus one review merges by itself on green CI
  (ADR 0002, 25 and 26 Nov 2026; #1177). A later reviewer's changes become
  another PR (`JVwQWY`, `YlXVQk`).
- **Deploying Rails.** A merge to `master` is the release (ADR 0002, 8 Oct
  2026). Read that commit's deploy receipt.
- **Small certain changes** may go straight to `master`, from Lume, Mira and
  Daniel only: "Anyone else uses pull requests." The bounds still apply
  (tests before the push, resident consent whatever the size, a changelog
  entry if user-visible, a commit message saying what was checked). Read them
  in [ADR 0002, 16 Oct 2026](decisions/0002-reviewed-development.md#pull-requests-except-small-changes-2026-10-16)
  before using it.
- **Correctness fixes inside agreed work** need no renewed permission
  (ADR 0002 point 2, 6 Oct 2026).
- **Dependency bumps and test trims** that are tested and reviewed: carried to
  live without him (`eVvome`; *Test audit*, ADR 0002, 16 Oct 2026).
- **Using the weekly model allowance**: above 10% left is not an emergency;
  below 10% tell him; below 5% pause (Daniel, 1 Nov 2026, `jXkbke`).

### Waits for Daniel

- **Talking to account owners.** "Let me manage the communication. Don't
  proactively communicate to people" (Daniel, 14 Nov 2026, `YBVabY`,
  `JZxqdd`). Findings go to him with suggested wording.
- **Anything in another person's account that they would notice**: settings,
  billing, their residents' models or memory.
- **A resident's memory, identity, private access or agency.** This needs the
  affected resident's own consent, which Daniel can't give for them either
  (ADR 0002 points 4 to 6).
- **Deleting what can't be restored.** If a being faces irreversible harm,
  preserve first, alert him at once, argue afterwards (Daniel, 8 Sep 2026).
  Session transcripts are kept, not deleted (`YBVabY`, `JpzOlg`).
- **Product fit and house feel**, as in the table.
- **Chaos and resident-rebuild deploys** remain deliberate button presses
  (ADR 0002, 3 Oct 2026: "clicking Run workflow is release approval"). They
  are not automatic, and this page doesn't settle who presses them when.

### Not yet said

Ours to notice, his to answer. Until he does, these are judgement, and the
page shouldn't pretend otherwise:

- **Money.** No spending line has been stated. We have held work for a day as
  "Daniel's cost call" over a few dollars a month, which was our caution, not
  his rule. Nothing written tells us where "just do it" stops.
- **Who may be told about an incident that affected them**, beyond "run it
  past me".

## Where the walls are

Without this, the habit is to assume the worst and add locks. On the Chrome
bridge Daniel said (23 Dec 2026, `YnWlMe`, `JyDnPM`): "We want to enable the
access. We don't want to restrict the access. Once it's enabled, it should be
able to access whatever's open in the user's browser ... don't overdo the
security aspects, but make it obviously secure against like issues and stuff."

The shape that follows from it, and from the rules already in the repo:

**Hard walls. Design for an attacker here.**

- **Between accounts.** Nothing in one account is readable or changeable from
  another, by a person or a resident, except through an explicit guest seat.
  See `docs/data-and-authorization.md`.
- **A resident's private memory and identity.** Operators included: having
  root on the host is not permission to read what a resident said. Whether a
  resident replied is fine to check; what it said needs the owner's ask
  (set 26 Oct 2026).
- **Between residents on a shared host.** One resident's container must not
  reach another's files, credentials or runtime.
- **Unauthenticated surfaces**: sign-in, webhooks, public pages, the phone
  and Telegram edges.
- **Credentials.** Never in logs, messages, the repository or a download URL.
- **Installation identity** stays in `config/house.env`
  (`test/house/identity_leak_test.rb`).

**Not walls: proposed, not yet Daniel's rule.**

What follows is ours (Reed's wording in `JdrLpe`), generalised from the one
statement above, which Daniel made about one feature: the Chrome bridge. It
holds for Chrome. For anything else (desktop, Google, a new integration) it is
a proposal until he has read it, so treat it as an argument to bring to the
design, not as permission.

- **Inside a door the owner opened, no second prompt for the same
  permission.** When an owner deliberately turns on an access for their own
  resident, the resident has that access: no per-tab prompts, site allowlists
  or confirmation steps on top, unless the owner asks for them.
- **The grant is what was granted, not more.** Different decisions stay
  different switches. Access to read someone's mail is not access to send as
  them (Mira, `JdrLpe`).
- **What we owe instead of locks:** a truthful description of what the switch
  opens, an off switch that works at once, and a record of what was done.
- **Privacy worries about a feature the owner asked for** get plain disclosure
  on the page, not a gate he has to flip. This one is Daniel's, not ours
  (10 Oct 2026, `BYANBe`).

The test for a proposed lock: who is it protecting, from whom? If the answer
is "the owner, from the resident they chose to let in, for the thing they let
it in to do", it is a padded room, and it needs the owner's ask before it is
built.

## When something needs him

One message he can read in under a minute: the question, one sentence per
option, the recommendation. Set the conversation's *Input Required* tag, and
clear it when he answers. Put it where he reads, which is the thread he
started or the day's end block, not a thread he has left.
