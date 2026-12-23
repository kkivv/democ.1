import JinnianCore
import SwiftUI

struct StudentInfo: View {
  var body: some View {
    List {
      Query(student: .profile) { student in
        if student == .null || student.field("name").isEmpty { Text("暂未取得学生画像") }
        Fields(
          student,
          [
            ("name", "姓名"), ("collegeName", "学院"), ("subjectName", "专业"), ("className", "班级"),
            ("classTeacherName", "班主任"), ("counselorName", "辅导员"), ("dorm", "寝室"),
          ])
      }
      NavigationLink("近期证件照") { PhotosList() }
      NavigationLink("综合测评") { Records(.assessment) }
    }.navigationTitle("学生画像").privacySensitive()
  }
}
struct PhotosList: View {
  var body: some View {
    List {
      Query(student: .photos) { values in
        Rows(values, empty: "暂时没有证件照") { item in
          if let data = Data(base64Encoded: item.field("base64")), let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
              .accessibilityLabel("证件照")
          } else if let url = SchoolWeb.address(
            "https://xuegong.jhc.cn/cloud/" + item.field("url")), !item.field("url").isEmpty
          {
            WebEntry(name: "查看证件照", url: url)
          } else {
            Text("该照片暂无法显示")
          }
        }
      }
    }.navigationTitle("证件照").privacySensitive()
  }
}

struct CreditHistory: View {
  @State private var refresh = 0
  var body: some View {
    List { CreditSections(refresh: refresh) }
      .navigationTitle("活动积分").refreshable { refresh += 1 }
  }
}

struct CreditSections: View {
  @Environment(\.campusTheme) private var theme
  let refresh: Int
  @State private var year = CampusTime.calendar.component(.year, from: Date())
  @State private var page = 1
  var body: some View {
    Section {
      Query(.points, refresh: refresh) { item in
        LabeledContent("活动总分", value: item.field("grades", item.field("totalGrades", "—")))
          .font(.title3.bold()).monospacedDigit()
      }
      Picker("统计年度", selection: $year) {
        ForEach(Array((2000...CampusTime.calendar.component(.year, from: Date())).reversed()), id: \.self) {
          Text(String($0)).tag($0)
        }
      }.onChange(of: year) { _, _ in page = 1 }
      Query(student: .creditRank(year), refresh: refresh) { ranks in
        HStack(alignment: .top) {
          rank("班级", ranks.field("classRank"))
          rank("学院", ranks.field("collegeRank"))
          rank("学校", ranks.field("schoolRank"))
        }.padding(.vertical, 6)
      }
    }
    Section("年度加分明细") {
      Query(student: .credit(year, page), refresh: refresh) { data in
        LabeledContent("年度合计", value: data.field("totalGrades", "—"))
        let list = data["itemVoList"]
        Rows(list, empty: "本年度暂无加分记录") { item in
          HistoryLine(item.field("activityName", "活动"), item.joined("activityCategory", "type", "createTime"),
                      item.field("grades", "—"), tone: theme.color)
        }
        if page > 1 || list.morePages(after: page) {
          Pages(number: $page, next: list.morePages(after: page))
        }
      }
    }
  }
  private func rank(_ name: String, _ value: String) -> some View {
    VStack(spacing: 5) {
      Text(name + "排名").font(.caption).foregroundStyle(.secondary)
      Text((Int(value) ?? 0) > 0 ? value : "—").font(.title3.bold()).monospacedDigit()
    }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
  }
}

struct MyClubs: View {
  @State private var selection = ClubSection.created
  @State private var pages: [ClubSection: Int] = [:]
  @State private var refresh = 0
  @Environment(\.dynamicTypeSize) private var size
  var body: some View {
    let page = pages[selection] ?? 1
    List {
      if size.isAccessibilitySize { picker.pickerStyle(.menu) }
      else { picker.pickerStyle(.segmented).listRowInsets(EdgeInsets()) }
      Section {
        Query(student: .clubList(page, selection), refresh: refresh) { list in
          Rows(list, empty: "暂无\(selection.rawValue)记录") { row in
            HStack(spacing: 12) {
              ClubMark(club: row)
              switch selection {
              case .created, .joined:
                Line(row.field("name", "社团"), row.joined("category", "leaderName", "teacher"))
              case .applied:
                Line(row.field("organizationName", "社团"), row.joined("category", "createTime"), row.clubStatus)
              case .received:
                Line(row.field("name", "申请人"), row.joined("organizationName", "collegeName", "className", "createTime"),
                     row.clubStatus)
              }
            }
          }
          if page > 1 || list.morePages(after: page) {
            Pages(number: Binding(get: { page }, set: { pages[selection] = $0 }),
                  next: list.morePages(after: page))
          }
        }
      } footer: {
        if selection == .received { Text("仅显示学校允许你查看的入社申请。") }
      }
    }
    .navigationTitle("我的社团")
    .refreshable { pages[selection] = 1; refresh += 1 }
  }
  private var picker: some View {
    Picker("社团记录", selection: $selection) {
      ForEach(ClubSection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
    }
  }
}

struct DormState: View {
  @EnvironmentObject private var session: Session
  @State private var remark = ""
  var body: some View {
    Query(student: .dorm) { row in
      let status = row.field("status")
      LabeledContent("学校住宿记录", value: status.isEmpty ? "暂无信息" : status)
      if !row.field("remark").isEmpty { Text(row.field("remark")) }
      if ["未归", "异常返校", "24小时未出现"].contains(status) && !session.isDemo {
        TextField("填写异常说明", text: $remark, axis: .vertical)
        ConfirmAction("提交说明", detail: remark) { try await session.perform(.dormNote(remark)) }
          .disabled(remark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
  }
}

struct CardSecurity: View {
  @EnvironmentObject private var session: Session
  @State private var code = ""
  @State private var retry = Date.distantPast
  @State private var alert = ""
  @State private var refresh = 0
  @State private var confirm = false
  var body: some View {
    Form {
      Section {
        Query(.wallet, refresh: refresh) { card in
          let state = card.field("accStatusNum")
          let lost = state == "1"
          LabeledContent("当前卡状态", value: lost ? "有效" : state.isEmpty ? "未确认" : "失效")
          if session.isDemo {
            Text("离线体验不发送短信，也不变更卡状态。")
          } else if !state.isEmpty {
            TextField("4 位验证码", text: $code).textContentType(.oneTimeCode).keyboardType(.numberPad)
            TimelineView(.periodic(from: .now, by: 1)) { time in
              let left = max(0, Int(ceil(retry.timeIntervalSince(time.date))))
              Button(left > 0 ? "\(left) 秒后可重发" : "发送短信验证码") { confirm = true }
                .disabled(session.writing || left > 0)
            }
            if !alert.isEmpty { Text(alert).font(.callout) }
            ConfirmAction(
              lost ? "挂失校园卡" : "解除挂失", detail: lost ? "挂失将使校园卡失效，确认继续？" : "恢复校园卡使用前，请确认卡片在本人手中。",
              success: "请求已受理，请重新查询卡状态。"
            ) {
              let current = try await session.load(.wallet)
              guard current.field("accStatusNum") == state else { throw CampusError.refused }
              try await session.perform(.card(lost, code))
              code = ""
            }.disabled(code.count != 4)
          }
        }.id(refresh)
        Button("重新查询卡状态") {
          code = ""
          refresh += 1
        }.disabled(session.writing)
      } footer: {
        Text("如卡片已丢失，请尽快向学校核实挂失状态。")
      }
    }.navigationTitle("挂失与解挂")
      .alert("向校园卡预留手机发送验证码？", isPresented: $confirm) {
        Button("取消", role: .cancel) {}
        Button("发送") {
          retry = Date().addingTimeInterval(60)
          Task {
            do {
              try await session.perform(.sendCardCode)
              alert = "已请求发送短信。"
            } catch { alert = "发送结果未确认，请查看短信或联系学校。" }
          }
        }
      }
  }
}

struct ActivityRating: View {
  let id: String
  @EnvironmentObject private var session: Session
  @State private var scores = [0, 0, 0]
  @State private var note = ""
  private let labels = ["内容设计的针对性和实用性", "活动准备与现场氛围", "整体评价"]
  var body: some View {
    Form {
      ForEach(labels.indices, id: \.self) { i in
        Section(labels[i]) {
          Picker(labels[i], selection: $scores[i]) {
            Text("未选").tag(0)
            ForEach(1...5, id: \.self) { v in Text("\(v) 分").tag(v) }
          }.pickerStyle(.segmented)
        }
      }
      TextField("改善建议（选填）", text: $note, axis: .vertical)
      ConfirmAction("提交评价", detail: scores.map { "\($0) 分" }.joined(separator: " · ")) {
        try await session.perform(.rating(id, scores[0], scores[1], scores[2], note))
      }.disabled(scores.contains(0))
    }.navigationTitle("活动评价")
  }
}
