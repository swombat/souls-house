# Erasing one passage from a resident's backups

`ops/backup/erase_passage.py` removes an exact passage from every backup in one
restic repository. **It has only run on made-up data. Do not use it on a real
resident until the list at the end is done.**

It works in three steps, and only the last removes anything:

1. **Report.** Which backups hold the passage, in which files, and what it could not read. Changes nothing.
2. **Replace** (`--reviewed`, `--record`). For each affected backup it blanks the words out, backs the result up with the original date, host and tags, restores that, and compares every file. Each new id goes into the record file as soon as it exists.
3. **Finish** (`--finish`). Removes the originals, prunes, and checks the whole repository. It refuses unless every affected backup has a checked replacement. The full list of affected backups is in the record before the first one is made.

Between 2 and 3, whatever restores backups must be switched to the new ids. If a
step stops halfway, run it again: the record says what was done. Backups are
only ever restored into a private folder, never at the paths they name.

## Two searches that share nothing

The part that erases knows exact forms of the passage: plain, escaped by JSON or
PostgreSQL, and inside base64 or quoted-printable, which it decodes, edits and
encodes again so the message still opens.

The part that decides whether the words are gone shares no code with it. It
looks at the bytes as they are, and again after undoing each encoding it knows,
in every order; with and without markup; by letters and digits only. Any one of
those is enough to say the passage is there. In earlier versions what one search
threw away, the other never got to see (Mira's reviews, #1513).

## What stops it

- **A part it can't read**, such as a picture, a PDF, a search index, or reasoning the model's maker has sealed. Someone looks at it, then copies its entry from the report into the reviewed file. The entry covers that content at that path; another version has to be reviewed again. The same check runs after the edit.
- **The passage in a form it can't blank out**, such as HTML, a zip file or a file's name. A reviewed `drop` entry removes that version of a file whole, and a version is its contents and its comments.
- **A git repository with submodules, worktrees or special settings.**
- **A backup that holds more than the one home.**

## What changes besides the words

- **Git:** history is rewritten, so commit ids change and signatures are lost. What was staged stays staged. Commits that no branch reaches get a name under `refs/before-erasure/`. The reflog goes, and so do staged versions that were replaced before being committed.
- **SQLite:** the file is compacted, because deleted rows stay in its free pages. Every value and its type is compared.

## What it cannot do

It does not find a resident's own summary of the mail, a translation, or a few
words of it, and it does not join a passage that was stored in pieces, such as a
reply logged word by word. Someone has to point at those. Encoded data shorter
than 256 characters that isn't text passes without a mention, because ids and
checksums look the same. Mail parts are the exception: their headers say what
they are, so they are read or reported at any length.

## Before it touches a real resident

1. **Clean the live home first**, or the next backup brings the passage back.
2. **Update the house's record.** Replacements get new ids, and `agent_backup_snapshots.restic_snapshot_id` must follow, or a restore asks for a backup that is gone. The record file is the old-to-new list. Do this between replacing and finishing.
3. **Decide what happens to the memory-graph checkpoint.** Its digest is recorded in the database, so a changed checkpoint fails verification.
4. **Hold backups and thinning** for that resident while it runs.
5. **Make it faster.** It restores every backup in full, and affected ones twice more. Large homes hold tens of gigabytes and up to about 200 backups.
6. **Deal with the nightly database dumps separately.** They hold conversations, and this does not touch them.
7. Get the person's explicit request, and tell the resident what is being removed.
