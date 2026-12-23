import JinnianCore
import SwiftUI

struct Wallet: View {
  @Environment(\.campusTheme) private var theme
  @EnvironmentObject private var session: Session
  @State private var refresh = 0
  var direct = false
  @State private var show = false
  var body: some View {
    List {
      Query(.wallet, refresh: refresh) { account in
        let ready = account.field("accStatusNum") == "1" && !account.field("balance").isEmpty
        if !session.isDemo && ready && (direct || show) { PaymentCode() }
        Section {
          VStack(alignment: .leading, spacing: 14) {
            Label("校园卡余额", systemImage: "creditcard.fill").font(.subheadline)
            Text(CardHistory.balance(account.field("balance"))).font(.system(.largeTitle, design: .rounded).bold())
              .monospacedDigit().privacySensitive()
            if !ready && !session.isDemo {
              Text("卡状态未确认或不可用").font(.footnote)
            }
          }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white).background(LinearGradient(colors: theme.cardColors, startPoint: .bottomLeading, endPoint: .topTrailing))
            .listRowInsets(EdgeInsets())
        }
        Section {
          if session.isDemo {
            Label("体验模式不生成付款码", systemImage: "lock")
          } else if !direct && !show {
            Button("出示付款码", systemImage: "qrcode") { show = true }.disabled(!ready)
          }
          NavigationLink("挂失与解挂") { CardSecurity() }
          NavigationLink("交易记录") { Transactions(account: account.field("accNum")) }
          NavigationLink("我的卡券") {
            List {
              Query(.coupons) { value in
                Rows(value) { c in
                  NavigationLink {
                    List {
                      Fields(
                        c,
                        [
                          ("couponsName", "卡券"), ("priceDescribe", "优惠"), ("startDate", "开始"),
                          ("endDate", "结束"),
                        ])
                      if !c.field("couponsNumber").isEmpty {
                        Query(student: .coupon(c.field("couponsNumber"))) { result in
                          Fields(result["data"], [("usableDate", "使用时间"), ("usableRange", "使用范围")])
                        }
                      }
                    }.navigationTitle("卡券详情")
                  } label: {
                    Line(
                      c.field("couponsName", "卡券"), c.joined("startDate", "endDate"),
                      c.field("priceDescribe"))
                  }
                }
              }
            }.navigationTitle("我的卡券")
          }
        } footer: {
          Text("到账与扣款以学校流水为准。此版未接入支付宝充值及人脸支付，请使用学校原有渠道。")
        }
      }
    }.navigationTitle("一卡通")
      .refreshable { refresh += 1 }
  }
}

private struct PaymentCode: View {
  @EnvironmentObject private var session: Session
  @Environment(\.scenePhase) private var phase
  @State private var code: UIImage?
  @State private var error = ""
  @State private var refresh = 0
  @State private var loading = false

  var body: some View {
    Section {
      VStack(spacing: 12) {
        if let code, phase == .active {
          Image(uiImage: code).interpolation(.none).resizable().scaledToFit()
            .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 18))
            .frame(maxWidth: 290).privacySensitive().accessibilityLabel("校园付款码")
        } else if !error.isEmpty {
          Text(error)
        } else {
          ProgressView("正在获取付款码")
        }
        Button("刷新付款码", systemImage: "arrow.clockwise") {
          code = nil
          error = ""
          refresh += 1
        }.buttonStyle(.bordered).disabled(loading || phase != .active)
        Text("被扫码可能扣款，请勿分享。有效期由学校决定，失效时请刷新。")
          .font(.footnote).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity)
    }
    .onDisappear { code = nil }
    .onChange(of: phase) { _, new in
      if new != .active { code = nil }
    }
    .task(id: phase == .active ? refresh : -1) {
      guard phase == .active else { return }
      code = nil
      error = ""
      loading = true
      defer { if !Task.isCancelled { loading = false } }
      do {
        let payload = try await session.load(.payment)
        let raw = try payload.require("qrCode")
        guard let data = Data(base64Encoded: String(raw.components(separatedBy: ",").last ?? ""),
                              options: .ignoreUnknownCharacters),
              let decoded = UIImage(data: data) else { throw CampusError.malformed }
        guard !Task.isCancelled, phase == .active else { return }
        code = decoded
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}

private struct Transactions: View {
  @Environment(\.campusTheme) private var theme
  let account: String
  @State private var page = 1
  @State private var refresh = 0
  @State private var range: ClosedRange<Date>?
  @State private var filtering = false

  var body: some View {
    List {
      Section {
        Button { filtering = true } label: {
          Label(rangeTitle, systemImage: "calendar")
        }
        if range != nil {
          Button("清除筛选") { apply(nil) }
        }
      }
      if let fields = try? CardHistory.query(account: account, page: page, range: range) {
        Query(.history, fields, refresh: refresh) { result in
          if let values = try? CardHistory.rows(result) {
            if values.isEmpty { Text(page == 1 ? "暂无交易记录" : "已到最后一页") }
            let days = Dictionary(grouping: values) { String($0.field("dealTime", "日期未知").prefix(10)) }
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
              Section(day) {
                Rows(.list(days[day] ?? [])) { row in
                  HistoryLine(row.field("businessName", row.field("feeName", "交易")),
                       [row.field("feeName"), String(row.field("dealTime").dropFirst(11))]
                         .filter { !$0.isEmpty }.joined(separator: " · "),
                       CardHistory.amount(row.field("monDeal")), tone: row.field("monDeal").hasPrefix("-") ? .primary : theme.color)
                }
              }
            }
            Pages(number: $page, next: values.count >= 20)
          } else {
            Text("暂时无法识别交易记录，请在学校系统核对。")
          }
        }
      }
    }.navigationTitle("交易记录").refreshable {
      page = 1
      refresh += 1
    }
    .sheet(isPresented: $filtering) { HistoryFilter(current: range, apply: apply) }
  }

  private var rangeTitle: String {
    guard let range else { return "按日期筛选" }
    let first = CampusTime.format(range.lowerBound)
    let last = CampusTime.format(range.upperBound)
    return first == last ? first : first + " 至 " + last
  }

  private func apply(_ dates: ClosedRange<Date>?) {
    page = 1
    range = dates
    filtering = false
  }
}

private struct HistoryFilter: View {
  @Environment(\.dismiss) private var dismiss
  @State private var start: Date
  @State private var end: Date
  @State private var single: Bool
  let apply: (ClosedRange<Date>?) -> Void

  init(current: ClosedRange<Date>?, apply: @escaping (ClosedRange<Date>?) -> Void) {
    let today = CampusTime.calendar.startOfDay(for: Date())
    _start = State(initialValue: current?.lowerBound ?? today)
    _end = State(initialValue: current?.upperBound ?? today)
    _single = State(initialValue: current == nil || current?.lowerBound == current?.upperBound)
    self.apply = apply
  }

  var body: some View {
    NavigationStack {
      Form {
        Picker("日期", selection: $single) {
          Text("单日").tag(true)
          Text("日期范围").tag(false)
        }.pickerStyle(.segmented)
        DatePicker(single ? "日期" : "开始", selection: $start, in: ...Date(), displayedComponents: .date)
          .onChange(of: start) { _, value in if end < value { end = value } }
        if !single {
          DatePicker("结束", selection: $end, in: start...max(start, Date()), displayedComponents: .date)
          Text("按学校时间查询，含起止两日，每次最多 32 天。").font(.footnote)
        }
      }
      .navigationTitle("筛选交易").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("查询") { apply(start...(single ? start : max(start, end))) }
            .disabled(!single && (end < start || (CampusTime.calendar.dateComponents(
              [.day], from: start, to: end).day ?? 32) > 31))
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}
