# 独立签名 QA：本机文件预览

本轮仅源码、实际私有临时合成 HMAC fixture、SDK 验证、隔离 unsigned 包。正式产品 gate 保持关闭。2027-01-02 起，QA exact ID 为每个新的私有准备 stage 唯一生成的 `com.axis.qa.localProjectPreview.<UUID v4>`，精确写入 Swift 编译身份与 Xcode 配置；不得重用历史固定 ID `com.axis.qa.localProjectPreview.20270101.v1`、旧清单、旧 QA 容器或正式 product 容器。普通源码仍无信任公钥及有效QA身份，正式权限保持关闭。专用 Dart 入口仅从有效签名清单取合成 host scope，不加载普通用户工作区、凭据文件、Host launcher、原生 preferences 或 provider channels；不会接任意端口/真实 Host。测试 token 仅临时私有 fixture 文件，清单公开数据不含 token。每次在同一已签应用内的 QA Dart 实际 HMAC challenge/state 证明精确 runtime/instance/journal/port/project/session（不是 native 独立网络验签、也不是生产权限）；native 自己核验签名、固定合成root/文件和 PowerBox， 仍须本人选择固定合成目录；不把 DTO 当文件授权。

## 准备 unsigned

执行 `scripts/prepare-local-project-preview-qa-unsigned.sh <exact 40-hex source commit>`。脚本只在新的 /private/tmp 私有 staging 目录复制源码，生成独立离线 Ed25519 keypair（私钥 0600 不入 app/source/Git），把公钥编入隔离副本，签入 source revision 和 exact QA identity 配置，专用 Dart entrypoint、QA-only Swift compile gate，QA entitlements 仅 sandbox + user-selected read-only + network client。Xcode 明确 CODE_SIGNING_ALLOWED/REQUIRED=NO，ARCHS=arm64 ONLY_ACTIVE_ARCH=YES 且实际 lipo 验证主 executable 仅 arm64（独立本机 QA，不宣称公开兼容性），不签名，不启动 App、不启动 host。arm64 链接器可能自带 ad-hoc Mach-O 标记，不等于已取得 Apple 签名；一旦实际产品有 Apple Authority/Team 即拒绝。固定 revision 的 archive 包含并执行同版 source preparer，旧提交缺少组件即拒绝。输出 QA_STAGE、QA_BUNDLE_ID 和 QA_UNSIGNED_APP；stage 内 `qa-bundle-id` 是新身份的精确回执。签名前须核对 bundle metadata、源 SHA、公钥和该身份，签后再次核验；不是前缀匹配。

## 后续需要单独批准的实际签封与验收（本轮不执行）

1. 核对 unsigned 包、签入 source revision 和 exact QA identity、QA entitlements。按批准的 Apple Development Team/hardened runtime 完成全组件签名及 outer App 最终严格嵌套签封；获取最终实际 CDHash。不能将自身 CDHash 编进自身代码或 Info 后重签。
2. 启动唯一独立 synthetic host：`node scripts/local-project-preview-qa-host.mjs`；它仅在新私有 /private/tmp root 建 project/README.md 固定合成内容，loopback GET identity/state，拒绝其他路由、无真实数据库。打印新 fixture root；私有 `fixture-token` 不打印，公开 `public-scope.json` 含 scope/root identity/唯一文件 identity 和 SHA。保持该 fixture 进程存活。
3. 使用 `node scripts/local-project-preview-qa-payload.mjs <fixture public-scope.json> <approved Team> <actual cdhash> <source revision> <expiry epoch seconds> <exact QA_BUNDLE_ID>` 生成 canonical LF payload（期限 ≤1h）；仅接受新建 fixture 的 canonical `/private/tmp/axis-local-preview-qa-UUID/public-scope.json`，校验目录 owner/0700、文件 owner/0600/独占 regular/no-follow/≤4096 字节及前后元数据；由 staging 独立 publisher 私钥离线 Ed25519 签此确切内容，追加64 raw signature bytes。仅在完成 Apple final signing 后操作，绝不重写 bundle/Info。真实私钥、证书、合成 token 不入Git。
4. 使用实际签好的 QA App 自己的公开配置模式 `--provision-local-preview-qa-manifest <payload+signature lowercase hex>`。自身核对 publisher签名、actual Team/ID/CDHash、source revision、strict nested bundle、允许 entitlements；只向其 exact UID 真实home 下 OS-own QA container Data 内原子独占保存公开 config。已有文件拒绝，不从 shell 写/删已有容器。配置模式退出不启动 Flutter UI。
5. 另明确批准后启动这个独立 QA App，输入**本次 synthetic token**（不是用户真实令牌），真实 host HMAC 完整核对；本人仅选合成 project 文件夹。native gate 复核 root 0700、文件清单只有 README.md，固定 fixture 身份/大小/mtime/ctime/实际UTF8字节和SHA/固定完整文本（读取前后两次完整成员校验，拒额外隐藏文件），不读或展示其他文件。实际 AppKit 视觉/键盘和关闭撤销验收；证据仅脱敏状态，不输出真实内容或令牌。停 fixture 并由其 own cleanup 清理合成临时目录，不删除保护容器。
6. 任一签名、配置、scope、文本合同异常停止而非扩大权限。若预览返回 `failed`，独立界面不会声称权限已经撤销，阻止下一次预览并提示关闭独立验证程序；只有收到撤销确认的 `closed` / `cancelled` / `changed` 才能重新核实合成主机。QA 通过不意味着正式产品已开放；正式开发版需独立发布者政策/实际用户许可和兼容审查。

## 合成验证

`scripts/native-local-project-preview-qa-manifest-test.sh` 验证新 Ed25519 domain canonical parser/wrong key/tamper/expiry/purpose/ID/合成路径文件合同；`flutter test --no-pub test/local_project_preview_qa_status_test.dart test/local_project_preview_qa_test.dart test/local_project_preview_test.dart` 验证真实临时 loopback HMAC host 和 ordinary widget/通道回归。两者不等于 Apple 实签或真实 PowerBox。
