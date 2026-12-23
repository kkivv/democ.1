import JinnianCore
import SwiftUI

struct DatedRecords<Content: View>: View {
  let data: Value
  let weekly: Bool
  @ViewBuilder let content: (Value) -> Content

  private func day(_ row: Value) -> String {
    let raw = weekly ? row["dataMap"].field("start_time") : row.field("courseDate")
    let date = String(raw.prefix(10))
    if CampusTime.validDay(date) { return date }
    let fallback = String(row.field("createTime").prefix(10))
    return weekly && CampusTime.validDay(fallback) ? fallback : ""
  }

  private func heading(_ day: String) -> String {
    guard weekly, !day.isEmpty else { return day }
    let parts = day.split(separator: "-").compactMap { Int($0) }
    let calendar = CampusTime.calendar
    guard parts.count == 3,
          let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
          let monday = calendar.dateInterval(of: .weekOfYear, for: date)?.start,
          let sunday = calendar.date(byAdding: .day, value: 6, to: monday) else { return day }
    return CampusTime.format(monday) + " 至 " + CampusTime.format(sunday)
  }

  var body: some View {
    if let rows = try? data.rows(), !rows.isEmpty {
      let dated = rows.map { (day($0), $0) }.sorted { $0.0 > $1.0 }
      let groups = Dictionary(grouping: dated) { heading($0.0) }
      ForEach(groups.keys.sorted(by: >), id: \.self) { key in
        Section(key.isEmpty ? "日期未提供" : key) {
          Rows(.list((groups[key] ?? []).map { $0.1 }), content: content)
        }
      }
    } else {
      Rows(data, content: content)
    }
  }
}

struct Records: View {
  let feature: Feature
  @State private var page = 1
  @State private var reload = 0
  init(_ feature: Feature) { self.feature = feature }
  private var endpoint: Endpoint {
    switch feature {
    case .attendance: return .attendance
    case .second: return .second
    case .sport: return .sport
    case .assessment: return .assessment
    case .exitSchool: return .exitSchool
    case .honors: return .honors
    case .survey: return .survey
    case .stay: return .stay
    case .donation: return .donation
    default: return .dorm
    }
  }
  var body: some View {
    if feature == .sport {
      ScrollView {
        Query(.sport, refresh: reload) { data in
          RunningHistory(data: data)
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: 680)
      }
      .navigationTitle("阳光长跑").navigationBarTitleDisplayMode(.inline)
      .refreshable { reload += 1 }
    } else {
      records
    }
  }

  private var records: some View {
    List {
      if feature == .dorm {
        DormState()
        Query(.profile, refresh: reload) { person in
          LabeledContent(
            "在校",
            value: person["isInSchool"].text.isEmpty ? "—" : person["isInSchool"].yes ? "是" : "否")
          LabeledContent(
            "在寝", value: person["isInDorm"].text.isEmpty ? "—" : person["isInDorm"].yes ? "是" : "否")
        }
        NavigationLink("住宿备案记录") { Records(.stay) }
      }
      let paged = [Feature.attendance, .survey, .honors, .stay].contains(feature)
      Query(endpoint, paged ? pageFields(page) : [:], refresh: reload) { data in
        switch feature {
        case .second:
          LabeledContent("第二课堂总分", value: data.field("allGrades", "—"))
          Rows(data["voList"]) { row in
            Line(
              row.field("title", row.field("reward")), row.joined("type", "rewardTime"),
              row.field("grades"))
          }
        case .exitSchool:
          if data == .null { Text("暂无办理信息") }
          Fields(
            data,
            [
              ("escrowFee", "代管费"), ("cardFee", "一卡通"), ("schoolFee", "学费"), ("bookNums", "未还书籍"),
              ("dormKeys", "寝室钥匙"), ("dorm", "寝室"),
            ])
        default:
          if feature == .attendance {
            DatedRecords(data: data, weekly: false) { item in record(item) }
          } else {
            Rows(data) { item in record(item) }
          }
          if paged && (data["records"].array != nil || data.array != nil) {
            Pages(number: $page, next: ((try? data.rows().count) ?? 0) >= 20)
          }
        }
      }
    }.navigationTitle(feature.rawValue).refreshable {
      page = 1
      reload += 1
    }
  }
  @ViewBuilder private func record(_ v: Value) -> some View {
    switch feature {
    case .attendance:
      let status = v.field("status", "待确认")
      let colors: [String: Color] = ["已到": .green, "迟到": .yellow, "旷课": .red,
                                     "缺勤": .orange, "早退": .orange]
      VStack(alignment: .leading, spacing: 8) {
        Text(v.field("courseName", "课程")).font(.headline)
        HStack(alignment: .firstTextBaseline) {
          Text(v.joined("startTime", "endTime", "classRoom")).foregroundStyle(.secondary)
          Spacer()
          Text(status).bold().foregroundStyle(colors[status] ?? .primary).fixedSize()
        }.font(.subheadline)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    case .assessment:
      DisclosureGroup(v.field("term", "综合测评") + "　" + v.field("totalGrades", "—")) {
        Fields(
          v,
          [
            ("classRank", "班级排名"), ("dgrades", "德育"), ("zkcGrades", "课程"), ("zcxGrades", "创新"),
            ("tgrades", "体育"), ("mgrades", "美育"), ("lgrades", "劳育"), ("kfGrades", "扣分"),
          ])
      }
    case .stay:
      Line(v.joined("holidayName", "destination"), v.joined("startDate", "endDate", "remark"))
    case .honors:
      Line(v.field("name", "荣誉"), v.joined("content", "rewardDate", "level"), v.field("grades"))
    case .donation:
      Line(v.field("name", "捐赠记录"), v.joined("collegeName", "createTime"), v.field("money"))
    case .survey:
      Line(
        v.field("name", "问卷"), v.field("description"),
        v["isWrite"].yes ? "已填写" : v.field("formStatus"))
    default:
      Line(
        v.field("area", "公寓"), v.field("accessTime"),
        v["isIn"] == .null ? "" : v["isIn"].yes ? "进入" : "离开")
    }
  }
}

private struct RunResult {
  let status: String
  let headline: String

  init(_ run: Value) {
    let distance = run.field("mileage")
    let labels: [String]
    if case .map(let fields) = run {
      labels = fields.values.map { $0.text }
    } else {
      labels = []
    }
    let flags = ["valid", "isValid"].map { run.field($0).lowercased() }
    let reason = ["invalidReason", "failReason", "reason", "remark"]
      .map { run.field($0) }.first { !$0.isEmpty && $0 != "无" && $0 != "正常" } ?? ""
    let short = labels.first { text in
      ["距离不够", "距离不足", "里程不足", "距离未达标"].contains { text.contains($0) }
    }
    // 仅识别明确的判定，不根据里程、速度或未知状态码猜测学校规则。
    if short != nil || labels.contains("无效")
        || flags.contains(where: { ["false", "0", "否"].contains($0) })
        || !["", "无", "正常", "—"].contains(run.field("invalidReason")) {
      status = "无效"
    } else if labels.contains("有效")
        || flags.contains(where: { ["true", "1", "是"].contains($0) }) {
      status = "有效"
    } else {
      status = "待确认"
    }
    let measured = Double(distance) == nil ? distance : distance + " m"
    let summary = ["", "有效", "无效"].contains(distance) ? "—" : measured
    headline = short ?? (status == "无效" && !reason.isEmpty ? reason : summary)
  }
}

private struct RunningHistory: View {
  let data: Value

  private func metric(_ label: String, _ key: String, _ unit: String) -> some View {
    VStack(spacing: 6) {
      Text(label).font(.subheadline).foregroundStyle(.secondary)
      HStack(alignment: .firstTextBaseline, spacing: 3) {
        Text(data.field(key, "—")).font(.system(.title, design: .rounded, weight: .semibold))
        Text(unit).font(.footnote).foregroundStyle(.secondary)
      }.lineLimit(1).minimumScaleFactor(0.6)
    }.frame(maxWidth: .infinity)
  }

  private func count(_ label: String, _ key: String) -> some View {
    HStack(spacing: 8) {
      Text(label).font(.subheadline).foregroundStyle(.secondary)
      Text(data.field(key, "—")).font(.system(.title3, design: .rounded, weight: .semibold))
    }.frame(maxWidth: .infinity)
  }

  private func dateLabel(_ raw: String, day: Bool) -> String {
    if raw.allSatisfy({ $0.isNumber }), raw.count == (day ? 8 : 6) {
      let prefix = day ? raw.dropFirst(4) : raw[...]
      return String(prefix.dropLast(2)) + "." + String(prefix.suffix(2))
    }
    let parts = raw.prefix(10).split(whereSeparator: { "-./年月日".contains($0) }).compactMap { Int($0) }
    guard parts.count >= 2 else { return raw }
    let pair = day ? Array(parts.suffix(2)) : Array(parts.prefix(2))
    return String(format: "%02d.%02d", pair[0], pair[1])
  }

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 6) {
        metric("总里程", "allMiles", "km")
        Divider()
        metric("总时长", "allHours", "h")
        Divider()
        metric("累计天数", "allDays", "days")
      }.fixedSize(horizontal: false, vertical: true)
      HStack {
        count("奖励次数", "reward")
        Divider()
        count("惩罚次数", "punishment")
      }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
      Divider()
      let months = data["mouthVoList"].array ?? []
      if months.isEmpty { Text("暂无长跑记录").foregroundStyle(.secondary) }
      let sorted = months.sorted {
        dateLabel($0.field("mouth"), day: false) > dateLabel($1.field("mouth"), day: false)
      }
      ForEach(sorted.indices, id: \.self) { index in
        let month = sorted[index]
        Text(dateLabel(month.field("mouth", "月度记录"), day: false))
          .font(.system(.title3, design: .rounded, weight: .semibold))
          .padding(.top, 6).accessibilityAddTraits(.isHeader)
        let runs = (month["voList"].array ?? []).sorted {
          dateLabel($0.field("date"), day: true) > dateLabel($1.field("date"), day: true)
        }
        if runs.isEmpty {
          let totals = [month.field("allDays"), month.field("miles")]
          Text(totals.allSatisfy { $0.isEmpty } ? "本月暂无明细" :
                "\(month.field("allDays", "—")) 天 · \(month.field("miles", "—")) km")
            .foregroundStyle(.secondary)
        }
        ForEach(runs.indices, id: \.self) { i in
          let run = runs[i]
          RunCard(run: run, date: dateLabel(run.field("date", "—"), day: true))
        }
      }
    }.monospacedDigit()
  }
}

private struct RunCard: View {
  let run: Value
  let date: String
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    let result = RunResult(run)
    let valid = result.status == "有效"
    let invalid = result.status == "无效"
    let accent: Color = valid ? .green : invalid ? .yellow : .gray
    let ink: Color = scheme == .dark ? accent :
      valid ? Color(red: 0.04, green: 0.43, blue: 0.23) :
      invalid ? Color(red: 0.55, green: 0.37, blue: 0) : .secondary
    HStack(spacing: 12) {
      Text(date).font(.system(.headline, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
        .frame(width: type.isAccessibilitySize ? 86 : 56)
      Capsule().fill(accent).frame(width: 5)
      VStack(alignment: .leading, spacing: 7) {
        Text(result.headline).font(.system(.title3, design: .rounded, weight: .semibold))
        let metrics = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) :
          AnyLayout(HStackLayout(spacing: 10))
        metrics {
          Text("\(run.field("minutes", "—")) min")
          Text("\(run.field("speed", "—")) km/h")
        }.font(.footnote).foregroundStyle(.secondary)
        if type.isAccessibilitySize { Text(result.status).bold().foregroundStyle(ink) }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if !type.isAccessibilitySize {
        Text(result.status).font(.headline).foregroundStyle(ink).fixedSize()
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.vertical, 16).padding(.horizontal, 14)
    .background((valid ? Color.green : Color.gray).opacity(scheme == .dark ? 0.18 : 0.10),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .accessibilityElement(children: .combine)
  }
}

struct Drive: View {
  var parent = "0"
  var title = "云盘"
  @EnvironmentObject private var session: Session
  var body: some View {
    List {
      ForEach(session.isDemo ? [1] : [0, 1], id: \.self) { type in
        Section(type == 0 ? "文件夹" : "文件") {
          Query(
            .drive,
            [
              "parentId": parent, "type": String(type), "currentPage": "1",
              "pageSize": type == 0 ? "500" : "200",
            ]
          ) { list in
            Rows(list) { item in
              if type == 0 && !item.field("id").isEmpty && item.field("id") != parent {
                NavigationLink {
                  Drive(parent: item.field("id"), title: item.field("name"))
                } label: {
                  Label(item.field("name"), systemImage: "folder")
                }
              } else if type == 1 {
                Line(item.field("name"), item.joined("fileType", "updateTime"))
              }
            }
          }
        }
      }
    }.navigationTitle(title)
  }
}

struct Dining: View {
  var body: some View {
    List {
      Section("食堂菜单 · 下单请使用学校原有渠道") {
        Query(.dining) { list in
          Rows(list) { room in
            NavigationLink {
              FoodList(room: room)
            } label: {
              Line(room.field("name", "食堂"), room.field("address"))
            }
          }
        }
      }
    }.navigationTitle("食堂")
  }
}

private struct FoodList: View {
  let room: Value
  @State private var page = 1
  var body: some View {
    List {
      Query(.foods, pageFields(page).merging(["departmentId": room.field("id")]) { _, new in new })
      { data in
        Rows(data) { item in
          Line(item.field("name"), item.field("nums") == "0" ? "售罄" : "", item.field("price"))
        }
        Pages(number: $page, next: ((try? data.rows().count) ?? 0) == 20)
      }
    }.navigationTitle(room.field("name"))
  }
}

struct Electricity: View {
  @State private var page = 1
  var body: some View {
    List {
      NavigationLink("查询宿舍剩余电量") { PowerLevel() }
      Section("充值记录") {
        Query(.electric, pageFields(page)) { data in
          let values =
            data["list"].array != nil
            ? data["list"] : data["data"].array != nil ? data["data"] : data
          Rows(values) { item in
            Line(
              item.joined("buildingName", "roomName"), item.field("createTime"), item.field("price")
            )
          }
          Pages(number: $page, next: ((try? values.rows().count) ?? 0) >= 20)
        }
      }
    }.navigationTitle("电费")
  }
}

struct PowerLevel: View {
  @EnvironmentObject private var session: Session
  var index = 0
  var fields = [String: String]()
  let names = ["选择公寓", "选择楼栋", "选择楼层", "选择房间", "剩余电量"]
  var body: some View {
    List {
      Query([Endpoint.flats, .buildings, .floors, .rooms, .power][index], fields) { data in
        if index == 4 {
          LabeledContent("学校返回余量", value: data.field("rest", data.text.isEmpty ? "—" : data.text))
          Button(session.homeRoom == fields ? "已在本次登录中选用" : "用于丰富首页 · 本次登录") {
            session.homeRoom = fields
            UserDefaults.standard.set(true, forKey: "homeElectric")
          }.disabled(session.homeRoom == fields)
        } else {
          let values =
            data["list"].array != nil
            ? data["list"] : data["data"].array != nil ? data["data"] : data
          Rows(values) { item in
            NavigationLink(item.field("name", item.field("id", "未知"))) {
              PowerLevel(index: index + 1, fields: next(item.field("id")))
            }.disabled(item.field("id").isEmpty)
          }
        }
      }
    }.navigationTitle(names[index])
  }
  func next(_ id: String) -> [String: String] {
    var result = fields
    if index == 3 { result.removeValue(forKey: "floor") }
    result[["flatId", "buildingId", "floor", "roomId"][index]] = id
    return result
  }
}

struct Clubs: View {
  @EnvironmentObject private var session: Session
  @State private var search = ""
  @State private var query = ""
  @State private var page = 1
  var body: some View {
    List {
      Section {
        NavigationLink { MyClubs() } label: { Label("我的社团", systemImage: "person.2.circle.fill") }
      }
      Query(.clubs, params) { data in
        Rows(data) { club in
          NavigationLink {
            List {
              Query(.club, ["sno": club.field("sno")]) { detail in
                HStack {
                  ClubMark(club: detail.clubLogo == nil ? club : detail)
                  Text(detail.field("name", club.field("name"))).font(.headline)
                }
                Fields(
                  detail,
                  [
                    ("name", "社团"), ("category", "类别"), ("deptName", "学院"), ("advisor", "指导老师"),
                    ("monitorName", "负责人"), ("aim", "宗旨"), ("introduction", "简介"),
                    ("applyStatus", "申请状态"),
                  ])
                if detail["isIn"].yes {
                  Label("已加入", systemImage: "checkmark.circle")
                } else if !session.isDemo && detail.field("applyStatus") != "10"
                  && detail.field("sno") == club.field("sno")
                {
                  ConfirmAction("申请加入", detail: detail.field("name")) {
                    try await session.perform(.joinClub(detail.field("sno")))
                  }
                }
              }
            }.navigationTitle(club.field("name", "社团详情"))
          } label: {
            HStack(spacing: 12) {
              ClubMark(club: club)
              Line(club.field("name"), club.joined("category", "deptName"), club.field("peopleNums"))
            }
          }
          .disabled(club.field("sno").isEmpty)
        }
        Pages(number: $page, next: ((try? data.rows().count) ?? 0) >= 20)
      }
    }.navigationTitle("社团").searchable(text: $search, prompt: "输入社团名后搜索")
      .onSubmit(of: .search) {
        page = 1
        query = search
      }
      .onChange(of: search) { _, new in
        if new.isEmpty {
          page = 1
          query = ""
        }
      }
  }
  private var params: [String: String] {
    var fields = pageFields(page)
    if !query.isEmpty { fields["name"] = query }
    return fields
  }
}
