# Mac：手机连接服务、授权记录与新增设备（独立源代码候选，暂不安装）

本轮仅 `AxisRemoteDevicesDialog` 的真实任务流程和视觉整理，不改主工作台、主机、native transport/API、加密、身份/权限协议或现有授权数据。与 iPhone 的 `REMOTE-PHONE-JOURNEY.md` 单独验收、独立文件。**Mac 新对话框没有原生实机验收；真实用户版本仍为已恢复安全的桌面基线，不能将 widget 测试或合成美观截图当作 macOS AX 修复。**

## 信息层级与动作

1. 顶部先说明**手机连接服务**实际状态：关闭、开启、正在切换、待核实。仅原有显式刷新读取主机/设备/已关闭时可用接口；选择手机所在的可信局域网及端口后，原有明确确认才能开启；停止同样需要既有确认。开启服务不代表手机在线，关闭面板不停止服务。Mac 可接网线、手机可接 Wi-Fi 形成同一可信局域网；当前面板不支持跨互联网连接。
2. 下方默认「已有授权」页签，无记录时显示空态和显式「新增设备」，不自动切换、开启监听或生成邀请。已有配对先在手机恢复原授权；记录数不等于物理手机数/在线数。同名或相同型号不构成身份，完整显示真实名称、状态、授权与到期时间、尾号和碰撞位置；不合并、不自动删除任何记录。撤销保留原精确ID确认和当前授权范围/新状态检查，仅撤销本人所选记录。
3. 用户主动打开「新增设备」后，只有连接服务处于已核实 active、scope 当前且原 gate 允许才出现生成邀请按钮；此页签导航本身没有新请求。邀请一次性、5分钟有效、再次生成旧码失效；二维码默认隐藏，主动显示/复制必须按原协议再次核实。切回授权记录立即隐藏并使迟到渲染代际失效，原有效未过期邀请可在回到新增设备页后主动显示/复制，不会自动揭示或生成新邀请码。
4. 操作繁忙或确认中、QR核验等待时两个页签禁用；原请求未知先明确提示刷新，不重复操作。错误反馈可滚动到当前实际操作提示，无额外网络读。scope 变化、失联、离开前台及过期仍应用原隐藏和失效规则。手机已授权记录独立于连接服务开关。

## 原生 AX 风险复审（不宣称修复）

- 端口控制使用单一 `Wrap` 父结构，按实际宽度改变字段和动作几何，不跨 Row/Column 重建编辑节点；验证320↔1100保持同一 Element/TextEditingController/FocusNode及手工输入。两个页签保持同一 OutlinedButton类型与固定 key/selected语义，未引入 MergeSemantics 或 SelectableText。
- 端口原有 `enabled` gate 保留，未增加 readOnly 切换或在禁用/只读状态改变 controller 值的流程；端口仍仅本人编辑。状态变化（开启/关闭）、关闭窗口、页签内容不同导致既有/新增子树变化依然可能触发 FlutterMacOS 原生桥竞态；上述设计降低新变动，不保证避免 engine 崩溃。
- 真实 macOS 事故的 `startEditing` 和另一路 reparent SIGSEGV 见 `MACOS-AX-REGRESSION.md`；保持独立源候选，实际 AX smoke、窗口变化、键盘/屏幕阅读器、QR安全状态和已授权设备真实验收另行批准后再做，不关闭全局无障碍、不修改SDK、不直接安装本候选。

## 合成证据与独立验收文件

- `apps/axis_client/lib/remote_devices_dialog.dart`
- `apps/axis_client/test/remote_devices_dialog_test.dart`
- `apps/axis_client/test/remote_device_journey_visual_test.dart`

常规无图回归：

```sh
cd apps/axis_client
flutter test --no-pub test/remote_devices_dialog_test.dart test/remote_device_journey_visual_test.dart
```

本轮实际合成视觉+功能专项 **22/22 PASS**（含4个可选图像测试）。生成10张320px英语浅色、640对话框中文深色、同名完整授权名单、宽/窄QR、服务关闭/未知和手工新增路径截图。已目视查看。二维码图片来自此前明确已过期的**合成**QR固定fixture，倒计时仅采用测试时钟，非可用真实配对码。可选导图通过独立临时目录设置 `AXIS_QA_DEVICE_JOURNEY_DIR`、`AXIS_QA_DEVICE_RECORDS_DIR`、`AXIS_QA_PAIRING_QR_DIR`（最后一个仅使用已过期合成 `expired-fixture.png`）。不截图/复制或接触用户真实授权秘密。

在恢复的安全桌面源基线之上，手机与桌面源候选的相关 transport/session/history/outbox、工作台与设置合并回归 **182/182 PASS**，含上述常规测试，不能与专项简单相加。合成测试并不等同于原生实机验收。
