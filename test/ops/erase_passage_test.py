"""Erases a passage from a made-up home in a scratch restic repository.

Set RESTIC_TEST_BINARY to a checksum-verified restic, with PostgreSQL's client
programs on PATH and a local server that lets you create databases.
"""
import base64, email.message, email.policy, gzip, io, json, os, shutil, sqlite3, subprocess, sys, tempfile, unicodedata, unittest, uuid, warnings, zipfile

os.environ["RESTIC_BINARY"] = os.environ.get("RESTIC_TEST_BINARY", "restic")
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "ops", "backup"))
import erase_passage as ep

MAIL = 'Your booking “Zephyr-7731” is confirmed:\nseat 14C, "business", café voucher included.'
KEEP = "We talked about the lighthouse at Finisterre before the mail was opened."

PLAIN = MAIL.replace("“", '"').replace("”", '"')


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

    def erase(self, **reviewed):
        """Both steps: add the replacements, then remove the originals."""
        record = os.path.join(self.top, "record.json")
        report = ep.erase_passage(self.data, MAIL.encode(), reviewed, record)
        ep.finish(record)
        return report

    def look(self, data):
        return ep.Look(MAIL.encode())(data)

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
                          "identity/journal.md", "state/claude/projects/s.jsonl")], list(day_two))
        self.assertIn(self.data + "/identity/.git", day_three)
        self.assertEqual({}, report["unchecked"])

    def test_erased_everywhere_and_the_rest_is_there(self):
        self.build(); before = ep.snapshots()
        report = self.erase()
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
        with self.assertRaisesRegex(ep.Refused, "work/export.gz in a form"): self.erase()
        self.assertEqual([old], [s["id"] for s in ep.snapshots()])
        path = self.data + "/work/export.gz"
        with self.assertRaisesRegex(ep.Refused, "in a form"): self.erase(drop={path: ["another version"]})
        self.erase(drop={path: [ep.erase_passage(self.data, MAIL.encode())["found_in"][old][path]]})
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
        self.assertEqual({}, unchecked)
        ep.clean(self.data, present, erase, {})
        self.assertEqual(([], {}), ep.scan(self.data, look))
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
                ep.clean(self.data, present, erase, {})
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
        with self.assertRaisesRegex(ep.Refused, "work/scan.pdf"): self.erase()
        report = ep.erase_passage(self.data, MAIL.encode())
        # Seen in the page by the second look, in a form the eraser doesn't know.
        with self.assertRaisesRegex(ep.Refused, "work/page.html in a form"): self.erase(unchecked=report["unchecked"])
        self.assertEqual([old], [s["id"] for s in ep.snapshots()])
        page = self.data + "/work/page.html"
        self.erase(unchecked=report["unchecked"], drop={page: [report["found_in"][old][page]]})
        self.open(ep.snapshots()[0]["id"])
        self.assertEqual(["notes.txt", "scan.pdf"], sorted(os.listdir(self.path("work/x")[:-2])))

    def test_a_second_root_is_read_and_never_written_to(self):
        other = os.path.join(self.top, "elsewhere"); os.mkdir(other)
        with open(os.path.join(other, "mail.txt"), "w") as f: f.write(MAIL)
        self.write("work/notes.txt", KEEP)
        ep.restic("backup", "--host", "h", self.data, other)
        self.empty(); shutil.rmtree(other)
        report = ep.erase_passage(self.data, MAIL.encode())
        self.assertEqual([[os.path.join(other, "mail.txt")]], [list(f) for f in report["found_in"].values()])
        with self.assertRaisesRegex(ep.Refused, "holds more than"): self.erase()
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
        ep.clean(self.data, ep.scan(self.data, look)[0], erase, {})
        self.assertEqual([], ep.scan(self.data, look)[0]); self.assertFalse(os.path.exists(proof))
        self.assertEqual(before, open(self.path("identity/.git/config")).read())

    def mail_part(self, charset):
        return (f"Subject: x\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\nContent-Type: text/plain; charset={charset}\r\n"
                "Content-Transfer-Encoding: base64\r\n\r\n" + base64.b64encode(PLAIN.encode(charset)).decode() + "\r\n--b--\r\n").encode()

    # Mira's second review: a clean verdict with readable copies still there.

    def test_spelled_another_way_it_is_still_found(self):
        seat = MAIL.replace("seat", "%s")
        html = MAIL.replace("&", "&amp;").replace('"', "&quot;")
        def zipped(entries, extra=b""):
            out = io.BytesIO()
            with warnings.catch_warnings(), zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
                warnings.simplefilter("ignore")
                for name, text in entries: z.writestr(name, text)
            return extra + out.getvalue()
        header = email.message.EmailMessage(policy=email.policy.SMTP); header["Subject"] = MAIL.replace("\n", " "); header.set_content(KEEP)
        ways = {
            "quoted-printable": (seat % "se=61t").encode(),
            "quoted-printable, lower case, line cut": (seat % "s=65a=\r\nt").encode(),
            "json escape": (json.dumps(seat % "s@t").replace("@", "\\u0065a")).encode(),
            "json in json": json.dumps(json.dumps(seat % "s@t").replace("@", "\\u0065a")).encode(),
            "attribute": f'<img alt="{html}">'.encode(),
            "attribute with numbers": f'<img alt="{html.replace("seat", "s&#101;at")}">'.encode(),
            "cut by tags": html.replace("seat", "se<b>at</b>").encode(),
            "link": ep.urllib.parse.quote(seat % "seat").replace("seat", "s%65at").encode(),
            "two entries with one name": zipped([("letter", MAIL), ("letter", KEEP)]),
            "zip in base64 in json": json.dumps({"data": base64.b64encode(zipped([("a", MAIL)])).decode()}).encode(),
            "escaped slashes": json.dumps({"data": base64.b64encode(("???" * 9 + MAIL).encode()).decode()}).replace("/", "\\/").encode(),
            "hex": b"\\\\x" + MAIL.encode().hex().encode(), "accents apart": unicodedata.normalize("NFD", MAIL).encode(),
            "utf-16": MAIL.encode("utf-16"), "latin-1 in base64": base64.b64encode(MAIL.translate({0x201c: '"', 0x201d: '"'}).encode("latin-1")),
            "mail subject": header.as_bytes(),
            "mail in json": json.dumps({"raw": "Content-Transfer-Encoding: base64\r\n\r\n" + base64.encodebytes(MAIL.encode()).decode()}).encode(),
            "short part in an old charset": self.mail_part("cp037"), "the same, inside json": json.dumps(self.mail_part("cp037").decode()).encode(),
            "the same, starting at the quote": json.dumps({"body": self.mail_part("cp037").split(b"--b\r\n")[1].decode()}).encode(),
            "the same, in json twice": json.dumps(json.dumps({"id": 7, "body": self.mail_part("cp037").split(b"--b\r\n")[1].decode(), "z": "abc"})).encode(),
            "the same, not base64": b"Content-Type: text/plain; charset=cp037\n\n" + PLAIN.encode("cp037"),
        }
        for name, data in ways.items():
            self.assertTrue(self.look(data)[0], name)
        self.assertFalse(self.look(KEEP.encode())[0])
        # The control: what the tool can blank, it does, and mail still opens.
        self.write("work/mail.eml", b"Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
                   + (seat % "se=61t").replace("“", "=E2=80=9C").replace("”", "=E2=80=9D").replace("é", "=C3=A9").encode() + KEEP.encode(), "wb")
        look = ep.Look(MAIL.encode()); present = ep.scan(self.data, look)[0]
        self.assertEqual([("file", "work/mail.eml")], present)
        ep.clean(self.data, present, ep.Eraser(MAIL.encode()), {}); self.assertEqual(([], {}), ep.scan(self.data, look))
        with open(self.path("work/mail.eml"), "rb") as f: body = email.message_from_binary_file(f).get_payload(decode=True)
        self.assertNotIn(b"Zephyr", body); self.assertIn(KEEP.encode(), body)

    def test_sealed_or_unreadable_parts_are_reported(self):
        noise = os.urandom(300)
        for name, data in {"sealed": b'{"reasoning":{"encrypted_content":"synthetic"}}', "sealed, nested": json.dumps(json.dumps({"signature": "abc"})).encode(),
                           "long base64": b'{"x":"' + base64.b64encode(noise) + b'"}', "long hex": noise.hex().encode(),
                           "short mail part": b"Subject: x\n\n--b\nContent-Type: application/x\nContent-Transfer-Encoding: base64\n\n" + base64.b64encode(noise[:40]) + b"\n--b--\n",
                           "zip with a part nobody lists": b"PK\x03\x04" + b"PK\x05\x06" + b"\0" * 18}.items():
            self.assertEqual((False, 1), (lambda p, u: (p, len(u)))(*self.look(data)), name)
        for data in (KEEP.encode(), b"x" * 900, base64.b64encode(KEEP.encode() * 9), b"id " + noise[:32].hex().encode(),
                     b"Content-Transfer-Encoding: base64\n\n" + base64.encodebytes(("é" + KEEP).encode() * 9),
                     b"Content-Type: text/plain; charset=latin-1\nContent-Transfer-Encoding: base64\n\n" + base64.encodebytes(("é" + KEEP).encode("latin-1") * 9)):
            self.assertEqual((False, {}), self.look(data))

    def test_names_and_leftovers_are_searched(self):
        name = "".join(c for c in MAIL if c.isalnum() or c == " ")
        self.write("work/" + name, KEEP); os.symlink("/nowhere/" + name, self.path("work/link"))
        self.write("identity/x", KEEP); self.git("init", "-q"); self.git("add", "."); self.git("commit", "-qm", "one")
        self.write("identity/.git/objects/pack/tmp_pack_1", MAIL)
        look = ep.Look(MAIL.encode()); present = ep.scan(self.data, look)[0]
        self.assertEqual({"work/" + name, "work/link", "identity/.git/objects/pack/tmp_pack_1"}, {rel for _, rel in present})
        ep.clean(self.data, present, ep.Eraser(MAIL.encode()), {})
        self.assertEqual({"work/" + name, "work/link"}, {rel for _, rel in ep.scan(self.data, look)[0]})

    def test_a_database_with_its_wal_file_is_read_without_changing_it(self):
        db = sqlite3.connect(self.path("live.db")); db.execute("PRAGMA journal_mode=WAL"); db.execute("PRAGMA wal_autocheckpoint=0")
        db.execute("create table m(body text)"); db.execute("insert into m values (?)", (MAIL,)); db.commit()
        db.execute("update m set body=?", (KEEP,)); db.commit()
        for tail in ("", "-wal", "-shm"): shutil.copy(self.path("live.db") + tail, self.path("home/x.db") + tail)
        db.close(); home = self.path("home/x")[:-2]
        look = ep.Look(MAIL.encode()); before = ep.digests(home)
        present, unchecked = ep.scan(home, look)
        self.assertEqual(([("file", "x.db-wal")], {}), (present, unchecked)); self.assertEqual(before, ep.digests(home))
        ep.clean(home, ep.of_database(present), ep.Eraser(MAIL.encode()), {}); self.assertEqual(([], {}), ep.scan(home, look))
        db = sqlite3.connect(self.path("home/x.db")); self.assertEqual([(KEEP,)], db.execute("select * from m").fetchall()); db.close()

    def test_a_review_covers_only_what_was_reviewed(self):
        self.write("work/notes.txt", MAIL); self.write("work/scan.pdf", b"%PDF-1.7\n\x00\xff", "wb"); self.backup(1)
        reviewed = {"unchecked": self.unchecked()}
        self.write("work/scan.pdf", b"%PDF-1.7\n\x00\xff another", "wb"); self.backup(2); self.empty(); old = ep.snapshots()
        with self.assertRaisesRegex(ep.Refused, "nobody has reviewed"): self.erase(**reviewed)
        self.assertEqual(old, ep.snapshots())
        self.erase(unchecked=self.unchecked()); self.assertEqual(2, len(ep.snapshots()))

    def unchecked(self):
        self.empty(); return ep.erase_passage(self.data, MAIL.encode())["unchecked"]

    def test_a_file_that_is_edited_is_reviewed_again(self):
        self.write("work/mixed.bin", b"\0\xff" + MAIL.encode(), "wb"); self.backup(1); old = ep.snapshots()
        reviewed = self.unchecked()
        with self.assertRaisesRegex(ep.Refused, "after the edit") as refusal: self.erase(unchecked=reviewed)
        self.assertEqual(old, ep.snapshots())
        path = self.data + "/work/mixed.bin"
        reviewed[path] |= json.loads(str(refusal.exception).split("removed: ")[1])[path]
        self.erase(unchecked=reviewed); self.assertNotEqual(old, ep.snapshots())

    def test_originals_stay_until_told_and_a_stop_halfway_can_be_resumed(self):
        self.build(); old = [s["id"] for s in ep.snapshots()]; record = os.path.join(self.top, "record.json")
        real, stop = ep.restic, []
        def failing(*args):
            if args[0] in stop: raise ep.Refused(f"{args[0]} stopped")
            return real(*args)
        ep.restic = failing; self.addCleanup(setattr, ep, "restic", real)
        # Stops while checking the second replacement.
        restores = []
        def second(*args):
            if args[0] == "restore": restores.append(args[1])
            if len(restores) == 7: restores.append(None); raise ep.Refused("cable pulled")
            return real(*args)
        ep.restic = second
        with self.assertRaisesRegex(ep.Refused, "cable"): ep.erase_passage(self.data, MAIL.encode(), None, record)
        with self.assertRaisesRegex(ep.Refused, "not all there yet"): ep.finish(record)
        ep.restic = failing
        replaced = ep.erase_passage(self.data, MAIL.encode(), None, record)["replaced"]
        self.assertEqual(set(old[1:]), set(replaced)); self.assertEqual(5, len(ep.snapshots()))
        self.assertTrue(set(old) <= {s["id"] for s in ep.snapshots()})
        with self.assertRaisesRegex(ep.Refused, "another erasure"): ep.erase_passage(self.data, KEEP.encode(), None, record)
        for step in ("forget", "prune", "check"):
            stop[:] = [step]
            with self.assertRaisesRegex(ep.Refused, step): ep.finish(record)
            self.assertEqual(replaced, {o: e["new"] for o, e in json.loads(ep.read(record))["replaced"].items()})
        stop.clear(); ep.finish(record)
        self.assertEqual({old[0], *replaced.values()}, {s["id"] for s in ep.snapshots()}); self.blobs_are_clean()

    # And her third.

    def test_stopping_between_two_replacements_is_not_complete(self):
        self.build(); old = {s["id"] for s in ep.snapshots()}; record = os.path.join(self.top, "record.json")
        real, made = ep.replacement, []
        def second_stops(*args):
            if made: raise KeyboardInterrupt
            made.append(1); return real(*args)
        ep.replacement = second_stops; self.addCleanup(setattr, ep, "replacement", real)
        with self.assertRaises(KeyboardInterrupt): ep.erase_passage(self.data, MAIL.encode(), None, record)
        saved = json.loads(ep.read(record))
        self.assertEqual((2, [True]), (len(saved["affected"]), [e["verified"] for e in saved["replaced"].values()]))
        with self.assertRaisesRegex(ep.Refused, "not all there yet"): ep.finish(record)
        # Even if the marker is wrong, the list decides.
        ep.save(saved | {"prepared": True}, record)
        with self.assertRaisesRegex(ep.Refused, "missing or was never checked"): ep.finish(record)
        self.assertTrue(old <= {s["id"] for s in ep.snapshots()})
        ep.replacement = real; ep.erase_passage(self.data, MAIL.encode(), None, record); ep.finish(record)
        self.assertEqual(3, len(ep.snapshots())); self.blobs_are_clean()

    def test_comments_on_files_and_folders(self):
        self.write("work/a.txt", KEEP); self.write("work/b.txt", KEEP)
        for rel, text in (("work/a.txt", MAIL), ("work/b.txt", KEEP), ("work/x", KEEP + MAIL)):
            os.setxattr(self.path(rel).removesuffix("/x"), "user.comment", text.encode())
        plain = ep.fingerprint(self.data); os.removexattr(self.path("work/b.txt"), "user.comment")
        self.assertNotEqual(plain, ep.fingerprint(self.data)); os.setxattr(self.path("work/b.txt"), "user.comment", KEEP.encode())
        self.backup(1); self.empty()
        self.assertEqual([[self.data + "/work", self.data + "/work/a.txt"]], [list(f) for f in ep.erase_passage(self.data, MAIL.encode())["found_in"].values()])
        self.erase(); self.assertEqual({}, ep.erase_passage(self.data, MAIL.encode())["found_in"])
        self.open(ep.snapshots()[0]["id"])
        self.assertEqual(KEEP.encode(), os.getxattr(self.path("work/b.txt"), "user.comment"))
        folder = os.getxattr(self.path("work/x")[:-2], "user.comment"); self.assertTrue(folder.startswith(KEEP.encode())); self.assertNotIn(b"Zephyr", folder)
        self.assertNotIn(b"Zephyr", os.getxattr(self.path("work/a.txt"), "user.comment")); self.assertEqual(KEEP, open(self.path("work/a.txt")).read())

    def test_a_drop_covers_only_the_version_reviewed_comments_included(self):
        look, erase = ep.Look(MAIL.encode()), ep.Eraser(MAIL.encode()); note = self.path("note")
        self.write("note", MAIL); os.setxattr(note, "user.keep", b"one"); drop = {"/note": [ep.version(note)]}
        os.setxattr(note, "user.keep", b"two")
        ep.clean(self.data, ep.scan(self.data, look)[0], erase, drop); self.assertEqual(b"two", os.getxattr(note, "user.keep"))
        self.write("note", MAIL); os.setxattr(note, "user.keep", b"one")
        ep.clean(self.data, ep.scan(self.data, look)[0], erase, drop); self.assertFalse(os.path.exists(note))


if __name__ == "__main__":
    unittest.main()
