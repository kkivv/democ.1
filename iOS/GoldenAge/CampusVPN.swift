import CampusBridge
import JinnianCore
import Network
import SwiftUI
import UIKit
import WebKit

private enum VPNBackend {
  struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  static func read(_ handle: Int64, failure: Bool) -> String {
    var buffer = [CChar](repeating: 0, count: 512)
    let size = failure ? VpnFailureStage(handle, &buffer, 512) : VpnProxyInfo(handle, &buffer, 512)
    return size > 0 ? String(cString: buffer) : ""
  }

  static func start(_ handle: Int64, profile: Data, ticket: String) throws -> CampusProxy {
    var json = [CChar](String(decoding: profile, as: UTF8.self).utf8CString)
    let length = Int32(json.count - 1)
    guard VpnSetProfile(handle, &json, length) == 0 else { throw Failure(message: "校园网络配置无效") }
    var bytes = Array(ticket.utf8CString)
    let count = Int32(bytes.count - 1)
    let state = VpnConnect(handle, &bytes, count)
    if state == 7 { throw Failure(message: "学校要求额外验证，请使用官方校园网络服务。") }
    guard state == 8, let proxy = CampusProxy(read(handle, failure: false)) else {
      let stage = read(handle, failure: true)
      throw Failure(message: stage.isEmpty ? "校园网络未连接" : "校园网络连接失败（\(stage)）")
    }
    return proxy
  }
}

@MainActor final class CampusVPN: ObservableObject {
  @Published private(set) var mode = CampusVPNMode(rawValue: UserDefaults.standard.string(forKey: "campusVPNMode") ?? "") ?? .automatic
  @Published private(set) var status = "未连接"
  @Published private(set) var connected = false
  @Published private(set) var busy = false
  private var handle: Int64 = 0
  private var pending: Task<Bool, Never>?
  private weak var store: WKWebsiteDataStore?
  private var operation = UUID()
  private let monitor = NWPathMonitor()
  private var previousPath: NWPath?

  init() {
    monitor.pathUpdateHandler = { [weak self] path in
      Task { @MainActor [weak self] in
        guard let self else { return }
        defer { previousPath = path }
        if let previousPath, previousPath != path, connected || pending != nil {
          disconnect()
          status = "网络已变化，访问时重连"
        }
      }
    }
    monitor.start(queue: DispatchQueue(label: "GDAG.campus.path"))
  }

  deinit { monitor.cancel() }

  func select(_ choice: CampusVPNMode, session: Session) {
    disconnect()
    mode = choice
    UserDefaults.standard.set(choice.rawValue, forKey: "campusVPNMode")
    if choice == .always { launch(session) }
  }

  func launch(_ session: Session) {
    guard mode == .always else { return }
    Task { _ = await connect(session) }
  }

  func disconnect() {
    operation = UUID()
    pending?.cancel()
    pending = nil
    busy = false
    store?.proxyConfigurations = []
    store = nil
    connected = false
    status = "未连接"
    let old = handle
    handle = 0
    if old != 0 {
      Task.detached {
        _ = VpnCancel(old)
        _ = VpnRelease(old)
      }
    }
  }

  func connect(_ session: Session) async -> Bool {
    guard mode != .off, session.isSignedIn, !session.isDemo else { return false }
    if connected { return true }
    if let pending { return await pending.value }
    busy = true
    let id = operation
    let work = Task { @MainActor in
      status = "正在获取校园网络票据…"
      do {
        let ticket = try await session.campusVPNTicket()
        guard id == operation else { return false }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
        let profile = try JSONSerialization.data(withJSONObject: [
          "platformVersion": UIDevice.current.systemVersion, "appName": "GDAG", "appVersion": version,
          "language": "zh-CN",
          "pinnedSpki": "66b3c1273307d9b8b8c26fafb33b0442b72424a3f8477c3f3fad183e2e667c1d",
          "nodeSpki": "a1fc19f2ad345aad86734ec5a03e0b5eb22d82c5af77e264c7e6930ae671d5bf",
          "process": ["Name": ProcessInfo.processInfo.processName, "Path": Bundle.main.executablePath ?? "",
                      "Platform": "iOS", "Version": version, "TrustStatus": "UNVERIFIED"]
        ] as [String: Any])
        status = "正在连接校园网络…"
        let native = VpnCreate()
        guard native != 0 else { throw VPNBackend.Failure(message: "无法创建校园网络会话") }
        handle = native
        let endpoint = try await Task.detached {
          try VPNBackend.start(native, profile: profile, ticket: ticket)
        }.value
        guard id == operation, let port = NWEndpoint.Port(rawValue: endpoint.port) else { return false }
        var config = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        config.applyCredential(username: "local", password: endpoint.password)
        config.matchDomains = ["jhc.cn"]
        store = session.webStore
        session.webStore.proxyConfigurations = [config]
        connected = true
        status = "校园代理已就绪"
        return true
      } catch {
        guard operation == id else { return false }
        disconnect()
        status = error.localizedDescription
        return false
      }
    }
    pending = work
    let result = await work.value
    if id == operation { pending = nil; busy = false }
    return result
  }
}

struct CampusVPNSettings: View {
  @ObservedObject var vpn: CampusVPN
  @EnvironmentObject private var session: Session
  var body: some View {
    Form {
      Section {
        Picker("校园 VPN", selection: Binding(get: { vpn.mode }, set: { vpn.select($0, session: session) })) {
          ForEach(CampusVPNMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        LabeledContent("当前状态", value: vpn.status)
      } footer: {
        Text("仅用于 GDAG 内的学校网页。自动模式在直连超时或无法连接时尝试一次校园代理。")
      }
      if vpn.mode != .off {
        Button(vpn.busy ? "取消连接" : (vpn.connected ? "断开连接" : "立即连接")) {
          if vpn.connected || vpn.busy { vpn.disconnect() }
          else { Task { _ = await vpn.connect(session) } }
        }
      }
    }.navigationTitle("校园网络")
  }
}
