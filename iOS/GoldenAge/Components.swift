import JinnianCore
import SwiftUI
import WebKit

struct RetryView: View {
  let text: String
  let retry: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(text, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
      Button("重新加载", action: retry).buttonStyle(.bordered)
    }.padding(.vertical, 8)
  }
}

struct Query<Content: View>: View {
  @EnvironmentObject private var session: Session
  let path: Endpoint?
  let service: StudentService?
  let fields: [String: String]
  let refresh: Int
  let content: (Value) -> Content
  @State private var request = 0
  @State private var result: Value?
  @State private var failure: String?
  @State private var forKey = ""
  init(
    _ path: Endpoint, _ fields: [String: String] = [:], refresh: Int = 0,
    @ViewBuilder content: @escaping (Value) -> Content
  ) {
    self.service = nil
    self.path = path
    self.fields = fields
    self.refresh = refresh
    self.content = content
  }
  init(
    student: StudentService, refresh: Int = 0, @ViewBuilder content: @escaping (Value) -> Content
  ) {
    self.path = nil
    self.service = student
    self.fields = [:]
    self.refresh = refresh
    self.content = content
  }
  private var key: String {
    let query = fields.keys.sorted().map { $0 + "=" + (fields[$0] ?? "") }.joined(separator: "&")
    return "\(path?.rawValue ?? String(describing:service))|\(query)|\(refresh)|\(request)"
  }
  var body: some View {
    Group {
      if key == forKey, let result {
        content(result).id(forKey)
      } else if key == forKey, let failure {
        RetryView(text: failure) { request += 1 }
      } else {
        HStack {
          ProgressView()
          Text("正在加载…").foregroundStyle(.secondary)
        }.padding(.vertical)
      }
    }
    .task(id: key) {
      let original = key
      do {
        let value: Value
        if let path {
          value = try await session.load(path, fields)
        } else if let service {
          value = try await session.perform(service)
        } else {
          throw CampusError.malformed
        }
        guard !Task.isCancelled else { return }
        result = value
        failure = nil
        forKey = original
      } catch {
        guard !Task.isCancelled else { return }
        result = nil
        failure = error.localizedDescription
        forKey = original
      }
    }
  }
}

struct Rows<Content: View>: View {
  let rows: [Value]?
  let empty: String
  let content: (Value) -> Content
  init(_ data: Value, empty: String = "暂无记录", @ViewBuilder content: @escaping (Value) -> Content) {
    rows = data == .null ? [] : try? data.rows()
    self.empty = empty
    self.content = content
  }
  var body: some View {
    if let rows {
      if rows.isEmpty { Text(empty).foregroundStyle(.secondary).padding(.vertical, 6) }
      ForEach(rows.indices, id: \.self) { index in content(rows[index]) }
    } else {
      Text("返回格式异常，无法显示内容。").foregroundStyle(.secondary)
    }
  }
}

struct Line: View {
  var title: String
  var subtitle: String
  var value: String
  init(_ title: String, _ subtitle: String = "", _ value: String = "") {
    self.title = title
    self.subtitle = subtitle
    self.value = value
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline) {
          Text(title).fixedSize()
          Spacer()
          if !value.isEmpty {
            Text(value).fixedSize().foregroundStyle(.tint).monospacedDigit()
          }
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(title)
          if !value.isEmpty { Text(value).foregroundStyle(.tint) }
        }
      }
      if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
    }.padding(.vertical, 5).accessibilityElement(children: .combine)
  }
}

struct Fields: View {
  let row: Value
  let pairs: [(String, String)]
  init(_ row: Value, _ pairs: [(String, String)]) {
    self.row = row
    self.pairs = pairs
  }
  var body: some View {
    ForEach(pairs.indices, id: \.self) { i in
      let value = row.field(pairs[i].0)
      if !value.isEmpty { LabeledContent(pairs[i].1, value: value).textSelection(.enabled) }
    }
  }
}
extension Value {
  func joined(_ keys: String...) -> String {
    keys.map { field($0) }.filter { !$0.isEmpty }.joined(separator: " · ")
  }
}
func pageFields(_ page: Int = 1) -> [String: String] {
  ["currentPage": String(page), "pageSize": "20"]
}

struct Pages: View {
  @Binding var number: Int
  let next: Bool
  var body: some View {
    HStack {
      Button("上一页") { number -= 1 }.disabled(number <= 1)
      Spacer()
      Text("第 \(number) 页").font(.footnote).foregroundStyle(.secondary)
      Spacer()
      Button("下一页") { number += 1 }.disabled(!next)
    }.buttonStyle(.borderless).frame(minHeight: 44)
  }
}

struct ConfirmAction: View {
  @EnvironmentObject private var session: Session
  @State private var asking = false
  @State private var busy = false
  @State private var submitted = false
  @State private var completed = false
  @State private var message = ""
  let title: String
  let detail: String
  let success: String
  let action: @MainActor () async throws -> Void
  init(
    _ title: String, detail: String, success: String = "请求已受理，请在记录中核对结果。",
    action: @escaping @MainActor () async throws -> Void
  ) {
    self.title = title
    self.detail = detail
    self.success = success
    self.action = action
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Button {
        asking = true
      } label: {
        HStack {
          if busy { ProgressView() }
          Text(completed ? "已提交" : submitted ? "请核对记录" : title).frame(maxWidth: .infinity)
        }.padding(.vertical, 6)
      }
      .buttonStyle(.borderedProminent).disabled(busy || submitted || session.writing)
      if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
    }
    .alert(title, isPresented: $asking) {
      Button("取消", role: .cancel) {}
      Button(session.isDemo ? "模拟操作" : "确认提交") {
        guard !busy && !submitted else { return }
        busy = true
        Task { @MainActor in
          defer { busy = false }
          do {
            try await action()
            completed = true
            submitted = true
            message = (session.isDemo ? "本地模拟 · " : "") + success
          } catch {
            submitted = error as? CampusError == .unknownResult
            message = error.localizedDescription
          }
        }
      }
    } message: {
      Text(detail + (session.isDemo ? "\n仅改变本次体验数据。" : "\n将以本人身份提交到学校。"))
    }
  }
}

struct WebEntry: View {
  @EnvironmentObject private var session: Session
  let name: String
  let url: URL
  var fromMenu = false
  @State private var present = false
  var body: some View {
    Button {
      present = true
    } label: {
      HStack {
        Text(name)
        Spacer()
        Image(systemName: "safari")
      }
    }.sheet(isPresented: $present) {
      SchoolBrowser(url: url, session: session, fromMenu: fromMenu)
    }
  }
}

struct HistoryLine: View {
  let title: String
  let detail: String
  let value: String
  let tone: Color
  init(_ title: String, _ detail: String, _ value: String, tone: Color) {
    self.title = title
    self.detail = detail
    self.value = value
    self.tone = tone
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline) {
          Text(title).fixedSize()
          Spacer(minLength: 8)
          amount.fixedSize()
        }
        VStack(alignment: .leading, spacing: 2) { Text(title); amount }
      }
      if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
    }
    .font(.subheadline).monospacedDigit()
    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    .accessibilityElement(children: .combine)
  }
  private var amount: some View { Text(value).fontWeight(.semibold).foregroundStyle(tone) }
}

struct ClubMark: View {
  let club: Value
  var body: some View {
    AsyncImage(url: club.clubLogo) { phase in
      if let image = phase.image {
        image.resizable().scaledToFit()
      } else {
        Text(String(club.field("organizationName", club.field("name", "社")).prefix(1)))
          .font(.headline).foregroundStyle(Color.indigo)
      }
    }
    .frame(width: 42, height: 42)
    .background(Color.indigo.opacity(0.10))
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .accessibilityHidden(true)
  }
}
