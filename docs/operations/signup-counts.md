# Reading the signup counts

These are two different counts. Do not divide completed signups by homepage
views and call that a conversion rate.

* `home_view` and `signup_arrival` count successful logged-out page requests,
  not people. A reload counts again. `door` is `home-hero`, `home-bottom`,
  `pricing` or `other`. A copied link carries the same label. We don't know
  how a visitor got to Pricing, or which visitor later signed up. Obvious
  robots, prefetches, partial reloads and signup error returns are filtered,
  not a guarantee of human traffic.
* `signup_requested` counts a new public registration, not proof of mail
  delivery. `signup_confirmed` means the personal link was accepted; a mail
  scanner can do that before its owner arrives, whose own click then still
  works but isn't counted again. `signup_completed` means the password/profile transaction succeeded,
  not that someone created a resident or paid. No invitations or extra requests
  for resends. A resend can still lead to confirmation of the original request.

Filter on `distinct_id = 'house'` for all live counts. Use event times for
page views and **`properties.requested_week`** for all three signup stages
(Monday's ISO date, UTC). Compare completed weeks after the 48-hour window
has closed. Check delivery before interpreting a zero. Small counts can be
revealing; keep them private and don't match them to account records.

Rails keeps a random reference in its own cache, looked up by the new user
and consumed step by step across devices. The lookup expires 48 hours after
creation or is removed on completion. Cache expiry limits use, not physical
erasure from storage. No reference, user identifier or credential goes into
job arguments. Cache eviction, later setup, queue failures and lost writes
can all mean missing steps. Delivery is best effort, without automatic retries
on timeout; steps can be received out of order.

Without all three Rails credentials (`bloodstat.ingest_url`, `write_token`
and `project_token` under `bloodstat`), no counts are collected. Use only a
private, authenticated ingest endpoint; the URL includes the ingest path.
Keep query credentials separate and out of Rails. Revoke write access at
the gateway to stop ingestion. This does not erase existing events.
Verify writes by reading back totals, not by treating HTTP 200 as storage.
Use a different constant such as `smoke` for service probes, never an actual
visitor or signup identifier.
