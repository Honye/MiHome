# 米家 for Mac

在 Mac 上查看和控制米家设备，提供主窗口（含 3D 户型、环境与照明概览）、菜单栏面板、控制中心控件和桌面小组件。需要 macOS 26 或更高版本，仅支持中国大陆区账号。

> 非官方项目，与小米公司无关。应用使用未公开的米家云接口，可能随时失效，也可能触发账号风控，请自行承担风险。请勿用于安防、烟雾或燃气报警。

登录凭据只保存在本机钥匙串中。除小米服务和公开的设备能力描述库（miot-spec.org）外，应用不连接其他服务。

## 安装

打开 DMG，把 `MiHomeMac` 拖进“应用程序”，启动后用米家 App 扫码登录。在控制中心点“编辑控制”，搜索“米家”即可添加控件。

## 开发

- `MiHomeMac.xcodeproj`：主应用 `App/`、控制中心扩展 `Controls/`、两者共用的 `Shared/`
- `Core/`：米家云接入、设备建模、通知规则、历史记录，以及命令行验证工具

```sh
cd Core && swift test                      # 单元测试
cd Core && swift run mihome-probe          # 查看验证工具的命令
scripts/package.sh                         # 签名、公证并生成 DMG，先看脚本开头的说明
```

需求见 `docs/requirements.md`，验证记录见 `docs/m0-findings.md`。

## 许可

Copyright (C) 2026 Honye

本项目以 [GNU 通用公共许可证第 3 版（GPL-3.0）](LICENSE) 开源，不提供任何担保。分发本项目或修改版时，须以相同许可证提供源代码。
