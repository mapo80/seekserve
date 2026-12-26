import json
from pathlib import Path
import tempfile
import unittest

import compare


class Pairs(unittest.TestCase):
    def test_tap_includes_selection_before_open(self):
        with tempfile.TemporaryDirectory() as output:
            path = Path(output)
            (path/'cold.json').write_text(json.dumps(dict(tap_to_visible_ms=610,
                                                          visible_ms=607,select_ms=90)))
            (path/'rows.json').write_text(json.dumps([dict(ms=515, present_ms=520)]))
            samples = compare.collect(path,1,'control','fast.mp4',[0],True,True)
            result = {r['metric']:r['value'] for r in samples if r['valid']}
            self.assertEqual(result['tap_to_visible'],610)
            self.assertEqual(result['add_to_frame'],607)
            self.assertEqual(result['start'],515)

    def test_prepared_time_is_reported_separately(self):
        with tempfile.TemporaryDirectory() as output:
            path = Path(output)
            (path/'prepared.json').write_text(json.dumps(dict(tap_to_visible_ms=130,
                    visible_ms=125,select_ms=4,preparation_ms=800,idle_ms=2000)))
            samples = compare.collect(path,1,'candidate','tail.mp4',[0],False,True,
                                      prepared=True)
            result = {r['metric']:r['value'] for r in samples if r['valid']}
            self.assertEqual(result,dict(tap_to_visible=130,preparation=800,select=4))

    def test_alternates_and_balances_containers(self):
        plan = list(compare.plan(2, ['fast.mp4','tail.mp4','film.mkv']))
        self.assertEqual(len(plan),12)
        self.assertEqual([item[1] for item in plan],
                         ['control','candidate','candidate','control','control','candidate',
                          'candidate','control','control','candidate','candidate','control'])
        for index in range(0,len(plan),2):
            self.assertEqual(plan[index][2],plan[index+1][2])
            self.assertNotEqual(plan[index][1],plan[index+1][1])

    def test_incomplete_pairs_have_no_speedup(self):
        records=[]
        for i,(before,after) in enumerate([(320,160),(150,100),(450,None)]):
            for name,value in [('control',before),('candidate',after)]:
                records.append(dict(number=i,arm=name,film='film.mkv',metric='start',
                                    value=value,valid=value is not None, exact=False))
        result=compare.summary(records)[0]
        self.assertEqual(result['pairs'],2)
        self.assertEqual(result['candidate_missing'],1)
        self.assertEqual(result['control_p50'],235)
        self.assertEqual(result['candidate_p50'],130)
        self.assertEqual(result['candidate_p95'],160)
        self.assertEqual(result['wins'],2)
        self.assertEqual(result['paired_median_delta'],-105)

    def test_no_invented_latencies_on_black_screen(self):
        result=compare.summary([dict(number=1,arm=arm,film='fast.mp4',
            metric='start',value=None,valid=False,exact=False)
            for arm in ['control','candidate']])[0]
        self.assertEqual(result['pairs'],0)
        self.assertIsNone(result['candidate_p50'])
        self.assertIsNone(result['paired_median_delta'])

if __name__ == '__main__':
    unittest.main()
