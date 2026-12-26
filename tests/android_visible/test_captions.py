"""A larger label alone does not establish a larger subtitle in the video."""
import unittest
import json
from pathlib import Path

from captions import bounds, measure_png, verify


def rectangle(left, top, width, height):
    image = bytearray(320 * 180)
    for y in range(top, top + height):
        image[320*y+left:320*y+left+width] = b'\xf4' * width
    return bounds(bytes(image), 320, 180)


class CaptionEvidence(unittest.TestCase):
    def test_android_recaptures_keep_the_current_line_and_reset_every_pixel(self):
        source = Path(__file__).resolve().parents[2] / 'docs/benchmarks/data/android/captions'
        original = (source / 'before-selection.png').read_bytes()
        with self.assertRaisesRegex(ValueError, 'centered cue'):
            measure_png(original)
        with self.assertRaisesRegex(ValueError, 'No white text'):
            measure_png((source / 'before-fix.png').read_bytes())
        png = [(source / f'{name}.png').read_bytes() for name in ('normal', 'large', 'reset')]
        samples = [measure_png(image) for image in png]
        self.assertEqual(samples, json.loads((source / 'captions.json').read_text()))
        self.assertEqual([2 * v['left'] + v['width'] for v in samples], [1280] * 3)
        self.assertEqual(png[0], png[2])
        verify(samples)

    def test_on_screen_glyphs_grow_and_return_to_original_bounds(self):
        normal = rectangle(110, 125, 100, 20)
        large = rectangle(95, 119, 130, 26)
        verify([normal, large, normal])
        self.assertEqual(normal['width'], 100)
        self.assertEqual(normal['height'], 20)

    def test_reject_stale_cue_reset_failure_and_width_only_scaling(self):
        a = rectangle(110, 125, 100, 20)
        b = rectangle(95, 119, 130, 26)
        c = rectangle(95, 125, 130, 20)
        for takes in [[a, a, a], [a, b, b], [a, c, a], [a, b]]:
            with self.subTest(takes=takes), self.assertRaises(ValueError):
                verify(takes)

    def test_reject_empty_clip_and_controls_in_picture(self):
        with self.assertRaises(ValueError):
            bounds(bytes(320 * 180), 320, 180)
        with self.assertRaises(ValueError):
            rectangle(10, 5, 300, 160)
