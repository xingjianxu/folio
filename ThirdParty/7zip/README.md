# 7-Zip

[上游版本 26.06](https://github.com/ip7z/7zip/releases/tag/26.06) 的原始 [7z2606-src.tar.xz](7z2606-src.tar.xz) 保持不变。SHA-256 校验值在 [build.sh](build.sh) 中。上游许可及 LGPL 2.1 全文随[应用资源](../../Folio/Resources/7zip-LICENSE.txt)分发，包括 RAR 解码器附加限制和 BSD 声明。

Xcode 的 Build 7-Zip 阶段在 Derived Sources 解包，向 ZIP 读取器加入 [ZipPath.inc](ZipPath.inc) 定义的私有属性，然后按目标架构构建 Format7zF。该属性只向 [Bridge.cpp](Bridge.cpp) 返回缺少 UTF-8 标记和有效 Unicode 路径字段的原始名称。变更上游版本时，须一起核对属性编号、格式编号和回调接口。

[Bridge.h](Bridge.h) 是 Swift 调用的 C 接口。动态库通过描述符和回调读写，文件名检测、目标路径、临时文件和发布由 Folio 管理。带压缩的 TAR 使用已解除路径关联的临时文件，需留出展开后 TAR 所占的磁盘空间。

按 [README 的构建命令](../../README.md#运行与测试)可重建应用及其中的 `Contents/Frameworks/libFolioArchive.dylib`。如需修改或替换库，可在本目录修改源码和构建脚本，更新对应校验值后重建，使用自己的开发签名安装。
