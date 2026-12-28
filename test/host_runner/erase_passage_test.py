"""Erases a passage from a made-up home in a scratch restic repository.

Set RESTIC_TEST_BINARY to a checksum-verified restic, with PostgreSQL's client
programs on PATH and a local server that lets you create databases.
"""
import base64, gzip, json, os, shutil, sqlite3, subprocess, sys, tempfile, unittest, uuid

os.environ["RESTIC_BINARY"] = os.environ.get("RESTIC_TEST_BINARY", "restic")
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "ops", "backup"))
import erase_passage as ep

MAIL = 'Your booking “Zephyr-7731” is confirmed:\nseat 14C, "business", café voucher included.'
KEEP = "We talked about the lighthouse at Finisterre before the mail was opened."


@unittest.skipUnless(os.environ.get("RESTIC_TEST_BINARY"), "published restic executable not supplied")
class ErasePassageTest(unittest.TestCase):
    def setUp(self):
        self.top = tempfile.mkdtemp()
        self.data = os.path.join(self.top, "data"); os.mkdir(self.data)
        os.environ.update(RESTIC_REPOSITORY=os.path.join(self.top, "repo"), RESTIC_PASSWORD="synthetic",
                          RESTIC_CACHE_DIR=os.path.join(self.top, "cache"),
                          GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        ep.restic("init")
        self.db = "erase_test_" + uuid.uuid4().hex[:8]
        subprocess.run(["createdb", self.db], check=True)

    def tearDown(self):
        subprocess.run(["dropdb", self.db], check=True)
        shutil.rmtree(self.top)

    def path(self, rel):
        full = os.path.join(self.data, rel); os.makedirs(os.path.dirname(full), exist_ok=True); return full

    def write(self, rel, text, mode="w"):
        with open(self.path(rel), mode) as f: f.write(text)

    def git(self, *args):
        subprocess.run(["git", "-C", self.path("identity/x")[:-2], *args], check=True, capture_output=True)

    def psql(self, sql):
        subprocess.run(["psql", "-qd", self.db], input=sql.encode(), check=True)

    def dump(self):
        os.makedirs(os.path.dirname(self.path("chaos-db/chaos-journal.dump")), exist_ok=True)
        subprocess.run(["pg_dump", "-Fc", "-Z0", "-f", self.path("chaos-db/chaos-journal.dump"), self.db], check=True)

    def backup(self, day):
        ep.restic("backup", "--host", "h", "--tag", "agent-1", "--time", f"2026-12-{day:02} 04:00:00", self.data)

    def build(self):
        # Day 1: before the mail was read.
        self.write("identity/journal.md", KEEP + "\n")
        self.git("init", "-q"); self.git("add", "."); self.git("commit", "-qm", "one")
        os.symlink("journal.md", self.path("identity/latest"))
        self.write("work/notes.txt", KEEP); os.chmod(self.path("work/notes.txt"), 0o600)
        self.psql("create table journal_entries(id int, item jsonb, note text);")
        self.psql(f"insert into journal_entries values (1, '{json.dumps({'t': KEEP})}', '{KEEP}');")
        db = sqlite3.connect(self.path("chaos/state.db")); db.execute("create table m(id integer primary key, body text)")
        db.execute("insert into m(body) values (?)", (KEEP,)); db.commit(); db.close()
        self.dump(); self.backup(1)
        # Day 2: the mail is read and lands everywhere a resident's home puts things.
        self.write("identity/journal.md", "Read: " + MAIL + "\n", "a")
        self.git("commit", "-qam", "two")
        body = base64.urlsafe_b64encode(("Hi!\r\n" + MAIL + "\r\nBye").encode()).decode()
        self.write("state/claude/projects/s.jsonl", json.dumps({"u": KEEP}) + "\n"
                   + json.dumps({"tool": json.dumps({"payload": {"data": body}})}) + "\n"
                   + json.dumps({"tool": json.dumps({"text": MAIL}, ensure_ascii=False)}, ensure_ascii=False) + "\n")
        item = json.dumps({"out": json.dumps({"text": MAIL})}).replace("'", "''")
        self.psql(f"insert into journal_entries values (2, '{item}', '{MAIL}');")
        db = sqlite3.connect(self.path("chaos/state.db"))
        db.execute("insert into m(body) values (?)", ("y" * 4050 + MAIL + "z" * 9000,)); db.commit(); db.close()
        self.write("work/notes.txt", KEEP + " Unrelated work.")
        self.dump(); self.backup(2)
        # Day 3: the resident deletes it. Git, SQLite's free pages and day 2 still have it.
        self.write("identity/journal.md", KEEP + "\n"); self.git("commit", "-qam", "three")
        db = sqlite3.connect(self.path("chaos/state.db")); db.execute("delete from m where id=2"); db.commit(); db.close()
        self.psql("delete from journal_entries where id=2"); os.remove(self.path("state/claude/projects/s.jsonl"))
        self.dump(); self.backup(3)
        shutil.rmtree(self.data); os.mkdir(self.data)

    def test_dry_run_changes_nothing(self):
        self.build(); before = [s["id"] for s in ep.snapshots()]
        report = ep.erase(self.data, MAIL.encode())
        self.assertEqual(before, [s["id"] for s in ep.snapshots()])
        self.assertEqual({before[1], before[2]}, set(report["found_in"]))
        day_two, day_three = (report["found_in"][s] for s in before[1:])
        self.assertEqual(["chaos-db/chaos-journal.dump (pgdump)", "chaos/state.db (sqlite)", "identity/.git (git)",
                          "identity/journal.md (plain)", "state/claude/projects/s.jsonl (plain)"], day_two)
        self.assertIn("identity/.git (git)", day_three)

    def test_erased_everywhere_and_the_rest_is_there(self):
        self.build(); before = ep.snapshots()
        report = ep.erase(self.data, MAIL.encode(), apply=True)
        after = ep.snapshots()
        self.assertEqual(3, len(after)); self.assertEqual(before[0]["id"], after[0]["id"])
        self.assertEqual([s["time"][:19] for s in before], [s["time"][:19] for s in after])
        self.assertEqual({s["id"] for s in after[1:]}, set(report["replaced"].values()))
        # An independent look: no needle list, just the distinctive word, in every blob restic still has.
        ep.restore(after[1]["id"], self.data)
        self.assertIn(KEEP, open(self.path("identity/journal.md")).read())
        self.assertIn(KEEP, open(self.path("state/claude/projects/s.jsonl")).read())
        for line in open(self.path("state/claude/projects/s.jsonl")): json.loads(json.loads(line).get("tool", "{}"))
        log = subprocess.run(["git", "-C", self.path("identity/x")[:-2], "log", "-p", "--format=%s"], capture_output=True, text=True, check=True).stdout
        self.assertIn("two", log); self.assertNotIn("Zephyr", log)
        subprocess.run(["git", "-C", self.path("identity/x")[:-2], "fsck", "--strict"], check=True, capture_output=True)
        # The database dump still restores, with both rows.
        subprocess.run(["dropdb", self.db], check=True); subprocess.run(["createdb", self.db], check=True)
        subprocess.run(["pg_restore", "--no-owner", "-d", self.db, self.path("chaos-db/chaos-journal.dump")], check=True)
        rows = subprocess.run(["psql", "-Atd", self.db, "-c", "select item::text||note from journal_entries order by id"], capture_output=True, text=True, check=True).stdout
        self.assertIn(KEEP, rows); self.assertNotIn("Zephyr", rows)
        db = sqlite3.connect(self.path("chaos/state.db"))
        self.assertEqual([KEEP], [r[0] for r in db.execute("select body from m where id=1")]); db.close()
        # Gmail's own encoding, decoded here rather than by the tool.
        first_tool = open(self.path("state/claude/projects/s.jsonl")).read().split("\n")[1]
        body = base64.urlsafe_b64decode(json.loads(json.loads(first_tool)["tool"])["payload"]["data"])
        self.assertNotIn(b"Zephyr", body); self.assertIn(b"Bye", body)
        self.blobs_are_clean()

    # The value's total length stays fixed: with it changing too, the page
    # boundary moves along with the passage and never falls inside it.
    def test_a_deleted_long_value_split_across_sqlite_pages(self):
        for pad in range(0, 4300, 37):
            path = self.path("x.db")
            if os.path.exists(path): os.remove(path)
            db = sqlite3.connect(path); db.execute("create table m(body text)")
            db.execute("insert into m values (?)", ("y" * pad + MAIL + "z" * (9000 - pad),)); db.commit()
            db.execute("PRAGMA secure_delete = OFF")  # Debian builds SQLite with it on
            db.execute("delete from m"); db.commit(); db.close()
            needles = ep.forms(MAIL.encode())
            self.assertEqual([("sqlite", "x.db")], ep.scan(self.data, needles)[0], pad)
            ep.clean_sqlite(path, needles)
            self.assertEqual([], ep.scan(self.data, needles)[0])

    def blobs_are_clean(self):
        for blob in ep.restic("list", "blobs").decode().split("\n"):
            if blob.startswith("data"):
                raw = ep.restic("cat", "blob", blob.split()[1])
                self.assertNotIn(b"Zephyr", raw)

    def test_packed_file_is_refused_then_dropped_whole(self):
        self.write("work/notes.txt", KEEP)
        with gzip.open(self.path("work/export.gz"), "wb") as f: f.write(MAIL.encode())
        self.backup(1); shutil.rmtree(self.data); os.mkdir(self.data)
        old = ep.snapshots()[0]["id"]
        with self.assertRaisesRegex(ep.Refused, "--drop work/export.gz"): ep.erase(self.data, MAIL.encode(), apply=True)
        self.assertEqual([old], [s["id"] for s in ep.snapshots()])
        shutil.rmtree(self.data); os.mkdir(self.data)
        ep.erase(self.data, MAIL.encode(), drop=["work/export.gz"], apply=True)
        self.assertEqual(["notes.txt"], os.listdir(self.path("work/x")[:-2]))


if __name__ == "__main__":
    unittest.main()
