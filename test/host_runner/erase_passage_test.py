"""Erases a passage from a made-up home in a scratch restic repository.

Set RESTIC_TEST_BINARY to a checksum-verified restic, with PostgreSQL's client
programs on PATH and a local server that lets you create databases.
"""
import base64, email.message, email.policy, gzip, json, os, shutil, sqlite3, subprocess, sys, tempfile, unittest, uuid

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

    def empty(self):
        shutil.rmtree(self.data); os.mkdir(self.data)

    def open(self, snapshot):
        """Puts a backup where the home was, for the test to look at."""
        self.empty(); ep.restic("restore", f"{snapshot}:{self.data}", "--target", self.data)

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
        report = ep.erase_passage(self.data, MAIL.encode())
        self.assertEqual(before, [s["id"] for s in ep.snapshots()])
        self.assertEqual({before[1], before[2]}, set(report["found_in"]))
        day_two, day_three = (report["found_in"][s] for s in before[1:])
        self.assertEqual([os.path.join(self.data, f) for f in ("chaos-db/chaos-journal.dump", "chaos/state.db", "identity/.git",
                          "identity/journal.md", "state/claude/projects/s.jsonl")], day_two)
        self.assertIn(self.data + "/identity/.git", day_three)
        self.assertEqual({}, report["unchecked"])

    def test_erased_everywhere_and_the_rest_is_there(self):
        self.build(); before = ep.snapshots()
        report = ep.erase_passage(self.data, MAIL.encode(), apply=True)
        after = ep.snapshots()
        self.assertEqual(3, len(after)); self.assertEqual(before[0]["id"], after[0]["id"])
        self.assertEqual([s["time"][:19] for s in before], [s["time"][:19] for s in after])
        self.assertEqual({s["id"] for s in after[1:]}, set(report["replaced"].values()))
        # An independent look: no needle list, just the distinctive word, in every blob restic still has.
        self.open(after[1]["id"])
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
            look, erase = ep.Look(MAIL.encode()), ep.Eraser(MAIL.encode())
            self.assertEqual([("file", "x.db")], ep.scan(self.data, look)[0], pad)
            ep.clean_sqlite(path, erase)
            self.assertEqual([], ep.scan(self.data, look)[0])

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
        with self.assertRaisesRegex(ep.Refused, "work/export.gz in a form"): ep.erase_passage(self.data, MAIL.encode(), apply=True)
        self.assertEqual([old], [s["id"] for s in ep.snapshots()])
        shutil.rmtree(self.data); os.mkdir(self.data)
        ep.erase_passage(self.data, MAIL.encode(), drop=[self.data + "/work/export.gz"], apply=True)
        self.open(ep.snapshots()[0]["id"])
        self.assertEqual(["notes.txt"], os.listdir(self.path("work/x")[:-2]))

    # The next four are Mira's, from her review of the first version: each one
    # got a clean scan with the passage still there, or lost unrelated work.

    def test_git_keeps_what_is_staged_and_searches_its_own_files(self):
        self.write("identity/note", "first\n"); self.write("identity/mail", "none\n")
        self.git("init", "-q"); self.git("add", "."); self.git("commit", "-qm", "one")
        self.write("identity/mail", MAIL); self.git("add", "."); self.git("commit", "-qm", "Read this:\n\n" + MAIL)
        self.git("commit", "-q", "--amend", "-m", "Tidied"); self.write("identity/mail", "none\n"); self.git("commit", "-qam", "gone")
        self.write("identity/.git/COMMIT_EDITMSG", "Read this:\n\n" + MAIL)
        self.write("identity/note", "staged\n"); self.git("add", "note"); self.write("identity/note", "not staged\n")
        self.write("identity/both", KEEP + MAIL); self.git("add", "both")
        look, erase = ep.Look(MAIL.encode()), ep.Eraser(MAIL.encode())
        present, unchecked = ep.scan(self.data, look)
        self.assertEqual({"identity/.git", "identity/.git/COMMIT_EDITMSG", "identity/both"}, {rel for _, rel in present})
        self.assertEqual([], unchecked)
        ep.clean(self.data, present, erase, [])
        self.assertEqual(([], []), ep.scan(self.data, look))
        show = lambda *a: subprocess.run(["git", "-C", self.path("identity/x")[:-2], *a], check=True, capture_output=True, text=True).stdout
        self.assertEqual("staged\n", show("show", ":note")); self.assertEqual("not staged\n", open(self.path("identity/note")).read())
        self.assertIn(KEEP, show("show", ":both")); self.assertNotIn("Zephyr", show("show", ":both"))
        self.assertNotIn("Zephyr", open(self.path("identity/.git/COMMIT_EDITMSG")).read())
        # The amended-away commit is still there, under a name of its own.
        kept = show("for-each-ref", "--format=%(refname)", "refs/before-erasure").split()
        self.assertEqual(1, len(kept)); self.assertIn("Read this", show("log", "-1", "--format=%B", kept[0]))
        self.assertNotIn("Zephyr", show("log", "--all", "-p", "--format=%B"))

    def test_mail_opened_with_a_mail_parser_afterwards(self):
        for coding in ("base64", "quoted-printable"):
            for lead in range(3):
                mail = email.message.EmailMessage(policy=email.policy.SMTP)
                mail["Subject"] = "Booking"
                mail.set_content("Hi " + "é" * lead + "a" * lead + "\n" + MAIL + "\n" + KEEP, cte=coding)
                raw = mail.as_bytes()
                self.write("work/mail.eml", raw, "wb")
                self.write("state/t.jsonl", json.dumps({"tool": json.dumps({"raw": base64.urlsafe_b64encode(raw).decode()})}) + "\n")
                look, erase = ep.Look(MAIL.encode()), ep.Eraser(MAIL.encode())
                present = ep.scan(self.data, look)[0]
                self.assertEqual({"work/mail.eml", "state/t.jsonl"}, {rel for _, rel in present}, (coding, lead))
                ep.clean(self.data, present, erase, [])
                saved = open(self.path("work/mail.eml"), "rb").read()
                sent = base64.urlsafe_b64decode(json.loads(json.loads(open(self.path("state/t.jsonl")).read())["tool"])["raw"])
                for body in (saved, sent):
                    text = email.message_from_bytes(body, policy=email.policy.SMTP).get_body().get_payload(decode=True).decode("utf-8", "strict")
                    self.assertNotIn("Zephyr", text); self.assertIn(KEEP, text); self.assertIn("Hi " + "é" * lead + "a" * lead, text)

    def test_sqlite_values_keep_their_types(self):
        db = sqlite3.connect(self.path("x.db")); db.execute("create table m(a, b, c, d)")
        db.execute("insert into m values (?, ?, 7, null)", (MAIL.encode() + b"\xff\x00", MAIL + KEEP)); db.commit(); db.close()
        ep.clean_sqlite(self.path("x.db"), ep.Eraser(MAIL.encode()))
        db = sqlite3.connect(self.path("x.db"))
        row = db.execute("select typeof(a), typeof(b), typeof(c), typeof(d), a, b from m").fetchone(); db.close()
        self.assertEqual(("blob", "text", "integer", "null"), row[:4])
        self.assertTrue(row[4].endswith(b"\xff\x00")); self.assertNotIn(b"Zephyr", row[4]); self.assertTrue(row[5].endswith(KEEP))

    def test_what_cannot_be_read_stops_the_deletion(self):
        self.write("work/notes.txt", MAIL); self.write("work/scan.pdf", b"%PDF-1.7\n\x00\xff", "wb")
        self.write("work/page.html", "<p>" + MAIL.replace("&", "&amp;").replace("\n", "<br>\n").replace('"', "&quot;") + "</p>")
        self.backup(1); self.empty(); old = ep.snapshots()[0]["id"]
        with self.assertRaisesRegex(ep.Refused, "work/scan.pdf"): ep.erase_passage(self.data, MAIL.encode(), apply=True)
        self.empty()
        # Seen in the page by the second look, in a form the eraser doesn't know.
        with self.assertRaisesRegex(ep.Refused, "work/page.html in a form"):
            ep.erase_passage(self.data, MAIL.encode(), accept=[self.data + "/work/*.pdf"], apply=True)
        self.assertEqual([old], [s["id"] for s in ep.snapshots()])
        self.empty()
        ep.erase_passage(self.data, MAIL.encode(), accept=[self.data + "/work/*.pdf"], drop=[self.data + "/work/page.html"], apply=True)
        self.open(ep.snapshots()[0]["id"])
        self.assertEqual(["notes.txt", "scan.pdf"], sorted(os.listdir(self.path("work/x")[:-2])))

    def test_a_second_root_is_read_and_never_written_to(self):
        other = os.path.join(self.top, "elsewhere"); os.mkdir(other)
        with open(os.path.join(other, "mail.txt"), "w") as f: f.write(MAIL)
        self.write("work/notes.txt", KEEP)
        ep.restic("backup", "--host", "h", self.data, other)
        self.empty(); shutil.rmtree(other)
        report = ep.erase_passage(self.data, MAIL.encode())
        self.assertEqual([[os.path.join(other, "mail.txt")]], list(report["found_in"].values()))
        with self.assertRaisesRegex(ep.Refused, "holds more than"): ep.erase_passage(self.data, MAIL.encode(), apply=True)
        self.assertFalse(os.path.exists(other)); self.assertEqual([], os.listdir(self.data))
        self.assertEqual([], [n for n in os.listdir(self.top) if n.startswith(".erase-")])

    def test_a_repository_cannot_make_git_run_its_programs(self):
        self.write("identity/mail", MAIL); self.git("init", "-q"); self.git("add", "."); self.git("commit", "-qm", "one")
        proof = os.path.join(self.top, "ran"); hook = self.path("identity/.git/hooks/reference-transaction")
        with open(hook, "w") as f: f.write(f"#!/bin/sh\ntouch {proof}\n")
        os.chmod(hook, 0o755)
        self.git("config", "core.fsmonitor", hook); self.git("config", "core.hooksPath", os.path.dirname(hook))
        if os.path.exists(proof): os.remove(proof)
        before = open(self.path("identity/.git/config")).read()
        look, erase = ep.Look(MAIL.encode()), ep.Eraser(MAIL.encode())
        ep.clean(self.data, ep.scan(self.data, look)[0], erase, [])
        self.assertEqual([], ep.scan(self.data, look)[0]); self.assertFalse(os.path.exists(proof))
        self.assertEqual(before, open(self.path("identity/.git/config")).read())


if __name__ == "__main__":
    unittest.main()
