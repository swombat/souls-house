# Erasing one passage from a resident's backups

`ops/backup/erase_passage.py` removes an exact passage from every backup in one
restic repository. **It has only run on made-up data. Do not use it on a real
resident until the list at the end is done.**

By default it only reports: which backups hold the passage, and which files it
could not read all the way through. Backups are only ever restored into a
private folder, never at the paths they name.

With `--apply`, for each backup that holds the passage it blanks the words out,
backs the result up with the original date, host and tags, restores that, and
compares every file. Originals go only after every replacement has passed. Then
it prunes and checks the whole repository.

## Two searches that share nothing

The part that erases knows exact forms of the passage: plain, escaped by JSON or
PostgreSQL, and inside base64 or quoted-printable, which it decodes, edits and
encodes again so the message still opens.

The part that decides whether the words are gone does not use that list. It
decodes, throws away markup and everything but letters and digits, and compares
what is left. If it still sees the passage, nothing is deleted. In the first
version one search did both jobs, so what it missed passed twice (Mira, #1513).

## What stops it

- **A file it can't read**, such as a picture, a PDF or a database's search index. Someone looks at it, then names it with `--accept-unchecked`.
- **The passage in a form it can't blank out**, such as HTML or a zip file. `--drop` removes that file whole.
- **A git repository with submodules, worktrees or special settings.**
- **A backup that holds more than the one home.**

## What changes besides the words

- **Git:** history is rewritten, so commit ids change and signatures are lost. What was staged stays staged. Commits that no branch reaches get a name under `refs/before-erasure/`. The reflog goes, and so do staged versions that were replaced before being committed.
- **SQLite:** the file is compacted, because deleted rows stay in its free pages. Every value and its type is compared.

## What it cannot do

It does not find a resident's own summary of the mail, a translation, or a few
words of it. Someone has to point at those. It also can't see inside encrypted
data, such as the sealed reasoning some models leave in a transcript.

## Before it touches a real resident

1. **Clean the live home first**, or the next backup brings the passage back.
2. **Update the house's record.** Replacements get new ids, and `agent_backup_snapshots.restic_snapshot_id` must follow, or a restore asks for a backup that is gone. `replaced` in the report is the old-to-new list.
3. **Decide what happens to the memory-graph checkpoint.** Its digest is recorded in the database, so a changed checkpoint fails verification.
4. **Hold backups and thinning** for that resident while it runs.
5. **Make it faster.** It restores every backup in full, and affected ones twice more. Large homes hold tens of gigabytes and up to about 200 backups.
6. **Deal with the nightly database dumps separately.** They hold conversations, and this does not touch them.
7. Get the person's explicit request, and tell the resident what is being removed.
