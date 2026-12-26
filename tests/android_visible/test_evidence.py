"""Recompute the reported metrics from the checked-in synthetic observations."""
import csv
import json
from pathlib import Path
from statistics import median
import unittest

import ui_frames
import warm_reads
from visible import FPS

DATA = Path(__file__).resolve().parents[2] / "docs/benchmarks/data/android"


def read(path):
    return json.loads((DATA / path).read_text())


class ReportedMeasurements(unittest.TestCase):
    def test_prepared_and_cold_medians_include_all_attempts_and_only_complete_pairs(self):
        for case, valid, complete, expected, wins in [
                ('prep-link', (3, 5), 3, (143.786, 199.219), 0),
                ('prep-final', (6, 5), 5, (447.587, 296.656), 3),
                ('cold-final', (6, 6), 6, (4841.9945, 1732.401), 5),
                ('start-0016', (3, 3), 3, (5681.246, 1526.623), 3),
                ('prepared-0016', (3, 3), 3, (236.131, 152.231), 3)]:
            with self.subTest(case=case):
                trial = read(case + '.json')
                scenario = trial['scenario']
                self.assertEqual(len(trial['captures']), 2 * len(scenario['films']) * scenario['rounds'])
                a, b = [trial['versions'][key] for key in ('control', 'candidate')]
                self.assertEqual(a['apk'], b['apk'])
                self.assertNotEqual(a['sdk'], b['sdk'])
                self.assertEqual(a['native'], b['native'])
                if case.endswith('0016'):
                    self.assertEqual(trial['versions'], read('warm-release.json')['versions'])
                    self.assertEqual(scenario['cap'], 1048576)
                    self.assertTrue(all(t['frames'][0]['present_ms'] is not None
                                        for t in trial['captures']))
                if case == 'prepared-0016':
                    for arm, expected_ms in [('control', 2961.33), ('candidate', 2915.507)]:
                        self.assertEqual(median(t['timing']['preparation_ms']
                                                for t in trial['captures'] if t['arm'] == arm),
                                         expected_ms)
                arms = {'control': {}, 'candidate': {}}
                for take in trial['captures']:
                    if not take['valid']:
                        continue
                    image, = take['frames']
                    self.assertIn(image['frame'], range(6))
                    t = take['timing']
                    self.assertAlmostEqual(t['visible_ms'], t['open_ms'] + image['ms'], delta=.002)
                    self.assertEqual('preparation_ms' in t, case.startswith('prep'))
                    arms[take['arm']][take['film'], take['number']] = t['tap_to_visible_ms']
                old, new = arms.values()
                self.assertEqual((len(old), len(new)), valid)
                paired = old.keys() & new.keys()
                self.assertEqual(len(paired), complete)
                self.assertEqual(sum(new[k] < old[k] for k in paired), wins)
                for baseline, arm in zip(expected, (old, new)):
                    self.assertAlmostEqual(median(arm[k] for k in paired), baseline, delta=.001)

    def test_paired_warm_seeks_preserve_slow_results_and_exact_frames(self):
        for case, related, count, latencies, exact, wins in [
                ('warm-link', 'prep-link', 3, (360.8925, 634.325), (12, 11), 3),
                ('warm-replay', 'cold-final', 4, (63.905, 79.271), (16, 16), 5)]:
            with self.subTest(case=case):
                trial = read(case + '.json')
                self.assertEqual(trial['versions'], read(related + '.json')['versions'])
                self.assertEqual(len(trial['captures']), 12)
                pairs = {}
                for take in trial['captures']:
                    if take['valid']:
                        pair = pairs.setdefault((take['film'], take['number']), {})
                        self.assertNotIn(take['arm'], pair)
                        pair[take['arm']] = take['frames'][1:]
                complete = [p for p in pairs.values() if len(p) == 2]
                self.assertEqual(len(complete), count)
                a, b = ([r for p in complete for r in p[arm]] for arm in ('control', 'candidate'))
                for rows, expected, hits in zip((a, b), latencies, exact):
                    self.assertEqual([r['target_ms'] for r in rows], [31375, 8625, 35125, 17625] * count)
                    self.assertAlmostEqual(median(r['ms'] for r in rows), expected, delta=.001)
                    self.assertEqual(sum(r['frame'] == round(r['target_ms'] * FPS / 1000)
                                         for r in rows), hits)
                    if case == 'warm-replay':
                        self.assertTrue(all(r['present_ms'] is not None for r in rows))
                self.assertEqual(sum(old['ms'] > new['ms'] for old, new in zip(a, b)), wins)

    def test_macos_leak_check_preserves_timing_failures(self):
        rows = read('../macos-leaks.json')
        self.assertEqual(len(rows), 8)
        self.assertEqual(sum(row['unreachable_bytes'] for row in rows), 0)
        self.assertEqual([name for row in rows for name in row['failed']], [
            'PassengerLeads.CachedSeeksDuringOutageAndPendingRangeRecovers',
            'PassengerLeads.ScatteredRangesOnDisk'])
        self.assertEqual([row['passed'] for row in rows if row['attempt'] == 3], [20, 30, 3])
        self.assertEqual(rows[-1]['recovery_ms'], [319, 141, 135])
        final = read('../macos-leaks-0016.json')
        self.assertEqual(len(final), 7)
        self.assertEqual(sum(r['unreachable_bytes'] for r in final), 0)
        self.assertEqual([r['passed'] for r in final if r['attempt'] == 3], [20, 30, 3])
        self.assertEqual(final[-1]['recovery_ms'], [132, 139, 142])
        self.assertEqual(sum(t >= 100000 for r in final for t in r.get('p95_us', [])), 3)

    def test_release_seeks_include_a_keyframe_and_the_subtitle_build(self):
        trial = read('warm-release.json')
        self.assertEqual(trial['versions']['candidate']['sdk'],
                         '294a153188cdc50619a63c93b97f878d27df2f73ddb6c17f7033c12c40e0095b')
        self.assertEqual(trial['versions']['candidate']['apk'], trial['versions']['control']['apk'])
        self.assertEqual(len(trial['captures']), 12)
        paired = {}
        for take in trial['captures']:
            if take['valid']:
                paired.setdefault((take['film'], take['number']), {})[take['arm']] = take['frames'][1:]
        self.assertEqual(len(paired), 5)
        for arm, expected, hits in [('control', 75.528, 25), ('candidate', 106.615, 24)]:
            samples = [r for pair in paired.values() for r in pair[arm]]
            self.assertEqual([r['target_ms'] for r in samples], [17625, 35125, 8625, 31375, 12000] * 5)
            self.assertAlmostEqual(median(r['ms'] for r in samples), expected, delta=.001)
            self.assertEqual(sum(r['frame'] == round(r['target_ms'] * FPS / 1000)
                                 for r in samples), hits)

    def test_warm_release_repeat_keeps_both_rejected_captures_and_checks_each_jump(self):
        trial = read('warm-repeat-0016.json')
        first = read('warm-release.json')
        self.assertEqual(trial['versions'], first['versions'])
        self.assertEqual(trial['scenario'], first['scenario'])
        self.assertEqual([t['case'] for t in trial['captures'] if not t['valid']],
                         ['00-control-tail.mp4', '00-candidate-tail.mp4'])
        paired = {}
        for take in trial['captures']:
            if take['valid']:
                paired.setdefault((take['film'], take['number']), {})[take['arm']] = take['frames'][1:]
        self.assertEqual(len(paired), 5)
        old, new = ([f for pair in paired.values() for f in pair[arm]]
                    for arm in ('control', 'candidate'))
        for rows, expected, worst in [(old, 70.922, 1125.521), (new, 74.235, 748.636)]:
            self.assertEqual([r['target_ms'] for r in rows], [17625, 35125, 8625, 31375, 12000] * 5)
            self.assertTrue(all(f['frame'] == round(f['target_ms'] * FPS / 1000) for f in rows))
            self.assertEqual(median(f['ms'] for f in rows), expected)
            self.assertEqual(max(f['ms'] for f in rows), worst)
        self.assertEqual(sum(a['ms'] > b['ms'] for a, b in zip(old, new)), 13)

    def test_identical_player_and_engine_measure_the_spread_without_a_code_change(self):
        trial = read('warm-aa.json')
        release = read('warm-release.json')
        for arm, typical, slowest in [('control', 83.377, 419.392), ('candidate', 76.698, 94.552)]:
            self.assertEqual(trial['versions'][arm], release['versions']['candidate'])
            takes = [t for t in trial['captures'] if t['arm'] == arm]
            self.assertEqual({t['film'] for t in takes if t['valid']}, set(trial['scenario']['films']))
            jumps = [f for t in takes for f in t['frames'][1:]]
            self.assertEqual(len(jumps), 15)
            self.assertTrue(all(f['frame'] == round(f['target_ms'] * FPS / 1000) for f in jumps))
            self.assertEqual(median(f['ms'] for f in jumps), typical)
            self.assertEqual(max(f['ms'] for f in jumps), slowest)

    def test_release_sdk_counters_are_flat_over_fifteen_buffered_jumps(self):
        takes = read('read-deltas.json')
        self.assertEqual([t['film'] for t in takes], ['fast.mp4', 'film.mkv', 'tail.mp4'])
        for take in takes:
            observed = warm_reads.delta(take['events'], take['before'], take['after'],
                                        warm_reads.TARGETS)
            self.assertEqual(take['delta'], observed)
            self.assertEqual(sum(observed.values()), 0)

    def test_cold_comparison_changes_only_engine_and_preserves_every_pair(self):
        trial = read("pressure.json")
        a, b = [trial["versions"][arm] for arm in ("control", "candidate")]
        self.assertEqual(a["apk"], b["apk"])
        self.assertNotEqual(a["sdk"], b["sdk"])
        pairs = {}
        for take in trial["captures"]:
            self.assertTrue(take["valid"])
            pair = pairs.setdefault((take["film"], take["number"]), {})
            self.assertNotIn(take["arm"], pair)
            image, = take["frames"]
            self.assertIn(image["frame"], range(6))
            self.assertIsNotNone(image["present_ms"])
            t = take["timing"]
            self.assertAlmostEqual(t["visible_ms"], t["open_ms"] + image["ms"], delta=.002)
            self.assertGreaterEqual(t["tap_to_visible_ms"], t["visible_ms"])
            pair[take["arm"]] = t["tap_to_visible_ms"]
        self.assertEqual(len(pairs), 6)
        self.assertEqual(sum(p["control"] > p["candidate"] for p in pairs.values()), 5)
        old, new = (median(p[arm] for p in pairs.values()) for arm in ("control", "candidate"))
        self.assertAlmostEqual(old, 5104.820, delta=.001)
        self.assertAlmostEqual(new, 2524.692, delta=.001)
        self.assertEqual(round(100 * (1 - new / old), 1), 50.5)

    def test_nonzero_resume_and_both_following_seeks_reach_the_exact_frame(self):
        trial = read("resume.json")
        self.assertEqual(len(trial["captures"]), 12)
        for take in trial["captures"]:
            self.assertTrue(take["valid"])
            self.assertEqual([r["target_ms"] for r in take["frames"]], [8625, 31375, 17625])
            for row in take["frames"]:
                self.assertEqual(row["frame"], round(row["target_ms"] * FPS / 1000))
                self.assertIsNotNone(row["present_ms"])

    def test_flutter_budget_replays_from_the_original_per_frame_counters(self):
        path = DATA / "ui-pass"
        report = ui_frames.evaluate((path / "events.log").read_text(),
                                    read("ui-pass/fences.json"),
                                    int((path / "period-ns.txt").read_text()))
        self.assertEqual(report, read("ui-pass/ui.json"))
        self.assertTrue(report["passed"])
        all_runs = read("ui-initial.json")
        self.assertEqual(len(all_runs), 9)
        self.assertEqual(sum(row["passed"] for row in all_runs), 1)
        self.assertEqual(all_runs[7]["phases"], report["phases"])

    def test_release_gestures_keep_all_attempts_and_replay_the_presentation_samples(self):
        runs = read('ui-release.json')
        self.assertEqual([r['run'] for r in runs], [f'ui-v11-{i:02}' for i in range(1, 16)])
        self.assertEqual([r['run'] for r in runs if r['passed']], ['ui-v11-11', 'ui-v11-13'])
        repeats = read('ui-repeat-release.json')
        self.assertEqual([r['passed'] for r in repeats], [False, False, True])
        self.assertEqual(repeats[1]['phases'][2]['present_gaps'], 1)
        self.assertEqual(sum(r['passed'] for r in runs + repeats), 3)
        path = DATA / 'ui-release-pass'
        report = ui_frames.evaluate((path / 'events.log').read_text(),
                                    read('ui-release-pass/fences.json'),
                                    int((path / 'period-ns.txt').read_text()))
        self.assertEqual(report, read('ui-release-pass/ui.json'))
        self.assertEqual(report['phases'], runs[10]['phases'])
        self.assertTrue(report['passed'])
        for phase, hz in zip(report['phases'][1:3], (60.017, 59.992)):
            self.assertEqual((phase['moves'], phase['presents'], phase['present_gaps']),
                             (180, 180, 0))
            self.assertEqual(phase['present_hz'], hz)

    def test_matched_lifetime_runs_isolate_the_descriptor_class(self):
        for build, peak, rest in (("before", 1024, {136}), ("fix", 151, {136}),
                                  ("stock", 170, {137, 138})):
            with (DATA / f"embedding-{build}.csv").open() as source:
                samples = [{key: int(v) for key, v in row.items()} for row in csv.DictReader(source)]
            self.assertEqual([s["cycle"] for s in samples], list(range(1, 31)))
            self.assertTrue(all(s["waitNs"] >= 7_000_000_000 and s["seeks"] == 1 for s in samples))
            self.assertEqual(max(s["fds"] for s in samples), peak)
            self.assertEqual({s["fds"] - s["fdFence"] for s in samples}, rest)
            if build == "stock":
                self.assertEqual(samples[-1]["nativeBytes"] - samples[0]["nativeBytes"], 217696)


if __name__ == "__main__":
    unittest.main()
