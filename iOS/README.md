# 金年 Pro · iOS V0.1 Alpha

**交付物是 Xcode 源码工程。** Windows 已编译纯 Swift 业务包，iOS 界面仍需 Apple SDK 编译、签名与实测。不要把整个工程当成可安装的 IPA。

## 第一次运行

保留解压后的目录结构，尤其是与 iOS 目录同级的 Packages。用支持 Swift 6 的 Xcode 打开 [GoldenAge.xcodeproj](GoldenAge.xcodeproj)，选择 GoldenAge 和 iPhone 模拟器，按 ⌘R。应用最低目标为 iOS 17。要调试 iPhone 17 / iOS 27，选用支持手机当前小版本的 Xcode，参考 [Apple 兼容表](https://developer.apple.com/xcode/system-requirements)。真机签名需在 Signing & Capabilities 选择自己的 Team，必要时换成唯一的 Bundle ID。没有把开发者账号、证书或私钥放入工程。

**先点「离线体验」。** 从今天进入课表，切换一周，再点一天查看课程。成绩可以切学期。服务页可搜索、编辑首页入口。体验模式报名后查看「我的活动」，预约后查「我的预约」，请假后查「我发起」。退出再进入，模拟记录应清空。实际课表、支付、验证码和预约结果不能用演示数据验收。

## 一条命令验收

在 Mac 终端进入包含 iOS、Packages 和工具的目录，执行以下命令。

```bash
bash 工具/验证iOS.sh
```

脚本在新的临时目录复制工程，检查 plist，运行 Swift 测试，自动挑选已安装的 iPhone 模拟器，再用 xcodebuild 执行两个界面测试。可以把指定模拟器的 UDID 作为第一个参数。需要完整 Xcode 和相应的模拟器运行时。测试用 Debug 启动参数直接进入演示模式。脚本首次遇到错误就停止，请保留输出目录的 Core.log、iOS.log 和 GoldenAge.xcresult 供排查。

## 真实账号

仅在接入条件确认后使用本人的账号进行验证。首次登录需主动勾选同意。可能触发设备绑定和短信验证。保持登录时仅把账号标识与令牌存入本机钥匙串，密码不落盘。切换账号前先退出。学校端的设备、网络、验证码、审批和交易规则仍然生效。

请从只读数据开始，对比同一账号同一周的 Android 课表与成绩。未在学校环境证明到账、预约、请假、销假、挂失或解挂。不要为测试制造真实申请或扫码扣款。详细矩阵见 [Alpha 交接](../项目文档/05-Alpha.md)。

## 开发入口

- [GoldenAgeApp.swift](GoldenAge/GoldenAgeApp.swift) 控制登录、离线入口和四个标签。
- [Session.swift](GoldenAge/Session.swift) 协调钥匙串、会话恢复与退出。更换身份后用新的 generation 作废旧任务结果。
- [Directory.swift](GoldenAge/Directory.swift) 定义服务目录、图标、快捷入口和 Android 路径映射。
- [Study.swift](GoldenAge/Study.swift) 负责首页、课表和成绩，公共日期与解析规则见 [JinnianCore](../Packages/JinnianCore/Sources/JinnianCore)。
- [Components.swift](GoldenAge/Components.swift) 包含列表状态、分页与二次确认。真实请求不会回退为演示数据。
- [核心测试](../Packages/JinnianCore/Tests/JinnianCoreTests) 和 [iOS 测试](GoldenAgeUITests/GoldenAgeUITests.swift) 分开维护。

参考 Android 3.6.2 (295) 公开源码，移植与改写为 Swift / SwiftUI。原项目声明见 [NOTICE](NOTICE)、[LICENSE](LICENSE)、[第三方声明](THIRD_PARTY_NOTICES.md)。第三方声明来自 Android 参考包，不代表 iOS 已链接其 SDK。当前仅供本地工程验证，未核验公开分发、学校授权及商店合规性。