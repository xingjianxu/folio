# Folio

Folio 是用 Swift、SwiftUI 和 AppKit 开发的 macOS 原生文件管理应用。浏览、搜索、预览、文件任务、菜单栏和终端会话由同一个 Folio 应用管理。仓库只需构建一个 Xcode 工程。

点击主窗口底部的终端或后台任务图标，可分别展开或收起[底部 Dock 的两个面板](docs/design-system.md#底部终端)。新任务会自动展开后台任务面板。面板默认勾选「隐藏完成任务」，显示进行中和出错的任务。取消勾选可查看最近的任务记录。两者同时打开时左右并排，拖动中间分隔线可调整宽度。收起面板保留终端会话和后台任务，关闭主窗口会直接结束该窗口的全部终端会话。关闭最后一个窗口后，菜单栏和文件任务可以继续运行。默认使用 ⇧⌘W 关闭当前浏览器面板，使用 ⌘Q 关闭当前窗口。从应用菜单选择「退出 Folio」时，Folio 会检查未保存的编辑、文件任务和终端会话。退出后 Folio 的文件任务会停止，已连接的网络卷继续挂载。重新打开时，请在任务列表核对中断的操作。

新建终端会话会使用当前 macOS 账号的默认 Shell，并按交互式登录方式加载个人配置。fish 和 zsh 支持[目录双向联动与拖入路径](docs/design-system.md#面板联动)。其他 Shell 可正常输入命令。修改默认 Shell 或启动配置后，请新建会话。

要将 Folio 安装到本机，请参阅[构建与启动](#构建与启动)。开发时，用 Xcode 打开 [Folio.xcodeproj](Folio.xcodeproj)，选择 `Folio` 和 `My Mac`，按 ⌘R 运行。阅读源码可从[目录约定](#目录约定)开始。

## 从终端打开目录

安装日常版后，在任意目录执行 `folio` 或 `folio .` 即可用 Folio 浏览当前目录。也可以指定一个目录。

```sh
folio ..
folio ~/Downloads
folio "项目资料/设计 文件"
folio --help
```

Folio 会将最近使用的主窗口切到前台，在活动面板中新建标签页。已在目标目录时保留当前标签页和选区。没有主窗口时会打开窗口并恢复之前的标签页。命令提交后即可继续使用终端。路径不存在或指向普通文件时，命令会报错并返回非零退出码。

日常版每次启动时都会在后台检查 `~/.local/bin/folio`。命令缺失时自动安装，应用版本、构建号或脚本变化时更新 Folio 自己的副本。删除该副本后，下次启动日常版会重新安装。

Folio 会保留同名的第三方文件、符号链接和手动修改过的脚本。首次安装或补装前，如果在应用进程的 `PATH`、`/opt/homebrew/bin` 或 `/usr/local/bin` 中找到其他可执行的 `folio`，会跳过安装。可用 `type -a folio` 查看当前 Shell 找到的命令。

Folio 不修改 Shell 配置。如果命令已安装但 Shell 找不到，fish 用户可执行一次 `fish_add_path --append ~/.local/bin`。zsh 或 bash 用户可在相应的启动文件中加入 `export PATH="$PATH:$HOME/.local/bin"`，然后重新打开终端。

## 产品与技术文档

| 文档 | 内容 |
| --- | --- |
| [产品规格](docs/product-design.md) | 预览、文件操作、冲突与恢复、产品范围 |
| [界面与交互](docs/design-system.md) | 工作空间、分栏、标签页、命令入口与键鼠操作 |
| [macOS 快捷键](docs/shortcuts.md) | 默认键位、绑定范围与导入导出 |
| [资源与数据模型](docs/data-model.md) | 文件身份、元数据、视图、索引与备份 |
| [技术架构](docs/architecture.md) | 单应用生命周期、并发、存储与文件安全 |

## 运行与测试

使用 Xcode 27.3，最低运行版本为 macOS 14，默认应用标识为 `cn.bixlab.Folio`，日常版使用 `cn.bixlab.Folio.Local`。

压缩包功能使用[随仓库保存的 7-Zip 源码](ThirdParty/7zip/)与 macOS 系统 ICU。首次构建由 Xcode 在派生目录编译并嵌入动态库，无需另装命令行工具。使用说明见[压缩包管理](docs/product-design.md#压缩包管理)。

### 网络连接

按 ⌘K 或选择「浏览 → 添加远程存储…」，选择 SMB、SFTP 或 FTP/FTPS，输入主机名或粘贴不含账号和密码的地址，点「保存」或「保存并连接」。开启侧边栏「位置」中的「网络卷」后，可在侧边栏点击已保存的连接，挂载成功后 Folio 打开远程目录。也可以从「浏览 → 网络连接…」或「设置 → 网络连接」管理连接。详见[网络连接与卸载](docs/product-design.md#网络连接与卸载)。

SMB 使用 macOS 自带的 NetFS。SFTP 需要 macFUSE 和 SSHFS，FTP 需要 macFUSE 和支持 cmount 的 rclone。按需用 Homebrew 安装，Folio 只检测组件。

```sh
brew install --cask macfuse
brew install gromgit/fuse/sshfs-mac
brew install gromgit/fuse/rclone-mac
```

macOS 26 及以上使用 [macFUSE 的 FSKit 后端](https://github.com/macfuse/macfuse/wiki/FUSE-Backends)。请按系统提示允许安装并启用文件系统扩展。使用 FSKit 只读挂载需要 macOS 26.4 及以上与 [macFUSE 5.5](https://github.com/macfuse/macfuse/releases/tag/macfuse-5.5.0) 或更高版本。旧系统需要已获准加载的 macFUSE 驱动。SMB 发现需要本地网络权限，读取挂载目录还可能需要网络卷权限。

### 准备命令行环境

所有命令从仓库根目录执行。本机构建和单元测试使用下方的 shell 函数，换到新的 zsh 或 bash 时重新定义。只运行 [Tart 后台 UI 测试](#tart-后台-ui-测试)时可直接调用脚本。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
folio_xcodebuild() {
  xcodebuild -project Folio.xcodeproj -scheme Folio \
    -destination 'platform=macOS' -configuration Debug \
    -derivedDataPath "$PWD/DerivedData" "$@"
}
```

若遇到 `xcodebuild requires Xcode`，检查 `DEVELOPER_DIR` 是否指向完整 Xcode 的 `Contents/Developer`。如果安装位置不同，调整上面的路径即可。该设置只影响当前 shell 及其子进程。用以下命令核对版本、工程和可用目标。

```sh
xcodebuild -version
xcodebuild -list -project Folio.xcodeproj
xcodebuild -project Folio.xcodeproj -scheme Folio -showdestinations
```

### 构建与启动

首次使用需在 Xcode 账户设置中创建 Apple Development 证书。用 `security find-identity -v -p codesigning` 核对可用身份。若有多个开发证书，设置 `FOLIO_SIGN_IDENTITY` 为对应证书的 SHA-1。若已有证书但没有有效身份，核对私钥及 [Apple WWDR 中间证书](https://www.apple.com/certificateauthority/)。证书和个人标识不入库。

在主仓库切换到 `master` 分支，从仓库根目录运行安装脚本。脚本使用当前 Git 历史的提交数作为构建号。

```sh
./scripts/install-local.sh
```

[安装脚本](scripts/install-local.sh) 使用本机架构构建 Release。[安装助手](scripts/install-local.swift)在签名验证通过后，将应用安装到 `~/Applications/Folio.app` 并核对启动状态。若仍有未完成的文件任务、终端会话或未保存内容，应先在应用中处理。日常使用时请将这份应用放到 Dock。

日常版的资料库位于 `~/Library/Application Support/FolioNative/`，Debug 版的资料库位于 `~/Library/Application Support/FolioNative-Debug/`。

#### 更新应用图标

编辑 [AppIcon.svg](docs/assets/AppIcon.svg) 的背景、内折、文件夹标签和下折页，保留 1024 × 1024 画布和四周的透明留白。然后在仓库根目录运行 `./scripts/export-app-icon.sh`，将 SVG 和更新后的 [AppIcon 图标集](Folio/Resources/Assets.xcassets/AppIcon.appiconset/) 一起提交。

脚本使用 `sips`、Swift 和 `iconutil`，先检查渲染结果，再导出 16、32、128、256、512 pt 的 1× 和 2× PNG。仅 16 × 16 像素的版本会收窄留白，避免系统额外添加灰色底板。日常构建由 Xcode 直接打包这些资源。

#### 按需调试

在[准备好命令行环境](#准备命令行环境)的终端中构建 Debug 版。

```sh
app="$PWD/DerivedData/Build/Products/Debug/Folio.app"
folio_xcodebuild build && test -x "$app/Contents/MacOS/Folio" && printf '%s\n' "$app"
```

需要手动启动时，在构建成功后运行 `open "$app"`。项目的 `DerivedData/` 已被忽略。Tart 的测试缓存和临时测试包独立存放。

### 按需选择测试

用 `-only-testing:测试目标/测试类/测试方法` 指定用例，标识中省略源码子目录。每个方法单独传一次参数。Swift Testing 使用完整方法签名，无参数时保留 `()`，用单引号包住整个参数。XCUITest 方法名省略括号，可查看 [UI 测试源码](FolioUITests/) 或在本机枚举标识。

```sh
# 浏览状态相关的单元测试
folio_xcodebuild test '-only-testing:FolioTests/BrowserStateTests/sortsFileNamesInNaturalOrder()'

# 只列出 UI 用例，不执行
folio_xcodebuild test -only-testing:FolioUITests -enumerate-tests \
  -test-enumeration-style flat -test-enumeration-output-path -
```

### Tart 后台 UI 测试

[Tart 脚本](scripts/tart/vm.sh)在本机编译，通过当前用户的 `tart-pool` 排队，将只读测试包交给共享客机 `dev-1` 或 `dev-2`，在独立的简体中文桌面运行 XCUITest。两台都忙时脚本会等待。终端直接显示结果，无需加 `&`。用 `./scripts/tart/vm.sh status` 查看实例状态，环境配置和故障排查见 [Tart 运行说明](scripts/tart/README.md)。

```sh
# 只验证反转名称排序
./scripts/tart/vm.sh test-host -only-testing:FolioUITests/FolioUITests/testReverseSortOrder

# 验证关闭检查器后文件区的宽度
./scripts/tart/vm.sh test-host -only-testing:FolioUITests/MainWindowShellUITests/testClosingInspectorReturnsWidthToTheFileArea

# 同一轮执行两个不同类中的用例
./scripts/tart/vm.sh test-host \
  -only-testing:FolioUITests/FolioUITests/testSameNameItemsHaveSeparateRowsInNaturalOrder \
  -only-testing:FolioUITests/BrowserDirectoryUITests/testEmptyDirectoryAndReadFailureShowDifferentStates
```

**省略筛选会运行全部 UI 测试。** 如需运行全部 Apple 测试，分两步运行本机单元测试和虚拟机 UI 测试。

```sh
folio_xcodebuild test -only-testing:FolioTests
./scripts/tart/vm.sh test-host -only-testing:FolioUITests
```

### 读取测试结果

**Tart UI 测试**的用例明细、统计和错误信息只显示在终端。脚本不保留测试报告、逐轮日志和截图附件，客机的临时结果包在核验后清理。

**本机单元测试**需要保留报告时，为每轮指定新路径。下面以浏览状态测试为例。

```sh
run_dir=$(mktemp -d "${TMPDIR:-/tmp}/folio.XXXXXXXX")
result="$run_dir/Folio.xcresult"
echo "$result"
folio_xcodebuild test '-only-testing:FolioTests/BrowserStateTests/sortsFileNamesInNaturalOrder()' -resultBundlePath "$result"

xcrun xcresulttool get test-results summary --path "$result"
xcrun xcresulttool get test-results tests --path "$result"
xcrun xcresulttool export attachments --path "$result" --output-path "$run_dir/attachments"
```

核对摘要中的 `result`、`totalTestCount` 和 `failedTests`。Swift Testing 的用例可能在 XCTest 输出 `Executed 0 tests` 后才运行。附件清单在 `attachments/manifest.json`，只有测试实际保留的截图才能导出。此处的附件导出命令仅适用于单独保留的本机结果包。

### 命令行调试

构建后用 LLDB 启动调试会话。

```sh
xcrun lldb "$PWD/DerivedData/Build/Products/Debug/Folio.app/Contents/MacOS/Folio"
```

在 LLDB 中执行 `breakpoint set --func-regex reverseSortOrder`，再用 `run` 启动应用。触发排序并停在断点后，用 `bt` 查看调用栈、`frame variable` 查看变量、`continue` 继续运行，最后用 `quit` 退出。

## 目录约定

Xcode 工程使用文件夹同步，放入下列目录的源码会随对应目标构建。Swift Package 依赖由 Xcode 按工程配置解析。

| 工程路径 | 用途 |
| --- | --- |
| [Folio/App/](Folio/App/) | 应用入口、生命周期、主窗口场景和命令注册 |
| [Folio/Features/](Folio/Features/) | 按功能组织 SwiftUI 视图、状态和业务操作 |
| [Folio/Platform/](Folio/Platform/) | 按职责组织 AppKit 组件、菜单、拖放、剪贴板和终端等系统集成 |
| `Folio/Resources/` | 资源目录与主题色 |
| [FolioTests/](FolioTests/) | 按功能组织单元测试 |
| [FolioUITests/](FolioUITests/) | 按功能组织 UI 测试，跨功能场景放在 [Acceptance/](FolioUITests/Acceptance/) |
| [FolioUITests/Support/](FolioUITests/Support/) | 共用的测试环境、窗口操作和设置导航 |
| [FolioUITests/Fixtures/](FolioUITests/Fixtures/) | UI 测试包中的音视频素材，预览单元测试也直接读取这些文件 |

[Browser](Folio/Features/Browser/) 保留 `BrowserState.swift` 和 `BrowserView.swift` 作为入口，列表、其他视图和排序分别放在 `List/`、`Views/` 和 `Sorting/`。[Operations](Folio/Features/Operations/) 按调度、传输、压缩、恢复等职责划分。[Settings](Folio/Features/Settings/) 按设置类别组织，[Preview](Folio/Features/Preview/) 按预览内容类型组织。
