"""Contract for Android release frame evidence and the strict refresh gate."""
import unittest

from ui_frames import evaluate, sample_phase


def samples(count, period=16667, begin=10_000_000):
    pts = [begin + period * i for i in range(count)]
    frames = [[t, t + 300, t + 2100, t + 2200, t + 4700] for t in pts]
    fences = [[0,(t + 11000)*1000,0] for t in pts]
    return frames, fences


class UiFramesTest(unittest.TestCase):
    def test_sixty_updates_on_a_sixty_hz_display(self):
        frames, fences = samples(60)
        p = sample_phase('drag', 10_000_000, 11_000_020, 60, frames, fences, 16_666_667)
        self.assertTrue(p['passed'])
        self.assertAlmostEqual(p['present_hz'], 60, places=2)
        self.assertEqual(p['ui_us']['p95'], 1800)
        self.assertEqual(p['raster_us']['p95'], 2500)
        self.assertEqual(p['total_us']['p95'], 4700)
        self.assertEqual(p['missed_vsync'],0)
        self.assertEqual(p['present_gaps'],0)

    def test_loss_on_gpu_fails_even_when_build_is_cheap(self):
        frames, fences = samples(60)
        frames[41][4] += 15000
        p = sample_phase('drag', 10_000_000, 11_000_020, 60, frames, fences, 16_666_667)
        self.assertFalse(p['passed'])
        self.assertEqual(p['raster_over_budget'],1)
        self.assertEqual(p['ui_over_budget'],0)
        self.assertLess(p['raster_us']['p95'], 16666)

    def test_fast_flutter_with_dropped_present_is_not_sixty(self):
        frames, fences = samples(60)
        fences.pop(42)
        fences.extend(fences[:4])
        p = sample_phase('fine', 10_000_000, 11_000_020, 60, frames, fences, 16_666_667)
        self.assertFalse(p['passed'])
        self.assertEqual(p['presents'],59)
        self.assertEqual(p['present_gaps'],1)

    def test_unscheduled_frames_count_against_budget(self):
        frames, fences = samples(60)
        frames.pop(46)
        p = sample_phase('drag', 10_000_000, 11_000_020, 60, frames, fences, 16_666_667)
        self.assertEqual(p['missed_vsync'],1)
        self.assertFalse(p['passed'])

    def test_missing_or_malformed_evidence_is_an_error(self):
        frames, fences = samples(60)
        with self.assertRaises(ValueError):
            evaluate('event=DONE', fences, 16_666_667)
        for invalid in [[],frames[::-1],frames+frames,[[1,2,3]],[[1,2,0,4,5]]]:
            with self.assertRaises(ValueError):
                sample_phase('drag',10_000_000,11_000_020,60,invalid,fences,16_666_667)

    def test_incomplete_or_lower_refresh_capture_fails_closed(self):
        frames, fences = samples(60)
        for period in (16_666_667,33_333_333):
            p = sample_phase('drag', 10_000_000, 11_000_020,60,frames,[],period)
            self.assertFalse(p['passed'])
            self.assertIsNone(p['present_hz'])

    def test_log_parsing_requires_every_phase_and_real_touches(self):
        frames, fences = samples(180)
        text = 'event=UI_SAMPLES data='+'|'.join(','.join(map(str,f)) for f in frames)
        for i,k in enumerate(['controls','drag','fine','tracks']):
            text += f'\nevent=UI_PHASE name={k} start={frames[i*45][0]} end={frames[i*45][0]+45*16667} moves={45 if k in ["drag","fine"] else 0}'
        with self.assertRaises(ValueError):
            evaluate(text,fences,16_666_667)
        text+='\nevent=UI_RESULT commits=2 panels=1\nevent=DONE'
        self.assertTrue(evaluate(text,fences,16_666_667)['passed'])
        with self.assertRaises(ValueError):
            evaluate(text.replace('panels=1','panels=0'),fences,16_666_667)
        with self.assertRaises(ValueError):
            evaluate(text.replace('name=drag','name=skip'),fences,16_666_667)


if __name__ == '__main__':
    unittest.main()
