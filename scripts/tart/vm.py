"""Run Folio UI tests via scripts/tart/vm.sh, keeping VM data outside the checkout."""
import datetime as dt
import json
import os
from pathlib import Path
import re
import subprocess as sub
import sys
import tempfile
import uuid

SCRIPTS = Path(__file__).resolve().parent
REPO = SCRIPTS.parents[1]
PROJECT = 'Folio.xcodeproj'
GUEST_INPUTS = (PROJECT, 'Folio', 'FolioTests', 'FolioUITests', 'ThirdParty')
POOL = Path.home() / '.local/bin/tart-pool'


def test_filters(args):
    """Pass only UI selectors through to both xcodebuild invocations."""
    filters = []
    args = iter(args)
    for arg in args:
        if arg == '-only-testing':
            selector = next(args, '')
        elif arg.startswith('-only-testing:'):
            selector = arg.split(':', 1)[1]
        else:
            raise SystemExit(f'未知的测试参数 {arg}，请使用 -only-testing:FolioUITests/测试类/测试方法')
        if not re.fullmatch(r'FolioUITests(?:/\w+(?:/\w+(?:\(\))?)?)?', selector):
            raise SystemExit(f'无效的 UI 测试标识 {selector!r}，请使用 FolioUITests/测试类[/测试方法]')
        filters.append('-only-testing:' + selector.removesuffix('()'))
    return filters or ['-only-testing:FolioUITests']


def check_selection(tests, filters):
    def cases(nodes):
        for node in nodes:
            if node['nodeType'] == 'Test Case':
                name = 'FolioUITests/' + node['nodeIdentifier'].removesuffix('()')
                print(f'{node["result"]}  {name}')
                yield name
            yield from cases(node.get('children', []))

    actual = set(cases(tests['testNodes']))
    requested = {flag.split(':', 1)[1] for flag in filters}
    def matches(case, selector):
        return case == selector or case.startswith(selector + '/')
    missing = [s for s in requested if not any(matches(c, s) for c in actual)]
    extra = [c for c in actual if not any(matches(c, s) for s in requested)]
    if missing or extra:
        raise RuntimeError(f'UI 测试范围不符。未匹配 {missing}，额外执行 {extra}')


class Runner:
    def __init__(self):
        self.name = os.environ['TART_POOL_VM']
        self.state = Path(os.environ['TART_POOL_DIR']) / 'folio'
        self.state.mkdir(exist_ok=True)
        self.products = Path(os.environ['TART_POOL_PRODUCTS'])
        self.derived = REPO / '.build/tart' / self.name

    def check_tests(self, proc, filters):
        # Guest stdout carries only the two compact JSON values. Diagnostics use stderr.
        try:
            summary, tests = (json.loads(line) for line in proc.stdout.splitlines() if line)
        except ValueError as exc:
            raise RuntimeError(f'客机未返回完整测试结果，退出码 {proc.returncode}') from exc
        total = summary.get('totalTestCount', 0)
        passed = summary.get('passedTests', 0)
        failed = summary.get('failedTests', 0)
        skipped = summary.get('skippedTests', 0)
        print(f'[{self.name}] {summary["result"]}  通过 {passed}/{total}  失败 {failed}  跳过 {skipped}')
        for failure in summary.get('testFailures', []):
            print(failure.get('failureText', failure))
        check_selection(tests, filters)
        if (proc.returncode or summary['result'] != 'Passed' or not total or passed != total
                or failed or skipped or summary.get('expectedFailures', 0)):
            raise RuntimeError('UI 测试未全部通过。')

    def build_on_host(self, archive, filters):
        self.products.mkdir(exist_ok=True)
        print(f'[{self.name}] 主机编译 UI 测试')
        with tempfile.TemporaryDirectory(dir=self.state) as scratch:
            bundle = Path(scratch) / 'Folio.xctestproducts'
            command = ['xcodebuild', 'build-for-testing', '-quiet', '-project', REPO / PROJECT,
                       '-scheme', 'Folio', '-configuration', 'Debug', '-destination', 'platform=macOS',
                       '-derivedDataPath', self.derived, *filters,
                       '-testProductsPath', bundle]
            sub.run(command, cwd=REPO, env=dict(os.environ, TMPDIR=scratch + '/'),
                    check=True)
            # VirtioFS can reject the relative Debug symlink in Xcode's test bundle.
            sub.run(['/usr/bin/tar', '-cf', archive, '-C', scratch, bundle.name],
                    env=dict(os.environ, COPYFILE_DISABLE='1'), check=True)

    def test(self, mode, filters):
        tag = dt.datetime.now().strftime('%Y%m%d-%H%M%S-') + uuid.uuid4().hex[:6]
        archive = self.products / f'folio-ui.{tag}.tar'
        try:
            if mode == 'host':
                self.build_on_host(archive, filters)
            print(f'[{self.name}] 开始 {" ".join(filters)}')
            command = [os.environ['TART_POOL_TART'], 'exec', self.name, '/bin/bash', '-c',
                       (SCRIPTS / 'guest.sh').read_text(), 'tart-pool-guest', tag, mode,
                       os.environ['TART_POOL_SHARE'], *filters]
            proc = sub.run(command, stdout=sub.PIPE, text=True)
            self.check_tests(proc, filters)
        finally:
            if mode == 'host':
                archive.unlink(missing_ok=True)


def main(args):
    if args[:1] == ['_run'] and os.environ.get('TART_POOL_VM'):
        return Runner().test(args[1], test_filters(args[2:]))
    command = [str(POOL)]
    if args[:1] == ['--vm'] and len(args) > 1:
        aliases = {'folio': 'dev-1', 'folio-2': 'dev-2'}
        command.extend(['--vm', aliases.get(args[1], args[1])])
        args = args[2:]
    action = args.pop(0) if args else 'status'
    if action in ('test', 'test-host', 'test-guest'):
        filters = test_filters(args)
        mode = 'guest' if action == 'test-guest' else 'host'
        command.extend(['run', '--project', 'Folio'])
        if mode == 'guest':
            for name in GUEST_INPUTS:
                command.extend(['--share', str(REPO / name)])
        command.extend(['--', sys.executable, '-B', '-u', __file__, '_run', mode, *filters])
    elif action in ('status', 'start', 'stop') and not args:
        command.append(action)
    else:
        raise SystemExit('用法: vm.sh [--vm 名称] {status|start|stop|test|test-host|test-guest} [-only-testing:方法 ...]')
    if not POOL.is_file():
        raise SystemExit('请先按 scripts/tart/README.md 安装 tart-pool')
    os.execv(POOL, command)


if __name__ == '__main__':
    try:
        main(sys.argv[1:])
    except KeyboardInterrupt:
        sys.exit(130)
    except (RuntimeError, sub.SubprocessError, OSError, ValueError) as error:
        sys.exit(str(error))
