# Axis 发布与版本规则

## 版本命名
- 2026-12-30 用户要求把既往提交次数纳入版本号。冻结公开 main 的第128个提交为历史基数（b21efdd），当前开发候选号 v0.0.0128；此后每次经验证的新产品交付只加1，下一号 v0.0.0129，不按每次 Git commit 再加，不重复或移动已发布标签。具体口径见 [版本台账](VERSION-LEDGER.md)。
- 此序号不是严格 SemVer。Flutter 当前候选使用 0.0.128+128、Node package 使用 0.0.128；之后分别为 0.0.129+129、0.0.129。将来版本体系重大调整另记 ADR。
- M1、M2.3a 等是内部功能验收里程碑，不是发布序号。当前 v0.0.0001 仅为开发预览；实测安装旧构建的内部版本为 0.1.0+1，当前源码重新编号，不声称旧安装包自动更新。

## 公开发布边界
历史本地开发提交可能含机器专用路径；首次公开只使用经过筛选的源码快照，保留原始本地历史独立分支及老里程碑，不推送它们。只发布公开 main 与明确选定的单个标签；不 `git push --all`、不 `git push --tags` 或 mirror。保留本机原始需求、独立参考项目、运行库、令牌、签名材料、构建包、测试截图及个人配置在 Git 外；不自动上传。公开 GitHub 不代表已经授予开源许可证；未确定许可证前不声明 MIT 等。

## 每次发布
1. 检查工作区、变更范围、第三方来源与许可证及隐私；检查所有拟公开可达提交，而不只查最新 diff。避免敏感文件进入历史。
2. 按 ROADMAP 验收，执行 scripts/verify.sh；实际设备/真实引擎独立验证，明确未测试与已知问题。
3. 记录 CURRENT、工作日志、必要的 ADR、变更摘要，检查内部版本与公开标签映射一致。
4. 本地提交，明确本次公开范围和远端目标；2026-12-29 19:55 CST 用户明确授权经审核测试的 Axis 公开 main 源码和交接文档按需直接推送；标签、正式发版、部署另行授权。不自动部署，不上传运行库或没有正确签名的安装包。
5. 核验远端可见性、分支/标签指向及实际提交；记录已发布链接。紧急修复使用新标签；已公布的错误版本不强推改写。

## v0.0.0001 预览说明
本地项目/会话工作台、无害审批协议、单实例主机、身份验证、Mac 程序坞启动和恢复入口。真实 AI 未接入，模拟回执明确标示；手机只完成模拟器业务联调，Mac 旧原生联调收尾失败；物理手机远程连接、选择性安全凭据保存、稳定打包、跨平台发布均待实现。

## 软件内版本与更新检查（源码候选）

- 设置 → 帮助 → 关于天枢通过 `axis/build-info` 读取当前安装包的 `Bundle.main` 版本、构建号；`0.0.1+1` 显示产品版本 `v0.0.0001`、构建 1。本地开发版与同名公开源码标签不是同一个安装包的证明。可选渠道/源码修订只读取实际封装的 `AxisBuildChannel` / `AxisSourceRevision`，不存在就不猜；旧本机安装包仍原样，不能声称当前 Git HEAD 已安装。
- 用户主动点击「检查更新」才调用原生 `checkUpdate`。当前没有受信发布者公钥和已签名更新渠道，因此只显示「未配置可信更新渠道」，不联网、不说已是最新版、不下载、不安装。未来可信检查需要额外授权部署和发布。
- `apps/axis_client/native/AxisBuildInfo.swift` 的离线更新清单验证器以 CryptoKit Ed25519 验证签名原始字节；严格规范 JSON、固定平台/架构/渠道/发布者、合法版本与单调序列/构建号、时间窗、白名单 HTTPS 目标及安装包长度/SHA256 字段。测试私钥仅临时生成，不随产品发布。它不是更新下载器，也没有生产密钥或渠道配置。未来实际发布必须独立验证下载的真实长度/SHA256、Mac 签名身份/公证、系统最低版本、回滚/数据迁移、iOS Apple 分发权限；不从 Git 主分支或仅源码标签自动安装。正式版本号只在实际稳定交付后增加。
- 合成验证：`bash scripts/native-build-info-test.sh`（只编译临时 Swift CLI）、`cd apps/axis_client && flutter --no-version-check test --no-pub test/build_info_test.dart`。实际 Mac/iPhone 安装与原生无障碍测试仍属独立门槛。

更新清单候选补充：签名字段包含 `minOS`、`notesZh`、`notesEn`，每语言 4000 UTF-8 字节 / 1500 Unicode 标量以内的纯文本，拒控制字符和隐形方向控制。同一序号必须对应同一构建号 `0.0.N+N`，N≤999999999；`current` 仅当签名清单与实际安装包封装的源码修订也完全相同时成立，否则 `unknown`。不满足最低系统版本时 `unsupported`；已验证较新版本仅显示 `newer` 与说明，不提供自动下载安装。实际生产仍无可信发布者配置，默认为 `unconfigured`。`python3 scripts/verify-version-consistency.py` 仅检查源码版本一致性；可选 `--bundle-plist` 检查明确选择的生成包；`--release` 还核对公开标签对应源码修订和封装渠道，但不代表签名、发布或安装许可。测试 `node --test tests/version-consistency.test.mjs`。

Mac 生成包的嵌入式 AxisHost helper 不再使用独立硬编码版本。包装前读取明确 staged parent Info.plist（包括 XML/binary）、校验 0.0.N / N 与 host package.json；不一致立即拒绝，未创建 helper。可选 source/channel 仅从原有严格校验成功的封包读取，绝不从当前 Git HEAD 猜测。参见 scripts/host-helper-version.py；这仍不是正式开发者签名或安装许可。

## 正式更新安装路线（未部署，待发行门）

- macOS 独立分发选择成熟更新器 Sparkle 2，而非自行编写覆盖安装器。参考 [官方文档](https://sparkle-project.org/documentation/)、[发布](https://sparkle-project.org/documentation/publishing/)、[配置](https://sparkle-project.org/documentation/customization/) 与 [沙盒](https://sparkle-project.org/documentation/sandboxing/)。已核查 [Sparkle 2.11.0 正式版本](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0)，将它或经复核更新的稳定修补版列为候选，集成前复查安全公告、签名、许可证、依赖版本和平台兼容。当前未安装依赖。
- 产品展示用已验签版本清单，真正安装用签名 appcast/归档与 Apple 签名、公证；单一固定发行记录绑定版本/构建/源码/渠道/bundle ID/平台/架构/minOS/实际 SHA256 和长度，任一不一致停止。采用支持 signed-feed、bundle ID 授权、解包前验签的版本，禁自动下载安装、外部脚本/HTML、pkg 安装及签名失败过期降级。无可信渠道不联网，不从 public main 或源码 tag 自动升级。
- Mac 沙盒保留，使用 Sparkle Installer Launcher XPC，现已有 network.client 不增无谓 downloader XPC；正式签名单独签嵌套 app/helper/XPC，再验证公证及装订。参照 [Apple macOS notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。当前 helper 仍含开发机的 Node/runtime 绝对路径；可移植 Node、私有 Application Support、安装前核对经认证的后台进程/待确认操作、有一致 SQLite 备份、迁移/恢复/凭据状态与实际独立升级测试均属正式发行硬门。不得自动反迁移。
- iPhone 用 [Apple TestFlight](https://developer.apple.com/testflight/) 测试后走 [App Store Connect](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-workflow/)；不自签替换 IPA。发布主体、Apple 已有团队/签名角色、正式 bundle identity/平台最低版本、可信更新域/费用/隐私、密钥管理分别由所有者在实际发行前集中确认；不要求分享账号密码、验证码或签名私钥。发布、部署、付费与真实密钥操作保持独立授权。

## 2026-12-31 便携 host 源码门（正式发行仍关闭）

保留现有本机调试安装脚本及绝对路径模式，未来独立 portable-release 包只允许固定内嵌 Node、固定 host entry、经验证的版本/架构/最低 OS/Team/完整应用及 helper ID/源 revision、SHA256/长度和依赖闭包；不从 PATH 查找或退回外置 Node。`scripts/AxisPortableHostConfig.swift` 目前只实现纯 canonical ASCII 18 字段 ≤4096 字节的精确元数据匹配；production factory 恒拒，test macro 才允许 syntheticFixture，不读取任何文件、不验证实际签名或启动。真实签名清单验证、嵌入 Node 24 固定 patch 的来源及 NOTICE、Mach-O 依赖闭包、原生私有 Application Support root/文件及锁身份仍未完成。

未来真实迁移需独立授权：原主机已核验停止、旧/新独占锁、同卷私有 staging、SQLite 一致备份和完整性/原日志 identity/审批期望/凭据及设备信任验证、fsync 原子切换，防原 host 再启动及双份 journal；不同卷、未知文件、符号/硬链接、身份不匹配或失败时关闭，不自动回滚数据或重派请求。Mac app 仅在数据 schema/identity 兼容时回退；如有不确定数据保留快照待恢复。GUI sandbox 保留，必要时仅一次既有 PowerBox 选择，严禁广泛提权。正式 launch policy 与迁移不得凭纯 manifest shape 验收代替。

## 2026-12-31 正式便携 Node 运行环境：系统版本与固定来源

- 本机 Homebrew Node v26.13.1 arm64 的可执行 loader 有93项 Homebrew直接依赖（共99项含系统和@rpath），minOS13.5，ad-hoc无 Team。不是可移植运行环境，禁止从开发机 PATH/Cellar复制或将 dylib 路径打包当便携发行。旧本机调试安装路径不改。
- 官方 Node 24.x [BUILDING](https://github.com/nodejs/node/blob/v24.x/BUILDING.md#platform-list) 的 macOS arm64 官方包支持13.5以上。纯 portable-release 清单保守修正为最低 **13.5**（拒12.0/13.4），不把 GUI 源码 macOS12.0 的独立编译门当作完整主机门。正式包必须明确整包最低要求；若以后保留旧 GUI floor，主机功能低于13.5显示未支持、无启动/无凭据解析/无建库及替代Node。生产 factory 继续拒绝。
- 固定候选 Node 24.24.0 LTS 安全修订：[官方发布说明](https://nodejs.org/en/blog/release/v24.24.0)、[archive](https://nodejs.org/dist/v24.24.0/node-v24.24.0-darwin-arm64.tar.gz)、官方列包 SHA-256 `a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14`，仅文本核查，还没有独立验签下载或运行证据。须基于独立固定可信发布者全指纹及隔离 keyring 核验官方 `SHASUMS256.txt.asc` 签名，再与原包 SHA 比对；参照 [官方验证流程](https://github.com/nodejs/node/blob/v24.x/README.md#verifying-binaries)，拒未知签名者/不匹配、不可仅信任同站裸哈希。随后独立检查实际 Mach-O minOS/arm64/系统动态库闭包、完整 [Node LICENSE](https://github.com/nodejs/node/blob/v24.24.0/LICENSE) 与包内 notices、生产 host 精确21项静态闭包（测试 fixture dynamic import 明确排除）。签名前原件及签后实际二进制各有独立 SHA/长度来源记录。
- 下一实装门为同一个已签名 native resolver 同时控制 launcher、GUI managedTokenURL、启动/停止，先验确切 parent/helper Team/ID/源/签名封包、OS/arch/清单和实际文件，再允许独占私有 Application Support runtime。ABI/签名不合格或未配置只报告不可用，禁止退回 PATH 或默默建立新日志库。开发机绝对路径脚本仍仅限旧调试版，portable-release 不是它的别名。

### 19:37：官方原件来源实证（非安装、非签名分发）

专责通过独立临时 keyring 和官方 release-keys，仅固定发布者主指纹 `5BE8A3F6C8A5C01D106C0AD820B1A390B168D356`。实际官方 `SHASUMS256.txt.asc` 单一 VALIDSIG 对应该主指纹、2026-12-09，gpgv exit0。签名正文唯一目标和原始53,188,409 B档案 SHA-256 均为上一段的 a729e07...；根独立重算、重验原件签名通过（受限只读 sandbox 内 codesign 曾提示 invalid，独立正常权限只读验签 exit0）。严格扫描5889成员，拒绝危险/重复路径，只解出固定两个普通文件，3链接不解。

| 原件 | 实际大小 | SHA-256 |
|---|---:|---|
| 官方 Node Darwin arm64 | 122846176 B | `83f766c7d54f39f0f8f99bf6ae4364c1db505399c2fb270155d3d975d2789c37` |
| 官方完整 LICENSE | 157609 B | `0d3371e921ea91519c5fb046f169eb2fb3ac3a9cee53d06a7e87604425dc491b` |

实际 Mach-O thin arm64, LC_BUILD_VERSION minOS13.5 SDK15.0，仅 CoreFoundation/Security/libc++/libSystem 四个系统依赖，无 LC_RPATH 或 Homebrew，Apple Developer ID `node` / Team `HX7739G8FX` 严格 requirement 验签 exit0。完整 LICENSE 包含依赖通知，无单独 NOTICE 文件（仍需对实际最终分发完整合规审查）。原始官方代码签名附有 JIT、unsigned executable memory、disable-executable-page-protection、disable-library-validation、allow-dyld-environment-variables 及 get-task-allow 等较宽权限；不能复制到 Axis 最终签名包。选择最小可用权限、真实运行/签名加固/公证/签后哈希重新记录是独立发布门。取得和检验过程未安装或执行 Node、未修改用户凭据/项目实际数据。原件只读保留在 Git 外，后续执行 QA 仅用独立验签副本和全新受控测试目录。

19:38 独立临时签名副本真实 Node v24.24.0 ARM64、SQLite3.54.1（当前 macOS27.2.1），空HOME/TMP、合成DB回滚/持久性、固定9b6f756独立真实host lifecycle及静态打包闭包2/2 PASS exit0；清理进程0、合成HOME/TMP为空。未安装、未改变原件/签名、未访问用户数据；不可将此作为最低OS实机、最终权限或正式包验证。

### 19:44 开发输入暂存工具（不生成发行包）

`python3 scripts/prepare-portable-host-stage.py --archive <官方已核验原档绝对路径> --signed-shasums <官方SHASUMS256.txt.asc绝对路径> --keyring <已固定发行者公共导出key绝对路径> --commit <完整40hex提交>`。当前要求 arm64 macOS、本地开发工具 `/usr/bin/git`、`/opt/homebrew/bin/gpg`/`gpgv`、`/usr/bin/codesign` 及支持 `hashlib.file_digest` 的 Python；只在开发阶段依赖这些工具，不进入运行包。拒不匹配，不下载/启动/签名、无 caller output路径；新生成目录只读内容，不提交二进制或私有绝对路径。

固定9b6f756真实源与官方原档，两次独立实际暂存闭包摘要一致，根核21个模块精确Git blob/逐文件SHA与长度、25文件0400，官方LICENSE完整，明确 `development_stage_not_production`；`productionAllowed=false`，最终签名后Node SHA、发行Team、生产manifest保持null。五项离线测试通过，含独立repo-less归档/同长度export-subst。下一关必须受信签名封包、精确权限、实际运行与用户数据迁移；不能将本工具输出当作正式包。

## 20:25 实际只读发行预检

`python3 -B scripts/audit-release-artifact.py --app <规范绝对.app路径> --platform macos|ios --version 0.0.N --revision <完整源SHA> --channel preview|stable [--team <已经所有者明确确认的Apple Team ID>]`。仅审计现成包，结构化JSON拒绝码，不执行/安装/签名、不解归档或查询钥匙串；未知 Team 拒绝。不接受任何自证替代实际签名公证/信任、完整SBOM及真实安装验收，当前永远 `ready:false`。根MIT精确文本要求，第三方和模型权利不由根MIT替代。实际df120 Mac/iOS、旧0128按期待0129预检分别13/11/27阻断码，均拒绝发布。10项fixture通过；正式发布前仍需完成真正可移植签名包等全部硬门。

20:31 共享 `AxisPortableHostResolver.swift` 已严控编译固定发布者/Team、真实OS及父子签名、detached `AxisPortableHost.manifest.sig` Ed25519、最终签后Node哈希/完整21模块closure、固定private runtime位置。生产trust=nil第一步拒绝（未取得可信配置），17项拒绝与合成签名测试通过，尚未接GUI/helper、启动或迁移。实际发行预检与真实签名、runtime、安装升级仍独立gate。

20:40 共享原生运行目录守卫仅安全元数据分类，28项私有fixture；生产先resolver trust拒绝，无实际runtime access/自动迁移。`boundMetadataOnly`不是授权，后续同一host-manager HMAC/唯一SQLite锁下精确身份与schema复验才可启动，prepared中断须明确处理，不自动重试。

20:47 在同现有唯一SQLite锁内真实只读admission，官方24.24.0签名副本独立实际8/8 PASS，验证两版明确schema/immutable URI/身份与真实锁，不自动迁移，不开有WAL/SHM/journal的未知库。production native attestation remains closed，现有server/manager/包未接，新fixture未纳入生产闭包，须真实owner consent及受信接线与复验才可启动。
