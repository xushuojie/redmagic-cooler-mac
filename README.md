# 红魔散热器 8 Pro · macOS 控制台

为红魔散热器 8 Pro 提供蓝牙直连和菜单栏冷端温度的独立 macOS 应用。[维护者 xushuojie](https://github.com/xushuojie)

## 界面截图

**Mac CPU 温控**

面板使用示例读数展示供电限档：CPU 温度为 82.4 °C 时，曲线目标为 7 档，设备受供电限制运行在 5 档。

![Mac CPU 温控已选中，面板同时显示冷端温度、Mac CPU 温度、目标档位和实际档位](docs/screenshots/control-panel.png)

**自定义温度曲线**

![CPU 温度曲线编辑器，默认基础档位为 1 档，达到 50、65、78、88 °C 时分别使用 3、5、7、9 档](docs/screenshots/cpu-curve.png)

**菜单栏温度**

![Mac 菜单栏直接显示冷端温度，点击可打开控制面板](docs/screenshots/menu-bar.png)

## 使用

从 [GitHub Releases](https://github.com/xushuojie/redmagic-cooler-mac/releases) 下载 macOS ZIP。解压后打开「红魔散热器控制」，也可按下文在本机从源码构建。发布包使用临时签名，未经过 Apple 公证。

首次搜索时，按 macOS 提示允许蓝牙访问。给散热器通电，断开手机「头玩」中的设备连接，然后在 Mac 应用中点「搜索散热器」和「连接 8 Pro」。

连接只读取当前设置和设备遥测。应用可以开启或关闭散热，切换手动、自动温控和破坏神模式，调节九档制冷和 RGB 灯效。手动档位会跟随设备报告的供电上限。冷端温度、转速和功率来自散热器。

Mac 菜单栏在温度计图标旁显示冷端温度。关闭控制面板后，应用会继续接收温度更新。点菜单栏温度，再点「打开控制面板」即可重新打开面板。暂未收到读数时显示 `— °C`。本版本首次成功连接后会记录设备，下次打开应用时自动连接同一台散热器。

应用面向 `RM Magcooler 8pro`，需要 macOS 14 或更高版本。构建包含 Apple 芯片与 Intel 两种架构。

## Mac CPU 温控

在「散热控制」中选择「Mac CPU 温控」，开启散热后，应用每 2 秒读取 Mac 的 CPU 温区，使用最近 3 次最高温区读数的中位数调整散热器。菜单栏仍显示散热器冷端温度。CPU 温控面板单独显示 Mac 温度、目标档位、实际档位和设备供电上限。

「编辑 CPU 温度曲线」可离线使用。设置基础档位，添加或删除温度下限，给每个区间选择 1–9 档。默认低于 50 °C 使用 1 档，达到 50、65、78、88 °C 时分别使用 3、5、7、9 档。保存后立即应用到当前温控会话。升温跨过阈值即可切换，降温需低于当前区间下限 3 °C 并持续 20 秒。相同档位不会重复写入。

首次无法测温或持续失温 10 秒时，应用请求散热器接管自动温控，连续取得 3 个有效样本后恢复 CPU 温控。关闭散热、系统睡眠或蓝牙断开时暂停调档。重新选择其他模式会取消 CPU 控制。正常退出时，若设备仍连接且散热已开启，应用会尝试交回设备自动温控。重新启动应用后，需再次选择 CPU 温控。

测温使用只读 AppleSMC，内置 Intel 与 Apple M1–M5 系列的 CPU 温区映射，实际可读温区取决于机型。未知机型或缺少有效读数时使用设备自动温控。

## 构建

安装 Xcode Command Line Tools，在本目录运行：

```sh
bash build.sh
```

构建使用 SwiftUI 和 CoreBluetooth。输出为本地临时签名的 `.app`。

## 协议依据

广播识别、九档映射及温控灯效来自工作区的「头玩」APK `V3.4.0.202610301050_975`，主要实现位于 `Jacket8ProManagerV2`、`Jacket8ProActivityV3` 和 8 Pro 灯效设置页面。连接与遥测也对照了已公开的同款设备通信记录。 [ColdFront 8 Pro 协议](https://github.com/wxmyyds/ColdFront/blob/main/docs/protocol-8pro.md) · [8 Pro macOS 蓝牙记录](https://github.com/Maheidem/redmagic-cooler-ble/blob/main/docs/protocol.md)
