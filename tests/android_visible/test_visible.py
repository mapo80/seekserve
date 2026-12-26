import struct
import unittest
from unittest.mock import patch

import visible


class VisibleTest(unittest.TestCase):
    def test_ffmpeg_cannot_conceal_bitstream_errors(self):
        # A damaged screenrecord packet can yield apparently valid barcode
        # pixels and a zero exit status when concealment is enabled.
        with patch.object(visible.Path, 'read_bytes', return_value=b''), \
                patch.object(visible, 'stamps', return_value=[101]), \
                patch.object(visible.subprocess, 'Popen') as popen:
            decoder = popen.return_value.__enter__.return_value
            decoder.stdout.read.side_effect = [bytes(320*180), b'']
            decoder.wait.return_value = 1
            with self.assertRaises(ValueError):
                list(visible.frames('corrupt-recording.mp4'))
            options = popen.call_args.args[0]
            self.assertIn('-xerror',options)
            self.assertLess(options.index('-xerror'),options.index('-i'))

    def test_only_a_proven_trailing_timestamp_can_be_unpaired(self):
        times = [1_000_000_000,1_010_000_000,1_030_000_000,1_080_000_000]
        self.assertEqual(visible.timestamp_prefix(times,[0,900,2700],'1/90000'),times[:-1])
        for pts in [[0,2700,7200],[0,900],[0,900,900],[0,900,2690],[]]:
            with self.assertRaises(ValueError):
                visible.timestamp_prefix(times,pts,'1/90000')

    def test_reads_real_elapsed_ns(self):
        blob = b"junk#VV1NSC0PET1ME2#" + struct.pack("<IqIQQ", 2, 88, 2, 123, 546)
        self.assertEqual(visible.stamps(blob), [123, 546])
        for corrupt in [blob[:38], blob[:-1], b"nothing", blob[:-8]+bytes(8)]:
            with self.assertRaises(ValueError):
                visible.stamps(corrupt)

    def test_rejects_black_spinner_and_one_bad_bit(self):
        self.assertIsNone(visible.read_bands([0]*20, [0]*20))
        self.assertIsNone(visible.read_bands([100]*20, [100]*20))
        for index in range(960):
            top = [v*169+30 for v in visible.pattern(index)]
            bottom = [225-y for y in top]
            self.assertEqual(visible.read_bands(top,bottom), index)
            top[9] = bottom[9]
            self.assertIsNone(visible.read_bands(top,bottom))

    def test_late_previous_frame_is_not_a_seek(self):
        events = [(1000000,0), (60000000,31375)]
        frames = [(10000000,None),(20000000,0),(66000000,1),
                  (110000000,720),(120000000,753),(160000000,754)]
        rows = visible.measure(events,frames)
        self.assertEqual([r['ms'] for r in rows],[19,60])
        self.assertEqual(rows[1]['frame'],753)
        self.assertIsNone(visible.measure(events,frames[:-2])[1]['ms'])

    def test_skipped_start_frame_is_recorded(self):
        result = visible.measure([(1000,0)],[(2000000,2)])
        self.assertEqual(result[0]['frame'],2)
        self.assertFalse(result[0]['exact'])

    def test_missed_interval_not_counted(self):
        events = [(1000,0), (2000000,31375)]
        self.assertIsNone(visible.measure(events,[(2100000,0)])[0]['ms'])


if __name__ == '__main__':
    unittest.main()
