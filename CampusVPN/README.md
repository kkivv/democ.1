# GDAG demo_c.1 校园网络

核心和桥接代码来自 Zircon 金年 Pro 3.6.2 的 vpncore、native/vpncore，原仓库许可证见 LICENSE（AGPL v3）。本地 iOS 移植调整了平台标识、User-Agent、C 接口名称和测试。网关和节点公钥指纹沿用 3.6.2 的 config/app.json。对外分发前需核对许可证和学校接入授权。

## 构建

保留 CampusVPN、Packages、iOS 三个同级目录。Mac 需安装 Xcode 和 Go 1.24 或更新版本。GoldenAge 的 Build Campus VPN 阶段通过 build.sh 按当前 SDK 和架构生成静态库。此阶段需要调用 Go 工具链，主应用目标的 Xcode 用户脚本沙箱已关闭。未加入系统网络扩展。iOS 17 及以上使用 WebKit 的代理配置。

离线核验可在项目根目录运行以下命令。

    go -C CampusVPN/vpncore test ./...
    go -C CampusVPN/native/vpncore test ./...
    swift test --package-path Packages/JinnianCore

Windows 不校验 Unix 权限位。纯 Go 包的 arm64 编译不包含 C 桥接、Apple SDK 链接和签名。

## 实机验收

1. 先用关闭模式访问学校网页，记录能直连和不能直连的服务。对照原生课表和官方请假记录。
2. 自动模式仅对学校域名的初次 GET 直连超时、DNS 或连接失败重试一次。证书错误、认证跳转、表单提交不触发重放。
3. 在个人页的校园网络中选择立即连接。确认出现代理就绪后，使用已授权的内网网页验证实际访问和网页身份。就绪仅代表已建本地代理和配置 WebKit。
4. 检验学校网关是否接受 iOS 环境，是否要求额外认证，以及指纹是否有效。若失败，记录失败阶段，勿上传票据、Cookie 或密码。
5. 测试蜂窝和 Wi-Fi 切换、连接中取消、退出登录和换号。始终开启模式登录后连接，网络切换后下次打开网页再连接。自动模式连接后保持到断开、切换网络或退出。
6. 校园代理限定于本应用 WebKit 的 jhc.cn 域，核心仅转发支持的 80 和 443 服务。未覆盖全机流量、UDP 或全部外部域名。
