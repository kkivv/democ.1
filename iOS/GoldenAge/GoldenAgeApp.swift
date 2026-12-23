import JinnianCore
import SwiftUI

@main
struct GoldenAgeApp: App {
  @StateObject private var session = Session()
  @StateObject private var alerts = CourseAlerts()
  @State private var target: CourseTarget?
  @AppStorage("appearance") private var appearance = 0
  @AppStorage("campusTheme") private var theme = CampusTheme.pine
  @Environment(\.scenePhase) private var phase

  var body: some Scene {
    WindowGroup {
      Group {
        switch session.mode {
        case .starting:
          VStack(spacing: 28) {
            LeafMark()
            ProgressView("正在恢复登录…")
          }
        case .deferred:
          VStack(spacing: 18) {
            LeafMark()
            Text("暂时无法恢复会话").font(.title2.bold())
            Text(session.notice).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("重新连接") { Task { await session.restore() } }.buttonStyle(.borderedProminent)
            Button("使用其他账号或离线体验") { session.useLoginScreen() }
          }.padding()
        case .guest: Welcome()
        case .campus, .preview: CampusTabs().id(session.generation)
        }
      }
      .onOpenURL { url in
        guard url.scheme == "goldenage", url.host == "course",
              let seconds = Int(url.lastPathComponent),
              abs(Double(seconds) - Date().timeIntervalSince1970) < 7 * 86400 else { return }
        target = CourseTarget(id: seconds)
      }
      .sheet(item: Binding(get: { session.mode == .campus ? target : nil }, set: { target = $0 })) { route in
        NavigationStack {
          CourseFromAlert(start: Date(timeIntervalSince1970: Double(route.id)))
            .toolbar { Button("关闭") { target = nil } }
        }
      }
      .onChange(of: session.mode) { _, value in if value == .guest { target = nil } }
      .modifier(CourseAlertDriver())
      .tint(theme.color)
      .environment(\.campusTheme, theme)
      .environmentObject(alerts)
      .environmentObject(session)
      .environment(\.timeZone, CampusTime.zone)
      .environment(\.locale, Locale(identifier: "zh_CN"))
      .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
      .overlay {
        if phase != .active {
          ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            LeafMark()
          }
        }
      }
      .task { if session.mode == .starting { await session.restore() } }
      .onChange(of: phase) { _, value in
        if value == .active && session.mode == .deferred {
          Task { await session.restore() }
        }
      }
    }
    .backgroundTask(.appRefresh(CourseAlerts.identifier)) {
      await CourseAlerts.advance()
    }
  }
}

private struct CourseTarget: Identifiable { let id: Int }
private struct CourseFromAlert: View {
  let start: Date
  var body: some View {
    if let week = TimetableWeek(containing: start, timeZone: CampusTime.zone) {
      WeekContent(week, refresh: 0) { lessons in
        let matches = lessons.filter { CourseWindow($0)?.start == start }
        if matches.count == 1, let lesson = matches.first {
          LessonDetail(item: lesson)
        } else { Timetable() }
      }
    }
  }
}

enum CampusTheme: String, CaseIterable, EnvironmentKey {
  case pine, ocean, lavender, rose, sunset, graphite
  static let defaultValue = CampusTheme.pine

  private var palette: (name: String, light: Int, dark: Int, shade: Int) {
    switch self {
    case .pine:     return ("松石绿", 0x056155, 0x73E0C7, 0x04403D)
    case .ocean:    return ("深海蓝", 0x165DAA, 0x80C4FF, 0x102F64)
    case .lavender: return ("薰衣紫", 0x7145AE, 0xCEAEFF, 0x412567)
    case .rose:     return ("樱花粉", 0xB13768, 0xFFACCA, 0x711F46)
    case .sunset:   return ("落日橙", 0xAE480E, 0xFFB377, 0x742F0A)
    case .graphite: return ("石墨黑", 0x383B43, 0xD2D5DE, 0x16171C)
    }
  }

  private func rgb(_ hex: Int) -> UIColor {
    UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
  }
  var name: String { palette.name }
  var color: Color {
    Color(uiColor: UIColor { traits in
      rgb(traits.userInterfaceStyle == .dark ? palette.dark : palette.light)
    })
  }
  // 卡片上使用白字，深色模式也保留深底。
  var cardColors: [Color] {
    [Color(uiColor: rgb(palette.shade)), Color(uiColor: rgb(palette.light))]
  }
}

extension EnvironmentValues {
  var campusTheme: CampusTheme {
    get { self[CampusTheme.self] }
    set { self[CampusTheme.self] = newValue }
  }
}

struct LeafMark: View {
  var body: some View {
    Image("Emblem").resizable().scaledToFit().frame(width: 74, height: 74)
      .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous)).accessibilityHidden(true)
  }
}

struct Welcome: View {
  @EnvironmentObject private var session: Session
  @State private var account = ""
  @State private var password = ""
  @State private var code = ""
  @State private var phone = ""
  @State private var challenge = ""
  @State private var fields = [String: String]()
  @State private var remember = true
  @State private var rememberPassword = false
  @State private var filledAccount: String?
  @State private var hasPassword = false
  @State private var consent = false
  @State private var busy = false
  @State private var retry = Date.distantPast
  @AppStorage("restore") private var saved = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        LeafMark().padding(.top, 36)
        VStack(alignment: .leading, spacing: 6) {
          Text(challenge.isEmpty ? "金年 Pro" : "短信验证").font(.largeTitle.bold())
          Text(challenge.isEmpty ? "课表、消息和校园服务，随手可查。" : "请用学校绑定的手机号完成验证。")
            .foregroundStyle(.secondary)
        }
        if challenge.isEmpty {
          VStack(spacing: 0) {
            TextField("学号", text: $account).textContentType(.username).textInputAutocapitalization(
              .never
            ).autocorrectionDisabled()
              .padding()
            Divider().padding(.leading)
            SecureField("统一身份认证密码", text: $password).textContentType(.password).padding()
          }.background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18))
          Toggle("在这台 iPhone 上保持登录", isOn: $remember)
          Toggle("在本机钥匙串记住账号和密码", isOn: $rememberPassword)
          if hasPassword {
            Button("忘记本机账号和密码", role: .destructive) {
              session.forget(includingPassword: true)
              clearForm()
              hasPassword = !session.notice.isEmpty
            }
          }
          Toggle(isOn: $consent) {
            Text("我同意将账号和加密密码发往学校进行验证。仅勾选记住密码时，在这台 iPhone 解锁后可自动填入。").font(.footnote)
          }
        } else {
          TextField("验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
            .textFieldStyle(.roundedBorder)
          TimelineView(.periodic(from: .now, by: 1)) { tick in
            let left = max(0, Int(ceil(retry.timeIntervalSince(tick.date))))
            Button(left == 0 ? "发送验证码" : "\(left) 秒后可再次发送") { sendCode() }.disabled(left > 0)
          }
          Button("返回修改账号或密码") {
            fields = [:]
            code = ""
            challenge = ""
            phone = ""
            retry = .distantPast
            session.notice = ""
          }
        }
        if !session.notice.isEmpty {
          Text(session.notice).font(.callout).foregroundStyle(.secondary)
        }
        Button(action: submit) {
          HStack {
            if busy { ProgressView() }
            Text(challenge.isEmpty ? "登录校园账号" : "验证并登录").bold()
          }.frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .disabled(
          challenge.isEmpty
            ? !consent || account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              || password.isEmpty : code.isEmpty)
        if saved && challenge.isEmpty {
          HStack {
            Button("重新恢复会话") { Task { await session.restore() } }
            Spacer()
            Button("清除会话", role: .destructive) { session.forget() }
          }.font(.subheadline)
        }
        if challenge.isEmpty {
          Button("离线体验") { session.explore() }.frame(maxWidth: .infinity)
          Text("体验数据仅保留到退出。真实登录可能触发学校的短信或设备验证，请仅使用本人账号。")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }.disabled(busy).frame(maxWidth: 470).padding(26).frame(maxWidth: .infinity)
    }
    .onAppear {
      do {
        guard account.isEmpty, let item = try Vault.load(SavedCredentials.self, from: .credentials)
        else { return }
        account = item.student
        filledAccount = item.student
        password = item.password
        hasPassword = true
        rememberPassword = true
      } catch { session.notice = error.localizedDescription }
    }
    .onChange(of: account) { _, newAccount in
      if let filledAccount, newAccount != filledAccount {
        password = ""
        self.filledAccount = nil
        rememberPassword = false
        consent = false
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
  }
  private func clearForm() {
    account = ""
    password = ""
    filledAccount = nil
    fields = [:]
    consent = false
    rememberPassword = false
  }
  private func sendCode() {
    guard !busy, Date() >= retry else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await session.sms(phone, challenge)
        retry = Date().addingTimeInterval(60)
        session.notice = "已请求发送验证码，请查看手机短信。"
      } catch { session.notice = error.localizedDescription }
    }
  }
  private func submit() {
    guard !busy else { return }
    busy = true
    session.notice = ""
    Task {
      defer { busy = false }
      do {
        if challenge.isEmpty {
          fields = [
            "userKey": account.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": try Vault.encrypt(password), "clientId": session.client, "mobileV": "223",
          ]
        }
        var request = fields
        if !challenge.isEmpty {
          request["uuid"] = challenge
          request["code"] = code
        }
        switch try await session.login(
          fields: request, remember: remember, savePassword: rememberPassword ? password : nil
        ) {
        case .session:
          password = ""
          fields = [:]
        case .sms(let number, let uuid):
          phone = number
          challenge = uuid
          code = ""
          session.notice = "学校要求验证身份，请点击发送验证码。"
        case .changePassword:
          fields = [:]
          password = ""
          challenge = ""
          session.notice = "请先在学校统一身份认证网站修改密码。"
        }
      } catch { session.notice = error.localizedDescription }
    }
  }
}

struct CampusTabs: View {
  @Environment(\.campusTheme) private var theme
  @EnvironmentObject private var session: Session
  var body: some View {
    VStack(spacing: 0) {
      if !session.taskWarning.isEmpty {
        Button {
          session.acknowledge()
        } label: {
          Label(session.taskWarning + "  知道了", systemImage: "exclamationmark.triangle").font(
            .footnote
          ).padding(10)
        }.background(.regularMaterial)
      } else if session.isDemo {
        HStack {
          Label("离线体验 · 示例数据", systemImage: "leaf.fill").font(.caption.weight(.medium))
          Spacer()
          Button("退出体验") { session.signOut() }.font(.footnote.bold())
        }.padding(.horizontal, 20).frame(minHeight: 44).background(theme.color.opacity(0.1))
      }
      TabView {
        NavigationStack { TodayView() }.tabItem { Label("今天", systemImage: "sun.max.fill") }
        NavigationStack { Directory() }.tabItem { Label("服务", systemImage: "square.grid.2x2.fill") }
        NavigationStack { Messages() }.tabItem {
          Label("消息", systemImage: "bubble.left.and.bubble.right.fill")
        }
        NavigationStack { Profile() }.tabItem { Label("我的", systemImage: "person.crop.circle.fill") }
      }
    }
  }
}
