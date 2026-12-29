# Folio 后台 UI 测试

在仓库根目录执行。默认由本机编译，Tart 在独立的简体中文桌面无窗口运行 XCUITest。每个 `-only-testing:` 指定一个具体测试方法，方法名不加括号。多个方法逐个重复传参。省略筛选会运行全部 UI 测试，仅在用户明确要求时使用。

```sh
./scripts/tart/vm.sh test-host -only-testing:FolioUITests/FolioUITests/testReverseSortOrder
```

## 实例调度

[vm.sh](vm.sh) 是命令入口。[vm.py](vm.py) 从已注册的 `folio` 和 `folio-2` 选一台，优先检查 `folio`。每次调用只占用一台，单次调用内的多个用例依次执行。两个工作区可以同时运行上述命令。只有一台注册时仍可工作。

- 各实例通过宿主机的 `~/VMs/<实例>/tmp/vm.lock` 跨仓库互斥。锁覆盖主机编译、启动或复用客机、执行测试、核验结果和清理临时文件及设置关机计时器。两台都忙时命令等待并每秒重试。等待时可以按 Ctrl-C 退出。
- 自动调度跳过手动启动的实例、无法确认空闲的客机和未注册实例。若没有可用实例且没有任务持锁，命令报错。排查时先看 `status` 和对应的 `logs/`，不要在本机桌面补跑。
- 每台独立计时。测试结束后空闲 15 分钟自动关机，再次分配该实例会重置计时。关机前重新取锁、核对启动进程和计时令牌，并检查客机是否还有 xcodebuild。停止使用客机正常关机流程，主机休眠可能推迟关机。

| 命令 | 用途 |
| --- | --- |
| `./scripts/tart/vm.sh status` | 查看已注册的两台实例、锁状态和预计关机时间，不重置倒计时 |
| `./scripts/tart/vm.sh start` | 预热一台可用实例，检查登录会话和共享目录 |
| `./scripts/tart/vm.sh test-host` 或 `test` | 主机编译，在客机执行，所选用例全部通过才返回 0 |
| `./scripts/tart/vm.sh test-guest` | 在客机同步 Xcode 工程并编译，见下方依赖限制 |
| `./scripts/tart/vm.sh stop` | 逐台等待已有任务释放锁，正常关闭脚本管理的实例 |

在动作前加 `--vm folio` 或 `--vm folio-2` 可指定单台。指定后仅等待该实例，不会分配到另一台。例如：

```sh
./scripts/tart/vm.sh --vm folio-2 status
./scripts/tart/vm.sh --vm folio-2 start
./scripts/tart/vm.sh --vm folio-2 test-host -only-testing:FolioUITests/FolioUITests/testReverseSortOrder
./scripts/tart/vm.sh --vm folio-2 stop
```

## 文件和运行环境

两端都需要 Xcode 27.3。宿主机默认使用 `/Applications/Xcode.app/Contents/Developer`，可在当前 shell 设置 `DEVELOPER_DIR`。脚本优先使用 Homebrew 路径下的 Tart，使用默认的 `~/.tart/`。通过 Guest Agent 将 [guest.sh](guest.sh) 传给客机。仅主机网络，关闭音频、剪贴板和 USB 配件共享。请用脚本启动，直接 `tart run` 缺少共享目录和空闲管理。

- `test-host` 生成 `.xctestproducts`，只挂载只读测试包目录。客机用 Xcode 的 `xcodebuild test-without-building` 和 XCTest 执行测试，**两台客机均保留完整 Xcode**。两端在退出时清理临时测试包。
- 主仓库的 UI 编译缓存位于 `~/VMs/<实例>/DerivedData/`。链接工作区使用各自的 `.build/tart/<实例>/`，随工作区删除。普通构建的 `DerivedData/` 另存于各工作区根目录。
- `test-guest` 分别只读挂载 `Folio.xcodeproj/`、`Folio/`、`FolioTests/`、`FolioUITests/` 和 `ThirdParty/`，同步至客机 `~/FolioBuild/project/`。仓库根目录、Git 数据和构建缓存不共享。客机编译需要可用的 Xcode 和已缓存或可解析的 Swift Package 依赖。日常验证使用 `test-host`。切换模式或更换客机编译的源码路径会重启所选实例。
- 终端显示实际用例、通过数、总数、失败数、跳过数和错误信息。核对用例范围和退出码。未匹配、额外执行、零用例、跳过或失败均不算通过。脚本不生成 HTML、JSON、逐轮日志或截图文件。Xcode 的临时结果包只在客机中读取，校验数据经标准输出传回，退出时清理结果包，失败时也不保留。
- 每次测试持锁后，脚本清理该实例 `results/` 下可识别的旧版报告。客机执行前清理上次异常中断遗留的临时目录和旧结果包。旧工作区如继续运行旧版脚本，仍会写入报告。
- `logs/` 保存虚拟机运行日志，`tmp/` 保存锁、进程标识、计时令牌和临时测试包。不要在运行期间删除这些文件。

## 虚拟机存放与克隆

本机两台均为 6 vCPU、12 GiB、1440 × 900 pt。原机 `folio` 基于 `ghcr.io/cirruslabs/macos-golden-gate-xcode:27.3`，`folio-2` 在原机关机后通过同一 APFS 卷上的 `tart clone` 克隆。未修改的数据块可以共享。Tart 的基础镜像缓存保存在 `~/.tart/cache/`。

| Tart 注册链接 | 实例目录 |
| --- | --- |
| `~/.tart/vms/folio` | `~/VMs/folio/vm/` |
| `~/.tart/vms/folio-2` | `~/VMs/folio-2/vm/` |

**两台已经就绪，无需重复克隆。** 仅在新宿主机已有 `folio`、尚无第二台时，暂停派发任务并确认无人测试后，在仓库根目录执行以下步骤。先确认两个目录属于同一 APFS 卷。保留原机和注册链接，禁止把整个 `~/VMs/` 当作临时目录清理。

```sh
(
  set -eu
  unset TART_HOME
  umask 077
  link="$HOME/.tart/vms/folio-2"
  data="$HOME/VMs/folio-2"
  test ! -e "$link" && test ! -L "$link" && test ! -e "$data" || exit 1
  ./scripts/tart/vm.sh --vm folio stop
  TART_NO_AUTO_PRUNE=1 tart clone folio folio-2
  mkdir "$data"
  mv "$link" "$data/vm"
  ln -s "$data/vm" "$link"
  ./scripts/tart/vm.sh status
)
```

核对两台实例的 MAC 地址不同，再从两个工作区各跑一条定向用例，核对各自的终端输出和退出码。改动调度代码时可运行 `python3 scripts/tart/test_vm.py`，在临时目录验证锁、排队、外部实例保护和独立计时。
