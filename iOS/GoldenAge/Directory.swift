import JinnianCore
import SwiftUI

enum Feature: String, CaseIterable, Identifiable {
  case timetable = "课表"
  case grades = "成绩"
  case attendance = "考勤"
  case agenda = "日程"
  case library = "图书馆"
  case assessment = "综合测评"
  case second = "第二课堂"
  case honors = "荣誉"
  case wallet = "一卡通"
  case dining = "堂食点餐"
  case power = "电费"
  case dorm = "住宿"
  case stay = "住宿备案"
  case sport = "阳光体育"
  case events = "校园活动"
  case clubs = "社团"
  case points = "活动积分"
  case donation = "捐赠记录"
  case survey = "问卷"
  case drive = "云盘"
  case leave = "请假"
  case tasks = "我的待办"
  case repair = "报修"
  case consult = "咨询"
  case suggest = "投诉建议"
  case exitSchool = "离校办理"
  case sst = "金职事事通"
  case menu = "学校菜单"
  case scanner = "扫一扫"
  var id: String { rawValue }
  var icon: String {
    switch self {
    case .timetable: return "calendar"
    case .grades: return "graduationcap.fill"
    case .attendance: return "checkmark.seal"
    case .agenda: return "calendar.badge.clock"
    case .library: return "books.vertical.fill"
    case .assessment: return "chart.bar.fill"
    case .second: return "book.pages"
    case .honors: return "rosette"
    case .wallet: return "creditcard.fill"
    case .dining: return "fork.knife"
    case .power: return "bolt.fill"
    case .dorm: return "bed.double.fill"
    case .stay: return "doc.text"
    case .sport: return "figure.run"
    case .events: return "ticket.fill"
    case .clubs: return "person.3.fill"
    case .points: return "star.circle"
    case .donation: return "heart"
    case .survey: return "list.clipboard"
    case .drive: return "icloud"
    case .leave: return "paperplane.fill"
    case .tasks: return "tray.full"
    case .repair: return "wrench.and.screwdriver"
    case .consult: return "bubble.left"
    case .suggest: return "text.bubble"
    case .exitSchool: return "door.left.hand.open"
    case .sst: return "building.columns"
    case .menu: return "square.grid.3x3"
    case .scanner: return "qrcode.viewfinder"
    }
  }
  static let groups: [(String, [Feature])] = [
    ("学习", [.timetable, .grades, .attendance, .agenda, .library, .assessment, .second, .honors]),
    ("生活", [.wallet, .dining, .power, .dorm, .stay, .sport]),
    ("校园", [.events, .clubs, .points, .donation, .survey, .drive]),
    ("办事", [.leave, .tasks, .repair, .consult, .suggest, .exitSchool, .sst, .menu, .scanner]),
  ]
  static let defaults = "课表,成绩,一卡通,请假"
  static func selected(_ string: String) -> [Feature] {
    string.split(separator: ",").compactMap { Feature(rawValue: String($0)) }
  }

  // 对应 Android ServiceDispatch 的服务入口。列表类服务统一从列表进入。
  private static let routes: [String: Feature] = [
    "/pages/subPackages/pages/serv/call/courseTable/index": .timetable,
    "/pages/subPackages/pages/serv/score/score": .grades,
    "/pages/subPackages/pages/serv/daily/daily": .agenda,
    "/pages/subPackages/pages/serv/play/playDetail": .events,
    "/pages/sub1Packages/pages/activity/allActivity": .events,
    "/pages/sub1Packages/pages/dining/paycode/paycode": .wallet,
    "/pages/subPackages/pages/survey/request/index": .leave,
    "/pages/subPackages/pages/survey/approval/approval": .tasks,
    "/pages/subPackages/pages/survey/request/detail/detail": .tasks,
    "/pages/subPackages/pages/survey/request/records/records": .leave,
    "/pages/sub1Packages/pages/library/selectPlace": .library,
    "/pages/sub1Packages/pages/library/reserveRecord": .library,
    "/pages/sub1Packages/pages/library/reserveDetail": .library,
    "/pages/subPackages/pages/knowAll/rearService/rearService": .sst,
    "/pages/subPackages/pages/serv/running/running": .sport,
    "/pages/tabBar/mine/status": .dorm,
    "/pages/subPackages/pages/dorm/help/explain": .dorm,
    "/pages/sub1Packages/pages/awards/award/index": .second,
    "/pages/sub1Packages/pages/honorCollection/collectionList/index": .honors,
    "/pages/subPackages/pages/other/MyComprehensive/index": .assessment,
    "/pages/other/MyComprehensive/index": .assessment,
    "/pages/sub1Packages/pages/other/LeaviSchool/index": .exitSchool,
    "/pages/other/LeaviSchool/index": .exitSchool,
    "/pages/subPackages2/pages/donated/donated": .donation,
    "/pages/subPackages2/pages/donated/donatedList": .donation,
    "/pages/sub1Packages/pages/questionnaire/questionnaireList/index": .survey,
    "/pages/sub1Packages/pages/questionnaire/index": .survey,
    "/pages/sub1Packages/pages/activity/index": .clubs,
    "/pages/sub1Packages/pages/activity/allClub": .clubs,
    "/pages/sub1Packages/pages/activity/joinClub": .clubs,
    "/pages/sub1Packages/pages/activity/clubJoinRecord": .clubs,
    "/pages/sub1Packages/pages/activity/clubRank": .clubs,
    "/pages/sub1Packages/pages/activity/myActivity": .events,
    "/pages/sub1Packages/pages/activity/activityGrades": .points,
    "/pages/subPackages/pages/knowAll/repair/repair": .repair,
    "/pages/subPackages/pages/knowAll/repair/agentRepair": .repair,
    "/pages/subPackages/pages/knowAll/consult/consult": .consult,
    "/pages/subPackages/pages/knowAll/suggest/suggest": .suggest,
    "/pages/subPackages/pages/knowAll/consult/detail/detail": .tasks,
    "/pages/subPackages/pages/knowAll/suggest/detail/detail": .tasks,
    "/pages/subPackages/pages/dining/index/index": .dining,
    "/pages/subPackages2/pages/dining/index/index": .dining,
    "/pages/subPackages/pages/knowAll/elec/elec": .power,
    "/pages/knowAll/elec/elec": .power,
  ]
  static func route(_ item: Value) -> Feature? {
    if item.field("name") == "活动报名" { return .events }
    guard !["20", "40"].contains(item.field("type")) else { return nil }
    let path = item.field("url").components(separatedBy: "?")[0]
    return routes[path] ?? Feature(rawValue: item.field("name"))
  }
}

struct FeaturePage: View {
  let feature: Feature
  var body: some View {
    switch feature {
    case .timetable: Timetable()
    case .grades: Grades()
    case .attendance: Records(.attendance)
    case .agenda: Agenda()
    case .library: Library()
    case .assessment: Records(.assessment)
    case .second: Records(.second)
    case .honors: Records(.honors)
    case .wallet: Wallet()
    case .dining: Dining()
    case .power: Electricity()
    case .dorm: Records(.dorm)
    case .stay: Records(.stay)
    case .sport: Records(.sport)
    case .events: Events()
    case .clubs: Clubs()
    case .points: CreditHistory()
    case .donation: Records(.donation)
    case .survey: Records(.survey)
    case .drive: Drive()
    case .leave: LeaveCenter()
    case .tasks: TasksView()
    case .repair: RequestForm(kind: 2)
    case .consult: RequestForm(kind: 3)
    case .suggest: RequestForm(kind: 4)
    case .exitSchool: Records(.exitSchool)
    case .sst: SchoolMenu(sst: true)
    case .menu: SchoolMenu(sst: false)
    case .scanner: ScannerView()
    }
  }
}

struct Directory: View {
  @State private var search = ""
  var body: some View {
    List {
      ForEach(Feature.groups.indices, id: \.self) { i in
        let group = Feature.groups[i]
        let filtered = group.1.filter {
          search.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(search)
        }
        if !filtered.isEmpty {
          Section(group.0) { ForEach(filtered) { f in link(f) } }
        }
      }
      if !search.isEmpty
        && !Feature.allCases.contains(where: {
          $0.rawValue.localizedCaseInsensitiveContains(search)
        })
      {
        ContentUnavailableView.search(text: search)
      }
    }.navigationTitle("服务").searchable(text: $search, prompt: "搜索课表、请假、图书馆…")
  }
  private func link(_ item: Feature) -> some View {
    NavigationLink {
      FeaturePage(feature: item)
    } label: {
      Label(item.rawValue, systemImage: item.icon)
    }
  }
}

struct SchoolMenu: View {
  let sst: Bool
  @State private var reload = 0
  @State private var search = ""
  var body: some View {
    List {
      Text("网页将在系统浏览器视图中打开，可能需要单独登录或连接校园网。").font(.footnote).foregroundStyle(.secondary)
      Query(sst ? .sst : .menu, sst ? [:] : ["type": "部门"], refresh: reload) { groups in
        Rows(groups, empty: "暂无学校下发的菜单") { group in
          let items =
            group["serviceList"].array ?? group["groupItems"].array ?? group["items"].array
            ?? group["list"].array ?? []
          let filtered = items.filter {
            search.isEmpty
              || $0.field("name", $0.field("title")).localizedCaseInsensitiveContains(search)
          }
          if !filtered.isEmpty {
            Section(
              group.field("categoryName", group.field("groupName", group.field("name", "服务")))
            ) {
              ForEach(filtered.indices, id: \.self) { i in
                let item = filtered[i]
                let name = item.field("name", item.field("title", "未命名服务"))
                if item.field("url").hasSuffix("/survey/idphoto/avatar") {
                  NavigationLink(name) { PhotosList() }
                } else if item.field("url").hasSuffix("/statics/portrait/self/self") {
                  NavigationLink(name) { StudentInfo() }
                } else if item.field("url").hasSuffix("/dining/pay/lock") {
                  NavigationLink(name) { CardSecurity() }
                } else if let url = SchoolWeb.address(item.field("url")), name != "活动报名" {
                  WebEntry(name: name, url: url, fromMenu: true)
                } else if let feature = Feature.route(item), feature != .menu && feature != .sst {
                  NavigationLink(name) { FeaturePage(feature: feature) }
                } else {
                  Line(name, "请通过学校原有渠道使用")
                }
              }
            }
          }
        }
      }
    }.navigationTitle(sst ? "金职事事通" : "学校菜单").searchable(text: $search).refreshable { reload += 1 }
  }
}
