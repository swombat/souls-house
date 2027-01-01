# Cloud resident hosting: foundation

Scope: [issue #140](https://github.com/swombat/souls-house/issues/140).
The intended first topology is one Hetzner Cloud VM per resident, not a
dedicated physical server per resident. Pooling is deferred.

## Present boundary

`AgentPlacement` records a resident's backend (`local` or `hetzner_cloud`),
state, provider server ID, future runtime endpoint and generation. The database
allows one placement per resident and one resident per non-null provider server
ID. The owning account is the resident's account; this introduces no new
cross-account interface.

- **No record:** today's local runtime, unchanged. There is no backfill.
- **Local, ready:** today's local runtime, explicitly recorded.
- **Any other placement:** unavailable to today's runtime. No fallback to local
  Docker or the old `Agent#endpoint_url`, even if the remote record says ready.
- Nothing creates placements automatically or offers them in the UI.
- No credentials belong in these records. The HTTPS endpoint is reserved
  metadata, not yet an authorized network destination.

`Agents::RuntimeLocation` reads the current persisted placement rather than a
potentially cached missing association. `Agents::Resources` applies that guard
before local Docker ownership checks, including the legacy production namespace.
Provisioning/startup, endpoint resolution and backup environment construction
also refuse unsupported placement.

Queued turns recheck placement at admission and immediately before submission:
their stored endpoint is not continuing permission to start work. Already
admitted turns use the existing cancellation-tombstone path on refusal, retaining
capacity until the old runtime confirms cancellation. Polling and containment of
already accepted work remain possible at its original endpoint.

This is **not fencing or a movement protocol**. A lookup and subsequent I/O are
not atomic; existing operations may already be in flight. `generation` is only
reserved metadata and is not yet enforced by any runner. Do not change a live
resident's placement to move it. Do not delete a remote placement to “retry”:
absence deliberately means legacy local. `retired` preserves an explicit
unavailable record.

## Integration still needed

1. Explicit hosting entitlement and approved server/image/location allowlists.
2. Durable procurement operations: reconcile unknown create outcomes before
   retrying; record ownership and provider action completion.
3. Bootstrap and a narrowly authenticated runner. Separate administrative
   authority from the resident's environment; no resident Docker socket or
   Hetzner project token.
4. Remote runtime endpoint enrollment and dispatch/lifecycle integration.
   HTTPS syntax validation is not host identity verification or an SSRF policy.
5. Remote backups, verified restore, private provider-state exclusions and a
   real single-writer cutover/fencing protocol.
6. A disposable, bounded-spend live pilot with separately approved credentials.

House-funded inference already has its own gateway and grant ledger; see
[house-funded inference](house-funded-inference.md). Its token entitlement does
not grant a VM or collect a paid hosting subscription.

## Testing and rollback

Use synthetic placement rows and mocked I/O, in the isolated Rails test
environment. Test missing/explicit-local compatibility, remote/non-ready refusal,
fresh lookup after a cached absence, unique database constraints and endpoint
validation. No Hetzner key or running VM is needed.

The migration is additive and creates no records. Existing residents require no
restart. This code is not a production rollout or approval to buy capacity.
Once real remote placements exist, reverting to code that ignores placements
would be unsafe; rollback must preserve the refusal boundary. The foundation
creates no such production placements.

## Host runner enrollment (pilot telemetry, #192)

A VM ordered for the pilot runs a small host runner
(`host-runner/souls_house_runner.py`) that **dials out** to Rails. This is a
deliberate, bounded deviation from the architecture page, which has Rails
calling the runner over a private network. It covers enrollment and telemetry
only; the transport for resident turns is still undecided.

- **Boot.** Procurement renders cloud-init with `RunnerUserData.render` and
  sends it in its single create request. The document installs Docker (daemon
  and `docker-cli`, which Debian 13 packages separately),
  `python3-cryptography` and nftables, embeds the runner source, and writes a
  0600 config holding the one-time enrollment token. That token is the only
  secret in it.
- **Token.** `RunnerEnrollment.mint!` is called inside procurement's create
  intent transaction. It stores only the SHA-256 digest and a 24-hour expiry.
  There is no re-mint. A lost plaintext or an expired token means operator
  review.
- **Enrollment.** `POST /api/v1/host_runner/enrollment` is signed with the
  key it asks Rails to pin, which proves possession. Until procurement calls
  `confirm_provider_server!`, the answer is 202 and the token is not burned.
  After that, the reported Hetzner server ID must match. A repeated request
  with the same key is answered "already enrolled", which is how a lost reply
  recovers. A different key is refused.
- **Signing.** Ed25519 over `souls-house-runner-v1`, method, path, the body's
  SHA-256, the runner ID, the timestamp and a nonce. The runner uses Debian's
  `python3-cryptography` and Rails uses Ruby's OpenSSL. No crypto is
  hand-written. Rails allows ±120 s of skew, caps bodies at 64 KB and rejects
  reused nonces through a unique index.
  `test/fixtures/files/runner_signature_vector.json` is produced by the Python
  runner and verified by Rails, which pins the format in both languages.
- **Heartbeats.** `POST /api/v1/host_runner/heartbeat` is signed with the
  pinned key and stores a fixed list of host facts. Health is derived from
  heartbeat age and lapses on its own.
- **What it cannot do.** Without `"commands_enabled": true` in its config the
  runner knows two actions, `report_facts` and `heartbeat`, and refuses
  anything else locally. Enrollment and health never make a placement ready or
  permit dispatch.
- **Network.** Host input is dropped except loopback, established traffic,
  ICMP and SSH. SSH uses the souls.house management key so Mira and Lume can
  administer customers' VMs; it is not Daniel's offline recovery key. Rails holds
  only the public half or its Hetzner key ID. Rails stays root-equivalent over
  the VM through the Hetzner project token (rebuild, rescue, user_data at
  create). The firewall limits the network, not Rails.

`RunnerEnrollment` is separate from procurement's states. Provisioned is not
enrolled, enrolled is not healthy, and healthy is not runtime-ready.

## Command channel (#238)

The transport for resident turns stays **dial-out** (Mira's shape check on
#238): Rails never calls the VM.

- **Commands.** `RunnerCommand` rows belong to one enrollment, its placement
  and the placement generation they were issued under. The payload is
  encrypted at rest and dropped once the runner answers. Kinds:
  `start_resident`, `stop_resident`, `submit_turn`, `turn_status`,
  `cancel_turn`; the runner refuses anything else locally.
- **Delivery.** `POST /api/v1/host_runner/commands/next` (signed like a
  heartbeat) returns at most one command at once, the oldest queued, or one
  delivered but unanswered for `REDELIVER_AFTER`. Commands from an older
  generation are refused by Rails and by the runner.
- **Answers.** `POST /api/v1/host_runner/commands/:id/result` accepts only a
  delivered command of this enrollment. The first answer wins. Outcomes are
  `done`, `failed`, `refused` or `unknown`; anything else is recorded as
  `unknown`. `done` for `submit_turn` is the trigger's answer, not turn
  completion.
- **Restarts.** The runner writes an in-flight marker before running a command
  and remembers every answer by command id. A redelivery is answered from
  memory, and a command interrupted by a restart is answered `unknown` and
  never run again. A turn in that state is reconciled by its dispatch id.
- **What runs on the VM.** `docker create` comes from a fixed template that
  mirrors `Agents::Sandbox#run_container!`: named volumes, a private bridge
  network, no published ports, no host mounts, no Docker socket. Rails supplies
  values, never flags. Images are pinned by image ID and fetched from the
  house (see below). Resident env
  keys are allowlisted (house inference only, no provider keys) and written to
  a `0600` env file, never to argv. Turns are relayed to the resident's
  trigger server on the private bridge.

## Remote dispatch (#238 part 2)

A resident on a VM is dispatchable only when its placement is `hetzner_cloud`
and `ready`, asynchronous turns are on, and the placement has a live, healthy
runner enrollment (`Agents::RemoteRuntime.dispatchable?`). Then:

- `Agents::Endpoint.url_for` returns `runner://<enrollment id>`. The house
  never calls that; the synchronous trigger path refuses it outright.
- `ResidentTurn` admits the turn as it would a local one, and
  `ResidentTurnPollJob` reconciles it unchanged through `RemoteTriggerClient`,
  which turns `turn_status`, `submit_turn`, `cancel_turn` and console
  containment's `resolve_turn` (#1056) into RunnerCommands. An unanswered command is reused, not duplicated. Anything but
  the resident's own answer (runner failed, refused, unknown, or silent) comes
  back as a 5xx and is retried; only the resident's trigger server can produce
  the 404 that licenses a submission. A turn recorded against a replaced or
  revoked runner is never sent to another one.
- Health is the runner's heartbeat plus the last lifecycle command it carried
  out being a successful `start_resident`. Cold-start and cleanup never touch
  local Docker for a VM resident.
- Starting and stopping are operator actions: `Agents::RemoteRuntime.start!`
  (the resident's local image, pinned by image ID) and `stop!`. Only
  house-inference residents with native homes can run on a VM; the
  environment is the house's own values with the public origin.
- A ready VM placement needs its `provider_server_id` but no
  `runtime_endpoint`: nothing calls the VM.
- VMs are ordered with the command channel off unless the credentials set
  `hetzner_cloud.runner_commands: true`.

## Resident images come from the house (#238 part 3)

Resident images are built on the house host and pushed to no registry, so a
VM gets its image from the house. `start_resident` pins the image by **image
ID** (`sha256:<64 hex>`, the hash of the image config, which `docker load`
reproduces exactly). The runner fetches it with a signed
`GET /api/v1/host_runner/images/sha256:<id>`. Rails serves it only while this
enrollment holds a delivered, unanswered `start_resident` naming exactly that
ID in the placement's current generation, and streams `docker save` of that ID.
The runner pipes it into `docker load`, refuses to run unless the image is then
present under that exact ID, and skips the fetch when it already has it. No
registry, no registry credential, nothing in cloud-init.

Not in this slice: moving an existing resident's data (backup, restore,
single-writer cutover) and real residents. Console containment on a VM came
later (#1056): `resolve_turn` closes the VM's ledger first, and a runner that
refuses it leaves the house's reservation in place.

## Deploys reach VM residents (ops/deploy)

"Update Chaos" and "Rebuild residents" roll residents on their own VMs as
well as those on the house host. The host worker builds and checks one stock
image as before, then, after the host residents, rolls each active VM
resident through its runner (`ops/deploy/roll-vm-resident.rb`):

- **What it runs now.** The image ID in the runner's own answer to its latest
  finished `start_resident`, not whatever the resident's tag on this host now
  points to. That image is still on the host (built here, handed over by ID),
  so its Chaos source label and version are read from it. The single-revision
  and no-downgrade rules cover VM residents too.
- **Restart.** Only between turns, under the turn gate: the resident's image
  is set to the new tag and `begin_refresh!` queues its start pinned by the
  built image ID. Turn admission stays held until the runner answers.
  If the tag resolves to any other ID, nothing is sent and nothing changes.
- **Healthy** only when the restart settles done and the runner confirmed the
  exact new image ID. Every refresh (deploy or credentials) records the image
  ID it sent, and `settle_refresh!` (the deploy's polling and the background
  sweep alike) releases turns only for a done answer naming exactly that ID.
  A done answer naming another image or none is a failed restart. Its
  recovery is pinned to the recorded ID, never to whatever the tag says now. A failed start gets the refresh's one recovery. If that
  fails too, or no answer comes within `vm_restart_wait_seconds` (default
  3600, as the VM fetches the image first), the run fails, the stock alias
  does not move, and turns stay held for an operator.
- **Skipped**, so the run ends partial: a VM resident that is busy past
  `idle_wait_seconds`, or not reachable (placement not ready, birth not
  finished, runner silent, or no confirmed start).
- Exception: if there is no host resident and every VM resident is
  unreachable, no running revision is known, so the run fails (closed)
  rather than ending partial.
- Inactive VM residents (retired throwaways) are left alone. A custom
  (development) runtime is never sent to a VM.

Not covered: the runner program itself (`host-runner/`) still ships only with
a VM's user_data, so a runner change reaches existing VMs only by rebuilding them.

## Spare servers (eRyZBY)

Hetzner's larger shared types are on sale for minutes at a time, so the house
buys them when it sees them. `HetznerAvailabilityCheckJob` (every five
minutes) hands the answer it just got to `SpareServers.replenish!`, which
orders, per type:

    residents waiting for the type + the type's spare target
      - spares of that type held or on order

A resident is waiting when it is ready on its own server, its plan in force
names a bigger server type than its provisioned purchase, and no cleanup has
been asked for. A spare is a `CloudProcurementOperation` with
`purpose: "spare"`: no placement, no requester, no runner enrollment and no
user_data. Its server carries the placement label `spare`. It goes through
the same one-create-request, reconcile-never-retry path as every other
purchase and becomes `provisioned` once Hetzner says it is running.

Limits, all in Site Admin > Settings > Spare servers and all 0 by default:

- `spare_server_limit`: the most spares that may exist or might exist
  (every unresolved spare purchase counts). 0 switches buying off.
- `spare_cx23_target`, `spare_cx33_target`, `spare_cx43_target`: how many
  of each to keep beyond those residents are waiting for.

Counting and planning happen in one transaction under the procurement
admission lock. A refused order (stock that was gone) is settled as refused,
and that type and location are skipped for 20 minutes.

Hetzner's stock flag is not trusted as a verdict. On 2026-11-15 it had CX23
and CX33 unavailable everywhere while the house bought one of each. So when
the house is short of a type and no allowed location is flagged, it tries
one location per check, the one tried longest ago. A refusal with
`resource_limit_exceeded` is the Hetzner project's own server limit, not
stock: all spare buying then rests for an hour, and the Site Admin card says
so. Any approved EU
location is used: a resident moves onto a spare by disk copy, so it has no
location to match.

Every check first recovers what a stopped worker left: a spare still
`planned` is submitted (the one-shot claim sends at most one request), and a
spare left settling with no reconcile for three minutes gets its reconcile
job again. Neither sends a second create for an uncertain purchase.

`bin/rails vm:spares` prints the state; with `RELEASE=<cpo-id>` and
`REQUESTED_BY=<site admin email>` it deletes one spare.

Debian installs security updates on a spare but never reboots it, and there is
no runner for `KernelReboot` to ask. `EmptyServerRebootJob` reboots every
running server with nobody on it on Sundays
(`CloudProcurementOperation.with_empty_server`: spares, and a server whose
resident was brought back to the house). It holds the purchase's row lock, the
one a move takes, until Hetzner has accepted the reboot. Don't put
`Automatic-Reboot` in a spare's user_data instead: a server keeps its user_data
through a rebuild, so cloud-init could switch it on for the resident who moves
in, and reboot them mid-turn (not tested).

Nothing in this section puts a resident on a spare. That is the move, a
separate step.

## Moving a resident to another server (eRyZBY)

`Agents::ServerMove` moves a resident from the server it runs on to a spare,
by disk copy. Hetzner will rarely resize a server in place when the larger
type is short, and a spare is a server the house already owns.

    hold turns -> shut the old server down -> snapshot its disk ->
    switch the house's records to the new server -> rebuild the new server
    from the snapshot -> its runner reports from the new server -> moved

Why a copy is enough: the runner reads its server id from Hetzner's metadata
service on every report, and the house accepts a report only from the server
the enrollment expects. The copy, started on the new server, reports as the
new server with the same runner key. Nothing else on the disk names the
server. The resident's container starts with the machine, as after a reboot.

One `VmServerMove` row per attempt holds both servers, the snapshot, the
provider actions and the phase. `VmServerMoveJob` steps it every 20 seconds;
`VmBirthSweepJob` restarts one left with no job. Each step reads the
provider before asking for anything, so a crash repeats nothing: a snapshot
is adopted by its label, a rebuild by the server's action history.

What holds:

- The old server is powered off and never changed. Its purchase becomes
  `move_source` with no placement; the spare's purchase becomes the
  placement's. Until `release!`, going back is: power the new server off,
  switch the records back, power the old one on. A failure in any phase, or
  a phase past its deadline, does that by itself.
- Only one of the two servers is on at a time. A server that came on anyway
  is refused by the house (server mismatch).
- A move starts only for an idle resident (the kernel-reboot idle check,
  under the turn admission gate), with a verified backup from the last 26
  hours. While it is open the resident's turns wait in the queue.
- A reporting runner is not a working resident. The move is finished only
  when a `start_resident` sent after the new server's first report comes
  back done and running: the runner keeps the home volumes and answers only
  after the resident's authenticated `/health`. Going back is confirmed the
  same way.
- Backups and kernel reboots are not admitted while a move is open.
- The proof that the resident answered belongs to one boot: a start sent
  before the server's current boot began is sent again.
- Going back always takes the old server to off first, unless this move has
  itself seen it off: no marker can prove a shutdown was never sent.
- Nothing is deleted before a site admin releases the move. A release needs
  the server reporting from where the move left the resident, the resident's
  own answer to a start sent for that release (the first release call sends
  it and refuses; the answer the move was verified by is never reused, since
  a resident can stop without its server restarting), and a verified backup
  taken since the move settled and since that boot. The backup protects the
  home; it is not evidence the resident is up (a backup succeeds for a
  stopped container).
  It is claimed in the database first (phase `releasing`), which shuts out
  going back; it deletes only the purchase this move's own switch set aside
  (recorded on the move then, `set_aside_operation`), and the snapshot. A release
  cut short is finished by the job or the sweep. After a release the move
  cannot be undone.
- A disabled account's settled move is released without those checks: a
  disabled account keeps no servers.

Operator commands:

    bin/rails "vm:move[<agent id>]" REQUESTED_BY=<admin email>             # dry run: every gate
    bin/rails "vm:move[<agent id>]" REQUESTED_BY=... MODE=apply [TARGET=<cpo-id>]
    bin/rails vm:moves                                                      # the newest ten
    bin/rails vm:moves RELEASE=<vsm-id> REQUESTED_BY=...                    # delete old server + snapshot
    bin/rails vm:moves REVERT=<vsm-id> REASON=... REQUESTED_BY=...          # back to the old server

Not built: a button in Site Admin, moving to a smaller disk, and using a
spare for a new resident's birth (a spare has no runner until a disk with
one is copied onto it).

Seen against Hetzner on 2026-11-15 (a throwaway resident's CX23 copied onto
a spare CX23 by hand): shutdown took 9 s and the action is `shutdown_server`;
a snapshot of 2.4 GB took 27 s (`create_image`), with the server `off`
throughout; the rebuild took 27 s (`rebuild_server`, no root password
returned), the server going `rebuilding` then `running`. On the copy:
cloud-init finished, the hostname became the spare's, the firewall, Docker
and the runner were active, the resident container was up, the metadata
service gave the new server id, and the runner's config was intact. The
house refused the copy's reports (server mismatch) while its records still
named the old server. Power actions are `stop_server` and `start_server`.
Not yet seen: the disk growing when the new server's is bigger.
