"""Exercise Folio's queue adapter and result checks without starting Tart."""
from contextlib import redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import subprocess as sub
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import vm
else:
    import vm


class RunnerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        with patch.dict(os.environ, TART_POOL_VM='dev-1', TART_POOL_DIR=temp.name,
                        TART_POOL_PRODUCTS=str(Path(temp.name) / 'products')):
            self.runner = vm.Runner()

    def test_guest_shares_only_project_and_targets(self):
        with patch.object(vm.os, 'execv') as launch, patch.object(Path, 'is_file', return_value=True):
            vm.main(['--vm', 'folio-2', 'test-guest', '-only-testing:FolioUITests/Example/testSort'])
        command = launch.call_args.args[1]
        self.assertEqual(command[1:4], ['--vm', 'dev-2', 'run'])
        shares = [command[i + 1] for i, arg in enumerate(command) if arg == '--share']
        expected = ['Folio.xcodeproj', 'Folio', 'FolioTests', 'FolioUITests', 'ThirdParty']
        self.assertCountEqual(shares, [str(vm.REPO / name) for name in expected])

    def test_test_results_in_memory(self):
        filters = ['-only-testing:FolioUITests/Example/testSort']
        tests = {'testNodes': [{'nodeType': 'Test Case', 'result': 'Passed',
                                'nodeIdentifier': 'Example/testSort()'}]}

        def result(code=0, nodes=tests, **fields):
            summary = dict(result='Passed', totalTestCount=1, passedTests=1)
            summary.update(fields)
            return sub.CompletedProcess([], code, json.dumps(summary) + '\n' + json.dumps(nodes))

        output = StringIO()
        with redirect_stdout(output):
            self.runner.check_tests(result(), filters)
            for proc in (result(code=65), result(totalTestCount=0, passedTests=0),
                         result(failedTests=1), result(skippedTests=1),
                         result(expectedFailures=1), result(nodes={'testNodes': []}),
                         sub.CompletedProcess([], 0, '')):
                with self.assertRaises(RuntimeError):
                    self.runner.check_tests(proc, filters)
            with self.assertRaisesRegex(RuntimeError, '未匹配.*额外执行'):
                self.runner.check_tests(result(), ['-only-testing:FolioUITests/Other'])
        self.assertIn('Passed  FolioUITests/Example/testSort', output.getvalue())
        self.assertIn('通过 1/1  失败 0  跳过 0', output.getvalue())
        self.assertFalse((self.runner.state / 'results').exists())

    def test_interrupted_run_removes_archive_without_reports(self):
        def build(archive, filters):
            archive.parent.mkdir()
            archive.touch()
        with patch.object(self.runner, 'build_on_host', build), \
                patch.dict(os.environ, TART_POOL_TART='tart', TART_POOL_SHARE='/share'), \
                patch.object(vm.sub, 'run', side_effect=KeyboardInterrupt):
            with self.assertRaises(KeyboardInterrupt):
                self.runner.test('host', ['-only-testing:FolioUITests/Example'])
        self.assertFalse((self.runner.state / 'results').exists())
        self.assertEqual(list(self.runner.products.iterdir()), [])


if __name__ == '__main__':
    unittest.main()
