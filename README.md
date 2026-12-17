# SRGamepadFix

[下载 Windows x64 预发布版](https://github.com/gszshdzz/SRGamepadFix/releases/tag/v0.1.1) · [所有版本](https://github.com/gszshdzz/SRGamepadFix/releases)

在《崩坏：星穹铁道》PC 版运行期间打开 PXN 承影 2.4G 手柄，Windows 能读到输入，游戏却没有反应。这个小工具在手柄上线后，向游戏的 `InControl` 窗口补发一次该手柄的 HID 接入通知。

适用范围为 Windows 11 x64、国服 `StarRail.exe` 和实测的承影 2.4G 接收器。其他型号、蓝牙、有线和多手柄场景未适配。

**第三方工具，未获米哈游明确授权。** 程序会主动向游戏窗口发送一条消息，无法保证账号零风险。使用前请阅读[用户协议](https://sr.mihoyo.com/terms/user)和[公平运营公告](https://sr.mihoyo.com/news/111246)。

## 安装

1. 在发布页的 Assets 中下载 `SRGamepadFix-v0.1.1-win-x64.zip`，解压全部文件。把接收器插在常用 USB 口，关闭手柄，等接收器进入待机，再打开手柄并保持连接。
2. 使用玩游戏的 Windows 账户，以管理员身份打开 64 位 PowerShell，进入解压目录。运行 `Check`，确认列出的手柄名称和端口。只有一个候选时自动选中，多个时输入编号。若显示 `Matching prior event: False`，请先重新开关手柄再检查。
3. 运行 `Install`。安装后关掉手柄，打开星铁并保持游戏在前台，再打开手柄尝试移动角色。

```powershell
powershell.exe -NoProfile -File .\Setup.ps1 Check
powershell.exe -NoProfile -File .\Setup.ps1 Install
```

安装会将 `SRGamepadFix.exe` 复制到 `%ProgramFiles%\SRGamepadFix`，注册一个名为 `SRGamepadFix` 的计划任务。仅在该用户登录时以最高可用权限运行，解决普通权限发送消息被拒绝的问题。程序未签名。安装脚本遇到同名任务或非空目录会停止。

可在 `Check`、`Install`、`Uninstall` 后追加 `-InstallDir "完整安装路径"`，三次使用同一个专用目录。任务以高权限启动，请选择可信目录。

## 安装时找不到手柄

> No compatible wireless transition found. Leave the receiver plugged in, turn the controller off, then on and retry.

这表示脚本没有找到能与在线手柄唯一配对的待机设备。请保持接收器插在同一个 USB 口，关闭手柄，等几秒后重新开机。**在手柄开着时**运行 `Check` 和 `Install`。如果仍然报错，请核对下方的兼容条件。仅凭 Windows 显示的手柄名称无法确定是否兼容。

## 自定义目标

`Profile.json` 中的 `Process` 是进程名（省略 `.exe`），`Window` 是接收通知的窗口类名。`CheckAtMs` 是从接收器退出待机起算的三个检测时点，默认 `[200, 500, 1000]` 毫秒，取值为 1 到 2000 的递增整数。`SendDelayMs` 是首次检测到手柄就绪后再等待的时间，默认 100 毫秒，取值为 1 到 1000 的整数。安装脚本通过手柄的物理端口和设备切换时间自动识别两组 USB 型号，连同配置写入计划任务，运行时只需 EXE。旧版 `ReadyAfterMs` 参数与新版不兼容，升级或修改配置后请重新安装。

仅适用于待机和工作时切换 USB 身份、实例后缀相同、具备单一路径 HID 游戏控制器接口的 XInput 手柄。选择列表使用 Windows 设备名，承影可能显示为 `Xbox 360 Controller for Windows`。目前只有承影在星铁中实测通过。

尝试发送后，Windows 通知会显示发送结果、检测到手柄和开始发送时距接收器退出待机的实际毫秒数。比如“检测到手柄 512 ms，尝试发送 616 ms”表示中间经过了 104 毫秒。游戏未在前台或设备不匹配时静默退出。勿扰模式或全屏游戏可能隐藏横幅。

## 停用与还原

在任务计划程序库中禁用 `SRGamepadFix` 即可暂停。彻底移除时，用同一账户在管理员 PowerShell 中运行下列命令，然后移除专用安装目录。更换 USB 口或升级时先卸载再安装。

```powershell
powershell.exe -NoProfile -File .\Setup.ps1 Uninstall
```

## 工作原理与限制

实测通用设备变化通知无效，稍后补发带真实 HID 路径的 `WM_DEVICECHANGE / DBT_DEVICEARRIVAL` 可以恢复输入。可能是游戏扫描早于 XInput 就绪，具体原因尚未证实。

- 任务精确匹配 `Microsoft-Windows-Kernel-PnP/Device Management` 日志中该接收器的 `1010` 事件，立即启动。如果任务启动较晚，已错过的时点合并为一次立即检测。拔出接收器也可能唤起程序。
- 仅当星铁在切换前已启动、检查时处于前台、存在唯一的 `InControl` 窗口时继续。核对 `1A34:F517` → `045E:028E` 的 USB 实例后缀、物理端口及两秒内的切换时间。
- 仅在一个 XInput 手柄在线时，沿该 USB 设备的子节点获取当前唯一的 HID 游戏控制器接口。尚未就绪时按下一个时点再查。首次就绪后停止检测，等待指定时间，复核连接和游戏窗口，再补发一次。三个时点均未就绪则静默退出。程序无法判断游戏是否已识别手柄，因此正常重连也可能收到一次通知。
- 只在接入后三秒内处理。发送后保留通知图标约两秒，计划任务忽略重叠触发。极短时间内再次开关手柄可能被跳过。程序不常驻，不记录输入，不重启设备，不修改游戏文件。

在任务计划程序中查看“上次运行结果”。`0` 表示发送完成，实际恢复以游戏为准。`1` 表示游戏或窗口不符合条件，`2` 表示设备、参数或时序不匹配，`3` 表示手柄接口未就绪或数量不符，`4` 表示发送失败或超时，`5` 表示访问被拒绝。

## 从源码构建

在项目根目录使用 Windows 自带的 .NET Framework 4.x 编译器。无需第三方包。

```powershell
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /codepage:65001 /target:winexe /platform:x64 /optimize+ /warnaserror+ SRGamepadFix.cs
powershell.exe -NoProfile -File .\SmokeTest.ps1
```

测试时保持手柄在线。脚本验证真实 USB 切换、物理端口和 HID 路径，并向独立测试窗口发送一次通知。测试不需要启动游戏。发布包包含 EXE、`Setup.ps1`、`Profile.json`、本说明和 [MIT 许可证](LICENSE)。
