import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('cycles', Path(__file__).resolve().parents[1] / 'check-cycles.py')
cycles = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cycles)


def lines():
    yield 'ns=0 run=other event=ERROR reason=player'
    yield 'ns=0 run=synthetic event=READY'
    ns = 1
    for i in range(1, 31):
        for event in [f'CYCLE_OPEN cycle={i}', 'OPEN_START', 'OPEN_DONE',
                      'SEEK_START', 'SEEK_DONE', f'CYCLE_DISPOSE cycle={i}']:
            yield f'I/SsPlayerLab: ns={ns} run=synthetic event={event}'
            ns += 1
        ns += 7_000_000_000
        yield (f'ns={ns} run=synthetic event=CYCLE_CLOSE cycle={i} '
               f'javaBytes=100 nativeBytes=200 fds=100 threads=30 gc=false')
        ns += 1
    yield f'ns={ns} run=synthetic event=DONE'


class CheckCycles(unittest.TestCase):
    def test_complete_run(self):
        rows = cycles.validate(lines(), 'synthetic', 30)
        self.assertEqual(len(rows), 30)
        self.assertEqual(rows[-1]['cycle'], 30)

    def test_descriptor_tallies_are_complete_and_do_not_export_arbitrary_values(self):
        def measured():
            for line in lines():
                if 'CYCLE_CLOSE' in line:
                    line += ' artGcBefore=8 artGcAfter=9 fdScanNs=60000'
                    line += ' fdSocket=100 fdPipe=0 fdFence=0 fdDmabuf=0 fdGpu=0 fdEmulator=0'
                    line += ' fdVideo=0 fdAshmem=0 fdMemfd=0 fdBinder=0 fdEventfd=0 fdEpoll=0'
                    line += ' fdAnon=0 fdDevice=0 fdFile=0 fdOther=0 fdGone=0 fdUnreadable=0'
                    line += ' arbitrary=synthetic'
                yield line

        rows = cycles.validate(measured(), 'synthetic', 30)
        self.assertEqual(rows[-1]['fdSocket'], 100)
        self.assertEqual(rows[-1]['artGcAfter'], 9)
        self.assertNotIn('arbitrary', rows[-1])
        for before, after in [('fdSocket=100', 'fdSocket=99'), ('fdPipe=0', ''),
                              ('fdFile=0', 'fdFile=-1'), ('artGcBefore=8', 'artGcBefore=10')]:
            with self.subTest(before=before), self.assertRaises(ValueError):
                cycles.validate((s.replace(before, after) for s in measured()), 'synthetic', 30)

    def test_failure_is_never_silent(self):
        for before, after in [('SEEK_DONE', 'ERROR'), ('CYCLE_DISPOSE', 'IGNORED'),
                              ('fds=100', 'fds=-1'), ('event=DONE', 'event=IGNORED'),
                              ('ns=7000000007', 'ns=9999')]:
            with self.subTest(before=before), self.assertRaises(ValueError):
                cycles.validate((s.replace(before, after) for s in lines()), 'synthetic', 30)


if __name__ == '__main__':
    unittest.main()
