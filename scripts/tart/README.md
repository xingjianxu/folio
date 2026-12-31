# Folio 后台 UI 测试

在仓库根目录执行。每个 `-only-testing:` 指定一个具体方法，多个方法重复传参。省略筛选会运行全部 UI 测试，仅在用户明确要求时使用。

```sh
./scripts/tart/vm.sh status
./scripts/tart/vm.sh test-host -only-testing:FolioUITests/FolioUITests/testReverseSortOrder
./scripts/tart/vm.sh --vm dev-2 test-host -only-testing:FolioUITests/FolioUITests/testReverseSortOrder
```

## 实例调度

[vm.sh](vm.sh) 通过 [vm.py](vm.py) 调用当前用户安装的 `~/.local/bin/tart-pool`。从调度器项目运行 `install -S -m 755 tart_pool.py "$HOME/.local/bin/tart-pool"`。首次安装先用 `mkdir -p "$HOME/.local/bin"` 建立目录。配置和新项目接入方法见调度器仓库的 README。

- 所有接入项目按提交顺序等待 `dev-1` 和 `dev-2`。每个任务独占一台，编译、测试、核验和清理期间一直持锁。只有一台注册时也能工作。Ctrl-C 取消本次请求。
- `--vm dev-1` 或 `--vm dev-2` 放在动作前可指定单台。旧参数 `folio` 和 `folio-2` 分别映射至新名。使用旧工作区时先同步新版入口，避免用旧脚本调度。
- `status` 显示占用项目、队列和计划关机时间。`start` 预热一台，`stop` 等待任务释放锁并正常关闭共享池中的受管实例，可先指定单台。每台空闲 15 分钟后自动关机。
- 调度器跳过外部启动的实例。无法确认状态时检查 `~/Library/Logs/tart-pool/实例名/` 下的 `events.log`、`tart.log` 和 `idle.log`。保留 `~/Library/Application Support/tart-pool/` 中的锁、排队记录和运行状态。

## 文件和运行环境

宿主和客机均使用 Xcode 27.3，客机使用简体中文桌面。宿主默认采用 `/Applications/Xcode.app/Contents/Developer`，可在当前 shell 设置 `DEVELOPER_DIR`。调度器通过 Guest Agent 执行 [guest.sh](guest.sh)，仅主机网络，关闭音频、剪贴板和 USB 配件共享。

- `test-host` 或 `test` 在本机编译，缓存按工作区和实例分开，位于 `.build/tart/实例名/`。客机从本次任务的只读目录解包 `.xctestproducts`，用 `test-without-building` 执行。
- `test-guest` 在客机编译，分别只读挂载 `Folio.xcodeproj/`、`Folio/`、`FolioTests/`、`FolioUITests/` 和 `ThirdParty/`，同步至客机 `~/FolioBuild/project/`。切换模式或更换源码路径会重启所选客机。该模式需要客机预先缓存 `Package.resolved` 锁定的 Swift 包。
- 核对终端显示的方法、统计和退出码。漏跑、多跑、零用例、跳过或失败均不能算通过。任务退出时清理本次测试包和临时结果，报告和截图不回传。

## 虚拟机存放与克隆

Tart 默认目录下的 `~/.tart/vms/dev-1` 和 `~/.tart/vms/dev-2` 由各项目共用。两台均为 6 vCPU、12 GiB、1440 × 900 pt，保留完整 Xcode。原 Folio 注册链接已移出注册目录留作回退。请保留客机数据、链接和基础镜像缓存。新环境按调度器安装说明准备实例。
