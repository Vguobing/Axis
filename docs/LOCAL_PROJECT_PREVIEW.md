# 本机文件预览（只读）：独立源码纵切

## 当前状态

这是下一版本的实现与合成测试，不是已开放的普通产品能力。默认 `AxisLocalProjectPreviewEnabled=false`，且源码中独立已批准发布者 Team 与确切签名 CDHash 均为 nil。单改签入 Info flag/Team 仍永久拒绝；ad-hoc 开发版也无法满足门。签名 entitlement 未知项、get-task-allow=true、read-write 或宽权限拒绝。普通通道只接受精确 `com.axis.local.axisClient`，不得使用该正式 bundle/container 进行独立 QA。另行审查签名、独立 QA identity/fixture Host+project+目录、真实 PowerBox、实际 AppKit UI 以及正式产品启用，才允许开放；本轮未启动/签名/安装。

## UX 与权限

普通 Mac 当前真实 project/session UUID、host-admin、受管本机 runtime/instance/journal 证明和新鲜快照都成立，同时独立已批准 Team/CDHash 与签入 Info 明确开启及 Team 匹配；实际动态代码需求和同一主 bundle 静态 strict/all-architecture 封签（包含 Info 资源）、Apple 证书/固定产品标识、签名 entitlement allowlist 与实际 App Sandbox + user-selected read-only entitlement 均成立，才显示工作区底栏「本机文件预览（只读，仅本次，不绑定项目）」图标。不是永久项目注册，也不把项目 ID 或显示名称视为文件授权。

用户主动点击，Dart 重新验证当前项目，原生 NSOpenPanel 仅允许本人选择目录；选择后再核实同 scope 才展示原生 sheet。路径/成员/文本全部留在原生端；Dart 只看 opaque handle 和固定状态，原生每次实际列出或读取前后通过仅 handle 的回调请求重新核实当前 scope。取消、关闭、父窗口关闭/最小化、应用失去活动、当前代签名或窗口失效或 scope 变化立即撤销；旧代回调不会关闭新会话，最长 5 分钟，不保存 bookmark。没有用户文件写改、Git/MCP、引擎、网络、云、手机或自动递归。

原生 lease 只读 root FD，使用 Darwin `O_NOFOLLOW_ANY`，不退回 realpath 或弱化打开；拒绝广泛根目录/用户 home、非本地 mount、非本 UID 或组/其他可写 root；重新打开核对 dev/inode/birthtime。首次观察根身份不符永久撤销，即使原路径恢复也不重用。只列第一层，最多 100 项/扫描 512 个，超限明确不完整；点开头文件及 Darwin UF_HIDDEN 隐藏成员、含 C0/C1/Unicode format 控制的名称、符号链接、特殊文件、异设备忽略；目录仅显示类型不展开。仅本人明确点查看支持文本时，原生根据列出时的 exact row 证据执行 `openat` / `fstatat`，禁止多硬链接、异设备、不符身份、组/其他可写、非 regular、超过 64 KiB、无效 UTF-8、C0（除制表符及换行）、C1 或 Unicode format 控制字符。读取前后重新核对文件/根身份（含 st_flags）；身份发生变化即撤销并关闭，不自动重试。随后复验项目 scope 才展示已核实的只读快照，不声称显示瞬间仍与磁盘一致；不做 Rich Text 或链接解析。

## 与现有能力的边界

现有 `directory_project_admin.mjs`/registry 是未接可信 native broker 的目录元数据注册协议，不是文件访问权，本轮不改变、不公开、不复用其权限。既有 native conversation export 与 token/model picker 也不能作为目录浏览权限。合成 Git/MCP fixture 不接入。

## 核验及待验

- `bash scripts/native-local-project-preview-test.sh`：仅私有临时合成目录实际 FD 列出/读取，路径/命令解析、文件/根替换及复原仍撤销、UF_HIDDEN 及翻转、符号及硬链接、FIFO、C1/方向/format、二进制/限额、当前/旧代撤销策略、独立发布锚及签名 entitlement 拒绝。
- `flutter test --no-pub test/local_project_preview_test.dart`：真实普通 AxisApp widget 与合成 Host/平台信道，验证无 proof/legacy/native-off 不出现入口、scope 变化拒绝、仅 handle 回调，及深浅色/窄窗键盘可达。不是实际 signed PowerBox。
- Swift 使用安装 SDK 与 FlutterMacOS 模块、arm64 macOS12 deployment target 的类型检查；旧系统实际 `O_NOFOLLOW_ANY` 不可用时失败关闭，不降级。
- 后续需要专用隔离签名 QA 构建（与 product identity 互斥）、同一已审核 host/fixture project/目录的原生真实手工选择、视觉/AX、退出授权及恶意输入反例；不得以合成通过标作已发布。任何正式启用均单独审核。
