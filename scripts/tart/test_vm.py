"""Exercise pool locks and timers without touching the user's Tart instances."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import subprocess as sub
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import vm
else:
    import vm


class PoolTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = patch.object(Path, 'home', return_value=Path(temp.name))
        home.start()
        self.addCleanup(home.stop)
        self.a, self.b = [vm.Machine(name) for name in vm.NAMES]
        self.pool = [self.a, self.b]
        for machine in self.pool:
            machine.info = lambda: {'Running': False, 'State': 'stopped'}

    def test_shared_locks_queue_and_release_on_error(self):
        with self.a.lock() as locked:
            self.assertTrue(locked)
            # Another checkout opens its own file descriptor for the same VM.
            with vm.Machine(self.a.name).lock() as second:
                self.assertFalse(second)
            with vm.acquire(self.pool) as selected:
                self.assertIs(selected, self.b)
                self.assertNotEqual(selected.results, self.a.results)
                self.assertNotEqual(selected.derived, self.a.derived)
        with self.assertRaisesRegex(RuntimeError, 'build failed'):
            with vm.acquire(self.pool):
                raise RuntimeError('build failed')
        with vm.acquire(self.pool) as selected:
            self.assertIs(selected, self.a)

    def test_all_busy_wait_is_interruptible(self):
        with self.a.lock(), self.b.lock():
            output = StringIO()
            with redirect_stdout(output), patch.object(vm.time, 'sleep', side_effect=InterruptedError):
                with self.assertRaises(InterruptedError):
                    with vm.acquire(self.pool):
                        self.fail('allocated a busy VM')
            self.assertIn('等待', output.getvalue())

    def test_unmanaged_or_busy_guest_never_taken(self):
        self.a.info = self.b.info = lambda: {'Running': True}
        self.a.is_owner = lambda: False
        self.b.is_owner = lambda: True
        self.b.guest_idle = lambda: False
        with self.assertRaisesRegex(RuntimeError, '没有可用实例'):
            with vm.acquire(self.pool):
                self.fail('allocated a running test or unmanaged VM')
        self.b.guest_idle = lambda: True
        with vm.acquire(self.pool) as selected:
            self.assertIs(selected, self.b)

    def test_guest_shares_only_project_and_targets(self):
        with patch.object(self.a, 'detached') as launch, patch.object(self.a, 'exec_guest') as ready:
            launch.return_value.pid = 123
            launch.return_value.poll.return_value = None
            ready.return_value = sub.CompletedProcess([], 0, 'ready')
            self.a.start('guest')
        command = launch.call_args.args[0]
        shares = [command[i + 1] for i, arg in enumerate(command) if arg == '--dir']
        expected = ['Folio.xcodeproj', 'Folio', 'FolioTests', 'FolioUITests', 'ThirdParty']
        self.assertCountEqual(shares, [f'{name}:{vm.REPO / name}:ro' for name in expected])
        with patch.object(vm.sub, 'run') as ps:
            ps.return_value.stdout = ' '.join(command)
            self.assertTrue(self.a.is_owner())
            ps.return_value.stdout = ' '.join(command[:-2])
            self.assertFalse(self.a.is_owner())

    def test_clean_only_legacy_runs_for_locked_machine(self):
        self.assertFalse(self.a.results.exists())
        old = self.a.results / '20261227-161733-7407e4'
        (old / 'Folio.xcresult').mkdir(parents=True)
        (old / 'build.log').touch()
        unknown = self.a.results / '20261227-161733-7407e5'
        unknown.mkdir()
        (unknown / 'notes.md').touch()
        other = self.b.results / old.name
        other.mkdir(parents=True)
        (self.a.results / '20261227-161733-7407e6').symlink_to(other)
        with self.a.lock():
            self.a.clean_reports()
        self.assertFalse(old.exists())
        self.assertTrue((unknown / 'notes.md').exists())
        self.assertTrue(other.exists())
        self.a.results = self.a.data / 'link'
        self.a.results.symlink_to(self.b.results)
        self.a.clean_reports()
        self.assertTrue(other.exists())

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
            self.a.check_tests(result(), filters)
            for proc in (result(code=65), result(totalTestCount=0, passedTests=0),
                         result(failedTests=1), result(skippedTests=1),
                         result(expectedFailures=1), result(nodes={'testNodes': []}),
                         sub.CompletedProcess([], 0, '')):
                with self.assertRaises(RuntimeError):
                    self.a.check_tests(proc, filters)
            with self.assertRaisesRegex(RuntimeError, '未匹配.*额外执行'):
                self.a.check_tests(result(), ['-only-testing:FolioUITests/Other'])
        self.assertIn('Passed  FolioUITests/Example/testSort', output.getvalue())
        self.assertIn('通过 1/1  失败 0  跳过 0', output.getvalue())
        self.assertFalse(self.a.results.exists())

    def test_interrupted_run_removes_archive_without_reports(self):
        def build(archive, filters):
            archive.parent.mkdir()
            archive.touch()
        with patch.object(self.a, 'build_on_host', build), patch.object(self.a, 'start'), \
                patch.object(vm.sub, 'run', side_effect=KeyboardInterrupt):
            with self.assertRaises(KeyboardInterrupt):
                self.a.test('host', ['-only-testing:FolioUITests/Example'])
        self.assertFalse(self.a.results.exists())
        self.assertEqual(list(self.a.products.iterdir()), [])

    def test_idle_checks_instance_and_token(self):
        vm.write(self.a.owner, {'pid': 1})
        vm.write(self.a.idle_file, {'token': 'new', 'owner': {'pid': 2}, 'deadline': 0})
        with patch.object(self.a, 'stop') as stop:
            self.a.idle('old')
            self.a.idle('new')
            stop.assert_not_called()
            vm.write(self.a.owner, {'pid': 2})
            self.a.idle('new')
            stop.assert_called_once()
            self.assertFalse(self.a.idle_file.exists())


if __name__ == '__main__':
    unittest.main()
