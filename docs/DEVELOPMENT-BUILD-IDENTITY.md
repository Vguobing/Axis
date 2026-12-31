# 开发候选身份：产品版本与源码修订分开

产品交付仍按 [版本台账](VERSION-LEDGER.md) 递增一次。当前候选 0128 可以有多个源码修订；这不是 128 次安装包发版，也不代表旧版已经安装更新。

独立准备源码（不构建、不安装、不签名、不发布）：

```sh
REV="$(git rev-parse --verify HEAD^{commit})"
python3 -B scripts/prepare-development-build.py --revision "$REV"
```

脚本仅接受完整小写 git commit SHA，以该精确 commit 的 git archive 创建私有全新临时源码目录，不使用正在编辑的工作区。若归档包含非普通文件、路径逃逸、重复路径，或两个平台源码 plist 版本模板、客户端/host 序号不一致，准备失败。脚本在归档的 Mac/iOS 源码 Info.plist 预置 local-development 渠道和完整源码修订；原项目文件不变，准备回执记录原归档摘要及两份 plist 准备前后摘要。不要把回执或源码 stamp 称为已验证签名。

后续经授权构建时使用同一次准备输出的源码目录，不混入外部 Dart 文件或其他 build 目录。完成后可显式检查生成包的元数据是否与准备回执一致：

```sh
python3 -B scripts/prepare-development-build.py --receipt "$PREPARED/source-receipt.json" \
  --check-bundle-plist "$ACTUAL_GENERATED_BUNDLE_PLIST"
```

已有 About 读取实际 Bundle.main。只有真正构建了有上述源码标记的包，才会显示类似 v0.0.0128 · 源码 488390cbd048；无来源字段时不伪称最新版。版本/渠道/源码字段匹配是元数据一致性，不证明真正以该源码编译，也不证明签名或发行资格。保持准备源与该包的实际编译记录、文件/依赖及签名验证、原生崩溃验收、备份/更新流程；正式发布必须另外满足渠道签名和授权门槛。准备临时目录不是安装包或更新产物。

回归：`node --test tests/development-build-identity.test.mjs`。测试用独立临时 Git 仓，不读用户配置与正式运行数据；覆盖未提交内容隔离、完整 commit SHA、固定版本、元数据不匹配及非法归档成员。
