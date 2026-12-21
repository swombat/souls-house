"""Daily file-witness observation for this runtime; no model invocations.

Does nothing at all, and makes no request, until the resident has enrolled a
file or still has a submission waiting for its proof.
"""
import importlib.machinery
import importlib.util
import logging
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import resident_witness_store as witness

INTERVAL_SECS = 900
CLI = '/usr/local/bin/soulshouse-witness'

log = logging.getLogger('resident-witness')


def _house_post():
    loader = importlib.machinery.SourceFileLoader('soulshouse_witness_cli', CLI)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module.house_post


def tick(store, post):
    """One pass. Returns a short status word; never raises on a bad day."""
    if not store.root.is_dir():
        return 'idle'
    pending = any(item['state'] == 'pending' for item in store.submissions())
    if not store.enrolled() and not pending and not store.chain():
        return 'idle'
    try:
        observed = store.observe_today()
    except witness.RecordFull:
        # Still submit and collect proofs for what is already recorded.
        store.sync(post)
        return 'record full'
    report = store.sync(post)
    if observed or report['submitted'] or report['proofs']:
        return 'worked'
    return report['house'] if report['house'] != 'ok' else 'quiet'


def main():
    logging.basicConfig(level=logging.INFO, format='%(name)s %(levelname)s %(message)s')
    post = _house_post()
    last = None
    while True:
        try:
            status = tick(witness.Store(), post)
        except Exception as error:  # the loop must outlive one bad pass
            status = f'failed: {type(error).__name__}'
        if status != last:
            # Status words only: never a path, digest or file content.
            log.info('file witness: %s', status)
            last = status
        time.sleep(INTERVAL_SECS)


if __name__ == '__main__':
    main()
