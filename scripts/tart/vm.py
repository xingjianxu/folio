"""Run Folio UI tests via scripts/tart/vm.sh, keeping VM data outside the checkout."""
from contextlib import contextmanager
import datetime as dt
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import subprocess as sub
import sys
import tempfile
import time
import uuid

SCRIPTS = Path(__file__).resolve().parent
REPO = SCRIPTS.parents[1]
PROJECT = 'Folio.xcodeproj'
GUEST_INPUTS = (PROJECT, 'Folio', 'FolioTests', 'FolioUITests', 'ThirdParty')
NAMES = ('folio', 'folio-2')
IDLE_SECONDS = 15 * 60
TART = 'tart'


def stamp():
    return dt.datetime.now().isoformat(timespec='seconds')


def read(path):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return {}


def write(path, value):
    temp = path.with_suffix('.new')
    temp.write_text(json.dumps(value) + '\n')
    temp.replace(path)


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


class Machine:
    def __init__(self, name):
        self.name = name
        self.data = Path.home() / 'VMs' / name
        self.log = self.data / 'logs'
        self.results = self.data / 'results'
        self.state = self.data / 'tmp'
        self.products = self.state / 'products'
        self.idle_file = self.state / 'idle.json'
        self.owner = self.state / 'instance.json'
        # Keep build output local to linked Git checkouts.
        self.derived = (REPO / '.build' / 'tart' / name if (REPO / '.git').is_file()
                        else self.data / 'DerivedData')
        for directory in (self.state, self.log):
            directory.mkdir(parents=True, exist_ok=True)

    @contextmanager
    def lock(self, wait=False):
        with (self.state / 'vm.lock').open('a') as handle:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
            except BlockingIOError:
                yield False
            else:
                yield True

    def note(self, message):
        line = f'{stamp()} [{self.name}] {message}'
        print(line, flush=True)
        with (self.log / 'events.log').open('a') as f:
            print(line, file=f)

    def info(self):
        data = sub.check_output([TART, 'get', self.name, '--format', 'json'], timeout=15)
        return json.loads(data)

    def exec_guest(self, command, timeout=15):
        return sub.run([TART, 'exec', self.name, '/bin/bash', '-c', command],
                       capture_output=True, text=True, timeout=timeout)

    def detached(self, args, log):
        with (self.log / log).open('ab') as output:
            return sub.Popen(args, cwd=self.data, stdin=sub.DEVNULL, stdout=output,
                             stderr=sub.STDOUT, start_new_session=True, close_fds=True)

    def shares(self, mode, source):
        if mode == 'host':
            return {'products': self.products}
        return {name: Path(source) / name for name in GUEST_INPUTS}

    def is_owner(self):
        owner = read(self.owner)
        pid = owner.get('pid')
        mode = owner.get('mode')
        if not pid or mode not in ('host', 'guest') or (mode == 'guest' and not owner.get('source')):
            return False
        check = sub.run(['/bin/ps', '-p', str(pid), '-o', 'command='], text=True,
                        stdout=sub.PIPE)
        shares = self.shares(mode, owner.get('source'))
        return (f'tart run {self.name} ' in check.stdout
                and all(f'--dir {name}:{path}:ro' in check.stdout for name, path in shares.items()))

    def start(self, mode='host'):
        proc = None
        if mode == 'host':
            self.products.mkdir(exist_ok=True)
        shares = self.shares(mode, REPO)
        mounted = ' && '.join(f'test -d "/Volumes/My Shared Files/{name}"' for name in shares)
        running = self.info()['Running']
        if running:
            if not self.is_owner():
                raise RuntimeError('发现非本脚本启动的实例，请先检查虚拟机状态。')
            owner = read(self.owner)
            if owner.get('mode') != mode or (mode == 'guest' and owner.get('source') != str(REPO)):
                self.note('编译位置或源码目录已变化，重新挂载只读输入目录')
                self.stop()
                running = False
        if running:
            self.note('复用虚拟机')
        else:
            if not (REPO / PROJECT).is_dir():
                raise RuntimeError(f'找不到工程 {REPO / PROJECT}')
            command = [TART, 'run', self.name, '--no-graphics', '--no-audio',
                       '--no-clipboard', '--no-usb-accessories', '--net-host']
            for name, path in shares.items():
                command.extend(['--dir', f'{name}:{path}:ro'])
            proc = self.detached(command, 'tart.log')
            write(self.owner, {'pid': proc.pid, 'instance': uuid.uuid4().hex, 'mode': mode,
                          'source': str(REPO) if mode == 'guest' else None})
            self.note(f'启动后台虚拟机 pid={proc.pid}')
        deadline = time.monotonic() + 240
        error = ''
        while time.monotonic() < deadline:
            if proc and proc.poll() is not None:
                raise RuntimeError(f'Tart 已退出，请检查 {self.log / "tart.log"}')
            try:
                check = self.exec_guest(f'''test "$(stat -f %Su /dev/console)" = "$(id -un)" &&
                    {mounted} &&
                    pgrep -x Finder >/dev/null && echo ready''', timeout=8)
                if check.returncode == 0 and 'ready' in check.stdout:
                    self.note('图形会话与共享目录已就绪')
                    return
                error = check.stderr.strip()
            except sub.TimeoutExpired:
                error = 'Guest Agent 无响应'
            time.sleep(3)
        raise RuntimeError(f'等待虚拟机登录或挂载超时。{error}')

    def guest_idle(self):
        check = self.exec_guest('if pgrep -x xcodebuild >/dev/null; then echo busy; else echo idle; fi')
        return check.returncode == 0 and check.stdout.strip() == 'idle'

    def stop(self):
        if not self.info()['Running']:
            self.note('虚拟机已关机')
            return
        if not self.is_owner():
            raise RuntimeError('实例不匹配，取消自动关机。')
        if not self.guest_idle():
            raise RuntimeError('客机仍在测试或未能确认空闲，未执行关机。')
        self.note('请求客机正常关机')
        try:
            result = self.exec_guest('sudo -n /sbin/shutdown -h now')
            error = result.stderr
        except sub.TimeoutExpired:
            error = 'Guest Agent 已断开'
        for _ in range(45):
            if not self.info()['Running']:
                self.note('已确认虚拟机停止')
                self.owner.unlink(missing_ok=True)
                return
            time.sleep(2)
        raise RuntimeError(f'关机未得到确认，未强制断电。{error}')

    def arm(self):
        if not self.is_owner():
            return
        token = uuid.uuid4().hex
        when = int(time.time()) + IDLE_SECONDS + 1
        write(self.idle_file, {'token': token, 'deadline': when, 'owner': read(self.owner)})
        self.detached([str(SCRIPTS / 'vm.sh'), '--vm', self.name, '_idle', token], 'idle.log')
        self.note('空闲关机时间 ' + dt.datetime.fromtimestamp(when).isoformat())

    def idle(self, token):
        while True:
            item = read(self.idle_file)
            if item.get('token') != token:
                return
            left = item['deadline'] - time.time()
            if left > 0:
                time.sleep(min(10, left))
                continue
            with self.lock(wait=True):
                item = read(self.idle_file)
                if item.get('token') != token or item['owner'] != read(self.owner):
                    return
                try:
                    self.stop()
                    self.idle_file.unlink(missing_ok=True)
                    return
                except ERRORS as exc:
                    self.note(f'关机推迟，{exc}')
                    # The checkout that launched this timer may already be gone.
                    item['deadline'] = int(time.time()) + IDLE_SECONDS
                    write(self.idle_file, item)

    def clean_reports(self):
        """Remove only old runner output while holding the instance lock."""
        if self.results.is_symlink() or not self.results.is_dir():
            return
        known = {'run.json', 'build.log', 'test.log', 'summary.json', 'tests.json',
                 'Folio.xcresult', 'attachments', 'index.html'}
        for run in self.results.iterdir():
            if (re.fullmatch(r'[0-9]{8}-[0-9]{6}-[a-f0-9]{6}', run.name)
                    and not run.is_symlink() and run.is_dir()
                    and {entry.name for entry in run.iterdir()} <= known):
                shutil.rmtree(run)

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
        self.clean_reports()
        archive = self.products / (tag + '.tar')
        try:
            if mode == 'host':
                self.build_on_host(archive, filters)
            self.start(mode)
            print(f'[{self.name}] 开始 {" ".join(filters)}')
            command = [TART, 'exec', self.name, '/bin/bash', '-c',
                       (SCRIPTS / 'guest.sh').read_text(), 'guest.sh', tag, mode, *filters]
            proc = sub.run(command, stdout=sub.PIPE, text=True)
            self.check_tests(proc, filters)
        finally:
            if mode == 'host':
                archive.unlink(missing_ok=True)


ERRORS = (RuntimeError, sub.SubprocessError, OSError, ValueError)


@contextmanager
def acquire(machines):
    """Hold one machine's cross-checkout lock through compilation, testing and cleanup."""
    waiting = False
    while True:
        busy = False
        unavailable = []
        for vm in machines:
            with vm.lock() as locked:
                if not locked:
                    busy = True
                    continue
                try:
                    state = vm.info()
                    if state['Running']:
                        if not vm.is_owner():
                            raise RuntimeError('由其他进程启动')
                        if not vm.guest_idle():
                            raise RuntimeError('客机仍有测试或无法确认空闲')
                    elif state['State'] != 'stopped':
                        raise RuntimeError(state['State'])
                except ERRORS as exc:
                    unavailable.append(f'{vm.name}: {exc}')
                    continue
                vm.note(f'分配实例，工作区 {REPO}')
                yield vm
                return
        if not busy:
            raise RuntimeError('没有可用实例。' + '，'.join(unavailable))
        if not waiting:
            print('实例忙，等待可用虚拟机…', flush=True)
            waiting = True
        time.sleep(1)


def main():
    args = sys.argv[1:]
    names = NAMES
    if args[:1] == ['--vm']:
        if len(args) < 2 or args[1] not in NAMES:
            raise SystemExit('--vm 请选择 folio 或 folio-2')
        names = (args[1],)
        args = args[2:]
    action = args.pop(0) if args else 'status'
    if action in ('test', 'test-host', 'test-guest'):
        filters = test_filters(args)
    elif action == '_idle' and len(names) == len(args) == 1:
        return Machine(names[0]).idle(args[0])
    elif action not in ('status', 'start', 'stop') or args:
        raise SystemExit('用法: vm.sh [--vm folio|folio-2] {status|start|stop|test|test-host|test-guest} [-only-testing:FolioUITests/类/方法 ...]')

    machines = []
    for name in names:
        if (Path.home() / '.tart' / 'vms' / name).is_dir():
            machines.append(Machine(name))
        else:
            print(f'跳过未注册的实例 {name}', file=sys.stderr)
    if not machines:
        raise RuntimeError('未找到指定的 Folio 虚拟机。')

    if action in ('status', 'stop'):
        errors = []
        for vm in machines:
            try:
                with vm.lock(wait=action == 'stop') as locked:
                    if action == 'stop':
                        vm.stop()
                        vm.idle_file.unlink(missing_ok=True)
                    else:
                        print(vm.name, '未加锁' if locked else '忙', json.dumps(vm.info(), ensure_ascii=False))
                        timer = read(vm.idle_file)
                        if timer:
                            print('空闲关机时间', dt.datetime.fromtimestamp(timer['deadline']))
            except ERRORS as exc:
                errors.append(f'{vm.name}: {exc}')
        if errors:
            raise RuntimeError('\n'.join(errors))
        return

    with acquire(machines) as vm:
        os.environ['TMPDIR'] = str(vm.state)
        vm.idle_file.unlink(missing_ok=True)
        try:
            if action == 'start':
                return vm.start()
            vm.test('guest' if action == 'test-guest' else 'host', filters)
        except ERRORS as exc:
            vm.note(str(exc))
            raise SystemExit(1)
        finally:
            vm.arm()


if __name__ == '__main__':
    try:
        main()
    except ERRORS as error:
        sys.exit(str(error))
