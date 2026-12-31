#!/usr/bin/env python3
"""Queries and time per controller action, from a production Rails log.

Usage: scripts/request_log_summary.py LOGFILE [--action Controller#action] [--param NAME]

The web container's log is the only place that says how many queries a
request ran (docs/code-health.md). Only a request's `Started` line carries
its request id, so a `Completed` line has to be matched to a `Processing by`
line by position, and requests overlap. This counts a request only when
nothing else was in flight between its `Processing by` line and its
`Completed` line. That is exact for the requests it keeps. It undercounts
slow requests, which are the likeliest to be overlapped, so totals are
totals of what was kept, and the first line of the output says how much
that was.

A request that never logs `Completed` (the process was stopped under it)
would leave everything after it looking overlapped. When a `Started` line is
more than STALE_SECONDS later than the last time nothing was in flight, the
count of requests in flight is taken to be wrong and starts again from zero;
the output says how often that happened. After a restart the count can be
too low for as long as the requests it forgot are still running, so a run
that reports any restarts is exact only away from them.

--action prints how many requests of one action ran each query count.
--param splits every action by the value of one request parameter, read from
the `Parameters:` line (for example `type` for the comms events).
"""

from __future__ import annotations

import argparse
import collections
import datetime
import re
import statistics
import sys

STALE_SECONDS = 120

# A record is recognised only where Rails writes it: at the start of the
# line, after the request id that only a `Started` line carries. Anywhere
# else in a line the same words are somebody's text (a conversation title
# pasted from a log arrives inside a `Parameters:` line), and matching them
# there would give a request another request's numbers.
STARTED = re.compile(r'(?:\[[0-9a-f-]{36}\] )?Started [A-Z]+ ".*?" for \S+ at (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)')
PROCESSING = re.compile(r"Processing by (\S+) as ")
COMPLETED = re.compile(r"Completed (\d+) .*? in (\d+)ms.*?\((\d+) quer")
PARAMETERS = re.compile(r"  Parameters: ")


class Summary:
    def __init__(self, param=None):
        self.param = re.compile(r'"%s"\s*=>\s*"([^"]*)"' % re.escape(param)) if param else None
        self.requests = collections.defaultdict(list)  # action -> [(ms, queries, status)]
        self.seen = 0
        self.kept = 0
        self.resets = 0
        self._in_flight = 0
        self._candidate = None
        self._idle_at = None
        self._clock = None

    def feed(self, line):
        if (match := STARTED.match(line)):
            self._started(datetime.datetime.strptime(match.group(1), "%Y-%m-%d %H:%M:%S"))
        elif (match := PROCESSING.match(line)):
            self.seen += 1
            self._candidate = match.group(1) if self._in_flight == 0 else None
            self._in_flight += 1
        elif (match := COMPLETED.match(line)):
            if self._candidate and self._in_flight == 1:
                self.requests[self._candidate].append((int(match.group(2)), int(match.group(3)), match.group(1)))
                self.kept += 1
            self._candidate = None
            self._in_flight = max(0, self._in_flight - 1)
            if self._in_flight == 0:
                self._idle_at = self._clock
        elif self.param and self._candidate and PARAMETERS.match(line):
            value = self.param.search(line)
            if value:
                self._candidate = "%s [%s]" % (self._candidate.split(" [")[0], value.group(1))

    def _started(self, at):
        self._clock = at
        if self._in_flight == 0:
            self._idle_at = at
            return
        # Another request is in flight: whatever was a candidate is overlapped.
        self._candidate = None
        if self._idle_at and (at - self._idle_at).total_seconds() > STALE_SECONDS:
            self.resets += 1
            self._in_flight = 0
            self._idle_at = at

    def rows(self):
        return [
            {
                "action": action, "calls": len(kept), "total_ms": sum(ms for ms, _, _ in kept),
                "p95_ms": percentile_95([ms for ms, _, _ in kept]),
                "median_queries": statistics.median(queries for _, queries, _ in kept),
                "max_queries": max(queries for _, queries, _ in kept),
            }
            for action, kept in self.requests.items()
        ]

    def query_counts(self, action):
        return collections.Counter(queries for _, queries, _ in self.requests.get(action, []))


def percentile_95(values):
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(len(ordered) * 0.95))]


def summarise(lines, param=None):
    summary = Summary(param=param)
    for line in lines:
        summary.feed(line)
    return summary


def print_table(title, rows):
    print("\n%s" % title)
    print("%-72s %6s %9s %7s %8s %6s" % ("action", "calls", "total ms", "p95 ms", "median q", "max q"))
    for row in rows:
        print("%-72s %6d %9d %7d %8g %6d" % (
            row["action"], row["calls"], row["total_ms"], row["p95_ms"], row["median_queries"], row["max_queries"]))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("logfile")
    parser.add_argument("--action")
    parser.add_argument("--param")
    parser.add_argument("--top", type=int, default=10)
    args = parser.parse_args(argv)

    with open(args.logfile, errors="replace") as handle:
        summary = summarise(handle, param=args.param)

    print("%d requests in the log, %d counted (nothing else in flight); in-flight count restarted %d times" % (
        summary.seen, summary.kept, summary.resets))
    if args.action:
        for queries, calls in sorted(summary.query_counts(args.action).items()):
            print("%6d queries: %d calls" % (queries, calls))
        return 0

    rows = summary.rows()
    often = [row for row in rows if row["calls"] >= 5]
    print_table("Heaviest by total time", sorted(rows, key=lambda row: -row["total_ms"])[:args.top])
    print_table("Slowest by p95, at least five calls", sorted(often, key=lambda row: -row["p95_ms"])[:args.top])
    print_table("Most queries by median, at least five calls", sorted(often, key=lambda row: -row["median_queries"])[:args.top])
    return 0


if __name__ == "__main__":
    sys.exit(main())
