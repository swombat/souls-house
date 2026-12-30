# GitHub deployment buttons

Four manual Actions deploy **Rails**, **Chaos**, **both** (Rails first), or
**Rebuild residents**. Select `master`, press **Run workflow**.

**Rebuild residents** (`runtime`) rebuilds resident images from souls-house
master but keeps the Chaos revision the residents already run, read from the
`house.souls.chaos-ref` label of each resident's current image. Use it to ship
`agent-runtime/` changes (helpers, hooks, entrypoint) without adopting an
unreviewed Chaos release. It never asks upstream for a newer build. It refuses
when residents run different revisions, and it refuses before restarting anyone
if the rebuilt `chaos --version` differs from any running one. **Update Chaos**
remains the only button that moves Chaos, always to the newest published
mainline build; it does not read `agent-runtime/chaos-ref`. When it moves
ahead of `agent-runtime/chaos-ref`, both the run summary and **Site Admin →
Deploy** report the drift; bumping `agent-runtime/chaos-ref` on `master`
ships with Rails alone without triggering **Rebuild residents**. No home computer or additional approval
is needed. The host resolves latest master / latest published mainline Chaos
once and records exact revisions. A green result means verification completed,
not merely that the request was accepted.

### Automatic rebuilds after a merge

A merge that passes CI deploys Rails on its own (`deploy-rails-on-green.yml`).
After Rails is healthy, the host compares `agent-runtime/` at the deployed
commit with the commit the residents' image was last built from
(`/var/lib/house-deploy/runtime-source.json`, written by every runtime build
once its image passes its checks; hosts without that file fall back to the
newest run that built an image). If anything there changed, or the comparison
can't be made, the receipt says `runtime_rebuild_needed: true` and the same
workflow runs **Rebuild residents** as a second job, bound to the same tested
commit (`runtime expect <sha>`): if master has moved on, the host builds
nothing (superseded) and the newer commit's own deploy decides again. A
Rails-only merge rebuilds nobody. Chaos never moves automatically.

Rebuild residents rolls idle residents straight away and leaves busy ones to
the host's minute sweep. A rebuild whose only unfinished work is busy host
residents (`skipped` equal to `waiting`, nothing `held`) is green; anything
held, a failed births alias, or an unreachable VM is red.

A failed or interrupted rebuild latches rebuilds, Chaos updates and **both**,
but not Rails deploys: the latch moves to `runtime-latch.json` and later Rails
deploys keep shipping. Their automatic rebuild jobs are refused (red) until the
failed job is acknowledged, for example by running Rebuild residents with
`acknowledge_failed_job` set to its id.

A roll the minute sweep attempts after the run has ended can still fail. That
hold lives in `pending-rolls.json` (`held`, or `births_alias_failed`), so the
gate refuses rebuilds, Chaos updates and **both** while it is there, however
many Rails deploys come after. Rails keeps deploying. Acknowledging the run
that owns the queue (its id is the queue's `run`) releases it, once that run
has finished. The gate's check is repeated by the worker under the deployment
lock, because a sweep can hold a roll after the gate admitted a rebuild; the
sweep writes its queue under the gate lock, and never writes back a queue that
was acknowledged during its pass.

Only the `swombat` GitHub account may execute deployments. The shared transport
checks both the original caller (`github.actor`) and the current attempt's
caller (`github.triggering_actor`) before the environment-backed job starts.
Other repository writers can still see and dispatch workflows, but their
deployment job is skipped without receiving credentials. They cannot deploy by
rerunning a previous owner-authorized run either. Use a fresh owner dispatch
rather than rerunning another person's rejected request.

This is an execution guard, not protection against malicious changes merged to
`master`: repository administrators and reviewed mainline workflow code remain
trusted. Keep the master-only environment policy and protected-mainline review
rules in place. Older workflow runs retain their old definition when rerun;
disable reruns of pre-guard deployment runs by deleting those Actions runs
(retain host-side deployment receipts).

The Chaos build channel includes upstream's `build-<sha>` prereleases. The
version-tagged “latest stable” release can be older than the installed runtime.
We require published Linux artifacts on upstream master, verify their checksum
and embedded source revision, and never compile as a fallback. A same-source
checksum verifies download integrity, not publisher independence. GitHub and
upstream release authority remain trusted. Existing SQL migration edits or
removals, divergent history, unknown custom images, or a downgrade require an
operator; this worker does not invent a state migration.
Migration checks compare complete recursive Git trees, rejecting a truncated
tree. They do not rely on GitHub compare's 300-file changed-file limit.

## From inside the app

**Site Admin → Deploy** (`/admin/deploys`) offers the same four buttons. Each
press dispatches the matching `workflow_dispatch` workflow on `master` through
the GitHub API, writes an audit log entry, and follows the run until it
finishes. It uses `credentials.github.deploy_token`, a fine-grained PAT owned by
the deploying account, scoped to this repository only, with **Actions: read and
write** and nothing else. Because the token is that account's, the workflow's
actor check passes, so the token is that account's hand. A site-admin session
can choose *when*, never *what*: the workflows only build `master`. The page
reads the repository from `HOUSE_SOURCE_REPO` (set it in `config/house.env` for
a fork) and warns when GitHub reports the token expiring within 14 days.
Credentials load when the app starts: add the token, then deploy once the old way.

A fork must also replace the upstream login in `deploy-house.yml`'s two actor
checks with its own deploying account. See "Optional: deploy from inside the
app" in `public/self-host.md`.

## Automatic Rails deploys

`deploy-rails-on-green.yml` runs when **CI** completes for a push to `master`.
If CI passed, it calls the same transport with `operation: rails` and
`expected_revision` set to the commit CI tested. The forced command accepts
`rails expect <40-hex sha>`; the worker clones `master` exactly as for a manual
press and deploys only if that clone is the expected commit. Otherwise the job
ends in the terminal host state `superseded` with nothing deployed, and the
GitHub job is red. The newer commit's own CI run deploys it if that run is
green; if the successor skipped (CI not green), production stays put until a
later green master deploys. Queue time behind another deployment can't let an
untested commit through. Treating superseded as GitHub success is the hole in
issue #313: two close merges can both look green while nothing ships.

Chaos, resident rebuilds and **Deploy both** stay manual. Set the repository
variable `AUTO_DEPLOY_RAILS` to `false` to stop automatic deploys. Until the
host is reinstalled with this gate grammar (`sudo ops/deploy/install`),
automatic requests are refused at the forced command and the run fails; manual
buttons keep working.

The Deployments page lists automatic runs beside manual ones. A finished
automatic run shows **deployed**, **master moved on, nothing deployed** or
**not deployed** (the job was skipped), read from the transport's marker steps,
and the commit shown is the tested one from the run name.

## A deploy waits for running VM backups

Switching releases stops the job worker, which cuts off any VM thinning or VM
backup it is running; a cut-off thinning leaves that resident's backups paused
until `Backup::VmThinningRecoveryJob` has taken it over and run it again. So a
Rails deploy builds and pushes the release first, then asks the live house
(`ops/deploy/backup-in-flight.rb`) whether a thinning holds a fresh mark or a
VM backup is pending, and waits while one is, checking every 15 seconds. The
run's step reads **waiting for running backups** and `waiting_for_backups`
lists the resident ids. The limit is `backup_wait_seconds` in `settings.json`
(2400 by default). How the wait ended is kept in `backup_wait`:

- `idle`: nothing was running.
- `waited`: something was, and it finished.
- `limit`: still running at the limit; the deploy went ahead and
  `backups_cut_off` lists who was cut.
- `limit_unread`: a backup had been seen and the house then stopped answering
  until the limit.
- `unread`: the house could not be asked three times in a row and no backup
  had been seen (a first deploy, a web container that is down), so the deploy
  did not wait.

An answer the house could not give counts as unknown, never as idle. The wait
is a best effort: after the last check Kamal still pulls the image and boots
web before it stops the job worker, and a backup that starts in that time is
cut off.

Backups of residents on the house are fenced and waited for. Before its wait
the deploy raises a fence (`Backup::DeployFence`; `backup_fence` in the run:
`raised`, `absent`, `unraised`, then `lowered` or `expires`). While it is up no
house backup claims or pauses a resident: the fence check and the pause claim
share one Postgres advisory lock, and the claim commits on its own connection,
so a backup either claimed first or is refused and busy-retried later. Any
claim counts, however old; a claim is gone only when its backup has unpaused
and released it, or an operator releases it by
`docs/operations/paused-resident-recovery.md`. Claims whose heartbeat
(`touched_at`, every 60 seconds until the unpause is over) is more than 3
minutes old are listed in `stale_pause_claims`: most likely a dead worker's,
and a resident still paused. The fence is lowered after the release switch,
even a failed one, and expires by itself only after the wait limit, a probe
overrun, Kamal's whole timeout and a margin.

**A routine deploy defers rather than cut a backup off.** The run ends in its
own terminal state, `deferred`, with `backup_wait: deferred`, a step beginning
`deferred:`, and nothing deployed. That happens when backups are still running
at the limit, when they can't be read while a job worker runs, when a release
that has the fence can't raise it, or when too little fence is left before the
switch. Deferred doesn't latch the gate: a rerun or the next merge deploys, and
the deploy alarm's grace check says so if production falls behind. In Actions
it is red with the marker step **A backup held the switch, nothing deployed**,
and the Deployments page names it. With no job worker running there is nothing
to cut off, and it deploys. A live release with no fence at all (the one before
the fence shipped) is deployed with the claim wait alone (`backup_fence:
absent`). If Kamal's tools container can't be removed after a failed switch,
the fence is left up to expire by itself (`backup_fence: held`). Every probe is
bounded: the web lookup takes at most 30 s and the Rails runner at most 300 s.
There is no override. A recovery deploy that must go out over a stuck claim
waits until an operator has released the claim by the recovery runbook. A
direct `kamal deploy` from a laptop bypasses this worker, the fence and the
wait entirely.

This lives in the root-installed worker, so it takes effect after
`sudo ops/deploy/install` on the host, not on merge.

### Build caches (#1133)

A successful run, still under the deployment lock and before it reports
success (so the gate never sees a finished run whose unit is still pruning),
requests a trim of each build cache targeting `build_cache_keep_gb`
(settings.json, default 30). This is not a guaranteed ceiling. The two are the
daemon's default builder (runtime images, `docker builder prune
--max-used-space`) and Kamal's local BuildKit container
`buildx_buildkit_kamal-local-docker-container-<digest>0`, where the digest is
of the registry account (Rails images, `buildctl prune --keep-storage`).
BuildKit drops least recently used records first, and the registry cache in
`config/deploy.yml` still holds every Rails layer, so a trim costs build time,
never a build. A run that ends partial, failed or deferred
leaves the trim to the next one; most runtime runs end partial (a busy
resident), so in practice the next Rails run trims.
`sudo /opt/house-deploy/worker.py prune-caches` does the same by hand, when no
deploy or sweep holds the lock.

Before the caches, runtime images (#1352). Each runtime run tags
`<stock_repository>:deploy-<run>` and, with a custom resident,
`<development_repository>:deploy-<run>`. Nothing untagged them until #1352,
and their layers are build cache records shared with the image, which no
cache prune may drop: on 15 Dec 2026 the cache said 138.8 GB with 9.8 GB
reclaimable while 115 runtime tags held 105 GB. A `deploy-<run>` tag is now
untagged (`docker image rm`, never forced) unless its image is used by any
container on the host, named by the sweep queue or a stock alias, named by a
resident's `container_image`, sent to a runner in a queued or delivered
`start_resident`/`check_runtime_trust` or among its last two confirmed starts
(a VM runs an image built here and handed over by ID, and the next roll
inspects that ID here; `runtime-images.rb` reads these for every enrollment,
ignoring health), tagged by one of the two newest runtime runs that ended
success (what residents run now and the last working image before it, which
failed builds after it can't push out), or among the three newest in its
repository (no code rolls back to an older tag; these are for an operator).
If any of those answers is missing, or the sweep queue isn't the shape the
worker writes, every image is kept. A trim that raises is logged as
`{"error": ...}` and never fails a deploy that has already verified. Kamal
already keeps only the last few `souls-house` app tags.

The private log line reads `build caches: {"caches": {...}, "freed_bytes": N,
"images": {"untagged": n, "refused": m}}`. `freed_bytes` is the change in free
space on Docker's filesystem across the whole trim; a cache outcome of `ran`
means only that the prune exited 0. Under `caches`, `default_bytes` and
`kamal_bytes` give `before` and `after` totals for each attempted prune,
including shared records. These are not filesystem savings. The worker asks
the local Docker Engine (API v1.47) and the running Kamal container (`buildctl du`)
for integer sizes; each read has a 15-second timeout. An unavailable reading
is `null`, not zero. No Kamal probe runs if the container isn't running.
Like the fence, these readings require installing the host worker.

## Authority and installation

See issue #144 and the scoped amendment to ADR 0002. Production secrets stay in
root-only `/etc/house-deploy/{house.env,secrets,settings.json,ssh/}`. The
`secrets` file is a deliberately provisioned Kamal secrets file, not extracted
from live containers. The internal Kamal SSH key is separate from the trigger
key. It reaches the deployment host from itself. The tools container uses host
Docker to build; it is not a GitHub runner.

After reviewing `ops/deploy/`, install on the host:

```sh
sudo ops/deploy/install
sudo docker build -t house-deploy-tools:1 ops/deploy
```

A Kamal bump reaches production deploys only through that image build, not on
merge. Kamal refuses a running proxy older than its own minimum, so upgrade the
shared proxy first, then build the image and reinstall the worker together (the
worker names Kamal's builder, which a release can rename).

Provision `settings.example.json` with local installation values; copy the
installation's `config/house.env` and `.kamal/secrets` to the above root-only
paths. Keep the whole SSH directory root-only; provide its `id_ed25519`,
`known_hosts`, and optional `config`. Authorize the internal Kamal key on the
host SSH account, restricted to host-local source addresses where practical.
Never copy a person's general-purpose private key.

In the trigger account's **root-owned** `authorized_keys`, install exactly:

```text
restrict,command="/opt/house-deploy/ssh-command" ssh-ed25519 PUBLIC-TRIGGER-KEY
```

The trigger account must have no additional keys, password login, groups or
sudo rules. Its root-owned forced command exact-matches four verbs plus bounded
job-status lookup. The privileged gate repeats validation and starts one of
four fixed units. It accepts no shell, revision, image, path or unit name.
The account cannot write the wrapper, home, keys, config or status directory.
Root worker scripts are installed explicitly; deploying master does not silently
replace this privilege boundary. Review and reinstall it when changing it. Adding
the **Rebuild residents** button requires re-running `sudo ops/deploy/install`
once, which installs the new gate grammar and the `house-deploy-runtime` unit;
until then the button is refused at the forced command.

Configure GitHub environment **`production-deploy`**:

- **Deployment branches/tags: selected branches**, exactly branch `master`;
  no tag rule, no required reviewer, no wait timer.
- Secrets `HOUSE_DEPLOY_KEY` and `HOUSE_DEPLOY_KNOWN_HOSTS`.
- Variables `HOUSE_DEPLOY_HOST` and `HOUSE_DEPLOY_PORT`.
- **No repository-level copy** of the key. The environment policy, not a
  workflow `if`, stops a branch-modified workflow from reading the credential.
- Verify the SSH fingerprint against the existing trusted operator connection,
  not an unverified `ssh-keyscan` at deploy time.

Changing master or the environment is consequential authority: the app already
has Docker access. A restricted trigger is not protection against malicious
approved source or a compromised repository administrator.

## Completion, interruptions, and ordinary recovery

The host serializes requests. Same-operation requests attach to an active job;
different operations are rejected while it runs. GitHub serializes its own
buttons too. The detached systemd worker survives an SSH disconnect.
Status includes only operation, IDs, state, revisions and progress. Raw logs,
previous resident image/availability metadata and per-resident receipts stay in
`/var/lib/house-deploy/runs/<id>/`, root-only. No raw Kamal log is sent to Actions.
Reconnect with `ssh … "status <id>"`; a network error is not deployment success.

Rails uses Kamal's normal deploy lock, including against manual Mac/Dell deploys.
It skips automatic runtime-build/reconcile hooks, checks web/jobs revisions and
public `/up`, and refreshes Telegram webhooks separately.

Chaos retains previous images and original volumes. Residents roll with one
canary first, then in parallel. The worker tries residents one at a time,
stock ones first, until one comes back healthy on the new image (busy ones are
skipped for the sweep). If that canary fails, nobody else is touched: they are
listed as `untouched` on the queue, and the sweep rolls nobody while the
image has a held failure and no proven canary. After the canary, host
residents roll `roll_concurrency` at a time (settings.json, default 6), and a
failure is held without stopping the others. VM residents all restart at once
(`vm_roll_concurrency`, default 32), each waiting at most ten minutes to be
idle; the first VM failure is raised after every other VM has settled. A
downgrade is refused before anyone is rolled. The minute sweep uses the same
canary-then-pool order.

A host roll (`roll-resident.rb`) holds the house-wide SQL turn gate only to
check the resident is idle and set its roll hold (`agents.runtime_roll_started_at`).
The restart itself runs outside the gate under the resident's own row lock, so
other residents' turns, and other rolls, carry on. While the hold is set,
admission skips that resident: a turn that arrives is queued and delivered
afterwards, not cancelled. A healthy roll clears the hold and dispatches
waiting turns; a failed one switches the resident off (as before) and clears
it. A worker that dies mid-roll leaves the hold set, so that resident's turns
wait for an operator, and a later roll answers `held` instead of taking the
hold over. PostgreSQL ends a roll transaction idle in external Docker/HTTP work
after 90 seconds; per-resident receipts record observed `gate_seconds` (now
the gate part only). This bounds a hung external call, not a claim that every
failure automatically restores a usable resident. No model is invoked,
private memory read, or full-volume snapshot made. Skipped busy residents
remain unchanged: final **partial** is red in Actions.

**Manual runtime operators must take the same host lock:**

```sh
sudo flock -n /var/lib/house-deploy/deployment.lock YOUR-REVIEWED-ROLLOUT-COMMAND
```

Never clear locks while a worker runs. Inspect the fixed units with
`systemctl status house-deploy-{rails,chaos,both,runtime}`. Stopping/cancelling GitHub does
not cancel the host deployment. Host timeout or restart produces `interrupted`,
not success. Failed and interrupted requests block further deployments.
Inspect resident/container state, then clear the latch from GitHub: rerun the
workflow with **acknowledge_failed_job** set to the failed run's host job id
(shown as "Host job" in its summary). Only that exact job is released, and only
once its service has exited; a running or successful job cannot be
acknowledged. No host shell or sudo is needed.

### Upstream migration changes (Update Chaos / Deploy both)

Before restarting anyone, Update Chaos compares every `*.sql` migration file
under a `migrat*` path in the residents' Chaos revision with the new release.
A resident's runtime refuses to open its database if a migration it already
applied is missing or different, so an edited, renamed or deleted migration
would take every resident down mid-rollout. Additions are always fine.

When it refuses, the run summary lists each change as `path@blob`, where blob
is the version residents have. If you've reviewed them (e.g. a deleted file
from a crate the binary never linked), rerun **Update Chaos** with:

- **acknowledge_failed_job**: the refused run's host job id
- **accept_migrations**: the listed entries, comma-separated, unchanged

Only the listed entries are accepted, each at that exact blob. Anything else
still stops the rollout. The acceptance applies to that run only and is
recorded in its status.

First used 2026-10-14: seuros/chaos#110 deleted the never-linked
`chaos-daemon` crate (`srv/daemon/migrations/001_init.sql@1cbbda87…`).

A failed resident recreation is left inactive/paused for operator repair, with
its image reconciled to Docker's actual image when the container can be inspected. Its
previous image and flags are recorded before changes. Rolling back a binary
does not reverse a schema migration; do not automatically boot an older binary
against migrated state. Existing GitHub/restic backups remain the recovery
system. There is no automatic full-volume backup ceremony here.

## Tests

```sh
python3 -m unittest discover -s test -p host_deploy_test.py
bash -n ops/deploy/install
```

Tests use temporary directories and fake subprocesses, never production
credentials. Provisioning verification must also exercise a rejected command,
master-only secret policy and a real GitHub request through final health checks.
