"""Validate the read window independently of Android, timing or the media file."""
import unittest

from warm_reads import delta


class WarmReads(unittest.TestCase):
    def setUp(self):
        self.events = 'elapsedNs=210 event=SEEK_START index=0 target=8625\n' \
                      'elapsedNs=310 event=SEEK_DONE index=0 target=8625\n' \
                      'elapsedNs=420 event=DONE'
        self.before = dict(ns=110, disk_reads=113, range_requests=2,
                           piece_reads=0, read_timeouts=0)
        self.after = dict(self.before, ns=530)

    def test_counts_only_the_interval_surrounding_the_real_seeks(self):
        self.assertEqual(delta(self.events, self.before, self.after, [8625]),
                         dict(disk_reads=0, range_requests=0, piece_reads=0, read_timeouts=0))
        after = dict(self.after, disk_reads=114, range_requests=4)
        self.assertEqual(delta(self.events, self.before, after, [8625])['range_requests'], 2)

    def test_a_missing_launch_read_or_late_snapshot_is_inconclusive(self):
        for before in (dict(self.before, ns=220), dict(self.before, range_requests=0),
                       dict(self.before, disk_reads=0), dict(self.before, range_requests=8)):
            with self.assertRaises(ValueError):
                delta(self.events, before, self.after, [8625])

    def test_a_failed_or_incomplete_sequence_cannot_look_cached(self):
        for events in [self.events.replace('DONE index', 'ERROR index'),
                       self.events.replace('event=DONE', ''), self.events.replace('310', '590'),
                       self.events.replace('8625', '4000')]:
            with self.assertRaises(ValueError):
                delta(events, self.before, self.after, [8625])
