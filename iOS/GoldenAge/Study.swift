import JinnianCore
import SwiftUI

struct WeekContent<Content: View>: View {
  @EnvironmentObject private var alerts: CourseAlerts
  let week: TimetableWeek
  let refresh: Int
  let content: ([Lesson]) -> Content
  init(_ week: TimetableWeek, refresh: Int, @ViewBuilder content: @escaping ([Lesson]) -> Content) {
    self.week = week
    self.refresh = refresh
    self.content = content
  }
  var body: some View {
    Query(
      .week,
      ["startDate": CampusTime.format(week.monday), "endDate": CampusTime.format(week.sunday)],
      refresh: refresh
    ) { value in
      if let lessons = try? Lesson.week(value, monday: week.monday) {
        content(lessons).onAppear { alerts.received(lessons, starting: week.monday) }
      } else {
        Label("课表数据不完整，下拉可重新加载。", systemImage: "exclamationmark.circle")
      }
    }
  }
}

private struct CampusRoof: Shape {
  func path(in rect: CGRect) -> Path {
    let w = rect.width
    let h = rect.height
    var p = Path()
    p.move(to: CGPoint(x: 0, y: h))
    let points: [(CGFloat, CGFloat)] = [
      (0, 0.89), (0.33, 0.73), (0.51, 0.79), (0.81, 0.51), (1, 0.62), (1, 1),
    ]
    for (x, y) in points {
      p.addLine(to: CGPoint(x: w * x, y: h * y))
    }
    p.closeSubpath()
    for i in 0..<6 {
      p.addRect(
        CGRect(x: w * (0.62 + CGFloat(i) * 0.066), y: h * 0.8, width: w * 0.029, height: h * 0.2))
    }
    return p
  }
}

struct TodayView: View {
  @Environment(\.campusTheme) private var theme
  @EnvironmentObject private var session: Session
  @State private var scanning = false
  @State private var showEmergency = false
  @State private var refresh = 0
  @AppStorage("richHome") private var rich = false
  @Environment(\.scenePhase) private var phase
  @AppStorage("courseAdvance") private var advance = 15

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        HStack(spacing: 12) {
          CampusHeader(refresh: refresh)
          HStack(spacing: 10) {
            Button {
              showEmergency = true
            } label: {
              Image(systemName: "light.beacon.max.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.red)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .campusGlass(.red)
            .accessibilityLabel("CALL！")

            Button {
              scanning = true
            } label: {
              Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 27, weight: .semibold))
                .foregroundStyle(theme.color)
                .frame(width: 58, height: 58)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .campusGlass(theme.color)
            .accessibilityLabel("扫一扫")
            .accessibilityHint("打开全屏扫码，从上往下滑退出")
          }
          .fullScreenCover(isPresented: $showEmergency) {
            EmergencyAlert()
              .presentationBackground(.clear)
          } message: {
            Text("""
            校园报警电话
            
            固定电话
            0579-82232110
            手机短号（移动、联通）
            666110


            附属医院急诊电话

            固定电话
            0579-89163755
            手机短号（移动、联通）
            666120
            """)
          }
        }.padding(.top, 8)
        TimelineView(.everyMinute) { time in
          if let week = TimetableWeek(containing: time.date, timeZone: CampusTime.zone) {
            WeekContent(week, refresh: refresh) { lessons in
              let daily = lessons.filter { $0.day == CampusTime.format(time.date) }
              let next = daily.first { (CourseWindow($0)?.end ?? .distantPast) > time.date }
              NavigationLink {
                Timetable()
              } label: {
                hero(next, at: time.date, count: daily.count)
              }.buttonStyle(.plain)
            }
          }
        }
        HomeLinks(rich: rich)
        if rich { HomeBalances(refresh: refresh) }
        VStack(alignment: .leading, spacing: 10) {
          Query(.channels, refresh: refresh) { data in
            if let channels = try? data.rows() {
              if let channel = channels.first(where: {
                $0.field("appName").trimmingCharacters(in: .whitespacesAndNewlines) == "系统消息"
                  && !$0.field("id").isEmpty && $0.field("id") != "2"
              }) ?? (session.isDemo ? channels.first : nil) {
                section("最新消息") { Inbox(channel: channel) }
                Query(.inbox, ["appId": channel.field("id"), "currentPage": "1",
                               "pageSize": rich ? "4" : "1"], refresh: refresh) { list in
                  Rows(list, empty: "暂无新消息") { item in
                    NavigationLink { MessageDetail(item: item) } label: {
                      Line(item.field("msgOverview", "查看通知"), item.joined("appName", "createTime"))
                    }.buttonStyle(.plain)
                    Divider()
                  }
                }
              } else {
                Text("暂无系统消息").foregroundStyle(.secondary)
              }
            } else {
              Text("无法读取消息分类").foregroundStyle(.secondary)
            }
          }
        }
        if rich {
          VStack(alignment: .leading, spacing: 10) {
            section("校园活动") { Events() }
            Query(.events, ["currentPage": "1", "pageSize": "5"], refresh: refresh) { data in
              Rows(data, empty: "最近还没有活动") { event in
                EventLink(row: event).buttonStyle(.plain)
                Divider()
              }
            }
          }
        }
      }.padding(.horizontal, 20).padding(.bottom, 22).frame(maxWidth: 680)
    }
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: phase) { _, value in
      if value == .active { refresh += 1 }
    }
    .toolbar(.hidden, for: .navigationBar)
    .fullScreenCover(isPresented: $scanning) { ScannerView() }
    .refreshable { refresh += 1 }
  }
  private func section<Destination: View>(
    _ title: String, @ViewBuilder destination: () -> Destination
  ) -> some View {
    NavigationLink(destination: destination()) {
      HStack {
        HStack(spacing: 6) {
          Text(title).font(.title3.bold())
          Image(systemName: "chevron.right").font(.caption.bold())
        }
        .foregroundStyle(theme.color)
        .shadow(color: theme.color.opacity(0.22), radius: 3, y: 2)
        Spacer()
      }
    }.buttonStyle(.plain)
  }
  private func hero(_ lesson: Lesson?, at date: Date, count: Int) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("今日课表", systemImage: "calendar")
        Spacer()
        Text("共 \(count) 节")
      }.font(.subheadline.weight(.medium)).opacity(0.94)
      Spacer(minLength: 6)
      if let lesson {
        let window = CourseWindow(lesson)
        let current = window?.isCurrent(date) == true
        let soon = (window?.reminder(minutes: advance) ?? .distantFuture) <= date
        Label(current ? "正在上课" : soon ? "即将上课" : "下一节",
              systemImage: current ? "waveform" : "clock")
          .font(.subheadline.bold()).foregroundStyle(current ? Color.white : Color(red: 1, green: 0.88, blue: 0.60))
        Text(lesson.title).font(.title.bold())
        Label("\(lesson.start) – \(lesson.end)　\(lesson.room)", systemImage: "clock").font(
          .callout.monospacedDigit())
      } else {
        Text(count == 0 ? "今天没有课" : "今天的课都结束了").font(.title.bold())
        Label("查看整周课表", systemImage: "calendar")
      }
    }
    .padding(22).frame(maxWidth: .infinity, minHeight: 184, alignment: .leading).foregroundStyle(
      .white
    )
    .background {
      ZStack(alignment: .topTrailing) {
        LinearGradient(
          colors: theme.cardColors, startPoint: .bottomLeading, endPoint: .topTrailing)
        Circle().fill(Color(red: 1, green: 0.86, blue: 0.61)).frame(width: 47, height: 47).padding(
          .top, 58
        ).padding(.trailing, 28).opacity(0.23)
        CampusRoof().fill(.white.opacity(0.075), style: FillStyle(eoFill: true))
      }
    }.clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
  }
}

struct Timetable: View {
  @EnvironmentObject private var session: Session
  @State private var signingLesson: Lesson?
  @State private var quickSubmitted = false
  @Environment(\.campusTheme) private var theme
  @State private var day = Date()
  @State private var refresh = 0
  @Environment(\.dynamicTypeSize) private var type
  private let cal = CampusTime.calendar
  var body: some View {
    List {
      if let week = TimetableWeek(containing: day, timeZone: CampusTime.zone) {
        Section {
          HStack {
            Button {
              move(-7)
            } label: {
              Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }.accessibilityLabel("上一周")
            Spacer()
            VStack(spacing: 4) {
              Text(CampusTime.format(day, "yyyy年 M月")).font(.headline)
              Query(.calendar, refresh: refresh) { value in
                if let zc = Lesson.label(value, monday: week.monday) {
                  Text("第 \(zc) 教学周").font(.caption).foregroundStyle(.secondary)
                }
              }
            }
            Spacer()
            Button {
              move(7)
            } label: {
              Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }.accessibilityLabel("下一周")
          }.buttonStyle(.borderless)
          let cols = type.isAccessibilitySize ? 3 : 7
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: cols), spacing: 8
          ) {
            ForEach(1...7, id: \.self) { i in
              if let date = week.day(at: i) {
                let chosen = cal.isDate(day, inSameDayAs: date)
                Button {
                  day = date
                } label: {
                  VStack(spacing: 8) {
                    Text(["一", "二", "三", "四", "五", "六", "日"][i - 1]).font(.caption)
                    Text(cal.isDateInToday(date) ? "今" : CampusTime.format(date, "d"))
                      .font(.body.monospacedDigit().bold())
                       .foregroundStyle(cal.isDateInToday(date) ? Color.pink : (chosen ? Color(uiColor: .systemBackground) : Color.primary))
                  }.frame(maxWidth: .infinity).padding(.vertical, 10)
                    .foregroundStyle(chosen ? Color(uiColor: .systemBackground) : Color.primary)
                    .background(chosen ? theme.color : Color.clear, in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel(CampusTime.format(date, "M月d日 EEEE"))
                  .accessibilityAddTraits(chosen ? .isSelected : [])
              }
            }
          }.listRowInsets(EdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6))
        }
        Section(CampusTime.format(day, "M月d日 EEEE")) {
          WeekContent(week, refresh: refresh) { all in
            let daily = all.filter { $0.day == CampusTime.format(day) }
            if daily.isEmpty { ContentUnavailableView("这一天没有课", systemImage: "cup.and.saucer") }
            ForEach(daily) { item in
              NavigationLink { LessonDetail(item: item) } label: {
                CourseLine(item: item)
              }
              .accessibilityIdentifier("timetable.lesson")
              .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if item.canSign && !session.writing {
                  Button {
                    quickSubmitted = false
                    signingLesson = item
                  } label: {
                    Label("签到", systemImage: "checkmark.circle.fill")
                  }
                  .tint(.green)
                }
              }
            }
          }
        }
      }
    }.navigationTitle("课表").refreshable { refresh += 1 }
      .modifier(SignWindow(lesson: $signingLesson, submitted: $quickSubmitted))
      .toolbar {
      if !cal.isDateInToday(day) {
        ToolbarItem(placement: .topBarTrailing) {
          Button("今天") { day = Date() }
        }

        if #available(iOS 26.0, *) {
          ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
      }

      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink { Records(.attendance) } label: {
          Label("考勤历史", systemImage: "clock.arrow.circlepath")
        }.accessibilityIdentifier("timetable.history")
      }
      }
  }
  private func move(_ n: Int) { if let d = cal.date(byAdding: .day, value: n, to: day) { day = d } }
}

struct LessonDetail: View {
  let item: Lesson
  var body: some View {
    List {
      Section(item.title) {
        LabeledContent("日期", value: item.day)
        LabeledContent("时间", value: "\(item.start) – \(item.end)")
        LabeledContent("教室", value: item.room)
        if !item.teacher.isEmpty { LabeledContent("老师", value: item.teacher) }
        if !item.group.isEmpty { LabeledContent("班级", value: item.group) }
        if !item.periods.isEmpty { LabeledContent("节次", value: item.periods) }
      }
      CourseSign(lesson: item)
      NavigationLink("考勤历史") { FeaturePage(feature: .attendance) }
    }.navigationTitle("课程详情")
  }
}

private struct CourseLine: View {
  let item: Lesson
  var body: some View {
    TimelineView(.everyMinute) { time in
      let current = CourseWindow(item)?.isCurrent(time.date) == true
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 5) {
          Text(item.start).bold()
          Text(item.end).foregroundStyle(.secondary)
        }.monospacedDigit().fixedSize()
        Capsule().fill(current ? Color.blue : Color.secondary.opacity(0.3)).frame(width: 3, height: 44)
        VStack(alignment: .leading, spacing: 0) {
          if current {
            Label("正在上课", systemImage: "waveform")
              .font(.caption.bold()).foregroundStyle(Color.blue)
          }
          Line(item.title, [item.room, item.teacher].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        Spacer(minLength: 0)
      }
      .padding(.vertical, 4)
      .background(Color.blue.opacity(current ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 12))
    }
  }
}

struct Grades: View {
  @State private var term = 0
  @State private var refresh = 0
  var body: some View {
    List {
      Query(.terms, refresh: refresh) { data in
        if let terms = data.array, !terms.isEmpty {
          if terms.allSatisfy({
            !$0.field("academicYear").isEmpty && !$0.field("academicTerm").isEmpty
          }) {
            Picker("学期", selection: $term) {
              ForEach(terms.indices, id: \.self) { i in
                Text("\(terms[i].field("academicYear")) 第 \(terms[i].field("academicTerm")) 学期")
                  .tag(i)
              }
            }
            if terms.indices.contains(term) {
              let selected = terms[term]
              Section("课程成绩") {
                Query(
                  .scores,
                  ["xn": selected.field("academicYear"), "xq": selected.field("academicTerm")],
                  refresh: refresh
                ) { scores in
                  Rows(scores, empty: "本学期暂无成绩") { item in
                    if let grade = try? Grade(item) {
                      Line(grade.course, "", grade.result)
                    } else {
                      Text("有一条成绩无法识别")
                    }
                  }
                }
              }
            }
          } else {
            Text("学期信息不完整，请下拉刷新。")
          }
        } else if data == .null || data.array != nil {
          Text("学校暂未提供学期")
        } else {
          Text("学期格式异常")
        }
      }
    }.navigationTitle("成绩").refreshable {
      term = 0
      refresh += 1
    }
  }
}
private extension View {
  @ViewBuilder
  func campusGlass(_ color: Color) -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffect(
        .regular.tint(color.opacity(0.16)).interactive(),
        in: Circle()
      )
    } else {
      self
        .background(.ultraThinMaterial, in: Circle())
        .background(color.opacity(0.12), in: Circle())
        .overlay {
          Circle()
            .stroke(.white.opacity(0.35), lineWidth: 0.8)
        }
    }
  }
}
private struct EmergencyAlert: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    ZStack {
      Color.black.opacity(0.28)
        .ignoresSafeArea()
        .onTapGesture { dismiss() }

      VStack(spacing: 0) {
        VStack(spacing: 16) {
          Text("校园报警电话")
            .font(.headline)

          phone("固定电话", "0579-82232110", .red)
          phone("手机短号（移动、联通）", "666110", .red)

          Divider()

          Text("附属医院急诊电话")
            .font(.headline)

          phone("固定电话", "0579-89163755", .green)
          phone("手机短号（移动、联通）", "666120", .green)
        }
        .padding(24)

        Divider()

        Button("我知道了") {
          dismiss()
        }
        .font(.headline)
        .frame(maxWidth: .infinity)
        .frame(height: 52)
      }
      .frame(width: 300)
      .background(.regularMaterial, in:
        RoundedRectangle(cornerRadius: 28, style: .continuous)
      )
      .shadow(color: .black.opacity(0.12), radius: 24)
    }
  }

  private func phone(
    _ title: String,
    _ number: String,
    _ color: Color
  ) -> some View {
    VStack(spacing: 4) {
      Text(title)
        .font(.subheadline)
        .foregroundStyle(.secondary)

      Link(number, destination: URL(string: "tel:\(number)")!)
        .font(.system(size: 22, weight: .semibold, design: .rounded))
        .foregroundStyle(color)
    }
  }
}
