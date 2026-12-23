# 第三方组件与素材声明

本文件随金年Pro源码和发布包一起提供。金年Pro原创部分按根目录 `LICENSE`
（GNU Affero General Public License v3.0）发布。下列组件、素材和许可证义务同时适用。

## 1. 原生运行时组件

默认 APK 通过 Go + JNI 静态链接本项目自己的 `vpncore/` 与 `native/vpncore/`；该组合当前没有
第三方 Go 运行时依赖。以下上游组件只属于源码内保留的 `--vpn-dev` 回退/诊断变体，不在默认 APK 中。

### zju-connect

- 上游：<https://github.com/Mythologyli/zju-connect>
- 为金年Pro 的 VPN 模块提供了设计思路和协议兼容参考。自主核心的配置校验参考了上游 `client/atrust/auth/anti_mitm.go`。
- 固定版本：`5d7f5b1`
- 上游源码压缩包：`zju-connect-5d7f5b1.tar.gz`
- SHA-256：`def8751e26f7626c6688c609e8fc63bef318b7ca083dcb08268c077d259efed9`
- 许可证：**AGPL-3.0**（上游 `LICENSE` 为 GNU Affero General Public License v3）
- 本项目修改：`patches/vpn/*.patch` 与 `native/vpn-core/`，构建时应用到上游源码。
- 源码状态：仅 `--vpn-dev` 回退/诊断构建使用。旧变体的补丁和适配文件保留在开发仓库。3.6.1 起，默认 APK 与对应源码包均排除旧后端。

### sing

- 上游：<https://github.com/SagerNet/sing>
- 版本：`v0.7.18`
- 许可证：GPL-3.0-or-later
- 许可证全文：`licenses/GPL-3.0.txt`

### sing-tun

- 上游：<https://github.com/Mythologyli/sing-tun>
- 版本：伪版本对应的提交 `c04d9db95dc7`
- 许可证：GPL-3.0-or-later
- 许可证全文：`licenses/GPL-3.0.txt`

### 其他 Go 模块

其余 Go 依赖以 BSD、MIT、Apache-2.0 等宽松许可证为主，完整坐标与校验和见
`tests/native/vpn-probe/go.sum` 和上游 `go.sum`。这些模块只用于旧诊断构建。

## 2. Android 依赖

- 锁定清单：`config/android-dependencies.json`（67 项，含 SHA-256）。
- 许可摘要与审计记录：`docs/DEPENDENCIES.md`、`docs/dependencies.cdx.json`。
- 绝大多数为 Apache-2.0；许可证全文见 `licenses/Apache-2.0.txt`。
- 支付宝 SDK 的分发范围见 `scripts/release/blockers.json` 的 `ALIPAY_SDK`。

主要 Android 依赖：

- AndroidX / Material Components（含 SwipeRefreshLayout 1.1.0）— Apache-2.0
- CameraX — Apache-2.0
- ZXing Core — Apache-2.0
- Kotlin Standard Library — Apache-2.0
- Alipay SDK — 闭源商业组件，按用户决定随 APK 原样提供；不公开 SDK 内部实现或细节，
  使用与再分发受支付宝 SDK 条款约束

## 3. 字体、图像与个人数据

- `app/src/main/res/font/title_font.otf`：用户提供的 ZhuoTe YueDongHei 2（ZT YueDongHei）
  标题字体的五个字形子集。原版权归 Beijing Droit Vision Technology Co., Ltd，按 SIL Open Font License 1.1 分发。
  [版权声明与许可证全文](app/src/main/assets/licenses/title-font-OFL.txt)随 APK 和源码一并提供。
- `app/src/main/res/drawable-nodpi/developer_profile.jpg`：开发者个人照片。
  用户 2026-11-03 明确允许公开。
- `core/src/main/java/com/zircon/goldenage/pro/domain/service/CampusPolice.java`：
  已删除值班医师、值班护士的个人手机号，只保留校园报警、短号、门诊和值班公开号码。

应用图标与界面矢量图标由本项目绘制，未使用需要单独署名的第三方图标集；如后续引入
Material Symbols 等素材，应在此补充来源与许可证。

## 4. 明确不随本项目分发的内容

- 官方「金色年华」APK（`cn.jhc.goldenAge_*.apk`、`金色年华_*.apk`）。
- 官方 APK 的反编译产物、资源、原生库和签名材料。
- 其他外部参考 APK（LSPosed、Scene、InstallerX Revived、HyperCeiler 等）。
- 真实账号、Cookie、Token、真实学校响应、个人日志、截图和签名私钥。

这些内容只用于本地研究，位于 `references/` 或项目目录之外；`release/` 打包脚本会
拒绝任何 `.apk`、`.aab`、`.idsig`、`.so`、`.dex`、`.jar`、密钥和日志进入源码包。

## 5. 对应源码

默认源码包包含：

- 应用 Java 源码、资源、清单与公开配置；
- 无 Gradle 的构建、测试和打包脚本；
- 自主 VPN 核心 `vpncore/`、Android JNI 绑定 `native/vpncore/` 及回归测试；
- 主线实际编译的 JNI 接口文件 `native/vpn/session_jni.c`；
- 第三方许可证全文与 SBOM。

支付宝 SDK 是闭源商业组件，只随 APK 原样提供，不包含实现源码；其使用与再分发受
支付宝 SDK 条款约束。
