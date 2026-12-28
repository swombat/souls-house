"""One-time operator provisioning; the Chaos database is authoritative thereafter.

Run before residents start. A partial attempt is deliberately NOT replayed: review
its private manifest and the database before repairing, so boot never silently
re-grants execution that a resident may have revoked.
"""
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time

MANIFEST = 'house-hooks-v1.json'
TRUST_COLUMNS = ['project_path', 'trust_level', 'created_at', 'updated_at']
HOUSE_PREFIXES = ('house-global-v1-', 'house-project-v1-')
EVENTS = {'SessionStart': 'session_start', 'BeforeTurn': 'before_turn', 'Stop': 'stop'}
HANDLER_KEYS = {'type', 'command', 'timeout', 'timeoutSec', 'async', 'statusMessage'}


def command(home, project, *args):
    result = subprocess.run(
        [os.environ.get('CHAOS_BIN', '/usr/local/bin/chaos'), 'hooks', *args],
        cwd=project, env={**os.environ, 'CHAOS_HOME': str(home)},
        capture_output=True, text=True, timeout=180)
    if result.returncode:
        raise RuntimeError('Chaos hook provisioning failed; inspect privately before retrying')
    return result.stdout


def save(path, data):
    fd, name = tempfile.mkstemp(prefix='.house-hooks-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as stream:
            json.dump(data, stream, indent=2)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def definitions(data, scoped):
    """The database hooks a hooks.json file describes, in the order they run.

    Chaos had its own importer for this file until 47.19.3 removed it, so the
    house reads the file and registers each hook with `chaos hooks add`. As
    the importer did, refuse anything not understood: a hook that is silently
    dropped or half read is worse than a boot that stops.
    """
    def check(ok, problem):
        if not ok:
            raise ValueError('hooks.json: ' + problem)

    # Bookkeeping keys (`_helixkit_managed`, a resident's `_note`) are not hooks
    # (#641); the source file keeps them.
    check(isinstance(data, dict), 'must be an object')
    check(not {key for key in data if not key.startswith('_')} - {'hooks'}, 'unsupported top-level key')
    events = data.get('hooks', {})
    check(isinstance(events, dict) and not set(events) - set(EVENTS), 'unsupported event')
    result = []
    for name, event in EVENTS.items():
        groups = events.get(name, [])
        check(isinstance(groups, list), 'an event must hold a list of groups')
        for group in groups:
            check(isinstance(group, dict) and not set(group) - {'matcher', 'hooks'} and
                  isinstance(group.get('hooks', []), list), 'unsupported hook group')
            for handler in group.get('hooks', []):
                check(isinstance(handler, dict) and handler.get('type') == 'command' and
                      not set(handler) - HANDLER_KEYS and handler.get('async', False) is False,
                      'only synchronous command hooks are supported')
                check(not {'timeout', 'timeoutSec'} <= set(handler), 'give timeout or timeoutSec, not both')
                command, matcher = handler.get('command'), group.get('matcher')
                timeout = handler.get('timeout', handler.get('timeoutSec'))
                timeout = 600 if timeout is None else timeout
                message = handler.get('statusMessage')
                # The limits of Chaos's validate_definition. It also compiles
                # the matcher, which only it can judge; see register.
                check(isinstance(command, str) and command.strip() and '\0' not in command and
                      len(command.encode()) <= 16384, 'command must be 1..16384 bytes of text')
                check(type(timeout) is int and 1 <= timeout <= 600, 'timeout must be 1..600 seconds')
                check(matcher is None or isinstance(matcher, str) and len(matcher.encode()) <= 4096 and
                      name != 'Stop', 'matcher must be text of at most 4096 bytes, and Stop takes none')
                check(message is None or isinstance(message, str), 'statusMessage must be text')
                result.append({'event': event, 'command': command, 'project': '.' if scoped else None,
                               'matcher': matcher, 'timeout_sec': timeout, 'order': len(result),
                               'status_message': message})
    check(len(result) <= 128, 'at most 128 hooks')
    return result


def register(home, project, run, hooks):
    """Add every hook, disabled, or none of them.

    `add` takes only the event and the command, so the matcher, timeout and
    order follow in an update. If Chaos refuses one, take back what this call
    added: nothing was enabled, so a corrected source can simply be tried again.
    A boot that dies in here leaves rows behind and waits for an operator.
    """
    added = []
    try:
        for ident, definition in hooks:
            scope = ['--project'] if definition['project'] else []
            run(home, project, '--yes', 'add', ident, '--event', definition['event'],
                f"--command={definition['command']}", *scope)
            added.append(ident)
            run(home, project, '--yes', 'update', ident, json.dumps(definition))
    except RuntimeError:
        for ident in added:
            run(home, project, '--yes', 'remove', ident)
        raise


def prepare(home, project, run=command, global_source=None):
    home, project = Path(home).resolve(), Path(project).resolve()
    marker = home / MANIFEST
    if marker.exists():
        record = json.loads(marker.read_text())
        if record.get('version') != 1 or record.get('project') != str(project):
            raise RuntimeError('Hook migration manifest does not match this home')
        if record.get('status') == 'complete':
            return
        # A first import that failed before anything was imported or enabled
        # left nothing to replay, so it is safe to start again. Anything that
        # got further still waits for an operator (#641).
        existing = json.loads(run(home, project, 'list'))
        if record.get('status') != 'pending' or record.get('enabled') or \
                any(row['id'].startswith(HOUSE_PREFIXES) for row in existing):
            raise RuntimeError('Incomplete hook migration; operator review required (no grants replayed)')
        marker.unlink()
    sources = []
    for path, prefix, scoped in [
        (Path(global_source) if global_source else home / 'hooks.json', 'house-global-v1', False),
        (project / '.chaos/hooks.json', 'house-project-v1', True),
    ]:
        if path.exists():
            content = path.read_bytes()
            found = definitions(json.loads(content), scoped)
            if found:
                sources.append({'path': str(path), 'prefix': prefix, 'project': scoped,
                                'sha256': hashlib.sha256(content).hexdigest(), 'definitions': found})
    existing = json.loads(run(home, project, 'list'))
    if any(row['id'].startswith(HOUSE_PREFIXES) for row in existing):
        raise RuntimeError('Hook migration ID collision; no existing hooks changed')
    record = {'version': 1, 'project': str(project), 'status': 'pending', 'sources': sources, 'enabled': []}
    save(marker, record)
    for source in sources:
        path = Path(source['path'])
        if hashlib.sha256(path.read_bytes()).hexdigest() != source['sha256']:
            raise RuntimeError('Hook source changed during provisioning')
    hooks = [(f"{source['prefix']}-{number}", definition)
             for source in sources for number, definition in enumerate(source['definitions'], 1)]
    register(home, project, run, hooks)
    for ident, _ in hooks:
        run(home, project, '--yes', 'enable', ident)
        record['enabled'].append(ident)
        save(marker, record)
    record['status'] = 'complete'
    save(marker, record)


def ensure_house_trust(home, project):
    """Mark a house resident's own workspace trusted in this Chaos home.

    Chaos runs project hooks (the memory recall and journal reflexes) only for
    a trusted project, and skips them silently otherwise. Chaos has no
    headless trust command, so this writes the one row its trust prompt
    writes, as the README's headless method does. Births after 2026-09-30
    never got the row and ran without their hooks (#631).

    Only ever inserts: an existing row, including a resident's own
    'untrusted', is left as it is. Never called for imported homes, whose
    trust is a reviewed operator step.
    """
    home, project = Path(home).resolve(), Path(project).resolve()
    path = home / 'chaos.sqlite'
    if not path.exists():
        return 'skipped (no Chaos database yet)'
    db = sqlite3.connect(str(path), timeout=30)
    db.isolation_level = None
    try:
        db.execute('BEGIN IMMEDIATE')
        columns = [row[1] for row in db.execute('PRAGMA table_info(project_trust)')]
        if columns != TRUST_COLUMNS:
            db.execute('ROLLBACK')
            raise RuntimeError('Unexpected Chaos trust schema; workspace trust not recorded')
        row = db.execute('SELECT trust_level FROM project_trust WHERE project_path = ?',
                         (str(project),)).fetchone()
        if row is None:
            now = int(time.time())
            db.execute('INSERT INTO project_trust VALUES (?, ?, ?, ?)',
                       (str(project), 'trusted', now, now))
        db.execute('COMMIT')
        return 'granted' if row is None else row[0]
    finally:
        db.close()


def homes():
    # One Chaos home; oauth-runtime holds only subscription credentials.
    return [Path(os.environ.get('CHAOS_HOME', str(Path.home() / '.chaos')))]


def main():
    project = Path(os.environ['AGENT_REPO_PATH'])
    if sys.argv[1:] == ['--house-trust']:
        for home in homes():
            print('Workspace trust: ' + ensure_house_trust(home, project))
        return
    home = Path(os.environ.get('CHAOS_HOME', str(Path.home() / '.chaos')))
    prepare(home, project)
    print('Chaos database hooks ready')


if __name__ == '__main__':
    main()
