import JinnianCore
import Security
import SwiftUI
import WebKit

struct StoredLogin: Codable {
  let student: String
  let token: String
}

struct SavedCredentials: Codable {
  let student: String
  let password: String
}

enum Vault {
  enum Slot: String {
    case session = "campus-session"
    case credentials = "campus-credentials"
  }
  private static func key(_ slot: Slot) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Bundle.main.bundleIdentifier ?? "GoldenAge",
      kSecAttrAccount as String: slot.rawValue,
    ]
  }
  static func load<T: Decodable>(_ type: T.Type, from slot: Slot) throws -> T? {
    var query = key(slot)
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data,
      let str = try? JSONDecoder().decode(type, from: data)
    else { throw CampusError.storage }
    return str
  }
  static func remove(_ slot: Slot) throws {
    let result = SecItemDelete(key(slot) as CFDictionary)
    guard result == errSecSuccess || result == errSecItemNotFound else { throw CampusError.storage }
  }
  static func save<T: Encodable>(_ login: T, to slot: Slot) throws {
    let attributes: [String: Any] = [
      kSecValueData as String: try JSONEncoder().encode(login),
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let query = key(slot)
    let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      let item = query.merging(attributes) { _, new in new }
      guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CampusError.storage }
    } else if status != errSecSuccess { throw CampusError.storage }
  }
  static func encrypt(_ input: String) throws -> String {
    // Android 3.6.2 auth-protocol.json 的 RSA 公钥，转换为 Security 所需的 PKCS#1。
    let encoded =
      "MIIBCgKCAQEAv4RebesoWNVxRmNAS5jCtkSGPXvZfK0gYCP2b/KSrgaGvJ+iphrO0o7+EHwQZ9YTUhV4TCGaSIzJ1bkrNMmlwNLuJMB5dahuY9rShrER4a1FDu4RzEx1XqpmaUP+OWX7OOg8+gMdD4SKPBMy93iOAuW1KLtF0JpNsc3w14E+rYLn6PLVKKHPLb4Z8SlFnmmOvgVxGUCZx6AHaiylGmzkFgMZ6FPekb453LZk2ZFvHVMyv53gIT4QzE4P7wCCcmrhoRqMjIHFAXVdQOdJe745Z7vQ7yB1EokklzaHMQyGgvYp8j/q1ONylr6zclKg7ymj0f99zPvFRhwYUH4JhL9aCQIDAQAB"
    let attrs: [String: Any] = [
      kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
      kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
    ]
    guard let bytes = Data(base64Encoded: encoded),
      let key = SecKeyCreateWithData(bytes as CFData, attrs as CFDictionary, nil)
    else { throw CampusError.password }
    let data = LoginResult.passwordBytes(input)
    guard !data.isEmpty, data.count <= SecKeyGetBlockSize(key) - 11,
      let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data as CFData, nil)
    else { throw CampusError.password }
    return (cipher as Data).base64EncodedString()
  }
}

@MainActor final class Session: ObservableObject {
  enum Mode { case starting, deferred, guest, preview, campus }
  @Published private(set) var mode = Mode.starting
  @Published var notice = ""
  @Published var homeRoom: [String: String]?
  @Published private(set) var generation = UUID()
  @Published private(set) var activity = [String]()
  @Published private(set) var writing = false
  @Published private(set) var revision = 0
  private var token: String?
  private var student = ""
  var avatarOwner: String {
    if mode == .preview { return "preview" }
    return mode == .campus && !student.isEmpty ? "campus:" + student : ""
  }
  private var actions = Actions()
  private(set) var webStore = WKWebsiteDataStore.nonPersistent()
  let vpn = CampusVPN()
  private var ticket: String?
  private var profileKey: String { "webProfile." + student }
  var newWebProfile: Bool { mode == .campus && !defaults.bool(forKey: profileKey + ".visited") }

  private func openWebProfile() {
    let saved = defaults.string(forKey: profileKey).flatMap(UUID.init(uuidString:))
    let id = saved ?? UUID()
    if saved == nil { defaults.set(id.uuidString, forKey: profileKey) }
    webStore = WKWebsiteDataStore(forIdentifier: id)
  }

  func webDidAuthenticate() {
    if newWebProfile { defaults.set(true, forKey: profileKey + ".visited") }
  }

  func menuDestination(_ url: URL) -> URL {
    SchoolWeb.menuDestination(url, token: token ?? "")
  }

  // VPN 取票失败只影响网页代理，不触发业务账号退出。
  func campusVPNTicket() async throws -> String {
    guard mode == .campus, let token else { throw CancellationError() }
    let value = try await api.call(.vpnTicket, token: token, fields: ["clientId": client])
    guard !value.text.isEmpty else { throw CampusError.malformed }
    return value.text
  }

  func webTicket() async -> String? {
    guard mode == .campus, let token else { return nil }
    if let current = ticket, !current.isEmpty {
      ticket = nil
      return current
    }
    let epoch = generation
    let value = try? await api.call(.renewTicket, token: token, fields: ["clientId": client])
    return epoch == generation ? value?.text : nil
  }
  private var preview: PreviewCampus?
  private var api = SchoolAPI()
  private let defaults = UserDefaults.standard
  @Published private(set) var taskWarning = ""
  var isDemo: Bool { mode == .preview }
  var isSignedIn: Bool { mode == .campus || mode == .preview }
  var client: String {
    if let existing = defaults.string(forKey: "installation") { return existing }
    let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    defaults.set(id, forKey: "installation")
    return id
  }
  private var restoring = false
  private var renewal: Task<String, Error>?
  private var lastRenewal = Date.distantPast
  private var authCall: SessionRecovery.Call {
    { [api] endpoint, token, fields in
      try await api.call(endpoint, token: token, fields: fields)
    }
  }

  // 首页会同时加载课表、消息和活动。并发过期时共享一次续期，退出后丢弃旧回包。
  private func refreshToken(_ old: String) async throws -> String {
    if let renewal { return try await renewal.value }
    if let token, token != old { return token }
    guard Date().timeIntervalSince(lastRenewal) > 30 else { throw CampusError.expired }
    let epoch = generation
    let task = Task<String, Error> { @MainActor in
      defer { if epoch == generation { renewal = nil } }
      let fresh = try await SessionRecovery.renew(old, client: client, call: authCall)
      guard generation == epoch else { throw CancellationError() }
      if defaults.bool(forKey: "restore") {
        try Vault.save(StoredLogin(student: student, token: fresh), to: .session)
      }
      lastRenewal = Date()
      token = fresh
      ticket = nil
      return fresh
    }
    renewal = task
    return try await task.value
  }

  private func authorized(retryRead: Bool, _ run: (String) async throws -> Value) async throws -> Value {
    guard let current = token, mode == .campus else { throw CancellationError() }
    let epoch = generation
    do { return try await run(current) }
    catch CampusError.expired {
      guard epoch == generation else { throw CancellationError() }
      let fresh: String
      do { fresh = try await refreshToken(current) }
      catch CampusError.refused { throw CampusError.expired }
      guard epoch == generation else { throw CancellationError() }
      // 即便续期成功，也不自动重放签到、预约、挂失等有实际后果的请求。
      guard retryRead else { throw CampusError.unknownResult }
      return try await run(fresh)
    }
  }
  func useLoginScreen() {
    if mode == .deferred { mode = .guest }
  }

  func restore() async {
    guard !isSignedIn && !restoring else { return }
    restoring = true
    defer { restoring = false }
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("--sample-campus") {
        enter(nil)
        return
      }
    #endif
    mode = .starting
    let expected = generation
    do {
      guard defaults.bool(forKey: "restore"), let saved = try Vault.load(StoredLogin.self, from: .session), !saved.token.isEmpty else {
        mode = .guest
        return
      }
      student = saved.student
      let restored: String
      do {
        try await SessionRecovery.validate(saved.token, client: client, call: authCall)
        restored = saved.token
      } catch CampusError.expired {
        guard generation == expected else { return }
        do { restored = try await refreshToken(saved.token) }
        catch CampusError.refused { throw CampusError.expired }
      }
      guard expected == generation else { return }
      enter(restored)
    } catch {
      guard expected == generation else { return }
      student = ""
      if error as? CampusError == .expired {
        forget()
        mode = .guest
      } else {
        mode = .deferred
      }
      notice = error.localizedDescription
    }
  }
  private func enter(_ value: String?) {
    notice = ""
    generation = UUID()
    activity = []
    revision = 0
    taskWarning = ""
    token = value
    if value != nil { openWebProfile() }
    preview = value == nil ? PreviewCampus() : nil
    mode = value == nil ? .preview : .campus
    if value != nil { vpn.launch(self) }
  }
  func explore() { if mode == .guest { enter(nil) } }
  func login(fields: [String: String], remember: Bool, savePassword: String?) async throws -> LoginResult {
    let expected = generation
    let data = try await api.call(.login, fields: fields)
    guard generation == expected, mode == .guest else { throw CancellationError() }
    let result = try LoginResult(data)
    if case .session(let value) = result {
      defaults.set(false, forKey: "restore")
      student = fields["userKey"] ?? ""
      lastRenewal = .distantPast
      if let savePassword, !savePassword.isEmpty {
        try Vault.save(SavedCredentials(student: student, password: savePassword), to: .credentials)
      } else {
        try Vault.remove(.credentials)
      }
      if remember {
        try Vault.save(StoredLogin(student: student, token: value), to: .session)
      } else {
        try Vault.remove(.session)
      }
      defaults.set(remember, forKey: "restore")
      ticket = data.field("ipToken")
      enter(value)
    }
    return result
  }
  func sms(_ phone: String, _ uuid: String) async throws {
    guard mode == .guest else { throw CancellationError() }
    _ = try await api.call(.sms, fields: ["phone": phone, "uuid": uuid])
  }
  func acknowledge() { taskWarning = "" }
  func forget(includingPassword: Bool = false) {
    defaults.set(false, forKey: "restore")
    do {
      if includingPassword { try Vault.remove(.credentials) }
      try Vault.remove(.session)
      notice = ""
    } catch { notice = error.localizedDescription }
  }
  func signOut(expired: Bool = false) {
    let old = token
    let wasPreview = isDemo
    vpn.disconnect()
    renewal?.cancel()
    renewal = nil
    lastRenewal = .distantPast
    generation = UUID()
    if !wasPreview {
      defaults.removeObject(forKey: profileKey)
      defaults.removeObject(forKey: profileKey + ".visited")
      webStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }
    student = ""
    homeRoom = nil
    actions.cancel()
    actions = Actions()
    api.cancel()
    api = SchoolAPI()
    preview = nil
    token = nil
    ticket = nil
    webStore = WKWebsiteDataStore.nonPersistent()
    writing = false
    activity = []
    if !wasPreview {
      forget()
      if expired {
        notice = CampusError.expired.localizedDescription
      } else if let old {
        Task {
          let client = SchoolAPI()
          _ = try? await client.call(.logout, token: old)
        }
      }
    }
    mode = .guest
  }
  @discardableResult
  func load(
    _ endpoint: Endpoint, _ fields: [String: String] = [:], body: Value? = nil, image: Data? = nil
  ) async throws -> Value {
    guard isSignedIn else { throw CancellationError() }
    let epoch = generation
    let start = Date()
    let write = endpoint.changesRecords
    if write && writing { throw CampusError.busy }
    if write { writing = true }
    defer { if write && epoch == generation { writing = false } }
    do {
      let value: Value
      if let preview {
        value = try await preview.response(endpoint, fields: fields, body: body)
      } else {
        value = try await authorized(retryRead: !write && endpoint != .upload) { current in
          try await api.call(endpoint, token: current, fields: fields, body: body, image: image)
        }
      }
      guard epoch == generation else { throw CancellationError() }
      if write { revision += 1 }
      log(endpoint, start, "完成")
      return value
    } catch {
      guard epoch == generation else { throw CancellationError() }
      log(endpoint, start, "未完成")
      if error as? CampusError == .expired { signOut(expired: true) }
      if error as? CampusError == .unknownResult {
        taskWarning = CampusError.unknownResult.localizedDescription
      }
      throw error
    }
  }
  @discardableResult
  func perform(_ service: StudentService) async throws -> Value {
    if isDemo { return try service.sample() }
    guard token != nil, mode == .campus else { throw CancellationError() }
    let epoch = generation
    if service.changes && writing { throw CampusError.busy }
    if service.changes { writing = true }
    defer { if service.changes && generation == epoch { writing = false } }
    do {
      let value = try await authorized(retryRead: !service.changes) { current in
        try await actions.perform(service, token: current, student: student)
      }
      guard generation == epoch else { throw CancellationError() }
      if service.changes { revision += 1 }
      return value
    } catch {
      guard generation == epoch else { throw CancellationError() }
      if error as? CampusError == .expired { signOut(expired: true) }
      if error as? CampusError == .unknownResult { taskWarning = error.localizedDescription }
      throw error
    }
  }
  private func log(_ op: Endpoint, _ start: Date, _ result: String) {
    activity.insert("\(op) · \(result) · \(Int(Date().timeIntervalSince(start)*1000)) ms", at: 0)
    if activity.count > 30 { activity.removeLast() }
  }
}
