# Erasing one passage from a resident's backups

`ops/backup/erase_passage.py` removes an exact passage from every backup in one
restic repository. **It has only run on made-up data. Do not use it on a real
resident until the list at the end is done.**

By default it only reports which backups hold the passage. With `--apply`, for each of
those it restores the backup, blanks the passage out, backs the result up with
the original date, host and tags, restores that, and compares every other file
with the original. Originals go only after every replacement has passed. Then
it prunes, checks the whole repository, and searches every backup again.

## Where the words hide

A plain text search misses most of these, and each has a test:

- **Git history.** Objects are compressed, and a deleted line stays in old commits. The history is rewritten, so commit ids change.
- **Gmail's encoding.** A session transcript holds the message body as base64url. The same words come out three ways, depending on where they start.
- **JSON inside JSON**, and PostgreSQL's own escaping on top of that.
- **SQLite's free pages**, where a deleted row stays, sometimes split across two pages.
- **The Chaos journal dump.** The passage is replaced at the same length, and the dump still restores.

Zip and gzip files are searched but only removed whole (`--drop`). PDFs, images
and other packed formats are listed under `not_looked_inside`.

## What it cannot do

It finds exact copies. It does not find a resident's own summary of the mail,
a translation, or a passage wrapped differently. Someone has to point at those.

## Before it touches a real resident

1. **Clean the live home first**, or the next backup brings the passage back.
2. **Update the house's record.** Replacements get new ids, and `agent_backup_snapshots.restic_snapshot_id` must follow, or a restore asks for a backup that is gone. `replaced` in the report is the old-to-new list.
3. **Decide what happens to the memory-graph checkpoint.** Its digest is recorded in the database, so a changed checkpoint fails verification.
4. **Hold backups and thinning** for that resident while it runs.
5. **Make it faster.** It restores every backup in full, and affected ones again. Large homes hold tens of gigabytes and up to about 200 backups.
6. **Deal with the nightly database dumps separately.** They hold conversations, and this does not touch them.
7. Get the person's explicit request, and tell the resident what is being removed.
