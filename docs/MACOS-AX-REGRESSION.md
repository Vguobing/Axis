# macOS 原生无障碍崩溃：隔离复现、控制组与发布门（2026-12-30）

## 结论和当前边界

- 实装候选 `02e7f98` 的真实崩溃报告：三次相同 `EXC_CRASH / SIGABRT`，`NSInvalidArgumentException`，普通 macOS AX 对象不识别 `startEditing`，调用来自 FlutterMacOS `AccessibilityBridgeMac::MacOSEventsFromAXEvent` → `CommitUpdates`。报告由负责人在实际事故中确认；本专项没有打开、读取或测试用户实际应用。
- 实装恢复到此前已工作的 `07bf90a`，用户确认能够打开。**尚未精确复现用户的 `startEditing` selector，不称事故已修复。** 原生 AX 的另一个 reparent 缺陷在隔离合成测试中被真实复现。
- SDK 使用 Mac 当时已有 Flutter **3.50.1**，Release 真正构建并运行 macOS 可执行文件，不仅是 Flutter widget test。生成的 QA Runner 为独立 bundle `org.axis.synthetictest.axisAxProbe`，不使用项目的生产 Runner、凭据、真实 host/API、项目数据、团队账号或个人设置，不改全局无障碍配置。通过合成方法通道、拒绝全部意外 HTTP 请求的客户端、假外观/布局 store 达成；所有日志仅固定合成阶段和计数。
- 原生 `updateSemantics:` 计数器仅存在于**独立 QA Runner**：调用原 IMP，原调用成功返回且该引擎启用 semantics 才加一，不读取任何节点，不吞异常，不改变其原有行为；Dart 框架、该引擎和 platform semantics 标志在目标阶段记录。非前台 LSUIElement 情况下，原生 `accessibilityChildren` 直接挂载状态一直未证明（`root=false`）；计数证明原 update 路径在启用条件下实际返回，不能声称真实 VoiceOver/屏幕阅读器已验收。

## 对照矩阵（实际进程结果）

| 组合 / 合成场景 | 真实进程结果 | 原生 AX 证据 / 限制 |
|---|---|---|
| 原 `02e7f98` 冷启动 | exit 0 | 框架与平台 semantics 为 true；初版无计数，未证实际更新 |
| 原 `02e7f98` 高级连接选项 → 编辑合成地址 → 执行真实连接代码（假 health、假授权取消） | SIGSEGV，pid 55600 | thread 0，KERN_INVALID_ADDRESS 0x48，符号化为 `AccessibilityBridge::CreateRemoveReparentedNodesUpdate():229` → `CommitUpdates` → `updateSemantics:`，非用户报告的 selector |
| 原 `02e7f98` 工作台编辑和状态切换 | exit 0 | 初版无计数且末尾 platform semantics=false，**不算实际原生通过** |
| 基线完整 `07bf90a` 相同高级连接（计数器） | exit 0，7.08s，pid 58752 | 15 次原生更新成功返回，目标阶段 native/platform 标志均 true |
| 基线 `07bf90a` 冷启动（计数器） | exit 6，5.02s | 测试自主拒绝无证据；0 次，**非产品崩溃** |
| 基线 `07bf90a` 工作台程序化焦点、合成编辑（计数器） | SIGSEGV，2.21s，pid 58762 | 同一 reparent 0x48、thread 0，符号化 accessibility_bridge.cc:229；说明此类引擎缺陷非新图标专属 |
| A/B：`07bf90a:main.dart` ＋ `02e7f98:workbench.dart`，其余基线 | exit 0，7.44s 连接，pid 59720 | 15 次成功原生更新 |
| 同一 A/B 互动工作台（编辑、发送合成回执、待审批、失联/恢复、搜索） | exit 0，6.94s，pid 59739 | 18 次成功原生更新 |
| 同一 A/B 被动工作台（12 轮实际状态切换，不强制焦点） | exit 0，31.63s，pid 59753 | 17 次成功原生更新，目标阶段 flags=true |

A/B 合计 **46.01 秒 / 50 次**，不相当于连续 60 秒，更非真实用户应用验收。一次通过也不证明没有竞态。两次合成 SIGSEGV 均有本 fixture 自己的 macOS crash report 和 FlutterMacOS dSYM 符号；没有复现用户的 SIGABRT/startEditing。中间两轮只跑到初始检测、因 root=false 或 counter=0 主动 exit 6，未发生目标交互，不列作产品控制组失败；最终允许初始0、只在结束要求计数大于0。

A/B 源文件身份（SHA-256，与 Git blobs 实际比对）：

- `07bf90a:apps/axis_client/lib/main.dart`: `3f5f83950d02140e4650e812bfd55153dc2287bda842839237451f3bf174217b`
- `02e7f98:apps/axis_client/lib/workbench.dart`: `54d9251fa3b9ee4935b7f731a0a0d3aa75e1711bf452e3919be3978ab20a62cd`

## 原因证据与发布决策

Flutter 3.50.1 本机 engine 原始源码显示：

- `shell/platform/darwin/macos/framework/Source/AccessibilityBridgeMac.mm:163–173` 的 VALUE_CHANGED 对 raw `kTextField` 分支调用 `startEditing`；Release 的 `FML_DCHECK` 不保证对象确实是 FlutterTextField。DOCUMENT_SELECTION_CHANGED 则有实际运行时类型检查。
- `FlutterPlatformNodeDelegateMac.mm:29–57` 对 read-only/disabled text field 创建普通 AX platform node；GetData() 将概念角色转换为 static text，但 raw AX 事件的类型假设仍可能不一致。
- `shell/platform/common/accessibility_bridge.cc:213–248` 的 reparent 更新路径229处解引用 `child->parent()`；Release 的 assert 不是运行时空指针保护。实际隔离 SIGSEGV 栈证实这个位置，但不能据此解释用户另一个 selector。
- 02e7f98 启动正常 nativeRemember=true 且默认高级选项收起，未配对、未连接时并无显式 Dart TextField。整个生产 lib 没有直接使用 SelectableText/SelectionArea（原样保留此前解除 SelectableText 崩溃路径）。高级连接改版新增 readOnly/disabled 与多个动态布局；新图标的 MergeSemantics 则仅工作台出现。不能凭视觉改版或一个 crash stack 就断言某个具体控件是用户 selector 的唯一触发条件。
- 官方相关问题 [Flutter #196761](https://github.com/flutter/flutter/issues/196761) 与 [PR #198980](https://github.com/flutter/flutter/pull/198980)，负责人在 2026-12-30 核实为相关 read-only/disabled field VALUE_CHANGED 问题及仍在 review 的运行时类型检查修复。不可把未发布 PR 当作已修复版本，也不能直接改系统/全局 Flutter SDK 或关闭无障碍兜底。

安全主线方向：保持已实装可用的 `07bf90a` UI，保留其他已验证后端改进；将新版入口/图标作为可独立重新引入的候选，不因一个 A/B 通过就实际升级。恢复原 UI 相关测试和普通使用说明时保留历史提交及审计证据，不 revert 无关原生/后端提交。未来在真实原生 AX 条件下重复验证冷启动、窗口 resize、授权提交前失败/取消、原授权恢复、工作台文本输入/等待/陈旧及配置切换；至少 60 秒连续流程验收和实际屏幕阅读器测试、明确未知失败保留行为；真实用户数据和实际客户端仍需单独明确许可。禁止为了通过而全局关闭 AX、吞原生异常、修改真实用户凭据或启动生产主机。

## 仅隔离测试的可复现步骤

附带 `apps/axis_client/test_support/native_qa/` 下四份 **.txt** 源文件，是观察过的 QA-only Dart/Swift 入口模板，不随生产构建，也不加入 production import。首次复现使用 initial Dart/Swift；计数对照使用 counted Dart/Swift；两个模式的 synthetic Dart 入口都调用真实固定版本的产品 Dart UI。后续复验必须仍选择固定 Git commit、备份原候选，不直接修改工作区或系统 SDK。

1. 创建权限0700的临时目录、从指定 commit 用 `git archive` 取 `apps/axis_client/{lib,assets,pubspec.yaml,pubspec.lock}`。创建**不同 bundle ID** 的 macOS Flutter 新壳：

   ```sh
   # 在项目根目录执行，仅新建独立 QA 目录；不要在生产 Runner 上改。
   QA="$(mktemp -d /tmp/axis-ax-qa.XXXXXX)"
   chmod 700 "$QA"
   git archive 07bf90a apps/axis_client/lib apps/axis_client/assets \
     apps/axis_client/pubspec.yaml apps/axis_client/pubspec.lock | tar xf - -C "$QA"
   flutter create --no-pub --platforms=macos --project-name axis_ax_probe \
     --org org.axis.synthetictest "$QA/probe"
   cp -R "$QA/apps/axis_client/lib/." "$QA/probe/lib/"
   cp -R "$QA/apps/axis_client/assets" "$QA/probe/"
   cp "$QA/apps/axis_client/pubspec.yaml" "$QA/apps/axis_client/pubspec.lock" "$QA/probe/"
   cp apps/axis_client/test_support/native_qa/ax_probe_counted.dart.txt "$QA/probe/lib/ax_probe.dart"
   cp apps/axis_client/test_support/native_qa/MainFlutterWindow.counted.swift.txt "$QA/probe/macos/Runner/MainFlutterWindow.swift"
   # 在新壳 Info.plist 中加 LSUIElement=true（只该QA应用，隐藏Dock，不抢前台）：
   /usr/libexec/PlistBuddy -c 'Add :LSUIElement bool true' "$QA/probe/macos/Runner/Info.plist"
   # A/B 才做如下单文件替换；完整初版对照则从02e7f98 archive取source并用initial两文件。
   # git show 02e7f98:apps/axis_client/lib/workbench.dart > "$QA/probe/lib/workbench.dart"
   cd "$QA/probe"
   flutter pub get --offline
   flutter build macos --release --no-pub --target lib/ax_probe.dart
   ```

2. 验证**独立 QA app** 的 bundle identifier/title、LSUIElement、签名深度与 sandbox entitlement，不得使用实际 Axis.app。生成的 Release.entitlements 应只含 app-sandbox 权限，无网络或用户文件权利；检查实际签名，不能只相信源配置。若增量构建嵌套 App.framework 签名失效，只对自有临时 QA 框架/外层包做 ad-hoc重签（保持 sandbox），验证通过才运行：

   ```sh
   APP="$QA/probe/build/macos/Build/Products/Release/axis_ax_probe.app"
   /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist"
   codesign --verify --deep --strict "$APP"
   codesign -d --entitlements :- "$APP"
   # 仅签名验证失败且确认是本临时包时：
   # codesign --force --sign - "$APP/Contents/Frameworks/App.framework"
   # codesign --force --sign - --entitlements "$QA/probe/macos/Runner/Release.entitlements" "$APP"
   # codesign --verify --deep --strict "$APP"
   ```

3. **不要默认启动。** 获得专门的独立合成原生测试授权后，才从临时目录直接启动裸 executable，以子进程PID为唯一控制对象。initial支持 cold/connection/workspace；counted另支持 workspace-passive。每个独立测试过程限时 <60s，不改变其他进程、前台或系统 AX 状态。示例仅输出固定合成阶段，超时则结束自己刚启动的 PID：

   ```python
   import os, subprocess, pathlib
   root = pathlib.Path(QA_DIRECTORY)  # 上述私有临时目录
   exe = root / "probe/build/macos/Build/Products/Release/axis_ax_probe.app/Contents/MacOS/axis_ax_probe"
   mode = "connection"  # "workspace", "workspace-passive", "cold"
   child = subprocess.Popen([str(exe)], cwd=root,
       env={**os.environ, "AXIS_AX_MODE": mode},
       stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
       stderr=subprocess.STDOUT, start_new_session=True)
   try:
       raw = child.communicate(timeout=45)[0]
   except subprocess.TimeoutExpired:
       child.terminate()
       try:
           raw = child.communicate(timeout=3)[0]
       except subprocess.TimeoutExpired:
           child.kill()
           raw = child.communicate()[0]
   print("own_pid", child.pid, "exit", child.returncode)
   for line in raw.decode("utf-8", "replace").splitlines():
       if "SYNTHETIC_AX " in line:
           print(line[line.index("SYNTHETIC_AX "):])
   ```

4. 若真发生崩溃，仅检查此独立 `axis_ax_probe` 对应刚才PID的诊断报告；从同一 Release FlutterMacOS dSYM 用 atos 符号化，不阅读其他应用的日志、截图或数据，不故意触发已知会干扰用户的崩溃正对照。结束后删该私有 QA build（本次已清理约660MB）；留无私密配置的模板及已核实汇总供其他工程师复验。每轮检查实际 native flag + callback增长；若0、exit6或未达阶段，报告为未证明，不做通过判断。

## 18:43 版本中心单独原生对照（不代表原事故修复）

在同一 Mac / Flutter 3.50.1 中，固定 07bf90a 和 950d4e8 两份独立 Release 合成应用使用不同 QA bundle identity、LSUIElement、真实签名 strict/deep、实际仅 app-sandbox=true。真 AxisPreferences（旧/新相应 Git blob）、独立 fake axis/build-info channel，固定 synthetic 中英值，非实际 Bundle 调用或网络；不导入真实账户/设备/主机。独立 test-only observer 计数原 updateSemantics IMP 成功返回，不吞异常；无系统 AX 调整。

| 固定源码 | 连续交互 | 进程 | 原 native 成功返回 |
|---|---:|---|---:|
| 07bf90a | 72.124 s | exit0，总 75.91 s | 102，12轮各+8~9 |
| 950d4e8 | 72.126 s | exit0，总 74.88 s | 192，12轮各+16 |

每轮 native enabled / observer / platform true，root=false；非前台独立壳未证明真实屏幕阅读器 root。新版每轮点击/检查中+7、结果+2、返回+5、关闭+2；真控件和中英版本文字、按钮在检查中禁用、五种**模拟已验签结果**及中英说明都验证。两进程无崩溃。没复现真实用户 startEditing，不能据此宣称整个桌面或 Flutter 上游 bug 已修复。实际所装 07bf90a 未覆盖。

复现：用前述独立归档及 Flutter create 步骤分别创建 baseline/candidate（project-name axis_version_baseline_qa / axis_version_candidate_qa，不同 QA bundle，不使用正式 Runner）。复制各固定 Git archive 的 lib/assets/pubspec；将 test_support/native_qa/ax_version_probe.dart.txt、MainFlutterWindow.version.swift.txt 分别复制到临时 probe/lib/ax_version_probe.dart 和 probe/macos/Runner/MainFlutterWindow.swift。临时 Info.plist 加 LSUIElement=true，Release entitlement 只允许 sandbox；构建前固定各 blob，使用 flutter build macos --release --no-pub --target lib/ax_version_probe.dart。核验实际签名和实际 entitlement（若生成包注入 debug entitlement，只对自建候选重新 ad-hoc 签并复核）。**仅专门获批后**才可复制 run_version_qa.py.txt 到该私有根目录的 run-version-qa.py，并分别以该根及 baseline/candidate 参数运行；仅启动准确临时 executable、95s上限、停止自己的PID。不把模板接进生产构建，不再运行旧崩溃路径。

## 23:27 底部设置齿轮最小切片

基于固定6eb0f51，仅 _bottomUtilities 从有常驻文字的 TextButton.icon 改已有 compactIcon，保持 key/action/实际 Cmd+,、中英 tooltip 和桌面32px；普通手机布局不变，不动编辑、动态TextField、焦点或跨pane reparent。workbench SHA256 80678e84615cef4d3da886cfd3b10f98fa19bbd3c97106a8dde11da0b7d9cbdd。51/51关联组件、8/8合成视觉；根完整固定源码+设置测试修复398/398。

独立QA Release真实strict/deep签名、actual entitlement仅sandbox、LSUIElement=true、不同bundle org.axis.synthetictest.axisBottomGearQa、无真实主机和网络。12轮连续72.188秒，进程exit0总74.83秒、opens=closes=12，每轮实际 IconButton onPressed/真实设置→快捷键→常规→完成 原native成功返回+2/+1/+1/+3，累计84，所有flags=true；root=false，不声称真实VoiceOver或旧事故恢复，未进行物理鼠标/键盘或生产窗口截图；组件另证悬停/Tab/Enter，widget默认图标字体无实际glyph证据。实际安装未修改。

复现使用同前文独立临时Flutter壳，固定6eb0f51并叠加实际workbench blob；将 ax_gear_probe.dart.txt 和 MainFlutterWindow.gear.swift.txt 复制至独立probe入口及Runner，使用LSUIElement和仅app-sandbox，Release后核对实际签名/entitlement。仅单独获批后复制 run_gear_qa.py.txt 并启动自己的QA子进程。禁止自动在生产Runner或现有用户客户端复现。

### 2026-12-31 14:29 固定 8e998d0 再现原生崩溃，发布仍拒绝

独立 Agent 在临时隔离 Release QA、app sandbox、ad-hoc strict/deep、原 Flutter 3.50.1 framework ae9b586f34a8443573f82ef57c3bf914a908cbf7 / engine 4d35714800b9266b6693a58e1225ecd7e9e45ed7 下运行合成 composer 聚焦与发送，fake send 延迟 1800ms 暴露真实锁帧，第 4 次 native update 后应用 SIGSEGV(-11)。外部 AX client 已有系统 trust（没有请求授权），只见该 QA app 1 窗口/8 个原生节点，未读到 Flutter 产品 marker/composer，root=false。此为实际候选故障，不是原始 startEditing SIGABRT 同因已证；未取得精确崩溃堆栈，不能将另一原生故障归为同一原因。隔离 FlutterMacOS SHA256 41359bec75ae74be45f4974d5db9d64bbabf3e69eb92b3021ac5ad0418b5a285。

风险路径 `workbench.dart` 发送过程中 TextField readOnly 状态变换与后续 composer.clear，须普通 UI 状态审查、widget 回归及真实可访问 Flutter tree 复验；当前观察发生在锁帧，不能靠仅改清空顺序就宣称修复。没有改生产 app、全局 AX 设置或 SDK。继续保留稳定安装。Flutter #196761 / PR #198980 尚未通过本项目实际对应修复资格验证，后续用明确修复版本的隔离包验证，不禁用 accessibility 绕行。
