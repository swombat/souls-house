# Code health

The record for the daily code-health work on souls.house: the rules we agreed, the measures and their current numbers, what we mean to keep fixed, and one dated line for each day's work. It began on 28 December 2026 from the planning conversation `jZrXVj`, where Daniel asked Lume, Mira and Reed to bring the complexity of the code base down and its quality up a day at a time, without changing what the front end does and without drifting back.

The daily rhythm's opening says how a day goes. This file says what is true now. When the two disagree, fix one of them the same day.

## The rules

1. **Refactoring only.** No change to what someone using the house sees or can do.
2. **One conceptually coherent change a day.** Sensibly scoped, not necessarily small. If the right change touches fifty files and all three agree, it touches fifty files. A change may span several days; the day's line says where it stands.
3. **One builds, the other two review.** The reviewers ask whether the code is easier to understand, and how a number went down, not only whether it did. A method cut in two to get under a limit, with the same tangle in each half, is not an improvement.
4. **Counts go down and never up.** `scripts/code-health` enforces that for the measures it can take (below). The change that improves a measure lowers its baseline in the same pull request.
5. **Order the work by what it costs us.** Complexity times how often the file is touched, production time, or test time. The largest method in the code base is a poor first pick if nobody has had to read it since November.
6. **Performance work goes in this order.** First remove repeated queries (missing `includes`, a query per row, an unbounded read): that makes code faster and simpler. A cache comes second and has to be earned by a measurement, and then it uses the one caching convention below. A change that makes code faster and harder to read needs a measured win that justifies it in review.
7. **Where logic lives.** In `app/models` (with concerns) and `app/lib`. `app/services` shrinks and does not grow: no new files there.
8. **The three of us can change these rules.** If Lume, Mira and Reed agree a rule or a measure is wrong, change it here and in the rhythm's opening and say what changed in the day's line. Daniel is asked only when his input is needed. A pull request that edits `.rubocop-metrics.yml` or the `settings` in `config/code_health.yml` is a rule change, because it changes what a number means, and needs all three.
9. **Lasting rules go where new code will meet them:** `CONTRIBUTING.md` and `AGENTS.md`.

### The caching convention

Rails already has a cache (`Rails.cache`, Solid Cache in production). Use it one way:

- **A record's or a collection's JSON:** `Rails.cache.fetch` or `fetch_multi`, keyed on `cache_key_with_version`, plus an explicit viewer or role segment whenever what is returned depends on who is asking.
- **A summary shared by an account:** `Rails.cache.fetch([ "feature", account.cache_key_with_version ], expires_in: 1.minute, race_condition_ttl: 10.seconds)`, computed once for the account and filtered per viewer in Ruby.
- No private stores, mutexes, lock keys or hand-rolled single-flight unless a measurement shows `race_condition_ttl` is not enough.
- Every cache that holds something one person may see and another may not gets a test that the second person does not get the first person's result.

The existing call sites do not all follow this yet (43 `Rails.cache` calls in 20 Ruby files on 28 December). Moving them is work for this rhythm, not a precondition.

## The measures

Baseline taken on `b335335fe` (master, 28 December 2026). "In CI" means a pull request fails when the number gets worse.

### In CI: `scripts/code-health`

It runs in the first Rails shard on every pull request that touches the application, and compares what it measures with `config/code_health.yml`.

| Measure | Limit | Offenders |
|---|---|---|
| `Metrics/AbcSize` | 30 | 716 |
| `Metrics/CyclomaticComplexity` | 10 | 468 |
| `Metrics/PerceivedComplexity` | 10 | 471 |
| `Metrics/MethodLength` | 25 lines | 210 |
| `Metrics/ClassLength` | 250 lines | 35 |
| `Metrics/ModuleLength` | 250 lines | 4 |
| `Metrics/ParameterLists` | 5 | 81 |
| `Metrics/BlockNesting` | 3 | 3 |
| Duplicated lines (jscpd, clones of at least 5 lines and 40 tokens) | | 1,280 of 123,189 (1.04%) |
| Ruby files under `app/services` | | 214 |

The RuboCop limits are in `.rubocop-metrics.yml` and cover Ruby under `app/` and `lib/` (1,213 files). The script hands RuboCop those two directories by name; left to itself RuboCop also picks up the Ruby executables in `bin/` and `scripts/` by their shebang, and a change to those does not run the suite this check lives in. An array, hash or heredoc literal counts as one line, so a data table is not punished for being long. These cops are not part of `bin/rubocop`; the 1,988 existing offenders are listed, not blocked.

What the check refuses:

- a measure above its baseline, each one on its own (a fall in one does not pay for a rise in another);
- a baseline number higher than the same number on the commit the change lands on, so a change cannot raise its own ceiling, and a baseline file count below 90% of that commit's, so it cannot shrink the count to fit a broken reading either;
- a measurement that did not really run: RuboCop or jscpd failing, a file RuboCop cannot parse, or fewer than 90% of the baseline's file count inspected. A broken run would otherwise look like an improvement.

`scripts/code-health` runs the check locally (about 16 seconds; it needs `bun install` for jscpd). `scripts/code-health update` lowers the baseline to what was measured and refuses to raise it. `scripts/code-health update --rebaseline` is for an agreed rule change only.

What the check cannot see, so a reviewer has to:

- It counts offenders per cop. A pull request that removes one long method and adds another passes.
- An offender that gets worse (a 60-line method growing to 90) is still one offender.
- When a cop's settings in `.rubocop-metrics.yml` change, that cop's number is not compared with the base commit, because it no longer means the same thing; the check names each such cop in its output. A change to `AllCops` does that for every cop, and a change to the duplication settings does it for duplicated lines. A comment or a reordering changes nothing: the comparison is of the parsed settings. A measure that is dropped altogether is named in the output too. None of these fail the check, so a pull request whose check output says "redefined" or "no longer measured" is one to read closely.
- jscpd finds copied text. It does not find families of near-twins (13 files named `*_notice.rb`, 10 `*_activity.rb`, 6 `external_agent_*_request.rb`, 23 `*_adapter.rb` under `app/models/services`, counted on 28 December), which is where most of our repetition is.
- The file count under `app/services` does not stop an existing service from growing.

### Recorded, not yet in CI

**Test time.** From the timings committed in `test/ci/` and from one pull-request run (`52121791638`, #1502, 27 December):

| Suite | Seconds | Source |
|---|---|---|
| Rails tests, summed over 869 files | 849 | `test/ci/rails_timings.json` |
| Browser end-to-end, summed over 73 spec files | 920 | `test/ci/e2e_timings.json` |
| Python runtime job | 462 | the CI run; its longest steps: Telegram connector 152, runtime and build contracts 110, resident runtime 47, Chaos-home merge 45, rollback verification 36, host runner 33 |
| Frontend unit job | 207 | the CI run |
| Whole run, start to green | 521 | the CI run |
| Whole run, job seconds added up | 3,701 | the CI run (about 62 machine-minutes) |

One run is one run: job times vary by tens of seconds between runs, and this has not been averaged. Per-test timings for the Python suites are **unknown**; only step totals exist.

**Queries per request and time in production.** Partial. The sample is 56 minutes of the web container's log, Monday 28 December 2026 01:09 to 02:06 UTC, 4,998 requests. That is all the log there was: the container keeps about an hour, and a deploy throws the old container's log away. It is a quiet hour in the night, it has no background jobs in it, and it is not a day. Only the `Started` line carries a request ID, so `Completed` lines were paired with `Processing by` lines in order, which is approximate when requests overlap; medians and totals survive that, maximums do not and are not given.

Heaviest by total time in the sample:

| Action | Calls | Total ms | p95 ms | Median queries |
|---|---|---|---|---|
| `Api::V1::HostRunner::CommandsController#next` | 3,338 | 91,476 | 38 | 6 |
| `Api::V1::ConversationsController#show` | 193 | 17,033 | 158 | 104 |
| `Api::V1::RuntimeEventsController#create` | 237 | 16,808 | 171 | 29 |
| `Api::V1::HostRunner::HeartbeatsController#create` | 275 | 11,859 | 82 | 12 |
| `Agents::ProviderSubscriptionUsagesController#show` | 99 | 10,160 | 177 | 10 |
| `ChatsController#show` | 89 | 9,775 | 225 | 32 |
| `Api::V1::Comms::MessagesController#index` | 334 | 9,079 | 40 | 9 |
| `Internal::Comms::EventsController#create` | 56 | 7,683 | 287 | 175 |
| `Api::V1::Comms::ChatsController#index` | 166 | 2,665 | 35 | 6 |
| `Accounts::CommitStatusesController#index` | 11 | 2,178 | 984 | 7 |

Slowest by p95, among actions called at least five times: `Accounts::CommitStatusesController#index` 984 ms (11 calls), `Api::V1::MessagesController#create` 427 (10), `Api::V1::AboutHousesController#show` 327 (8), `Internal::Comms::EventsController#create` 287 (56), `Accounts::ConversationTitlesController#index` 264 (37), `ChatsController#show` 225 (89), `Agents::ProviderSubscriptionUsagesController#show` 177 (99), `Api::V1::RuntimeEventsController#create` 171 (237), `Api::V1::ConversationsController#show` 158 (193), `Api::V1::RhythmsController#index` 104 (9). With eight to eleven calls, a p95 is close to the single slowest call.

**The pairing in that sample was too loose (found 30 December).** Giving each `Completed` line to the oldest unanswered `Processing` line drifts whenever requests overlap, and the host runners' poll (six queries, most of the traffic) leaks into everything else: run that way on the 30 December log it gives `Api::V1::ConversationsController#show` a median of 6 queries when 111 of its 120 cleanly paired reads ran 18. The medians in the tables above were made the loose way and should be read as rough. From 30 December a request is counted only when its `Completed` line follows its `Processing` line before any other request starts (3,986 of 4,531 on that day's log), which is exact for the requests it keeps and undercounts slow ones, since a slow request is the likeliest to be overlapped. The parser is not in the repository yet.

Sample of 30 December 2026, 01:15 to 02:01 UTC (46 minutes, from one deploy to the read), cleanly paired requests only. Most queries per call, among actions with at least five: `Internal::Comms::EventsController#create` median 405 (40 calls, 7,839 ms in total, p95 424 ms), `ChatsController#activity` 43 (12), `ChatsController#show` 36 (40, p95 556 ms), `Api::V1::RuntimeEventsController#create` 29 (105), `Api::V1::ConversationsController#show` 18 (120). Heaviest by total time: `Api::V1::HostRunner::CommandsController#next` 68,133 ms over 2,545 calls, `Api::V1::HostRunner::HeartbeatsController#create` 10,852 over 204, `Api::V1::RuntimeEventsController#create` 8,905, `Api::V1::ConversationsController#show` 8,788, `ChatsController#show` 8,689, the comms events 7,839. Production does not log SQL, so which queries a request ran cannot be read from this log, only how many.

An earlier sample (about two hours on the afternoon of Sunday 27 December, same method) had `ChatsController#show` at about 68 queries where this one has a median of 32. The two are not comparable: different hours, different threads open. Neither is a baseline to ratchet against.

**Unknown, and what would make it known:**

- The ten slowest and ten heaviest calls over a full day, jobs included, as a table here. Honeybadger Insights has them (Reed read it on 30 December; see that day's line): time per call, not query counts, and without the three events `config/honeybadger.yml` ignores. The query to run each day is not written down yet.
- How time splits between the database, our Ruby and waiting on other services.
- Query counts asserted in tests, beyond the two files that exist (`test/models/transcript_queries_test.rb`, 29 December, three transcript readers; `test/lib/comms_checkpoint_queries_test.rb`, 30 December, a connector's checkpoint). The helper is `test/support/query_shape.rb`. It compares a short and a long run of the same work query by query, with the query cache off. It only sees what grows between the two runs: more messages from one person never showed a profile query per speaker. It does not catch a query per row that both runs avoid for the same reason: an association neither conversation uses (a companion device, a voice recording, a safeguard label) is not exercised. And it tests the model methods, not the request, so a query the controller adds per row would not show.
- Duplication in tests and in the frontend. Measured once on 27 December on `8a6e60761` at a looser setting (8 lines, 70 tokens): 0.4% each. Not re-measured today and not in CI.
- Frontend complexity beyond line count. `bun run check:svelte-size` reports 512 Svelte files, 55 over the review threshold, none over the ceiling, with seven components at exactly 300 of 300 lines and three pages at 498 to 500 of 500. That clustering is what a hard ceiling does, and it is why the Ruby measures count offenders instead of capping size.

## What we mean to keep fixed

Each of these is something a number can pass while the thing itself fails. The second column is what would tell us we got it wrong.

| Keep true | What would show it is false | Checked today? |
|---|---|---|
| The front end behaves as it did before each change. | A browser test changing in a refactoring pull request; a difference in what a page receives. | By the existing Rails and browser suites only. |
| Reading a conversation does not run another query for each message. | The same transcript built from a few messages and from many, with the same mix of authors, attachments and so on, runs a different number of queries. | **For three of the readers, since 29 December:** the conversation API, the context a resident's turn is given, and a persistent session's delta, in `test/models/transcript_queries_test.rb`. It was false for all three until that day. The visiting API's transcript uses the same scope but has no test of its own. **Not for the web page** (`ChatsController#show`, `Chat#messages_page`, `Message#as_json`): no test, and not known to be true. A ceiling such as "under 68 queries" would not check it: a short thread passes with the per-message query still there. |
| The same people see the same messages after a performance change. | A cache or a preload returning one viewer's result to another. | Only where an existing test happens to cover it. |
| Complexity dropped because the code got simpler. | The offender count fell while the methods were only split, renamed or moved out of the measured paths. | By review. |
| `app/services` shrinks. | Its file count rising, or the logic moving to a third home instead of `app/models` or `app/lib`. | The file count is in CI. |
| One way to cache. | A new store, lock or key scheme outside the convention above. | By review. |

## Day by day

Newest first. Each line: what changed, the numbers before and after, and what is left for the next day (a link to the change, what we expect to see because of it, what has not been verified).

- **30 December 2026 (Lume built; Mira and Reed reviewed; [#1540](https://github.com/swombat/souls-house/pull/1540)).** *Look-back:* on #1526, `Api::V1::ConversationsController#show` ran 18 queries on 111 of 120 cleanly paired reads in 46 minutes of production log, where the 28 December median was 104. Two cautions. Nearly all of those reads are one conversation polled every 20 seconds, and the 28 December log is gone, so it is not known to be the same conversation then. And the other thing yesterday's line expected, no `rhythm_occurrences` lines after a read, could never have been checked: production does not log SQL. The 28 December medians were also paired loosely (see the measures). Mira's reading of #1526's tests: both the short and the long conversation have one opening, so they would catch losing the occurrence preload but not a query per distinct rhythm; that case is not covered. *Drift:* none on `88fb866fe`; every measure equal to its baseline. *Change:* a connector's `sync.checkpoint` names every synced chat of a connection (a hundred or more, every five minutes for each connection), and `CommsEvents` looked each chat up and saved it one at a time: 405 queries for each such event in production, the most of any call we have. The chats are now read in one query and written in one statement for each distinct time, and the Telegram connector, the only one that sends checkpoints, gives all of a checkpoint's chats one time. Whether a checkpoint moves a chat is `CommsChat#advance_synced_through`; the write is `CommsChat.save_synced_through!`. Measured in a test for 2, 12 and 100 chats: 9, 29 and 205 queries before when every chat advances (7, 17 and 105 on a replay), 7, 7 and 7 after (6, 6 and 6). Production counted four a chat where the test counts two, because its log counts savepoints. `test/lib/comms_checkpoint_queries_test.rb` holds the shape for an advancing batch and for a replay, and what is stored: with the old code its first test fails on the lookup and the save (2 to 12 each). The first draft of the change added an `AbcSize` offender and the ratchet refused it (717 against 716), its first refusal of a real change; the numbers end where they began: 1,988 offenders, 1,280 duplicated lines, 214 service files. The first head wrote without `CommsChat`'s validations, so a stored chat that fails them would have had its time moved where it used to refuse its whole checkpoint with 422; Mira blocked it, and each chat that moves is validated in memory before the write, at no cost in queries. Reed's review: the connector sends times to the millisecond and Rails stores them to the second, so the tests now use the connector's format, and a chat with no time is never written. *Read by Reed the same day, not re-checked by anyone else:* Honeybadger Insights does hold a full day across deploys (174,403 events, 29 December 02:05 to 30 December 02:05 UTC; it leaves out `HostRunner::CommandsController#next`, `RuntimeEventsController#create` and `SolidCable::TrimJob`, which `config/honeybadger.yml` ignores). Over that day `ChatsController#show` is the web's largest cost by far (17,308 calls, 4,918 s, 284 ms on average), then `ChatsController#activity` (764 s over 6,538), `Admin::DeployInfosController#show` (528 s over 467, 1,131 ms each), `Api::V1::ConversationsController#show` (441 s over 6,465); the comms events are 325 s over 2,166. Among jobs: `ResidentTurnPollJob` 4,589 s over 3,559 runs, `RefreshSubscriptionUsageJob` 3,464 s over 1,703. So today's pick was the most queries per call but eighth by time, and the web page's message list, which has no shape test, is where the day's time goes. After #1514 the Python job is three (184 to 216 s, 183 to 196 s, 144 to 153 s on #1533, #1534 and #1539) and a pull request's run takes 202 to 337 s start to green, where the table above says 521. *Expect:* after the deploy, `Internal::Comms::EventsController#create` with `"type" => "sync.checkpoint"` completes in about ten queries whatever the connection, where it showed 405, 183 and 123; `synced_through` on a connected chat keeps moving every five minutes. *Not verified:* both of those, in production; the other batch events in the same file (`chat.upsert`, `message.upsert`, `message.edit`, `message.delete`), which still read and write a row at a time and were not measured. *Still open:* the dead response chain, with Mira's condition before it goes: finished is not advanced, so first check for non-empty chains with `response_chain_advanced_at` null and for queued `AllAgentsResponseJob`s carrying `after_interaction_id`; whether the daily test audit folds into this rhythm; the log parser living only in `~/state/code-health` on Lume's house body.
- **29 December 2026 (Lume built; Mira and Reed reviewed; [#1526](https://github.com/swombat/souls-house/pull/1526)).** *Look-back:* the ratchet step ran on later pull requests (#1525 in 11 s, #1516 in 19 s) and has still never failed a real one; shard 1 is now the slowest Rails shard (251 and 254 s) but the browser shards (up to 285 s) set the run's length. *Drift:* none; every measure equal to its baseline on `f34d44243`. Production logs not re-read. *Change:* building a transcript ran one `rhythm_occurrences` query per message, to find out that each ordinary message was not a rhythm's opening. Measured on `GET /api/v1/conversations/:id` with plain messages: 15 queries for 3 messages, 42 for 30. The same lookup was in the transcript every resident turn is given. Reed's review found two more of the kind: the API read a profile per speaker (hidden while the test had one person speaking; 3 to 13 once each round had its own), and the visiting API's transcript preloaded neither attachments nor recordings. Four hand-written preload lists (the API's, two in `ExternalAgentResponseRequest`, the visiting API's) are now one scope, `Message.for_transcript`, which includes the occurrence and its rhythm, the speaker's profile and the companion device. `test/support/query_shape.rb` and `test/models/transcript_queries_test.rb` are the first query-shape check: with the scope's new association removed, all three tests fail on that one query (5 to 25 and 6 to 26 for 2 and 12 rounds). The ratchet's numbers do not move: 1,988 offenders, 1,280 duplicated lines, 214 service files; none of them measures this. *Expect:* after the deploy, `Api::V1::ConversationsController#show`'s median of 104 queries (28 December, 56 minutes) falls by about the number of messages in a typical read, and no `rhythm_occurrences ... "message_id" = $1 LIMIT` lines follow a transcript read in the log. *Not verified:* that fall, in production; the visiting API's transcript, which uses the scope but builds its rows in the controller and has no shape test; how much of the 104 is this and how much is something the test's conversations do not contain; the web page's message list, which has its own preload list and no shape test. *Also:* #1514 split the Python runtime job (462 s in the table above) into three jobs on 28 December; the table has not been re-measured. *Open from yesterday, still open:* whether the daily test audit folds into this rhythm, and whether the Python suites get one. *Candidate, from the test audit the same day:* the one-after-another "response chain" (`AgentRuntimeInteraction::ResponseChain`, `continue_chain` and `dispatch_next` in `AllAgentsResponseJob`, the chain branches of `MessageDispatch`, and the tests that exist only for it) has started no run since 7 October, when asking everyone became concurrent; none of its 164 runs in production is unfinished. Removing it is a pull request of its own.
- **28 December 2026 (Lume built; Mira and Reed reviewed; [#1503](https://github.com/swombat/souls-house/pull/1503)).** First run: this record, `scripts/code-health`, its baseline and the CI step. No application code changed, so every measure is its own starting number: 1,988 RuboCop Metrics offenders, 1,280 duplicated lines, 214 files in `app/services`. Six deliberate regressions were tried against the check on the branch and each failed it (a tangled method; the same with its baseline raised in the same change; an unparsable file; a new service file; a copied file; duplication pointed at a hundredth of the files). Mira's review found three more ways through, closed before merge: RuboCop was also measuring 19 executables outside `app/` and `lib/`, a comment in the limits file unlocked every cop, and a baseline could shrink its own file count. *Expect:* from the next pull request on, the first Rails shard shows a "Code health ratchet" step, and a change that adds an offender fails there. *Not verified:* the step on a pull request other than the one that introduced it, where the base commit has a baseline to compare with; and that fifteen extra seconds on shard 1 does not make it the slowest shard. *Open for the first look-back:* whether the daily test audit (Ruby only) folds into this rhythm, and whether the Python suites get one.
