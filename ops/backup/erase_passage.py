#!/usr/bin/env python3
"""Erase one exact passage from every backup in a restic repository.

Dry run by default: says which backups hold it. With --apply it rewrites those
backups with the passage blanked out, proves the rewritten ones, and only then
removes the originals. It stops before removing anything if a file could not
be read all the way through, unless that file is named with --accept-unchecked.

    RESTIC_REPOSITORY=... RESTIC_PASSWORD=... \
      erase_passage.py --data /data --passage passage.txt [--apply]

--data must be an empty directory at the path the backups were taken from.
Backups are only ever restored into a private folder beside it.
"""
import argparse, base64, contextlib, fnmatch, gzip, hashlib, io, json, os, re, shutil, sqlite3, subprocess, sys, tempfile, zipfile

RESTIC = os.environ.get("RESTIC_BINARY", "restic")
DEPTH = 5  # a mail inside a mail inside a JSON transcript


class Refused(Exception):
    pass


def read(path):
    with open(path, "rb") as f:
        return f.read()


def run(*args, stdin=None):
    env = dict(os.environ)
    if args[0] != RESTIC:
        # These open files a resident wrote. They get no keys.
        env = {k: v for k, v in env.items() if not k.startswith(("RESTIC_", "AWS_"))}
        env |= {"GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"}
    result = subprocess.run(args, input=stdin, capture_output=True, env=env)
    if result.returncode:
        raise Refused(f"{os.path.basename(args[0])} failed: {result.stderr.decode(errors='replace')[-400:]}")
    return result.stdout


def restic(*args):
    return run(RESTIC, *args)


# --- Encoded text -----------------------------------------------------------

# Line breaks inside a run may be real, or escaped once or more by JSON.
BASE64 = re.compile(rb"(?:[A-Za-z0-9+/_-]|\\+[rn]|\r|\n){40,}")
BREAK = re.compile(rb"\\+[rn]|\r|\n")


def base64_runs(data):
    """(positions of the encoded characters, decoded bytes) for every run, at
    each of the four places it could start."""
    for run_ in BASE64.finditer(data):
        skip = set()
        for b in BREAK.finditer(data, *run_.span()):
            skip.update(range(*b.span()))
        at = [i for i in range(*run_.span()) if i not in skip]
        for start in range(4):
            part = at[start:]
            if len(part) % 4 == 1:
                part = part[:-1]
            if len(part) < 40:
                continue
            text = bytes(data[i] for i in part).replace(b"-", b"+").replace(b"_", b"/")
            yield part, base64.b64decode(text + b"=" * (-len(text) % 4))


def quoted_printable(data):
    """Decoded bytes, and for each the span it came from. None if not in use."""
    if not re.search(rb"=[0-9A-F]{2}|=\r?\n", data):
        return None
    out, spans, at = bytearray(), [], 0
    for m in re.finditer(rb"=\r?\n|=([0-9A-F]{2})", data):
        out += data[at:m.start()]
        spans += [(i, i + 1) for i in range(at, m.start())]
        if m[1]:
            out.append(int(m[1], 16))
            spans.append(m.span())
        at = m.end()
    out += data[at:]
    spans += [(i, i + 1) for i in range(at, len(data))]
    return bytes(out), spans


def readable(data):
    if b"\0" in data:
        return False
    try:
        data.decode("utf-8")
        return True
    except UnicodeDecodeError:
        return False


# --- The eraser -------------------------------------------------------------

class Eraser:
    """Blanks the exact passage, at the same length, wherever it is encoded."""

    def __init__(self, passage):
        forms = {passage, passage.replace(b"\n", b"\r\n")}
        for form in list(forms):
            for ascii_only in (True, False):
                once = json.dumps(form.decode(), ensure_ascii=ascii_only)[1:-1]
                forms |= {once.encode(), json.dumps(once, ensure_ascii=ascii_only)[1:-1].encode()}
        # PostgreSQL's COPY text escapes backslashes and control characters again.
        for form in list(forms):
            forms.add(form.replace(b"\\", b"\\\\").replace(b"\n", b"\\n").replace(b"\r", b"\\r").replace(b"\t", b"\\t"))
        self.forms = sorted(forms, key=len, reverse=True)

    def __call__(self, data, depth=DEPTH):
        for form in self.forms:
            data = data.replace(form, b"x" * len(form))
        quoted = quoted_printable(data)
        if quoted:
            decoded, spans = quoted
            for form in self.forms:
                for m in re.finditer(re.escape(form), decoded):
                    data = bytearray(data)
                    for start, end in spans[m.start():m.end()]:
                        data[start:end] = b"x" * (end - start)
                    data = bytes(data)
        if depth:
            # Decode, erase, encode again. Blanking the encoded characters
            # instead leaves broken characters at both ends of the passage.
            for at, decoded in list(base64_runs(data)):
                changed = self(decoded, depth - 1)
                if changed == decoded:
                    continue
                data = bytearray(data)
                web = any(data[i] in b"-_" for i in at)
                coded = (base64.urlsafe_b64encode if web else base64.b64encode)(changed).rstrip(b"=")
                for i, byte in zip(at, coded, strict=True):
                    data[i] = byte
                data = bytes(data)
        return data


# --- The second look --------------------------------------------------------

class Look:
    """Decides whether the passage is still there. It knows nothing of the
    eraser's list of forms: it decodes, throws away markup, escapes and
    everything but plain letters and digits, and compares what is left."""

    NOISE = re.compile(rb"\\+u[0-9a-fA-F]{4}|\\+x[0-9a-fA-F]{2}|\\+[nrtbf]|=[0-9A-F]{2}|&#?[A-Za-z0-9]+;|<[^<>]{0,2000}>")

    def __init__(self, passage):
        self.words = self.letters(passage)
        if len(self.words) < 32:
            raise Refused("the passage is too short to be sure of")

    def letters(self, data):
        return re.sub(rb"[^a-z0-9]", b"", self.NOISE.sub(b"", data).lower())

    def layers(self, data, depth=DEPTH):
        """(bytes, could it be read). Archives are opened, encodings undone."""
        if data.startswith(b"\x1f\x8b"):
            try:
                yield from self.layers(gzip.decompress(data), depth - 1) if depth else [(data, False)]
            except (OSError, EOFError):
                yield data, False
            return
        if data.startswith(b"PK\x03\x04"):
            try:
                with zipfile.ZipFile(io.BytesIO(data)) as z:
                    for name in z.namelist():
                        yield from self.layers(z.read(name), depth - 1) if depth else [(data, False)]
            except (zipfile.BadZipFile, RuntimeError, NotImplementedError):
                yield data, False
            return
        yield data, readable(data)
        for _, decoded in base64_runs(data):
            packed = decoded.startswith((b"\x1f\x8b", b"PK\x03\x04", b"\x89PNG", b"\xff\xd8\xff", b"%PDF", b"GIF8"))
            if readable(decoded) or packed:
                if depth:
                    yield from self.layers(decoded, depth - 1)
                else:
                    yield decoded, False
            elif self.words in self.letters(decoded):
                yield decoded, True

    def __call__(self, data, pages=False):
        """(present, everything could be read)"""
        clear = True
        for layer, ok in self.layers(data):
            clear = clear and ok
            letters = self.letters(layer)
            if self.words in letters:
                return True, clear
            # SQLite splits a long value across pages, deleted ones included.
            # One split spoils one piece, so of two or more one still matches.
            if pages and any(self.words[i:i + 16] in letters for i in range(0, len(self.words) - 15, 16)):
                return True, clear
        return False, clear


# --- Files, databases and git repositories ----------------------------------

def git(path, *args, stdin=None):
    return run("git", "-c", "safe.directory=*", "-c", "core.logAllRefUpdates=false", "-c", "gc.auto=0",
               "-c", "core.hooksPath=/dev/null", "--git-dir", path, *args, stdin=stdin)


@contextlib.contextmanager
def without_its_settings(path):
    """A repository's own config can name programs for git to run. It is set
    aside while git works here, and put back untouched."""
    config, aside = os.path.join(path, "config"), os.path.join(path, "config.set-aside")
    if not os.path.isfile(config) or os.path.islink(config):
        raise Refused(f"{path} has no plain config file")
    os.rename(config, aside)
    try:
        with open(config, "w") as f:
            f.write("[core]\n\trepositoryformatversion = 0\n")
        yield
    finally:
        os.replace(aside, config)


def git_beyond_us(path):
    """What this cannot rewrite, or even read all of, in a repository."""
    odd = [n for n in ("modules", "worktrees", "shallow", "objects/info/alternates", "reftable") if os.path.exists(os.path.join(path, n))]
    config = os.path.join(path, "config")
    if os.path.isfile(config) and re.search(rb"^\s*\[\s*(extensions|include)", read(config), re.I | re.M):
        odd.append("special settings")
    return odd


def git_objects(path):
    """Every blob, commit and tag; trees hold only names and ids."""
    out = io.BytesIO(git(path, "cat-file", "--batch-all-objects", "--batch"))
    while header := out.readline():
        _, kind, size = header.split()
        body = out.read(int(size))
        out.read(1)
        if kind != b"tree":
            yield body


def git_index(path):
    """What is staged, by content: {(path, stage): (mode, id)}"""
    found = {}
    for entry in git(path, "ls-files", "-s", "-z").split(b"\0"):
        if entry:
            info, name = entry.split(b"\t", 1)
            mode, blob, stage = info.split()
            found[(name, stage)] = (mode, blob.decode())
    return found


def walk(root):
    """Files, and git object stores as one item. The rest of .git is files."""
    for folder, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(folder, d))]
        if "HEAD" in files and "objects" in dirs:
            dirs.remove("objects")
            yield "git", folder
            files = [f for f in files if f != "index"]  # names and ids; its contents are objects
        for f in files:
            path = os.path.join(folder, f)
            if os.path.isfile(path) and not os.path.islink(path):
                yield "file", path


def sqlite(path):
    db = sqlite3.connect(path)
    db.text_factory = lambda b: b.decode("utf-8", "surrogateescape")
    return db


def sqlite_rows(db, change=lambda v: v):
    """Every stored value with its type. Rows are compared as a set, because
    VACUUM may renumber a table without an integer key."""
    found = {}
    for name, sql in db.execute("SELECT name, sql FROM sqlite_master WHERE type='table'").fetchall():
        if (sql or "").upper().startswith("CREATE VIRTUAL"):
            continue
        found[name] = sorted(repr([(type(v).__name__, change(v)) for v in row]) for row in db.execute(f'SELECT * FROM "{name}"'))
    return found


def inspect(kind, path, look):
    """(present, everything could be read)"""
    if kind == "git":
        odd = git_beyond_us(path)
        try:
            with without_its_settings(path):
                results = [look(body) for body in git_objects(path)]
        except Refused:
            return False, False
        return any(p for p, _ in results), all(c for _, c in results) and not odd
    data = read(path)
    if data.startswith(b"SQLite format 3\0"):
        db = sqlite(path)
        try:
            present, clear = look(data, pages=True)[0], True
            for table in sqlite_rows(db):
                for row in db.execute(f'SELECT * FROM "{table}"'):
                    for value in row:
                        if isinstance(value, (str, bytes)):
                            p, c = look(value.encode("utf-8", "surrogateescape") if isinstance(value, str) else value)
                            present, clear = present or p, clear and c
            # A search index keeps the words apart, where nothing here finds them.
            virtual = db.execute("SELECT count(*) FROM sqlite_master WHERE sql LIKE 'CREATE VIRTUAL%'").fetchone()[0]
            return present, clear and not virtual
        except (sqlite3.Error, UnicodeError):
            return look(data, pages=True)[0], False
        finally:
            db.close()
    if data.startswith(b"PGDMP"):
        present, clear = look(run("pg_restore", "-f", "-", path))
        return present or look(data)[0], clear
    return look(data)


def scan(root, look):
    present, unchecked = [], []
    for kind, path in walk(root):
        rel = os.path.relpath(path, root)
        found, clear = inspect(kind, path, look)
        if found:
            present.append((kind, rel))
        if not clear:
            unchecked.append(rel)
    return present, unchecked


def clean_git(path, erase):
    refused = git_beyond_us(path)
    if refused:
        raise Refused(f"{path} uses {refused[0]}, which this cannot rewrite safely")
    # Commits no branch reaches (an amended one, an older stash) would be lost
    # with the reflog. They keep a name of their own instead.
    lost = git(path, "fsck", "--unreachable", "--no-reflogs", "--no-progress").decode().splitlines()
    for line in lost:
        _, kind, object_id = line.split()[:3]
        if kind == "commit":
            git(path, "update-ref", f"refs/before-erasure/{object_id}", object_id)
    staged = {key: (mode, git(path, "cat-file", "blob", blob)) for key, (mode, blob) in git_index(path).items() if mode != b"160000"}

    def export():
        return git(path, "fast-export", "--all", "--signed-tags=strip",
                   "--tag-of-filtered-object=rewrite", "--reencode=no", "--full-tree")

    out, source = io.BytesIO(), io.BytesIO(export())
    for line in source:
        size = re.fullmatch(rb"data (\d+)\n", line)
        if size:
            body = erase(source.read(int(size[1])))
            line = b"data %d\n" % len(body) + body
        out.write(line)
    git(path, "fast-import", "--force", "--quiet", stdin=out.getvalue())
    # Only what is staged with the passage changes; every other entry, and the
    # working copy, is left alone.
    changed = b""
    for (name, stage), (mode, body) in staged.items():
        if erase(body) != body:
            blob = git(path, "hash-object", "-w", "--stdin", stdin=erase(body)).strip()
            changed += mode + b" " + blob + b" " + stage + b"\t" + name + b"\0"
    if changed:
        git(path, "update-index", "-z", "--index-info", stdin=changed)
    git(path, "reflog", "expire", "--expire=now", "--all")
    git(path, "gc", "--prune=now", "--quiet")
    now = {key: (mode, git(path, "cat-file", "blob", blob)) for key, (mode, blob) in git_index(path).items() if mode != b"160000"}
    if now != {key: (mode, erase(body)) for key, (mode, body) in staged.items()}:
        raise Refused(f"what was staged in {path} did not survive")
    if export() != out.getvalue():
        raise Refused(f"the history of {path} did not survive")
    git(path, "fsck", "--strict", "--no-progress")


def clean_sqlite(path, erase):
    def change(value):
        if isinstance(value, str):
            return erase(value.encode("utf-8", "surrogateescape")).decode("utf-8", "surrogateescape")
        return erase(value) if isinstance(value, bytes) else value

    db = sqlite(path)
    try:
        expected = sqlite_rows(db, change)
        db.create_function("erase", 1, change, deterministic=True)
        for table in expected:
            for column in [r[1] for r in db.execute(f'PRAGMA table_info("{table}")')]:
                db.execute(f'UPDATE "{table}" SET "{column}"=erase("{column}") '
                           f'WHERE typeof("{column}") IN (\'text\',\'blob\') AND erase("{column}") IS NOT "{column}"')
        db.commit()
        db.execute("VACUUM")
        db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        if db.execute("PRAGMA integrity_check").fetchone()[0] != "ok" or sqlite_rows(db) != expected:
            raise Refused(f"{path} came out different in more than the passage")
    except (sqlite3.Error, UnicodeError) as error:
        raise Refused(f"{path} could not be cleaned: {error}")
    finally:
        db.close()


def clean(root, present, erase, drop):
    for kind, rel in present:
        path = os.path.join(root, rel)
        if rel in drop:
            os.remove(path)
            continue
        folder = os.path.dirname(path)
        before = [(p, os.stat(p)) for p in (path, folder)]
        if kind == "git":
            with without_its_settings(path):
                clean_git(path, erase)
        elif read(path).startswith(b"SQLite format 3\0"):
            clean_sqlite(path, erase)
        else:
            data = erase(read(path))
            with open(path, "r+b") as f:
                f.write(data)
        for p, info in before:
            os.utime(p, ns=(info.st_atime_ns, info.st_mtime_ns))


def digests(root, skip=()):
    """Everything the erasure must leave exactly as it was."""
    found = {}
    for folder, dirs, files in os.walk(root):
        for name in files + [d for d in dirs if os.path.islink(os.path.join(folder, d))]:
            path = os.path.join(folder, name)
            rel = os.path.relpath(path, root)
            if any(rel == s or rel.startswith(s + "/") for s in skip) or not (os.path.isfile(path) or os.path.islink(path)):
                continue
            info = os.lstat(path)
            body = os.readlink(path).encode() if os.path.islink(path) else read(path)
            found[rel] = (info.st_mode, info.st_uid, info.st_gid, info.st_mtime_ns, hashlib.sha256(body).hexdigest())
    return found


@contextlib.contextmanager
def restored(snapshot, beside):
    """The whole backup, every root in it, in a private folder of its own.
    Never at the paths it names, which could be anywhere on this machine."""
    scratch = tempfile.mkdtemp(prefix=".erase-", dir=os.path.dirname(beside))
    try:
        restic("restore", snapshot, "--target", scratch)
        yield scratch
    finally:
        shutil.rmtree(scratch)


def snapshots():
    return sorted(json.loads(restic("snapshots", "--json") or b"[]"), key=lambda s: s["time"])


def erase_passage(root, passage, drop=(), accept=(), apply=False):
    root = os.path.abspath(root)
    if os.listdir(root):
        raise Refused(f"{root} is not empty")
    look, erase = Look(passage), Eraser(passage)
    report = {"backups": 0, "found_in": {}, "unchecked": {}, "replaced": {}}
    work = []
    for snap in snapshots():
        report["backups"] += 1
        with restored(snap["id"], root) as scratch:
            present, unchecked = scan(scratch, look)
        if present:
            report["found_in"][snap["id"]] = sorted("/" + rel for _, rel in present)
            work.append((snap, present))
        for rel in unchecked:
            if not any(fnmatch.fnmatch("/" + rel, pattern) for pattern in accept):
                report["unchecked"].setdefault("/" + rel, []).append(snap["id"][:8])
    if not apply:
        return report
    if report["unchecked"]:
        raise Refused("these could not be read all the way through, so nothing was changed; look at each, "
                      "then name it with --accept-unchecked: " + ", ".join(sorted(report["unchecked"])))
    for snap, _ in work:
        if snap["paths"] != [root]:
            raise Refused(f"{snap['id'][:8]} holds more than {root}: {', '.join(snap['paths'])}")
    planned = []
    for snap, present in work:
        with restored(snap["id"], root) as scratch:
            # An SQLite database's side files count as part of it.
            touched = [rel for _, rel in present] + [rel + tail for _, rel in present for tail in ("-wal", "-shm")]
            untouched = digests(scratch, touched)
            clean(scratch, present, erase, [d.lstrip("/") for d in drop])
            left = scan(scratch, look)[0]
            if left:
                raise Refused(f"it is in /{left[0][1]} in a form this cannot blank out; --drop removes a file whole. No original has been removed")
            cleaned = digests(scratch)
            # Backed up from the path it came from, so the record matches.
            inside = os.path.join(scratch, root.lstrip("/"))
            os.rename(inside, root)
            args = ["backup", "--json", "--force", "--host", snap["hostname"], "--time", snap["time"][:19].replace("T", " ")]
            for tag in snap.get("tags") or []:
                args += ["--tag", tag]
            try:
                new = json.loads(restic(*args, root).splitlines()[-1])["snapshot_id"]
            finally:
                os.rename(root, inside)
                os.mkdir(root)
        with restored(new, root) as scratch:
            if digests(scratch) != cleaned or digests(scratch, touched) != untouched:
                raise Refused(f"the replacement for {snap['id'][:8]} is not right; no original has been removed")
        planned.append((snap["id"], new))
    if planned:
        restic("forget", *[old for old, _ in planned])
        restic("prune", "--max-unused", "0")
        restic("check", "--read-data")
        report["replaced"] = dict(planned)
    return report


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--data", required=True)
    p.add_argument("--passage", required=True, help="file with the exact words")
    p.add_argument("--drop", action="append", default=[], help="remove this file whole where it holds the passage")
    p.add_argument("--accept-unchecked", action="append", default=[], help="a file (or pattern) someone has looked at by hand")
    p.add_argument("--apply", action="store_true")
    a = p.parse_args()
    try:
        print(json.dumps(erase_passage(a.data, read(a.passage).rstrip(b"\n"), a.drop, a.accept_unchecked, a.apply), indent=2))
    except Refused as error:
        sys.exit(f"refused: {error}")
