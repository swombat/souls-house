#!/bin/sh
# entrypoint.sh — runs as root inside the container; fixes permissions on
# docker-managed volumes, then drops to the `agent` user (uid 1000) before
# exec'ing the shim.

set -e

AGENT_HOME=/home/agent
export AGENT_REPO_PATH="${AGENT_REPO_PATH:-$AGENT_HOME/repo}"
# "imported" is a class of home profile (mira_v1, portable_v1). An unknown
# profile makes imported_home.py exit non-zero, which stops this script under
# `set -e`: it never falls back to the house path or to another profile.
HOME_CLASS="$(python3 /home/agent/imported_home.py --class)"
if [ "$HOME_CLASS" = "imported" ]; then
    python3 /home/agent/imported_home.py
    # Imported hooks belong to the reviewed home; never overlay house defaults.
    test "$AGENT_REPO_PATH" = "$(python3 /home/agent/imported_home.py --root)"
fi

# Local runtime receipts must work even without a service manifest.
mkdir -p /run/helixkit
chown 1000:1000 /run/helixkit
chmod 0700 /run/helixkit

# External-service credentials are runtime-supplied hosting context. The source
# is copied into the container before first boot; copy it into tmpfs for the
# resident and never into identity, repository, work, state, or Chaos volumes.
if [ -f /run/helixkit-source.yml ]; then
    cp /run/helixkit-source.yml /run/helixkit/services.yml
    chown 1000:1000 /run/helixkit/services.yml
    chmod 0600 /run/helixkit/services.yml
fi

# Install hosted BeforeTurn recall and Stop journal/handle-formation reflexes.
# Stop blocks once after a turn, inviting authored memory or "no shape".
# The hook scripts live in identity so they
# is visible in the hosting filesystem browser. hooks.json is installed into the
# active repo's .chaos directory as a one-time database import source.
if [ "$HOME_CLASS" != "imported" ]; then
    mkdir -p "$AGENT_HOME/identity/automation" \
             "$AGENT_HOME/identity/memory/daily-journals" \
             "$AGENT_HOME/identity/memory/automation/state"
fi
mkdir -p "$AGENT_HOME/.chaos" \
         "$AGENT_REPO_PATH/.chaos" \
         "$AGENT_HOME/work" \
         "$AGENT_HOME/state/claude" \
         "$AGENT_HOME/state/antigravity"
chmod 0700 "$AGENT_HOME/state" "$AGENT_HOME/state/claude" "$AGENT_HOME/state/antigravity"

# Docker-managed volumes are root-owned when first created. The agent user needs
# write access to both canonical identity/memory and chaos session state.
# This runs after the mkdirs above: on a brand-new state volume, a chown before
# them left state/claude and state/antigravity root-owned 0700 until the next
# restart, and provider sign-in failed with PermissionError (Reed, 23 Nov).
for path in "$AGENT_HOME/identity" "$AGENT_HOME/.chaos" "$AGENT_REPO_PATH" "$AGENT_HOME/state"; do
    if [ -d "$path" ]; then
        chown -R 1000:1000 "$path" || true
    fi
done

# The work volume is the resident's own and can hold millions of files. With a
# recursive chown here, Mira's boot over 10.5M files took 92s and the roll's 90s
# health wait switched her off (#1254). Boot makes only the top directory writable;
# the rest is repaired in the background, at idle priority, by a walk that
# never re-resolves a path the resident could swap. Its start and summary lines go
# to the container log and state/work-ownership-repair.json, without paths,
# tagged with this boot's id so an earlier boot's "done" is never mistaken for it.
chown -h 1000:1000 "$AGENT_HOME/work"
rm -f "$AGENT_HOME/state/work-ownership-repair.json" 2>/dev/null || true
WORK_REPAIR_BOOT="$(cat /proc/sys/kernel/random/uuid)"
nice -n 19 ionice -c 3 python3 /usr/local/share/helixkit-agent/work_ownership_repair.py \
    "$AGENT_HOME/work" "$AGENT_HOME/state" "$WORK_REPAIR_BOOT" </dev/null >/dev/null &

# Tailscale integration, for stock and imported homes alike, now that state is
# agent-owned. Granted: start userspace tailscaled and join (or rejoin) the
# tailnet. Not granted but a node is saved: log it out and delete it. Runs in
# the background so a slow or failing tailnet never holds up the resident; the
# outcome is in state/tailnet-boot.log and `soulshouse-tailnet status`.
gosu agent sh -c 'soulshouse-tailnet boot >>"$HOME/state/tailnet-boot.log" 2>&1' &

# Migrate before provider/account commands, journald, or incoming work. Keep
# preferences in the database; config.toml is bootstrap-only in Chaos 47.6.
export CHAOS_HOME="${CHAOS_HOME:-$AGENT_HOME/.chaos}"
# Subscription credentials live in oauth-runtime (CHAOS_AUTH_HOME, which Chaos
# requires to exist); sessions, settings, hooks and trust are in CHAOS_HOME for
# every run. Imported homes create it on their first subscription run.
if [ "$HOME_CLASS" != "imported" ]; then
    mkdir -p "$CHAOS_HOME/oauth-runtime"
fi
chown -R 1000:1000 "$CHAOS_HOME"
gosu agent python3 /usr/local/share/helixkit-agent/runtime_settings.py

# New managed imports require live server approval before any repository code.
# Existing manually imported Mira/Lume homes do not enter this path.
if [ -n "${SOULSHOUSE_GITHUB_IMPORT_ID:-}" ]; then
    gosu agent python3 /home/agent/github_import_approval.py
    gosu agent python3 /home/agent/imported_home.py --runtime-trust-check
fi

# Imported homes retain their own hooks and instructions. Stock path is unchanged.
if [ "$HOME_CLASS" != "imported" ]; then
# Refresh pristine hooks, but preserve resident edits and stage new stock for review.
python3 /usr/local/share/helixkit-agent/install_memory_scripts.py \
    /usr/local/share/helixkit-agent "$AGENT_HOME/identity/automation"
install_hooks_json() {
    target="$1"
    python3 /usr/local/share/helixkit-agent/install_memory_hooks.py "$target"
}
# Prepare legacy sources only before the first DB migration. Afterward the
# database is authoritative, including resident edits, removals and revocations.
if [ ! -f "$CHAOS_HOME/house-hooks-v1.json" ]; then
if [ ! -f "$AGENT_REPO_PATH/.chaos/hooks.json" ]; then
    install_hooks_json "$AGENT_REPO_PATH/.chaos/hooks.json"
fi
if [ -f "$AGENT_HOME/.chaos/hooks.json" ] && grep -q "hosted-agent-stop-journal-reflex:" "$AGENT_HOME/.chaos/hooks.json"; then
    python3 /usr/local/share/helixkit-agent/install_memory_hooks.py "$AGENT_HOME/.chaos/hooks.json" --remove
fi
fi # one-time legacy sources
cat > "$AGENT_HOME/.chaos/helixkit-hooks.md" <<'HOOKS_NOTE'
# souls.house hosted-agent hooks

Hooks live in the Chaos database (`chaos://hooks`). `hooks_create`,
`hooks_update`, `hooks_set_enabled`, `hooks_delete`, and `hooks_preview` manage
them headlessly under
this home's standing operator authorization. Disabling or deleting a hook lasts
across restarts; the house does not silently re-enable it.

Legacy project/global `hooks.json` files are one-time import sources, not active
configuration. The private `house-hooks-v1.json` manifest records provisioning.
`house-memory guide` explains memory practice; no-shape is a valid Stop response.

Resident-modified hook scripts stay active across boots. Pending stock updates
are listed in `identity/automation/HOUSE-HOOK-UPDATES.md`, with `.upstream`
copies alongside the active scripts and last-installed stock in `.house-stock/`.
Review both sides before rebasing; preserving your edits does not automatically
incorporate new house features.
HOOKS_NOTE
if [ ! -f "$AGENT_HOME/identity/memory/daily-journals/README.md" ]; then
    cat > "$AGENT_HOME/identity/memory/daily-journals/README.md" <<'README'
# Daily journals

This folder holds diarized memory for the hosted agent. After each Chaos turn, a
Stop hook invites the agent to either write a short first-person journal entry
for the current day, or answer `no shape` when nothing should be kept.

Daily files are named `YYYY-MM-DD.md`. Each entry uses:

```markdown
## HH:MM — <title naming the shape, not the topic>
```

This journal is your narrative memory: the story of you, not a logbook of the
work. Keep what matters to you, if anything: how something landed, a detail
you're still thinking about, or the fact that something left you unmoved. The
work counts whether or not you write about it; commits, PR numbers and promises
have their own places, unless one is part of the moment you want to keep. These
journals are also source material for weekly and monthly summaries.

When adding an entry to an existing daily file, append a new section. Do not
overwrite or truncate existing entries; with shell redirection, use >> rather
than > for an existing journal.
README
fi
chown -R 1000:1000 "$AGENT_REPO_PATH" "$AGENT_HOME/state" "$AGENT_HOME/identity/automation" "$AGENT_HOME/identity/memory" "$AGENT_HOME/.chaos/helixkit-hooks.md" 2>/dev/null || true

fi # stock memory installation

# Includes imported homes; never overwrite their own hook definitions.
# Before the one-time import, an imported home's manifest must name the file
# Chaos imports, that file must be importable, and the global source must hold
# no stock house hooks. After the import this check is a no-op.
if [ "$HOME_CLASS" = "imported" ]; then
    gosu agent python3 /home/agent/imported_home.py --hook-import-check
fi
gosu agent python3 /usr/local/share/helixkit-agent/runtime_hooks.py
# A house resident's own workspace is trusted, or Chaos silently skips its
# memory hooks (#631). Imported homes keep their reviewed operator step.
if [ "$HOME_CLASS" != "imported" ]; then
    gosu agent python3 /usr/local/share/helixkit-agent/runtime_hooks.py --house-trust
fi

# A portable home gets only its sync worker, never its host-owned scheduled jobs.
if [ "$HOME_CLASS" = "imported" ]; then
    gosu agent python3 /home/agent/home_sync_loop.py &
fi

# File witness: a daily observation of the files a resident has enrolled, for
# stock and imported homes alike. It makes no request and writes nothing until
# the resident enrolls a file with soulshouse-witness.
gosu agent python3 /usr/local/share/helixkit-agent/resident_witness_loop.py &

# Some chaos providers read API keys directly from the environment (Anthropic),
# while others require a provider account entry under the agent user's ~/.chaos.
# Seed those account entries opportunistically from host-supplied env vars on
# every boot. This writes into the persisted chaos-home volume and is idempotent;
# never echo the key.
register_provider_key() {
    provider="$1"
    key="$2"
    if [ -n "$key" ]; then
        printf '%s' "$key" | gosu agent chaos accounts --provider "$provider" --with-api-key >/dev/null 2>&1 || true
    fi
}

register_provider_key anthropic "$ANTHROPIC_API_KEY"
register_provider_key openai "$OPENAI_API_KEY"

# Keep one matching Chaos journal daemon alive for the lifetime of the hosted
# runtime. Long-running provider turns and later resume processes must share the
# same socket instead of relying on per-command detached bootstrap. Keep the
# post-storage-refactor journal separate from legacy chaos.sqlite databases:
# SQLx correctly refuses to reuse a database whose original migration changed.
export CHAOS_HOME="${CHAOS_HOME:-$AGENT_HOME/.chaos}"
export CHAOS_JOURNALD_SOCKET="${CHAOS_JOURNALD_SOCKET:-$CHAOS_HOME/run/journald.sock}"
CHAOS_JOURNALD_DB="${CHAOS_JOURNALD_DB:-$CHAOS_HOME/journal.sqlite}"
mkdir -p "$(dirname "$CHAOS_JOURNALD_SOCKET")"
chown -R 1000:1000 "$CHAOS_HOME"
gosu agent chaos_journald \
    --socket "$CHAOS_JOURNALD_SOCKET" \
    --db "$CHAOS_JOURNALD_DB" &
CHAOS_JOURNALD_PID=$!

attempt=0
while [ ! -S "$CHAOS_JOURNALD_SOCKET" ]; do
    if ! kill -0 "$CHAOS_JOURNALD_PID" 2>/dev/null; then
        echo "chaos_journald stopped before creating its socket" >&2
        exit 1
    fi
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 100 ]; then
        echo "timed out waiting for chaos_journald socket" >&2
        exit 1
    fi
    sleep 0.05
done

# Optional local guardrail if the identity volume is itself a git working tree.
# The hosted path does not require git, but agents may initialize it for local
# history. Protect soul.md from accidental commits unless explicitly allowed.
if [ "$HOME_CLASS" != "imported" ] && [ -d "$AGENT_HOME/identity/.git/hooks" ]; then
    cat > "$AGENT_HOME/identity/.git/hooks/pre-commit" <<'HOOK'
#!/bin/sh
set -e

if [ "${ALLOW_PROTECTED_IDENTITY_CHANGE:-}" = "1" ]; then
    exit 0
fi

protected='soul.md'
if git diff --cached --name-only -- "$protected" | grep -qx "$protected"; then
    cat >&2 <<'MSG'
Refusing to commit soul.md.

That file is the agent's defining system prompt and is protected. If Daniel has
explicitly reviewed and approved this change, rerun the commit with:

  ALLOW_PROTECTED_IDENTITY_CHANGE=1 git commit ...
MSG
    exit 1
fi
HOOK
    chmod 0755 "$AGENT_HOME/identity/.git/hooks/pre-commit" || true
    chown 1000:1000 "$AGENT_HOME/identity/.git/hooks/pre-commit" || true
fi

# The resident's own startup script, ~/state/on-boot.sh, if they wrote one.
# Last, so the approval and trust checks above have passed and the journal is
# up. In the background and unwaited: it can hang or fail without holding up the
# boot. The subshell hands it to tini, which reaps it; the shim would not.
(gosu agent python3 /usr/local/share/helixkit-agent/resident_on_boot.py </dev/null >/dev/null &)

exec gosu agent "$@"
