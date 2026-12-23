import JinnianCore
import PhotosUI
import SwiftUI

struct LeaveCenter: View {
  @State private var expanded = true
  @State private var page = 1
  @State private var refresh = 0
  @EnvironmentObject private var session: Session

  var body: some View {
    List {
      Section {
        NavigationLink { RequestForm(kind: 1) } label: {
          Label("新建请假", systemImage: "plus.circle.fill").font(.headline).padding(.vertical, 12)
        }
        if !session.isDemo {
          WebEntry(name: "官方请假记录", url: SchoolWeb.leaveRecords)
        }
      }
      Section {
        Button {
          withAnimation { expanded.toggle() }
        } label: {
          HStack {
            Label("请假记录与销假", systemImage: "list.bullet.rectangle")
            Spacer()
            Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
          }.font(.headline).padding(.vertical, 12).contentShape(Rectangle())
        }.accessibilityValue(expanded ? "已展开" : "已收起")
      }
      if expanded {
        let fields = pageFields(page).merging(["status": "30", "configId": "1"]) { _, new in new }
        Query(.submitted, fields, refresh: refresh + session.revision) { data in
          DatedRecords(data: data, weekly: true) { row in
            NavigationLink { TaskInfo(id: row.field("id"), fromLeave: true) } label: {
              let form = row["dataMap"]
              let dates = form.joined("start_time", "end_time")
              Line(form.field("reason", row.field("title", "请假申请")),
                   dates.isEmpty ? row.field("createTime") : dates, row.taskStatus)
            }.disabled(row.field("id").isEmpty)
          }
          Pages(number: $page, next: ((try? data.rows().count) ?? 0) >= 20)
        }
      }
    }.navigationTitle("请假").refreshable {
      page = 1
      refresh += 1
    }
  }
}

struct RequestForm: View {
  let kind: Int
  @EnvironmentObject private var session: Session
  @State private var leave: Leave = {
    var value = Leave()
    value.destination = LeaveRegion().text
    return value
  }()
  @State private var region = LeaveRegion()
  @State private var choosingRegion = false
  @State private var address = ""
  @State private var location = ""
  @State private var topic = "学业咨询"
  @State private var selected: [PhotosPickerItem] = []
  @State private var uploading = false
  @State private var locked = false
  private var title: String { ["", "请假", "报修", "咨询", "投诉建议"][kind] }
  private var issue: String? {
    if kind == 1 { return leave.issue(hasAttachment: !selected.isEmpty) }
    if kind == 2 && (address.isEmpty || location.isEmpty) { return "请填写报修地点和详细位置。" }
    if leave.remark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请填写内容。" }
    return nil
  }
  private var summary: String {
    let info =
      kind == 1
      ? "\(leave.reason) · \(leave.destination)\n\(CampusTime.format(leave.start,"M月d日 HH:mm")) 至 \(CampusTime.format(leave.end,"M月d日 HH:mm"))"
      : [title, address, location].joined(separator: " ")
    return "\(info)\n\(leave.remark)\n附件 \(selected.count) 张"
  }
  var body: some View {
    Form {
      Group {
        if kind == 1 {
          Section("请假事项") {
            Picker("类型", selection: $leave.reason) {
              ForEach(Leave.reasons, id: \.self) { Text($0).tag($0) }
            }
            Button { choosingRegion = true } label: {
              LabeledContent("去向") {
                HStack(spacing: 6) {
                  Text(leave.destination)
                  Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
              }
            }
            .accessibilityIdentifier("leave.region")
            .sheet(isPresented: $choosingRegion) {
              RegionChooser(selection: region) { choice in
                region = choice
                leave.destination = choice.text
              }
            }
            Picker("期间住校", selection: $leave.dorm) {
              Text("请选择").tag("")
              Text("是").tag("是")
              Text("否").tag("否")
            }
          }
          Section("北京时间") {
            DatePicker("开始", selection: $leave.start)
            DatePicker("结束", selection: $leave.end)
          }
        } else if kind == 2 {
          Query(.addresses) { data in
            Picker("报修地点", selection: $address) {
              Text("请选择").tag("")
              ForEach(data.array ?? [], id: \.textForAddress) { item in
                Text(item.textForAddress).tag(item.textForAddress)
              }
            }
          }
          TextField("详细位置", text: $location)
        } else if kind == 3 {
          Picker("咨询类型", selection: $topic) {
            ForEach(["学业咨询", "心理咨询", "生活咨询", "其他咨询"], id: \.self) { Text($0).tag($0) }
          }
        } else {
          TextField("地点（选填）", text: $address)
        }
        Section {
          TextField("填写\(title)说明", text: $leave.remark, axis: .vertical).lineLimit(3...8)
          PhotosPicker(selection: $selected, maxSelectionCount: 4, matching: .images) {
            Label("选择图片 · \(selected.count)/4", systemImage: "paperclip")
          }
          if !selected.isEmpty { Button("清空附件", role: .destructive) { selected = [] } }
        } footer: {
          Text(kind == 1 ? "有课请上传任课老师同意证明。病假必须上传附件。确认后才会上传。" : "确认后上传所选图片，请检查隐私内容。")
        }
      }.disabled(locked || uploading)
      Section {
        if let issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
        ConfirmAction("提交\(title)", detail: summary) { try await submit() }.disabled(issue != nil)
        NavigationLink("查看我发起的记录") { TasksView(kind: kind) }.disabled(uploading)
      }
    }.navigationTitle(title).navigationBarBackButtonHidden(uploading)
  }
  @MainActor private func submit() async throws {
    guard issue == nil, !locked, !uploading else { throw CampusError.busy }
    uploading = true
    defer { uploading = false }
    let epoch = session.generation
    var names = [String]()
    for item in selected {
      guard let bytes = try await item.loadTransferable(type: Data.self),
        let photo = UIImage(data: bytes), let data = photo.jpegData(compressionQuality: 0.76),
        data.count <= 5_000_000
      else { throw AttachmentIssue() }
      guard epoch == session.generation else { throw CancellationError() }
      let result = try await session.load(.upload, image: data)
      let name = result.field("name", result.text)
      guard !name.isEmpty else { throw CampusError.malformed }
      names.append(name)
    }
    var params: [String: Value] = [
      "remark": .string(leave.remark), "files": .list(names.map(Value.string)),
    ]
    if !address.isEmpty { params["address"] = .string(address) }
    if kind == 2 { params["location_details"] = .string(location) }
    if kind == 3 { params["type"] = .string(topic) }
    let payload: Value =
      kind == 1
      ? leave.body(files: names) : ["flowTaskId": .number(Decimal(kind)), "params": .map(params)]
    do {
      try await session.load(.apply, body: payload)
      locked = true
    } catch {
      locked = error as? CampusError == .unknownResult
      throw error
    }
  }
}
extension Value {
  fileprivate var textForAddress: String { field("area1") + "," + field("area2") }
}
private struct AttachmentIssue: LocalizedError {
  var errorDescription: String? { "附件读取失败或压缩后超过 5 MB，请更换图片。" }
}
struct TasksView: View {
  @EnvironmentObject private var session: Session
  var kind: Int? = nil
  @State private var submitted = true
  @State private var page = 1
  @State private var refresh = 0
  var body: some View {
    List {
      if kind == nil {
        Picker("类型", selection: $submitted) {
          Text("我发起").tag(true)
          Text("待处理").tag(false)
        }.pickerStyle(.segmented).onChange(of: submitted) { _, _ in page = 1 }
      }
      Query(submitted ? .submitted : .pending, params, refresh: refresh + session.revision) { data in
        Rows(data) { row in
          NavigationLink {
            TaskInfo(id: row.field("id"))
          } label: {
            Line(row.field("title", "办事记录"), row.joined("createTime", "applyName"), row.taskStatus)
          }.disabled(row.field("id").isEmpty)
        }
        Pages(number: $page, next: ((try? data.rows().count) ?? 0) >= 20)
      }
    }.navigationTitle(kind == nil ? "我的待办" : "我发起").refreshable {
      page = 1
      refresh += 1
    }
  }
  private var params: [String: String] {
    var p = pageFields(page)
    p["status"] = submitted ? "30" : "10"
    if let kind { p["configId"] = String(kind) }
    return p
  }
}
extension Value {
  fileprivate var taskStatus: String {
    let other = (Int(field("configId")) ?? 1) > 1
    if self["dataMap"]["is_remove"].yes { return "已销假" }
    switch field("status") {
    case "10": return other ? "处理中" : "审批中"
    case "20": return other ? "已完成" : "已通过"
    case "-10": return other ? "已终止" : "未通过"
    default: return field("status", "待核对")
    }
  }
}
private struct TaskInfo: View {
  let id: String
  var fromLeave = false
  @State private var withdrawn = false
  @State private var permissionChanged = false
  @EnvironmentObject private var session: Session
  @State private var refresh = 0
  var body: some View {
    List {
      if permissionChanged { Text("审批权限已变化，请核对最新进度。") }
      if withdrawn {
        Label(session.isDemo ? "本地模拟 · 申请已撤回" : "已提交撤回，请返回列表核对。", systemImage: "checkmark.circle")
      }
      Query(.detail, ["id": id], refresh: refresh) { info in
        if info == .null && withdrawn { Text("此申请已不在可查看的记录中。") }
        let data = info["dataMap"]
        if info != .null { Line(info.field("title", "申请"), info.field("createTime"), info.taskStatus) }
        Fields(
          data,
          [
            ("reason", "类别"), ("start_time", "开始"), ("end_time", "结束"), ("destination", "去向"),
            ("is_in_dorm", "住校"), ("type", "咨询类型"), ("address", "地点"), ("location_details", "详细位置"),
            ("remark", "说明"),
          ])
        if let steps = info["approveList"].array, !steps.isEmpty {
          Section("办理进度") {
            ForEach(steps.indices, id: \.self) { i in
              Line(steps[i].field("approveName"), steps[i].joined("opinion", "optionTime"))
            }
          }
        }
        let leave = info.field("configId", data.field("configId")) == "1"
        if !session.isDemo, !withdrawn, info != .null, fromLeave || leave,
           let url = SchoolWeb.leaveDetail(id: id) {
          WebEntry(name: "查看官方审批结果", url: url)
        }
        if !withdrawn && info.field("id") == id && leave
          && info.field("status") == "20" && info["isMine"].yes && !data["is_remove"].yes
        {
          ConfirmAction("销假", detail: data.joined("destination", "start_time", "end_time")) {
            try await session.load(.finishLeave, ["id": id])
          }
        }
        if !withdrawn && info.canWithdraw {
          Section {
            ConfirmAction("取消申请", detail: "确认撤回这份申请？\n" + data.joined("destination", "start_time", "end_time")) {
              // 审批可能在用户阅读详情时改变，提交前重新核对一次。
              let latest = try await session.load(.detail, ["id": id])
              guard latest.canWithdraw else {
                permissionChanged = true
                refresh += 1
                throw CampusError.refused
              }
              try await session.load(.withdrawLeave, ["id": id])
              withdrawn = true
              refresh += 1
            }.tint(.red)
          }
        }
      }.id(refresh)
    }.navigationTitle("办理详情").refreshable { refresh += 1 }
  }
}

private struct RegionChooser: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var type
  @State private var selection: LeaveRegion
  let commit: (LeaveRegion) -> Void

  init(selection: LeaveRegion, commit: @escaping (LeaveRegion) -> Void) {
    _selection = State(initialValue: selection)
    self.commit = commit
  }

  private static let provinces: [Province] = {
    guard let url = Bundle.main.url(forResource: "Regions", withExtension: "json"),
          let data = try? Data(contentsOf: url) else { return [] }
    return (try? JSONDecoder().decode([Province].self, from: data)) ?? []
  }()
  private var cities: [Province.City] {
    Self.provinces.first { $0.name == selection.province }?.cities ?? []
  }
  private var districts: [String] {
    cities.first { $0.name == selection.city }?.districts ?? []
  }
  private var province: Binding<String> {
    Binding(get: { selection.province }, set: { name in
      guard let first = Self.provinces.first(where: { $0.name == name })?.cities.first,
            let district = first.districts.first else { return }
      selection = LeaveRegion(name, first.name, district)
    })
  }
  private var city: Binding<String> {
    Binding(get: { selection.city }, set: { name in
      guard let first = cities.first(where: { $0.name == name })?.districts.first else { return }
      selection = LeaveRegion(selection.province, name, first)
    })
  }
  private var district: Binding<String> {
    Binding(get: { selection.district }, set: { name in
      if districts.contains(name) { selection = LeaveRegion(selection.province, selection.city, name) }
    })
  }
  private func wheel(_ title: String, _ names: [String], _ selected: Binding<String>) -> some View {
    Picker(title, selection: selected) {
      ForEach(names, id: \.self) { name in
        Text(name).lineLimit(1).minimumScaleFactor(0.52).tag(name)
      }
    }.frame(maxWidth: .infinity).clipped()
  }
  var body: some View {
    NavigationStack {
      ScrollView {
        if Self.provinces.isEmpty {
          ContentUnavailableView("地区数据未加载", systemImage: "map")
        } else {
          Text(selection.text).font(.headline).padding()
          if type.isAccessibilitySize {
            VStack {
              wheel("省份", Self.provinces.map(\.name), province)
              wheel("城市", cities.map(\.name), city)
              wheel("区县", districts, district)
            }.pickerStyle(.menu)
          } else {
            GeometryReader { geo in
              HStack(spacing: 0) {
                wheel("省份", Self.provinces.map(\.name), province).frame(width: geo.size.width / 3).clipped()
                wheel("城市", cities.map(\.name), city).frame(width: geo.size.width / 3).clipped()
                wheel("区县", districts, district).frame(width: geo.size.width / 3).clipped()
              }.pickerStyle(.wheel).labelsHidden()
            }.frame(height: 216)
          }
        }
      }
      .navigationTitle("选择去向").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { commit(selection); dismiss() }
            .disabled(!districts.contains(selection.district))
        }
      }
    }.presentationDetents([.medium, .large])
  }
}
