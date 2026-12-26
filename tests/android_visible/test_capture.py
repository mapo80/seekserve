import os
import unittest
from unittest.mock import patch

import capture
import visible

class ScreenEvidence(unittest.TestCase):
    def test_ui_fixture_is_local_only_and_cannot_join_cold_runs(self):
        with patch.object(capture, 'shell', return_value='1'), \
                patch.object(capture.subprocess, 'Popen') as server:
            with self.assertRaises(ValueError):
                with capture.local_engine('/data/local/tmp/ss-chart-ui', 'fast.mp4', ui=True):
                    self.fail('UI fixture accepted in a cold run')
            server.assert_not_called()

    def test_present_requires_a_single_ready_layer_in_the_same_refresh(self):
        # App elapsedRealtimeNs is monotonicNs + 10 ms in this synthetic trace.
        log = 'ns=10000000 elapsedNs=20000000 event=OPEN_START target=0'
        rows = visible.measure(visible.markers(log), [(100000000, 1)])
        fence = [70000000, 95000000, 87000000]
        for other in ([], [[70000000, 96000000, 91000000]],
                      [[70000000, 110000000, 87000000]],
                      [[70000000, 89000000, 88000000]],
                      [[70000000, (1 << 63)-1, 88000000]]):
            r = visible.present(rows, log, other, 16666667)[0]
            self.assertIsNone(r['present_ms'])
            r = visible.present(rows, log, other+[fence], 16666667)[0]
            self.assertEqual((r['ms'],r['present_ms']), (80,85))
        r = visible.present(rows, log, [fence,[71000000,94500000,86000000]],16666667)[0]
        self.assertIsNone(r['present_ms'])

    def test_no_fence_or_callback_can_rescue_a_blank_frame(self):
        log = ('ns=10000000 elapsedNs=20000000 event=OPEN_START target=0\n'
               'ns=20000000 elapsedNs=30000000 event=STAGE name=firstFrame')
        rows = visible.measure(visible.markers(log), [(31000000, None)])
        r = visible.present(rows,log,[[17000000,27000000,20000000]],16666667)[0]
        self.assertIsNone(r['present_ms'])
        with self.assertRaisesRegex(ValueError, 'missing'):
            visible.validate([r], [0], [1000000, 31000000])

    def test_rejects_late_recording_and_truncated_run(self):
        rows = visible.measure([(1000,0)], [(2000,1)])
        with self.assertRaisesRegex(ValueError,'late'):
            visible.validate(rows, [0], [1700,2000])
        with self.assertRaisesRegex(ValueError,'targets'):
            visible.validate(rows, [0,8000], [100,2000])
        visible.validate(rows, [0], [100,2000])

    def test_cold_time_includes_the_add_not_the_lab_lead_time(self):
        r = visible.measure([(31000000,0)], [(47000000,1)])
        report = visible.cold(r, 'ADD 1000000 SELECTED 4500000')
        self.assertEqual(report,dict(add_ns=1000000, select_ms=3.5,
                                    open_ms=30.0, visible_ms=46.0))
        for bad in ['', 'ADD 32000000 SELECTED 34000000', 'ADD 2000000 SELECTED 1000000']:
            with self.assertRaises(ValueError):
                visible.cold(r,bad)

    def test_prepared_separates_transfer_idle_and_tap(self):
        r = visible.measure([(2531000000,0)], [(2640000000,1)])
        report = visible.prepared(r,'ADD 1000000 READY 1901000000 TAP 2500000000 SELECTED 2504000000')
        self.assertEqual(report,dict(add_ns=1000000, preparation_ms=1900,
                                    idle_ms=599,select_ms=4,open_ms=31,visible_ms=140))
        for bad in ['ADD 10 SELECTED 20', 'ADD 10 READY 60 TAP 50 SELECTED 70',
                    'ADD 10 READY 11 TAP 12 SELECTED 3000000000',
                    'ADD 10 READY 11 TAP 2600000000 SELECTED 2610000000']:
            with self.assertRaises(ValueError):
                visible.prepared(r,bad)

    def test_controller_cannot_open_an_unselected_stream(self):
        # A timed lead is racy on a busy emulator. Require the device-side
        # selector to return the actual URL before opening the player.
        r = visible.measure([(31_000_000,0)], [(47_000_000,1)])
        with self.assertRaises(ValueError):
            visible.cold(r, 'ADD 1000000 SELECTED 35500000')
        with self.assertRaises(ValueError):
            visible.prepared(r, 'ADD 1 READY 10 TAP 30 SELECTED 35500000')

    def test_never_selects_an_attached_phone(self):
        for s in ('','PH-1','emulator-test','emulator-5566device'):
            with patch.dict(os.environ, {'ANDROID_SERIAL':s}):
                with self.assertRaises(RuntimeError):
                    capture.device()
        with patch.dict(os.environ, {'ANDROID_SERIAL':'emulator-5582'}):
            self.assertEqual(capture.device(),['adb','-s','emulator-5582'])

if __name__ == '__main__':
    unittest.main()
