import JinnianCore
import SwiftUI

struct Library: View {
  var reserving = false
  @State private var refresh = 0
  var body: some View {
    List {
      if !reserving { NavigationLink("我的预约") { LibraryHistory() } }
      Section("选择分馆") {
        Query(.branches, refresh: refresh) { data in
          let nested = data["data"]["catagory"].array ?? data["data"]["category"].array
          let values = data.array ?? data["catagory"].array ?? data["category"].array ?? nested
          if let values, !values.isEmpty {
            ForEach(values.indices, id: \.self) { i in
              let name = values[i].text
              if !name.isEmpty { NavigationLink(name) { Booking(branch: name) } }
            }
          } else {
            Text("暂无可用分馆")
          }
        }
      }
      if reserving { NavigationLink("我的预约") { LibraryHistory() } }
    }.navigationTitle(reserving ? "座位预约" : "图书馆").refreshable { refresh += 1 }
  }
}
private struct Booking: View {
  let branch: String
  @State private var day = ""
  @State private var minutes = 14 * 60
  @State private var hours = 2
  private var closing: Int { branch == "本部图书馆" ? 1290 : 1350 }
  private var stop: Int { min(minutes + hours * 60, closing) }
  private func hm(_ t: Int) -> String { String(format: "%02d:%02d", t / 60, t % 60) }
  private var start: String { day + " " + hm(minutes) }
  private var end: String { day + " " + hm(stop) }
  var body: some View {
    List {
      Section("学校开放的预约日") {
        Query(.dates, ["type": branch]) { data in
          if let dates = try? data.rows(), !dates.isEmpty {
            Picker("日期", selection: $day) {
              Text("请选择").tag("")
              ForEach(dates.indices, id: \.self) { i in
                let key = String(dates[i].field("date").prefix(10))
                if CampusTime.validDay(key) { Text(key).tag(key) }
              }
            }
          } else {
            Text("没有可预约的日期")
          }
        }
        Query(student: .libraryHours(branch)) { config in
          let base = config["data"] == .null ? config : config["data"]
          let hours = base["reserveLibConfig"] == .null ? base : base["reserveLibConfig"]
          LabeledContent("学校开放时间", value: hours.joined("startTime", "endTime"))
        }
        Picker("开始", selection: $minutes) {
          ForEach(Array(stride(from: 480, to: closing, by: 10)), id: \.self) { t in
            Text(hm(t)).tag(t)
          }
        }
        Picker("时长", selection: $hours) {
          ForEach(1...5, id: \.self) { n in Text("\(n) 小时").tag(n) }
        }
        LabeledContent("结束", value: hm(stop))
      }
      if !day.isEmpty {
        if start <= CampusTime.format(Date(), "yyyy-MM-dd HH:mm") {
          Text("请改选未来的时段。")
        } else {
          Section("选择区域 · 开放时段以学校为准") {
            Query(.zones, ["type": branch]) { data in
              Rows(data) { zone in
                NavigationLink(zone.field("name", "阅览区")) {
                  Seats(zone: zone, start: start, end: end)
                }.disabled(zone.field("id").isEmpty)
              }
            }
          }
        }
      }
    }.navigationTitle(branch)
  }
}
private struct Seats: View {
  let zone: Value
  let start: String
  let end: String
  @EnvironmentObject private var session: Session
  @State private var selected = ""
  @State private var seatName = ""
  @State private var refresh = 0
  @State private var locked = false
  var body: some View {
    List {
      Text("\(start) – \(end.suffix(5))").font(.headline.monospacedDigit())
      Query(
        .desks, ["zoneId": zone.field("id"), "startTime": start + ":00", "endTime": end + ":00"],
        refresh: refresh
      ) { data in
        Rows(data, empty: "没有可用座位") { desk in
          let seats = desk["seats"].array ?? []
          Section(desk.field("deskName", "自习区")) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))], spacing: 12) {
              ForEach(seats.indices, id: \.self) { i in
                let seat = seats[i]
                let no = seat.field("no")
                let busy = seat.field("status") == "busy"
                Button {
                  selected = no
                  seatName = seat.field("name", no)
                } label: {
                  VStack {
                    Image(systemName: selected == no ? "checkmark.circle.fill" : "chair")
                    Text(seat.field("name", no))
                    if busy { Text("占用").font(.caption) }
                  }.frame(maxWidth: .infinity, minHeight: 60)
                }.buttonStyle(.bordered).disabled(busy || no.isEmpty || locked || session.writing)
              }
            }
          }
        }
      }
      NavigationLink("查看我的预约") { LibraryHistory() }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if !selected.isEmpty {
        VStack(alignment: .leading, spacing: 10) {
          Text("\(seatName) · \(start) – \(end.suffix(5))")
            .font(.subheadline.weight(.medium)).monospacedDigit()
          ConfirmAction("确认预约",
            detail: "\(zone.field("name")) · \(seatName)\n\(start) – \(end.suffix(5))",
            success: "预约已提交，请查看我的预约。"
          ) {
            guard !locked else { throw CampusError.busy }
            let fields = [
              "orderDate": String(start.prefix(10)), "startTime": String(start.suffix(5)) + ":00",
              "endTime": String(end.suffix(5)) + ":00", "seatId": selected,
            ]
            do {
              try await session.load(.reserve, fields)
              locked = true
            } catch {
              locked = error as? CampusError == .unknownResult
              throw error
            }
          }.id(selected)
          if locked { NavigationLink("查看我的预约") { LibraryHistory() } }
        }
        .padding().frame(maxWidth: .infinity, alignment: .leading).background(.regularMaterial)
      }
    }.navigationTitle("选择座位").refreshable {
      if !locked && !session.writing {
        selected = ""
        refresh += 1
      }
    }
  }
}

struct LibraryHistory: View {
  @EnvironmentObject private var session: Session
  @State private var page = 1
  @State private var refresh = 0
  var body: some View {
    List {
      Query(.library, ["currentPage": String(page)], refresh: refresh) { list in
        Rows(list, empty: "还没有预约") { item in
          VStack(alignment: .leading) {
            Line(
              item.joined("name", "position"), item.joined("date", "startTime", "endTime"),
              item.field("status"))
            if !item.field("id").isEmpty {
              DisclosureGroup("预约详情") {
                Query(student: .reservation(item.field("id"))) { detail in
                  Fields(
                    detail,
                    [
                      ("position", "位置"), ("startTime", "开始"), ("endTime", "结束"),
                      ("arriveTime", "到馆时间"), ("status", "状态"),
                    ])
                }
              }
            }
            if item["canRelease"].yes && !item.field("id").isEmpty {
              ConfirmAction("取消预约", detail: item.joined("name", "position", "date", "startTime")) {
                try await session.load(.releaseSeat, ["id": item.field("id")])
              }.id(item.field("id"))
            }
          }
        }
        Pages(number: $page, next: ((try? list.rows().count) ?? 0) >= 10)
      }
    }.navigationTitle("我的预约").refreshable { refresh += 1 }
  }
}
