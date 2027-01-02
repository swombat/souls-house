#!/usr/bin/env python3
"""Erase one exact passage from every backup in a restic repository.

    erase_passage.py --data /data --passage passage.txt
        Changes nothing. Says which backups hold it, and what it couldn't read.
    ... --reviewed reviewed.json --record record.json
        Adds a replacement beside each of those backups, checks it, and writes
        the old and new ids to the record. Removes nothing. Can be run again.
    erase_passage.py --finish record.json
        Removes the originals. Only after whatever restores backups has been
        switched to the new ids. Can be run again if it stops halfway.

RESTIC_REPOSITORY and RESTIC_PASSWORD come from the environment. --data must be
an empty directory at the path the backups were taken from; backups are only
ever restored into a private folder beside it.

reviewed.json is what a person has looked at, by content as well as by path:
{"unchecked": {path: {hash: note}}, "drop": {path: [hash]}}. Both come from the
first run's report, and a different version of the same file is not covered.
"""
import argparse, base64, collections, contextlib, email, gzip, hashlib, html, io, json, os, re, shutil, sqlite3, subprocess, sys, tempfile, unicodedata, urllib.parse, zipfile

RESTIC = os.environ.get("RESTIC_BINARY", "restic")
DEPTH = 5  # a mail inside a mail inside a JSON transcript


class Refused(Exception):
    pass


def read(path):
    with open(path, "rb") as f:
        return f.read()


def sha(data):
    return hashlib.sha256(data).hexdigest()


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
    """Decides whether the passage is still there. It shares no code with the
    eraser. It looks at the bytes as they are, and again after undoing each kind
    of encoding it knows, in every order; keeps only plain letters and digits;
    and compares. Any one of those looks is enough to say it is there.

    What it can't read it reports, by the hash of the unreadable part."""

    ENCODED = 256  # shorter unreadable runs are ids and checksums
    LIMIT = 16
    TAG = re.compile(rb"<[^<>]{0,2000}>")
    ESCAPE = re.compile(rb"\\(u[0-9a-fA-F]{4}|x[0-9a-fA-F]{2}|[0-7]{3}|.)", re.S)
    QUOTED = re.compile(rb"=\r?\n|=([0-9a-fA-F]{2})")
    HEADER = re.compile(rb"=\?[^?\s]+\?([bBqQ])\?([^?\s]*)\?=(?:\s+(?==\?))?")
    RUN = re.compile(rb"[A-Za-z0-9+/_\r\n-]{40,}")
    HEX = re.compile(rb"[0-9a-fA-F]{64,}")
    STRING = re.compile(rb'"((?:[^"\\]|\\.)*)"', re.S)
    MIME = re.compile(rb"content-(?:type|transfer-encoding):", re.I)
    SEALED = re.compile(rb'"(?:encrypted_content|signature|thought_?signature|redacted_thinking)"\s*:\s*"([^"]+)"', re.I)
    PACKED = (b"\x1f\x8b", b"PK\x03\x04", b"\x89PNG", b"\xff\xd8\xff", b"%PDF", b"GIF8")

    def __init__(self, passage):
        self.words = self.letters(self.composed(passage))
        self.literal = self.letters(passage)
        if len(self.words) < 32:
            raise Refused("the passage is too short to be sure of")

    @staticmethod
    def letters(data):
        return re.sub(rb"[^a-z0-9]", b"", data.lower())

    # Each undoes one layer of one encoding.

    @staticmethod
    def composed(data):
        return unicodedata.normalize("NFC", data.decode("utf-8", "surrogateescape")).encode("utf-8", "surrogateescape")

    @staticmethod
    def entities(data):
        return html.unescape(data.decode("utf-8", "surrogateescape")).encode("utf-8", "surrogateescape") if b"&" in data else data

    @staticmethod
    def percent(data):
        return urllib.parse.unquote_to_bytes(data) if b"%" in data else data

    def escapes(self, data):
        def one(m):
            c = m[1]
            if len(c) == 1:
                return {b"n": b"\n", b"r": b"\r"}.get(c, b" " if c in b"tbfv" else c)
            if c[:1] == b"u":
                return chr(int(c[1:], 16)).encode("utf-8", "surrogatepass")
            return bytes([int(c[1:], 16) if c[:1] == b"x" else int(c, 8) & 255])
        return self.ESCAPE.sub(one, data)

    def quoted(self, data):
        return self.QUOTED.sub(lambda m: bytes([int(m[1], 16)]) if m[1] else b"", data)

    def headers(self, data):
        def one(m):
            if m[1] in b"qQ":
                return self.quoted(m[2])
            try:
                return base64.b64decode(m[2] + b"==")
            except ValueError:
                return m[0]
        return self.HEADER.sub(one, data)

    def shows(self, data, pages):
        for letters in {self.letters(data), self.letters(self.TAG.sub(b"", data))}:
            if self.words in letters or self.literal in letters:
                return True
            # SQLite splits a long value across pages, deleted ones included.
            # One split spoils one piece, so of two or more one still matches.
            if pages and any(self.words[i:i + 16] in letters for i in range(0, len(self.words) - 15, 16)):
                return True
        return False

    def unpacked(self, data):
        """What is inside an archive, or None if not all of it opens."""
        try:
            if data.startswith(b"\x1f\x8b"):
                return [gzip.decompress(data)]
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                entries = z.infolist()  # by entry: two can share a name
                if data.count(b"PK\x03\x04") > len(entries):
                    return None  # something in there that isn't listed
                return [z.read(entry) for entry in entries]
        except Exception:  # damaged, locked with a password, or a kind Python can't open
            return None

    def mail_parts(self, data):
        """(contents, the same as text if its headers say how to read it) for
        everything mail headers introduce, however short."""
        data, done = data.replace(b"\r\n", b"\n"), set()
        for m in re.finditer(rb"^content-(?:type|transfer-encoding):", data, re.I | re.M):
            blank = data.find(b"\n\n", m.start())
            if blank < 0 or blank in done:
                continue
            done.add(blank)
            top = max(data.rfind(b"\n\n", 0, m.start()) + 1, data.rfind(b"\n", 0, data.rfind(b"\n--", 0, m.start()) + 1) + 1, 0)
            top += data.startswith(b"\n", top)
            if data.startswith(b"--", top):
                top = data.index(b"\n", top) + 1
            end = re.compile(rb"\n--(?=\S)").search(data, blank)
            part = email.message_from_bytes(data[top:end.start() + 1 if end else len(data)])
            if part.is_multipart():
                continue
            try:
                body = part.get_payload(decode=True) or b""
                text = body.decode(part.get_content_charset("utf-8")) if part.get_content_maintype() == "text" else None
            except (LookupError, ValueError):
                text = None
            yield body, None if text is None or "\0" in text else text.encode("utf-8", "surrogateescape")

    def encoded(self, data):
        """(the encoded run, every way of decoding it) for base64 and hex."""
        for run_ in (r for m in self.RUN.finditer(data) for r in re.split(rb"\r?\n\r?\n", m[0]) if len(r) >= 40):
            run_ = re.sub(rb"[\r\n]", b"", run_).replace(b"-", b"+").replace(b"_", b"/")
            if not re.fullmatch(rb"x?[0-9a-fA-F]+", run_):
                parts = [run_[start:] for start in range(4)]
                parts = [part[:-1] if len(part) % 4 == 1 else part for part in parts]
                yield run_, self.ENCODED, [base64.b64decode(part + b"=" * (-len(part) % 4)) for part in parts]
        for m in self.HEX.finditer(data):
            yield m[0], self.ENCODED * 2, [bytes.fromhex(m[0][s:len(m[0]) - (len(m[0]) - s) % 2].decode()) for s in (0, 1)]

    def __call__(self, data, pages=False):
        """(present, {hash of a part it could not read: why})"""
        present, unread, seen = False, {}, set()
        # whole: a complete piece, so it should be text. sound: undoing nothing but
        # JSON's escapes got here. The other undoings also mangle what was never
        # encoded that way: enough for finding, not for calling a part unreadable.
        todo = collections.deque([(data, 0, True, True)])
        while todo:
            data, depth, whole, sound = todo.popleft()
            if sha(data) in seen:
                continue
            seen.add(sha(data))
            present = present or self.shows(data, pages)
            for m in self.SEALED.finditer(data):
                unread[sha(m[1].rstrip(b"="))] = "sealed by the model's maker"
            if depth == self.LIMIT:
                unread[sha(data)] = "encoded too many times over"
                continue
            if whole and data.startswith(self.PACKED[:2]):
                inside = self.unpacked(data)
                if inside is None:
                    unread[sha(data)] = "an archive that doesn't open completely"
                else:
                    todo.extend((d, depth + 1, True, True) for d in inside)
                continue
            if whole and not readable(data):
                unread[sha(data)] = "not text"
            for undo in (self.escapes, self.quoted, self.headers, self.entities, self.percent, self.composed):
                view = undo(data)
                if view != data:
                    todo.append((view, depth + 1, False, sound and undo == self.escapes))
            # A mail kept as a JSON value starts and ends at the quotes, not at a line.
            for m in self.STRING.finditer(data):
                if self.MIME.search(m[1]):
                    todo.append((self.escapes(m[1]), depth + 1, False, sound))
            understood = set()
            for body, text in self.mail_parts(data):
                todo.append((body, depth + 1, sound and (text is None or body.startswith(self.PACKED)), sound))
                if text is not None:
                    understood.add(body)
                    todo.append((text, depth + 1, False, sound))
            for run_, long, ways in self.encoded(data):
                good = [d for d in ways if readable(d) or d.startswith(self.PACKED)]
                todo.extend((d, depth + 1, True, True) for d in good)
                present = present or any(self.shows(d, pages) for d in ways)
                # Fewer than eight different characters is a blank or a rule.
                if sound and not good and not understood.intersection(ways) and len(run_) >= long and len(set(run_)) >= 8:
                    unread[sha(run_)] = "encoded data that isn't text"
        return present, unread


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
    """(kind, contents) of every object, reachable or not."""
    out = io.BytesIO(git(path, "cat-file", "--batch-all-objects", "--batch"))
    while header := out.readline():
        _, kind, size = header.split()
        body = out.read(int(size))
        out.read(1)
        yield kind, body


def git_index(path):
    """What is staged, by content: {(path, stage): (mode, id)}"""
    found = {}
    for entry in git(path, "ls-files", "-s", "-z").split(b"\0"):
        if entry:
            info, name = entry.split(b"\t", 1)
            mode, blob, stage = info.split()
            found[(name, stage)] = (mode, blob.decode())
    return found


GIT_OWN = re.compile(r"[0-9a-f]{2}/[0-9a-f]{38}|pack/pack-[0-9a-f]{40}\.\w+|pack/multi-pack-index|info/(packs|commit-graph)")


def walk(root):
    """Files, and git object stores as one item. The rest of .git is files."""
    for folder, dirs, files in os.walk(root):
        for name in dirs + files:
            yield "name", os.path.join(folder, name)
            yield "attributes", os.path.join(folder, name)
        dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(folder, d))]
        if "HEAD" in files and "objects" in dirs:
            dirs.remove("objects")
            yield "git", folder
            files = [f for f in files if f != "index"]  # names and ids; its contents are objects
            store = os.path.join(folder, "objects")
            for sub, _, found in os.walk(store):  # leftovers git doesn't count as objects
                strays = [os.path.join(sub, f) for f in found]
                yield from (("file", f) for f in strays if not GIT_OWN.fullmatch(os.path.relpath(f, store)))
        for f in files:
            path = os.path.join(folder, f)
            if os.path.isfile(path) and not os.path.islink(path):
                yield "file", path


def attributes(path):
    """Extended attributes: a file's comment, where it was downloaded from."""
    return {name: os.getxattr(path, name, follow_symlinks=False) for name in sorted(os.listxattr(path, follow_symlinks=False))}


def version(path):
    """One exact version of a file, its comments included."""
    return sha(repr([sorted(attributes(path).items()), sha(read(path))]).encode())


def folder_hash(path):
    return sha(repr(sorted((rel, d[-1]) for rel, d in digests(path).items())).encode())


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


def as_bytes(value):
    return value.encode("utf-8", "surrogateescape") if isinstance(value, str) else value


def inspect_sqlite(path, look):
    # A copy, because opening a database folds its -wal file in and removes it.
    present, unread = look(read(path), pages=True)[0], {}
    with tempfile.TemporaryDirectory(prefix=".erase-", dir=os.path.dirname(path)) as aside:
        copy = os.path.join(aside, "db")
        shutil.copyfile(path, copy)
        if os.path.isfile(path + "-wal"):
            shutil.copyfile(path + "-wal", copy + "-wal")
        db = sqlite(copy)
        try:
            rows = sqlite_rows(db)
            for table in rows:
                for row in db.execute(f'SELECT * FROM "{table}"'):
                    for value in row:
                        if isinstance(value, (str, bytes)):
                            p, u = look(as_bytes(value))
                            present, unread = present or p, unread | u
            # A search index keeps the words apart, where nothing here finds them.
            for (name,) in db.execute("SELECT name FROM sqlite_master WHERE sql LIKE 'CREATE VIRTUAL%'").fetchall():
                unread[sha(repr([(t, r) for t, r in sorted(rows.items()) if t.startswith(name + "_")]).encode())] = f"search index {name}"
        except (sqlite3.Error, UnicodeError):
            unread[sha(read(path))] = "a database that doesn't open"
        finally:
            db.close()
    return present, unread


def inspect(kind, path, look):
    """(present, {hash of a part it could not read: why})"""
    if kind == "name":
        target = b"\n" + os.readlink(os.fsencode(path)) if os.path.islink(path) else b""
        return look(os.fsencode(os.path.basename(path)) + target)[0], {}
    if kind == "attributes":
        present, unread = False, {}
        for name, value in attributes(path).items():
            p, u = look(value)
            present = present or p or look(os.fsencode(name))[0]
            if name.startswith("user."):  # the rest are the system's own, in its own format
                unread |= u
        return present, unread
    if kind == "git":
        odd = git_beyond_us(path)
        present, unread = False, {folder_hash(path): f"a repository with {', '.join(odd)}"} if odd else {}
        index = os.path.join(path, "index")
        if os.path.isfile(index):
            present = look(read(index))[0]
        try:
            with without_its_settings(path):
                for kind_, body in git_objects(path):
                    p, u = look(body)
                    present = present or p
                    if kind_ != b"tree":  # names, and ids that aren't text
                        unread |= u
        except Refused:
            unread[folder_hash(path)] = "a repository git can't read"
        return present, unread
    data = read(path)
    if data.startswith(b"SQLite format 3\0"):
        return inspect_sqlite(path, look)
    main = re.sub("-(wal|shm)$", "", path)
    if main != path and os.path.isfile(main) and read(main).startswith(b"SQLite format 3\0"):
        return look(data, pages=True)[0], {}  # its rows are read with the database
    if data.startswith(b"PGDMP"):
        present, unread = look(run("pg_restore", "-f", "-", path))
        return present or look(data)[0], unread
    return look(data)


@contextlib.contextmanager
def times_kept(*paths):
    before = [(p, os.stat(p)) for p in paths]
    yield
    for p, info in before:
        os.utime(p, ns=(info.st_atime_ns, info.st_mtime_ns))


def scan(root, look):
    """([(kind, path)] that hold it, {path: {hash of an unread part: why}})"""
    present, unchecked = [], {}
    for kind, path in walk(root):
        rel = os.path.relpath(path, root)
        with times_kept(*({os.path.dirname(path), path} if kind in ("git", "file") else ())):
            found, unread = inspect(kind, path, look)
        if found:
            present.append((kind, rel))
        if unread:
            unchecked.setdefault(rel, {}).update(unread)
    return present, unchecked


def not_reviewed(unchecked, reviewed):
    left = {"/" + rel: {h: why for h, why in parts.items() if h not in reviewed.get("/" + rel, {})} for rel, parts in unchecked.items()}
    return {path: parts for path, parts in left.items() if parts}


def of_database(present):
    """A database's -wal file is cleaned by cleaning the database."""
    return sorted({(kind, re.sub("-(wal|shm)$", "", rel) if kind == "file" else rel) for kind, rel in present})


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
    """drop: {path: hashes of the versions someone has agreed to lose}"""
    for kind, rel in present:
        path = os.path.join(root, rel)
        if not os.path.lexists(path) or os.path.isdir(path) and kind not in ("git", "attributes"):
            continue  # already dropped, or a folder's name: the look afterwards decides
        if os.path.isfile(path) and not os.path.islink(path) and version(path) in drop.get("/" + rel, ()):
            os.remove(path)
            continue
        if kind == "name":
            continue
        if kind == "attributes":
            for name, value in attributes(path).items():
                if erase(value) != value:
                    os.setxattr(path, name, erase(value), follow_symlinks=False)
            continue
        with times_kept(path, os.path.dirname(path)):
            if kind == "git":
                with without_its_settings(path):
                    clean_git(path, erase)
            elif read(path).startswith(b"SQLite format 3\0"):
                clean_sqlite(path, erase)
            else:
                data = erase(read(path))
                with open(path, "r+b") as f:
                    f.write(data)


def digests(root):
    """Everything the erasure must leave exactly as it was. Extended attributes
    have a line of their own, so either half can be changed alone."""
    found = {}
    for folder, dirs, files in os.walk(root):
        for name in files + dirs:
            path = os.path.join(folder, name)
            rel, info = os.path.relpath(path, root), os.lstat(path)
            found[rel + ATTRIBUTES] = (sorted(attributes(path).items()),)
            owner = (info.st_mode, info.st_uid, info.st_gid)
            if os.path.islink(path):
                found[rel] = owner + (info.st_mtime_ns, sha(os.fsencode(os.readlink(path))))
            elif os.path.isfile(path):
                found[rel] = owner + (info.st_mtime_ns, sha(read(path)))
            else:
                found[rel] = owner + ("",)
    return found


ATTRIBUTES = "\0attributes"


def changed_elsewhere(before, after, targets):
    """What differs, outside the places that were to be cleaned."""
    meant = set()
    for kind, rel in targets:
        if kind == "attributes":
            meant.add(rel + ATTRIBUTES)
        elif kind == "file":  # an SQLite database's side files count as part of it
            meant |= {rel, rel + "-wal", rel + "-shm"}
            meant |= {name + ATTRIBUTES for name in tuple(meant) if name not in after}
    inside = tuple(rel + "/" for kind, rel in targets if kind == "git")
    return [name for name in before.keys() | after.keys()
            if before.get(name) != after.get(name) and name not in meant and not name.startswith(inside)]


@contextlib.contextmanager
def restored(snapshot, beside):
    """The whole backup, every root in it, in a private folder of its own.
    Never at the paths it names, which could be anywhere on this machine."""
    scratch = tempfile.mkdtemp(prefix=".erase-", dir=os.path.dirname(beside))
    try:
        try:  # without these restic would leave comments out, and say nothing
            os.setxattr(scratch, "user.erase", b"1")
        except OSError as error:
            raise Refused(f"{scratch} can't hold extended attributes: {error}")
        restic("restore", snapshot, "--target", scratch)
        yield scratch
    finally:
        shutil.rmtree(scratch)


def snapshots():
    return sorted(json.loads(restic("snapshots", "--json") or b"[]"), key=lambda s: s["time"])


def save(record, path):
    """Whole or not at all, and on the disk before anything relies on it."""
    with open(path + ".new", "w") as f:
        json.dump(record, f, indent=2)
        f.flush()
        os.fsync(f.fileno())
    os.replace(path + ".new", path)
    folder = os.open(os.path.dirname(os.path.abspath(path)), os.O_RDONLY)
    try:
        os.fsync(folder)
    finally:
        os.close(folder)


def repository():
    return json.loads(restic("cat", "config"))["id"]


def search(root, look, reviewed):
    report, work = {"backups": 0, "found_in": {}, "unchecked": {}}, []
    for snap in snapshots():
        report["backups"] += 1
        with restored(snap["id"], root) as scratch:
            present, unchecked = scan(scratch, look)
            if present:
                files = {rel: os.path.join(scratch, rel) for _, rel in present}
                report["found_in"][snap["id"]] = {"/" + rel: version(f) if os.path.isfile(f) else "a folder" for rel, f in sorted(files.items())}
                work.append((snap, present))
        for path, parts in not_reviewed(unchecked, reviewed).items():
            known = report["unchecked"].setdefault(path, {})
            for part, why in parts.items():
                known.setdefault(part, f"{why}, first in {snap['id'][:8]}")
    return report, work


def fingerprint(root):
    return sha(repr([sorted(attributes(root).items()), sorted(digests(root).items())]).encode())


def replacement(root, snap, targets, look, erase, seen_by_hand, drop):
    """Adds a cleaned copy of one backup. Returns its line in the record."""
    with restored(snap["id"], root) as scratch:
        before = digests(scratch)
        clean(scratch, targets, erase, drop)
        left, unchecked = scan(scratch, look)
        if left:
            raise Refused(f"it is in /{left[0][1]} in a form this cannot blank out; a reviewed drop removes a file whole. No original has been removed")
        unchecked = not_reviewed(unchecked, seen_by_hand)
        if unchecked:
            raise Refused("after the edit these hold something nobody has reviewed; no original has been removed: " + json.dumps(unchecked))
        changed = changed_elsewhere(before, digests(scratch), targets)
        if changed:
            raise Refused(f"cleaning {snap['id'][:8]} changed something else ({changed[0]!r}); no original has been removed")
        # Backed up from the path it came from, so the record matches.
        inside = os.path.join(scratch, root.lstrip("/"))
        expected = fingerprint(inside)
        os.rename(inside, root)
        args = ["backup", "--json", "--force", "--host", snap["hostname"], "--time", snap["time"][:19].replace("T", " ")]
        for tag in snap.get("tags") or []:
            args += ["--tag", tag]
        try:
            new = json.loads(restic(*args, root).splitlines()[-1])["snapshot_id"]
        finally:
            os.rename(root, inside)
            os.mkdir(root)
    return {"new": new, "fingerprint": expected, "verified": False}


def erase_passage(root, passage, reviewed=None, record_path=None):
    """Reports. With a record path, also adds the replacements."""
    root, reviewed = os.path.abspath(root), reviewed or {}
    seen_by_hand, drop = reviewed.get("unchecked", {}), reviewed.get("drop", {})
    if os.listdir(root):
        raise Refused(f"{root} is not empty")
    look, erase = Look(passage), Eraser(passage)
    report, work = search(root, look, seen_by_hand)
    if not record_path:
        return report
    if report["unchecked"]:
        raise Refused("these could not be read all the way through and nobody has reviewed them, so nothing was changed: "
                      + json.dumps(report["unchecked"]))
    for snap, _ in work:
        if snap["paths"] != [root]:
            raise Refused(f"{snap['id'][:8]} holds more than {root}: {', '.join(snap['paths'])}")
    record = {"repository": repository(), "passage": sha(passage), "affected": [], "prepared": False, "replaced": {}}
    if os.path.exists(record_path):
        saved = json.loads(read(record_path))
        if (saved["repository"], saved["passage"]) != (record["repository"], record["passage"]):
            raise Refused(f"{record_path} belongs to another erasure")
        record = saved
    # All of them, before the first is replaced: if this stops halfway, the
    # record must not look complete.
    record["affected"] = sorted({*record["affected"], *(snap["id"] for snap, _ in work)})
    record["prepared"] = False
    save(record, record_path)
    for snap, present in work:
        entry = record["replaced"].get(snap["id"])
        if not entry:
            entry = record["replaced"][snap["id"]] = replacement(root, snap, of_database(present), look, erase, seen_by_hand, drop)
            save(record, record_path)
        if entry["verified"]:
            continue
        with restored(entry["new"], root) as scratch:
            if fingerprint(os.path.join(scratch, root.lstrip("/"))) != entry["fingerprint"]:
                raise Refused(f"the replacement for {snap['id'][:8]} is not right; no original has been removed")
        entry["verified"] = True
        save(record, record_path)
    if any(not record["replaced"].get(old, {}).get("verified") for old in record["affected"]):
        raise Refused("some affected backups have no checked replacement; no original has been removed")
    record["prepared"] = True
    save(record, record_path)
    return report | {"replaced": {old: e["new"] for old, e in record["replaced"].items()}}


def finish(record_path):
    record = json.loads(read(record_path))
    if record["repository"] != repository():
        raise Refused(f"{record_path} belongs to another repository")
    if not record["prepared"]:
        raise Refused("the replacements are not all there yet: run the step that makes them again; nothing was removed")
    here = {s["id"] for s in snapshots()}
    for old in record["affected"]:
        entry = record["replaced"].get(old, {})
        if not entry.get("verified") or entry["new"] not in here:
            raise Refused(f"the replacement for {old[:8]} is missing or was never checked; nothing was removed")
    old = [o for o in record["affected"] if o in here]
    if old:
        restic("forget", *old)
    restic("prune", "--max-unused", "0")
    restic("check", "--read-data")
    save(record | {"finished": True}, record_path)
    return {"removed": old}


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--data")
    p.add_argument("--passage", help="file with the exact words")
    p.add_argument("--reviewed", help="JSON file: what a person has looked at")
    p.add_argument("--record", help="add the replacements, and write their ids here")
    p.add_argument("--finish", metavar="RECORD", help="remove the originals this record replaces")
    a = p.parse_args()
    if a.finish and (a.data or a.passage or a.reviewed or a.record) or not a.finish and not (a.data and a.passage):
        p.error("give --data and --passage, or only --finish")
    try:
        if a.finish:
            done = finish(a.finish)
        else:
            reviewed = json.loads(read(a.reviewed)) if a.reviewed else None
            done = erase_passage(a.data, read(a.passage).rstrip(b"\n"), reviewed, a.record)
        print(json.dumps(done, indent=2))
    except Refused as error:
        sys.exit(f"refused: {error}")
