"""The review status is the merge gate, so its refusals are the contract."""
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
# A .pyc under scripts/ would trip the Rails identity-leak scan of that tree.
sys.dont_write_bytecode = True
_loader = SourceFileLoader("review_status", str(ROOT / "scripts" / "review-status"))
_spec = spec_from_loader("review_status", _loader)
review_status = module_from_spec(_spec)
_loader.exec_module(review_status)

HEAD = "0123456789abcdef0123456789abcdef01234567"
CLEAN = {"path": ["enablePullRequestAutoMerge"], "message": "Pull request Pull request is in clean status"}


def pull(state="open", sha=HEAD, draft=False):
    return {"number": 7, "state": state, "head": {"sha": sha}, "node_id": "PR_7", "draft": draft}


class FakeGitHub:
    """Records every call in order, so tests can assert what reached GitHub first."""

    def __init__(self, pr, statuses=(), pulls_for_sha=()):
        self.pr, self.statuses, self.pulls_for_sha, self.calls = pr, list(statuses), list(pulls_for_sha), []
        self.arm = {"data": {"enablePullRequestAutoMerge": {
            "pullRequest": {"number": 7, "autoMergeRequest": {"mergeMethod": "SQUASH"}},
        }}}

    def __call__(self, method, url, auth, body=None):
        if url.endswith("/graphql"):
            name = body["query"].split("{")[1].split("(")[0].strip()
            self.calls.append(("graphql", name))
            if name == "enablePullRequestAutoMerge":
                self.mutation = body
                return self.arm
            return {"data": {}}
        self.calls.append((method, url.split("/repos/")[1].split("/", 2)[2], (body or {}).get("context")))
        if method == "GET" and "/pulls/" in url:
            return self.pr
        if method == "GET" and url.endswith("/pulls"):
            return self.pulls_for_sha
        if method == "GET":
            return {"sha": HEAD, "statuses": self.statuses}
        return {}


class AlreadyGreen(FakeGitHub):
    def __init__(self):
        super().__init__(pull(), [{"context": f"review/{who}", "state": "success"}
                                  for who in ("lume", "mira", "quorum")])
        self.arm = {"errors": [CLEAN]}
        self.fresh = dict(pull(), mergeable_state="clean", base={"ref": "master"})
        self.combined = {"sha": HEAD, "total_count": 3, "statuses": self.statuses.copy()}
        self.run = {"name": "CI result", "head_sha": HEAD, "app": {"id": 15368},
                    "status": "completed", "conclusion": "success"}
        self.merges = []
        self.result = {"merged": True, "sha": "a" * 40}

    def __call__(self, method, url, auth, body=None):
        if method == "PUT":
            self.merges.append((url, body))
            return self.result
        if method == "GET" and hasattr(self, "mutation"):
            if url.endswith(f"/commits/{HEAD}/check-runs?check_name=CI%20result&filter=latest"):
                return {"total_count": 1, "check_runs": [self.run]}
            if url.endswith(f"/commits/{HEAD}/status?per_page=100"):
                return self.combined
            if url.endswith("/pulls/7"):
                return self.fresh
            raise AssertionError(url)
        return super().__call__(method, url, auth, body)


class ReviewStatusTest(unittest.TestCase):
    def test_approves_only_the_head_that_was_read(self):
        self.assertEqual(review_status.check_head(pull(), "0123456"), HEAD)
        with self.assertRaisesRegex(review_status.Refused, "read the new head"):
            review_status.check_head(pull(sha="f" * 40), "0123456")

    def test_refuses_a_short_or_missing_sha(self):
        with self.assertRaisesRegex(review_status.Refused, "at least 7"):
            review_status.check_head(pull(), "0123")

    def test_refuses_a_closed_pull_request(self):
        with self.assertRaisesRegex(review_status.Refused, "closed"):
            review_status.check_head(pull(state="closed"), "0123456")

    def test_each_resident_writes_their_own_slot(self):
        self.assertEqual(
            review_status.status_body("approve", "Mira: read  the diff"),
            {"state": "success", "context": "review/mira", "description": "Mira: read the diff"},
        )
        self.assertEqual(review_status.status_body("block", "Reed: lock too late")["state"], "failure")
        self.assertEqual(review_status.status_body("auto-merge", "Lume: builder")["context"], "review/lume")
        with self.assertRaisesRegex(review_status.Refused, "say who you are"):
            review_status.status_body("approve", "looks good")
        # A slot the ruleset doesn't require would be a review nobody waits for.
        with self.assertRaisesRegex(review_status.Refused, "say who you are"):
            review_status.status_body("approve", "Daniel: fine")
        with self.assertRaisesRegex(review_status.Refused, "verdict"):
            review_status.status_body("lgtm", "Mira: fine")

    def test_long_notes_fit_a_status_description(self):
        body = review_status.status_body("approve", "Mira: " + "x" * 300)
        self.assertEqual(len(body["description"]), review_status.MAX_DESCRIPTION)

    def test_ci_still_reports_the_check_the_ruleset_requires(self):
        # "Protect Main" requires a check named exactly "CI result"; renaming
        # the job would leave every PR waiting for ever.
        workflow = (ROOT / ".github" / "workflows" / "ci.yml").read_text()
        self.assertRegex(workflow, re.compile(r"^\s+name: CI result$", re.M))

    def test_builder_plus_one_review_is_a_quorum(self):
        state, description = review_status.quorum([
            {"context": "review/reed", "state": "success"},
            {"context": "review/mira", "state": "success"},
        ])
        self.assertEqual(state, "success")
        self.assertIn("mira + reed", description)

    def test_one_slot_alone_waits(self):
        self.assertEqual(review_status.quorum([{"context": "review/lume", "state": "success"}])[0], "pending")
        self.assertEqual(review_status.quorum([])[0], "pending")

    def test_a_block_holds_against_any_number_of_approvals(self):
        state, description = review_status.quorum([
            {"context": "review/lume", "state": "success"},
            {"context": "review/mira", "state": "success"},
            {"context": "review/reed", "state": "failure"},
        ])
        self.assertEqual(state, "failure")
        self.assertIn("reed", description)

    def test_only_resident_slots_count(self):
        # The quorum's own earlier verdict, CI, or an unknown name must not
        # stand in for a second resident.
        state, _ = review_status.quorum([
            {"context": "review/lume", "state": "success"},
            {"context": "review/quorum", "state": "success"},
            {"context": "review/daniel", "state": "success"},
            {"context": "CI result", "state": "success"},
        ])
        self.assertEqual(state, "pending")

    def test_the_newest_status_for_a_slot_wins(self):
        # The combined-status API lists newest first; an approval after a
        # block by the same reviewer lifts it.
        state, _ = review_status.quorum([
            {"context": "review/mira", "state": "success"},
            {"context": "review/mira", "state": "failure"},
            {"context": "review/lume", "state": "success"},
        ])
        self.assertEqual(state, "success")

    def run_with(self, fake, fn, *args):
        original = review_status.request
        review_status.request = fake
        try:
            fn(*args)
        finally:
            review_status.request = original
        return fake.calls

    def test_a_block_drafts_the_pr_before_its_status_lands(self):
        # The quorum can read green until its job runs; a draft can't merge meanwhile.
        calls = self.run_with(FakeGitHub(pull()), review_status.review, 7, "0123456", "block", "Mira: no", "t")
        draft = calls.index(("graphql", "convertPullRequestToDraft"))
        status = next(i for i, c in enumerate(calls) if c[0] == "POST" and c[2] == "review/mira")
        self.assertLess(draft, status)

    def test_an_approval_leaves_draft_alone(self):
        calls = self.run_with(FakeGitHub(pull(draft=True)), review_status.review, 7, "0123456", "approve", "Reed: ok", "t")
        self.assertNotIn("graphql", [c[0] for c in calls])

    def test_arming_marks_a_draft_ready_then_enables_auto_merge(self):
        fake = FakeGitHub(pull(draft=True))
        calls = self.arm(fake)
        self.assertIn("expectedHeadOid: $head", fake.mutation["query"])
        self.assertEqual(fake.mutation["variables"]["head"], HEAD)
        mutations = [c[1] for c in calls if c[0] == "graphql"]
        self.assertEqual(mutations, ["markPullRequestReadyForReview", "enablePullRequestAutoMerge"])

    def arm(self, fake):
        return self.run_with(fake, review_status.review, 7, HEAD[:7], "auto-merge", "Lume: builder", "t")

    def test_already_green_squashes_only_the_full_reviewed_head(self):
        fake = AlreadyGreen()
        self.arm(fake)
        self.assertEqual(fake.merges, [(f"{review_status.API}/repos/{review_status.REPO}/pulls/7/merge",
                                        {"sha": HEAD, "merge_method": "squash"})])

    def test_no_other_error_or_missing_acknowledgement_permits_a_merge(self):
        for reply in ({"errors": [dict(CLEAN, message="not authorized")]},
                      {"errors": [dict(CLEAN, path=["other"])]}, {"errors": [CLEAN, CLEAN]}, {"data": {}}):
            fake = AlreadyGreen()
            fake.arm = reply
            with self.subTest(reply=reply), self.assertRaises(review_status.Refused):
                self.arm(fake)
            self.assertFalse(fake.merges)

    def test_clean_rechecks_the_pr_slots_quorum_and_ci(self):
        for field, update in [
            ("fresh", {"draft": True}), ("fresh", {"state": "closed"}),
            ("fresh", {"head": {"sha": HEAD[:7] + "f" * 33}}), ("fresh", {"mergeable_state": "blocked"}),
            ("fresh", {"base": {"ref": "other"}}), ("combined", {"total_count": 4}),
            ("combined", {"sha": "b" * 40}), ("run", {"app": {"id": 1}}),
            ("run", {"head_sha": "b" * 40}), ("run", {"conclusion": "failure"}),
            ("run", {"status": "queued"}),
        ]:
            fake = AlreadyGreen()
            getattr(fake, field).update(update)
            with self.subTest(field=field, update=update), self.assertRaises(review_status.Refused):
                self.arm(fake)
            self.assertFalse(fake.merges)
        for slots in ({"reed": "failure"}, {"quorum": "pending"}, {"mira": "pending"},
                      {"lume": "pending", "reed": "success"}):
            fake = AlreadyGreen()
            states = {"lume": "success", "mira": "success", "quorum": "success", **slots}
            fake.combined.update(total_count=len(states), statuses=[
                {"context": f"review/{who}", "state": state} for who, state in states.items()])
            with self.subTest(slots=slots), self.assertRaises(review_status.Refused):
                self.arm(fake)
            self.assertFalse(fake.merges)

    def test_no_success_or_retry_on_declined_squash(self):
        fake = AlreadyGreen()
        fake.result = {"merged": False, "message": "head moved"}
        with self.assertRaisesRegex(review_status.Refused, "head moved"):
            self.arm(fake)
        self.assertEqual(len(fake.merges), 1)

    def test_arming_refuses_while_the_head_is_blocked(self):
        # Re-arming would mark the draft ready while quorum may still read green.
        fake = FakeGitHub(pull(draft=True), statuses=[{"context": "review/mira", "state": "failure"}])
        with self.assertRaisesRegex(review_status.Refused, "stays a draft"):
            self.run_with(fake, review_status.review, 7, "0123456", "auto-merge", "Lume: builder", "t")
        self.assertNotIn("graphql", [c[0] for c in fake.calls])

    def test_the_quorum_job_drafts_a_pr_blocked_some_other_way(self):
        fake = FakeGitHub(
            pull(),
            statuses=[{"context": "review/reed", "state": "failure"}, {"context": "review/lume", "state": "success"}],
            pulls_for_sha=[pull()],
        )
        calls = self.run_with(fake, review_status.write_quorum, HEAD, "t")
        self.assertIn(("POST", f"statuses/{HEAD}", "review/quorum"), calls)
        self.assertIn(("graphql", "convertPullRequestToDraft"), calls)

    def test_a_green_quorum_drafts_nothing(self):
        fake = FakeGitHub(pull(), statuses=[{"context": "review/reed", "state": "success"}, {"context": "review/lume", "state": "success"}])
        calls = self.run_with(fake, review_status.write_quorum, HEAD, "t")
        self.assertNotIn("graphql", [c[0] for c in calls])

    def test_the_quorum_workflow_runs_on_review_statuses_only(self):
        workflow = (ROOT / ".github" / "workflows" / "review-quorum.yml").read_text()
        self.assertRegex(workflow, re.compile(r"^on:\n  status:", re.M))
        self.assertIn("github.event.context != 'review/quorum'", workflow)
        self.assertIn("scripts/review-status quorum", workflow)
        self.assertEqual(review_status.QUORUM_CONTEXT, "review/quorum")
        # Drafting a PR blocked some other way needs this.
        self.assertIn("pull-requests: write", workflow)


if __name__ == "__main__":
    unittest.main()
