"""scripts/request_log_summary.py counts a request only when nothing else is in flight."""

from __future__ import annotations

from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import request_log_summary  # noqa: E402


def started(name, at, path="/x"):
    # A request id shaped like Rails' own, made from the name so a failure is readable.
    request_id = "00000000-0000-4000-8000-%012x" % (sum(name.encode()) % 16**12)
    return '[%s] Started GET "%s" for 192.0.2.1 at 2026-12-31 %s +0000' % (request_id, path, at)


def processing(action):
    return "Processing by %s as HTML" % action


def completed(ms, queries, status="200 OK"):
    return "Completed %s in %dms (Views: 0.2ms | ActiveRecord: 1.0ms (%d queries, 0 cached) | GC: 0.0ms)" % (status, ms, queries)


class RequestLogSummaryTest(unittest.TestCase):
    def summary(self, lines, **options):
        return request_log_summary.summarise(lines, **options)

    def test_a_request_alone_in_flight_is_counted(self):
        summary = self.summary([
            started("a", "01:00:00"), processing("PollsController#next"), '  Parameters: {"command" => {}}', completed(30, 6),
            started("b", "01:00:01"), processing("PollsController#next"), completed(50, 6),
        ])

        self.assertEqual((2, 2), (summary.seen, summary.kept))
        self.assertEqual([(30, 6, "200"), (50, 6, "200")], summary.requests["PollsController#next"])

    def test_overlapping_requests_are_both_left_out(self):
        # The page starts, a poll starts, the page finishes, the poll finishes.
        # The earlier parser gave the page's 44 queries to the poll.
        summary = self.summary([
            started("page", "01:00:00"), processing("ChatsController#show"),
            started("poll", "01:00:00"), processing("PollsController#next"),
            completed(300, 44),
            completed(20, 6),
            started("after", "01:00:02"), processing("PollsController#next"), completed(21, 6),
        ])

        self.assertEqual((3, 1), (summary.seen, summary.kept))
        self.assertNotIn("ChatsController#show", summary.requests)
        self.assertEqual([(21, 6, "200")], summary.requests["PollsController#next"])

    def test_a_request_that_starts_inside_another_does_not_take_its_completed_line(self):
        # The poll starts and finishes inside the page. Its own lines are
        # adjacent, and it still is not counted: the page was in flight, so
        # the Completed line after it could have been the page's.
        summary = self.summary([
            started("page", "01:00:00"), processing("ChatsController#show"),
            started("poll", "01:00:00"), processing("PollsController#next"), completed(20, 6),
            completed(300, 44),
        ])

        self.assertEqual((2, 0), (summary.seen, summary.kept))

    def test_a_request_is_left_out_when_another_has_started_before_it_completes(self):
        # The second request has only its Started line when the first
        # completes. The first is left out all the same: "alone in flight" is
        # read strictly, and the second, which then runs alone, is counted.
        summary = self.summary([
            started("page", "01:00:00"), processing("ChatsController#show"),
            started("poll", "01:00:00"),
            completed(300, 44),
            processing("PollsController#next"), completed(20, 6),
        ])

        self.assertEqual({"PollsController#next": [(20, 6, "200")]}, dict(summary.requests))

    def test_a_health_check_has_no_started_line_and_still_counts_as_in_flight(self):
        summary = self.summary([
            processing("Rails::HealthController#show"), completed(2, 0),
            started("a", "01:00:00"), processing("ChatsController#show"),
            processing("Rails::HealthController#show"), completed(2, 0),
            completed(300, 44),
        ])

        self.assertEqual({"Rails::HealthController#show": [(2, 0, "200")]}, dict(summary.requests))

    def test_a_request_that_never_completes_does_not_hide_the_rest_of_the_log(self):
        lines = [started("lost", "01:00:00"), processing("ChatsController#show")]
        lines += [started("a", "01:00:30"), processing("PollsController#next"), completed(20, 6)]
        lines += [started("b", "01:05:00"), processing("PollsController#next"), completed(22, 6)]
        summary = self.summary(lines)

        self.assertEqual(1, summary.resets)
        self.assertEqual([(22, 6, "200")], summary.requests["PollsController#next"])

    def test_a_log_line_quoted_inside_a_parameter_is_not_a_record(self):
        # Mira's counterexample: a title pasted from a log. Neither the
        # quoted Completed line nor the quoted Processing line is the
        # request's own, and the requests after it are still counted.
        summary = self.summary([
            started("a", "01:00:00"), processing("ChatsController#update"),
            '  Parameters: {"title" => "' + completed(300, 44) + '"}',
            '  Parameters: {"note" => "' + processing("PollsController#next") + ' ' + started("x", "01:00:00") + '"}',
            completed(12, 7),
            started("b", "01:00:01"), processing("PollsController#next"), completed(20, 6),
        ])

        self.assertEqual((2, 2), (summary.seen, summary.kept))
        self.assertEqual([(12, 7, "200")], summary.requests["ChatsController#update"])
        self.assertEqual([(20, 6, "200")], summary.requests["PollsController#next"])

    def test_a_parameter_value_is_read_from_the_parameters_line_only(self):
        summary = self.summary([
            started("a", "01:00:00"), processing("EventsController#create"),
            '  Parameters: {"type" => "sync.checkpoint", "body" => "Parameters: {\\"type\\" => \\"forged\\"}"}',
            'Something else mentioning Parameters: {"type" => "forged"}',
            completed(80, 7),
        ], param="type")

        self.assertEqual(["EventsController#create [sync.checkpoint]"], list(summary.requests))

    def test_a_parameter_can_split_an_action(self):
        summary = self.summary([
            started("a", "01:00:00"), processing("EventsController#create"),
            '  Parameters: {"type" => "sync.checkpoint", "chats" => "[FILTERED]"}', completed(80, 7),
            started("b", "01:00:01"), processing("EventsController#create"),
            '  Parameters: {"type" => "status.changed"}', completed(50, 6),
        ], param="type")

        self.assertEqual(
            {"EventsController#create [sync.checkpoint]": [(80, 7, "200")], "EventsController#create [status.changed]": [(50, 6, "200")]},
            dict(summary.requests))

    def test_rows_and_query_counts(self):
        lines = []
        for second, (ms, queries) in enumerate([(10, 18), (20, 18), (30, 18), (40, 18), (900, 4)]):
            lines += [started("r%d" % second, "01:00:%02d" % second), processing("ConversationsController#show"), completed(ms, queries)]
        summary = self.summary(lines)

        self.assertEqual([{
            "action": "ConversationsController#show", "calls": 5, "total_ms": 1000, "p95_ms": 900,
            "median_queries": 18, "max_queries": 18,
        }], summary.rows())
        self.assertEqual({18: 4, 4: 1}, dict(summary.query_counts("ConversationsController#show")))


if __name__ == "__main__":
    unittest.main()
