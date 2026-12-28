#!/usr/bin/env python3
"""Erase one exact passage from every backup in a restic repository.

Dry run by default: says which backups hold it. With --apply it rewrites those
backups with the passage blanked out, proves the rewritten ones, and only then
removes the originals. Nothing else in a backup changes.

    RESTIC_REPOSITORY=... RESTIC_PASSWORD=... \
      erase_passage.py --data /data --passage passage.txt [--drop PATH] [--apply]

--data must be an empty directory at the path the backups were taken from.
"""
import argparse, base64, gzip, hashlib, io, json, os, re, shutil, sqlite3, subprocess, sys, zipfile

RESTIC = os.environ.get("RESTIC_BINARY", "restic")


class Refused(Exception):
    pass


def forms(passage):
    """The ways the same words are stored. Longest first, so a longer form is
    never half-replaced by a shorter one."""
    text = passage.decode("utf-8")
    found = {passage}
    for ascii_only in (True, False):
        once = json.dumps(text, ensure_ascii=ascii_only)[1:-1]
        # A tool result is JSON inside a JSON transcript line.
        found |= {once.encode(), json.dumps(once, ensure_ascii=ascii_only)[1:-1].encode()}
    # PostgreSQL's COPY text escapes backslashes and control characters again.
    for form in list(found):
        found.add(form.replace(b"\\", b"\\\\").replace(b"\n", b"\\n").replace(b"\r", b"\\r").replace(b"\t", b"\\t"))
    # Gmail returns message bodies as base64url. The same words come out three
    # different ways, depending on where they start in the message.
    for lead in range(3):
        coded = base64.b64encode(b"\0" * lead + passage)
        first = (lead * 8 + 5) // 6
        last = (lead + len(passage)) * 8 // 6
        if last - first >= 16:
            found |= {coded[first:last], coded[first:last].replace(b"+", b"-").replace(b"/", b"_")}
    return sorted(found, key=len, reverse=True)


def holds(data, needles):
    return any(n in data for n in needles)


def blank(data, needles):
    # Same length, so files with internal offsets stay valid.
    for n in needles:
        data = data.replace(n, b"x" * len(n))
    return data


def run(*args, stdin=None, cwd=None):
    result = subprocess.run(args, input=stdin, capture_output=True, cwd=cwd)
    if result.returncode:
        raise Refused(f"{os.path.basename(args[0])} {args[1]} failed: {result.stderr.decode(errors='replace')[-400:]}")
    return result.stdout


def restic(*args):
    return run(RESTIC, *args)


def walk(root):
    """Files, and git repositories as one item each."""
    for folder, dirs, files in os.walk(root):
        for d in list(dirs):
            path = os.path.join(folder, d)
            if os.path.islink(path):
                dirs.remove(d)
            elif os.path.exists(os.path.join(path, "HEAD")) and os.path.isdir(os.path.join(path, "objects")):
                dirs.remove(d)
                yield "git", path
        for f in files:
            path = os.path.join(folder, f)
            if os.path.isfile(path) and not os.path.islink(path):
                yield "file", path


def git_data(path):
    return run("git", "-c", "safe.directory=*", "--git-dir", path, "cat-file", "--batch-all-objects", "--batch")


def read(path):
    with open(path, "rb") as f:
        return f.read()


def pieces(needles):
    """A long value in SQLite is split across pages, and a deleted one stays in
    the free pages that way. One split spoils one piece, so of two or more
    whole pieces at least one still matches."""
    return [n[at:at + 16] for n in needles for at in range(0, len(n) - 15, 16)]


def contents(path):
    """(kind, bytes to search). `opaque` means nobody looked inside."""
    data = read(path)
    if data.startswith(b"SQLite format 3\0"):
        db = sqlite3.connect(path)
        try:
            return "sqlite", "\n".join(db.iterdump()).encode(errors="surrogateescape"), data
        finally:
            db.close()
    if data.startswith(b"PGDMP"):
        return "pgdump", data + run("pg_restore", "-f", "-", path)
    if data.startswith(b"\x1f\x8b"):
        return "packed", data + gzip.decompress(data)
    if data.startswith(b"PK\x03\x04"):
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            return "packed", data + b"\n".join(z.read(n) for n in z.namelist())
    if re.match(rb"%PDF|\x89PNG|\xff\xd8\xff|7z\xbc\xaf|\x28\xb5\x2f\xfd|\xfd7zXZ|BZh", data):
        return "opaque", data
    return "plain", data


def scan(root, needles):
    hits, opaque = [], []
    for kind, path in walk(root):
        rel = os.path.relpath(path, root)
        if kind == "git":
            if holds(git_data(path), needles):
                hits.append(("git", rel))
            continue
        kind, data, *pages = contents(path)
        if holds(data, needles) or any(holds(p, pieces(needles)) for p in pages):
            hits.append((kind, rel))
        elif kind == "opaque":
            opaque.append(rel)
    return hits, opaque


def clean_git(path, needles):
    git = ("git", "-c", "safe.directory=*", "--git-dir", path)
    stream = run(*git, "fast-export", "--all", "--signed-tags=strip", "--tag-of-filtered-object=rewrite",
                 "--reencode=no", "--full-tree")
    out = io.BytesIO()
    source = io.BytesIO(stream)
    for line in source:
        size = re.fullmatch(rb"data (\d+)\n", line)
        if size:
            body = blank(source.read(int(size[1])), needles)
            out.write(b"data %d\n" % len(body) + body)
        else:
            out.write(line)
    run(*git, "fast-import", "--force", "--quiet", stdin=out.getvalue())
    if os.path.basename(path) == ".git":
        run("git", "-c", "safe.directory=*", "reset", "--mixed", "--quiet", cwd=os.path.dirname(path))
    run(*git, "reflog", "expire", "--expire=now", "--all")
    for leftover in ("ORIG_HEAD", "FETCH_HEAD"):
        if os.path.exists(os.path.join(path, leftover)):
            os.remove(os.path.join(path, leftover))
    run(*git, "gc", "--prune=now", "--quiet")


def clean_sqlite(path, needles):
    db = sqlite3.connect(path)
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    tables = [r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table' AND sql NOT LIKE 'CREATE VIRTUAL%'")]
    for table in tables:
        for column in [r[1] for r in db.execute(f'PRAGMA table_info("{table}")')]:
            for n in needles:
                for value in (n.decode(errors="surrogateescape"), n):
                    db.execute(f'UPDATE "{table}" SET "{column}"=replace("{column}",?,?) WHERE typeof("{column}")=? AND instr("{column}",?)',
                               (value, "x" * len(value), "text" if isinstance(value, str) else "blob", value))
    db.commit()
    db.execute("VACUUM")
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    if db.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
        raise Refused(f"{path} failed its integrity check after cleaning")
    db.close()


def clean(root, hits, needles, drop):
    for kind, rel in hits:
        path = os.path.join(root, rel)
        if rel in drop:
            os.remove(path)
            continue
        if kind == "packed" or kind == "opaque":
            raise Refused(f"it is inside {rel}, which can only be removed whole: pass --drop {rel}")
        before, folder = os.stat(path), os.stat(os.path.dirname(path))
        if kind == "git":
            clean_git(path, needles)
        elif kind == "sqlite":
            clean_sqlite(path, needles)
        else:
            data = blank(read(path), needles)
            with open(path, "r+b") as f:
                f.write(data)
        os.utime(path, ns=(before.st_atime_ns, before.st_mtime_ns))
        os.utime(os.path.dirname(path), ns=(folder.st_atime_ns, folder.st_mtime_ns))


def digests(root, skip):
    """Everything the erasure must leave exactly as it was."""
    result = {}
    for folder, dirs, files in os.walk(root):
        for name in files + [d for d in dirs if os.path.islink(os.path.join(folder, d))]:
            path = os.path.join(folder, name)
            rel = os.path.relpath(path, root)
            if any(rel == s or rel.startswith(s + "/") for s in skip) or not (os.path.isfile(path) or os.path.islink(path)):
                continue
            info = os.lstat(path)
            body = os.readlink(path).encode() if os.path.islink(path) else read(path)
            result[rel] = (info.st_mode, info.st_uid, info.st_gid, info.st_mtime_ns, hashlib.sha256(body).hexdigest())
    return result


def restore(snapshot, root):
    for name in os.listdir(root):
        path = os.path.join(root, name)
        shutil.rmtree(path) if os.path.isdir(path) and not os.path.islink(path) else os.remove(path)
    restic("restore", snapshot, "--target", "/")


def snapshots():
    return sorted(json.loads(restic("snapshots", "--json") or b"[]"), key=lambda s: s["time"])


def erase(root, passage, drop=(), apply=False):
    root = os.path.abspath(root)
    if os.listdir(root):
        raise Refused(f"{root} is not empty")
    if len(passage) < 32:
        raise Refused("the passage is too short to be sure of")
    needles = forms(passage)
    report = {"backups": 0, "found_in": {}, "not_looked_inside": [], "replaced": {}}
    unseen, planned = set(), []
    for snap in snapshots():
        report["backups"] += 1
        restore(snap["id"], root)
        hits, opaque = scan(root, needles)
        unseen |= set(opaque)
        if not hits:
            continue
        report["found_in"][snap["id"]] = sorted(f"{rel} ({kind})" for kind, rel in hits)
        if not apply:
            continue
        # An SQLite read can move its -wal, so siblings count as part of it.
        touched = [rel for _, rel in hits] + [rel + tail for _, rel in hits for tail in ("-wal", "-shm")]
        restore(snap["id"], root)
        untouched = digests(root, touched)
        clean(root, hits, needles, drop)
        if scan(root, needles)[0]:
            raise Refused(f"still present after cleaning {snap['id'][:8]}; nothing has been removed")
        args = ["backup", "--json", "--force", "--host", snap["hostname"], "--time", snap["time"][:19].replace("T", " ")]
        for tag in snap.get("tags") or []:
            args += ["--tag", tag]
        lines = restic(*args, *snap["paths"]).splitlines()
        new = json.loads(lines[-1])["snapshot_id"]
        restore(new, root)
        if scan(root, needles)[0] or digests(root, touched) != untouched:
            raise Refused(f"the replacement for {snap['id'][:8]} is not right; no original has been removed")
        planned.append((snap["id"], new))
    report["not_looked_inside"] = sorted(unseen)
    if planned:
        restic("forget", *[old for old, _ in planned])
        restic("prune", "--max-unused", "0")
        restic("check", "--read-data")
        report["replaced"] = dict(planned)
        for snap in snapshots():
            restore(snap["id"], root)
            if scan(root, needles)[0]:
                raise Refused(f"still present in {snap['id'][:8]} after the erasure")
    return report


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--data", required=True)
    p.add_argument("--passage", required=True, help="file with the exact words")
    p.add_argument("--drop", action="append", default=[], help="remove this file whole where it holds the passage")
    p.add_argument("--apply", action="store_true")
    a = p.parse_args()
    try:
        print(json.dumps(erase(a.data, read(a.passage).rstrip(b"\n"), a.drop, a.apply), indent=2))
    except Refused as error:
        sys.exit(f"refused: {error}")
