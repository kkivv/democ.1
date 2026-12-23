import ActivityKit
import BackgroundTasks
import JinnianCore
import SwiftUI

private typealias CourseActivity = Activity<CourseAttributes>
@MainActor final class CourseAlerts: ObservableObject {
  static let identifier = "dev.xiang.jinnian.alpha.course-refresh"
  @Published private(set) var status = ""
  @Published private(set) var revision = 0
  private var week: [Lesson]?
  private var monday: Date?

  func received(_ lessons: [Lesson], starting day: Date) {
    guard let current = TimetableWeek(containing: Date(), timeZone: CampusTime.zone),
          CampusTime.calendar.isDate(day, inSameDayAs: current.monday) else { return }
    week = lessons
    monday = day
    revision += 1
  }

  func clear() {
    week = nil
    monday = nil
    status = ""
  }

  static func stop() async {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    for activity in CourseActivity.activities {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
  }

  private static func scheduleCleanup() {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    let dates = CourseActivity.activities.map {
      $0.content.state.inClass ? $0.content.state.end : $0.content.state.start
    }
    if let boundary = dates.min() {
      let request = BGAppRefreshTaskRequest(identifier: identifier)
      request.earliestBeginDate = boundary
      try? BGTaskScheduler.shared.submit(request)
    }
  }

  // 后台刷新由系统调度。即使没有得到后台时间，下一次前台同步仍核对所有过期活动。
  static func advance() async {
    let now = Date()
    for activity in CourseActivity.activities {
      let state = activity.content.state
      if now >= state.end || (now >= state.start && !state.during) {
        await activity.end(nil, dismissalPolicy: .immediate)
      } else if !state.inClass && now >= state.start {
        let next = CourseAttributes.ContentState(course: state.course, room: state.room,
          start: state.start, end: state.end, during: true, inClass: true)
        await activity.update(ActivityContent(state: next, staleDate: state.end))
      }
    }
    scheduleCleanup()
  }

  func reconcile(minutes: Int, during: Bool) async {
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      status = "请在系统设置中允许实时活动。"
      await Self.stop()
      return
    }
    await Self.advance()
    guard !Task.isCancelled else { return }
    let now = Date()
    guard let week, let monday,
          let current = TimetableWeek(containing: now, timeZone: CampusTime.zone),
          CampusTime.calendar.isDate(monday, inSameDayAs: current.monday)
    else {
      status = "等待本周课表，回到首页可刷新。"
      return
    }
    let plans = CourseWindow.schedule(week, from: now, minutes: minutes)
      .filter { during || ($0.course.start > now && $0.fire < $0.course.start) }
    var wanted: [(CourseAttributes.ContentState, Date)] = []
    for plan in plans.prefix(5) {
      let lesson = plan.course
      if plan.fire > now {
        if #unavailable(iOS 26.0) { continue }
      }
      let state = CourseAttributes.ContentState(course: lesson.title, room: lesson.room,
        start: lesson.start, end: lesson.end, during: during, inClass: lesson.isCurrent(now))
      wanted.append((state, plan.fire))
    }
    for activity in CourseActivity.activities {
      if let i = wanted.firstIndex(where: {
        $0.0 == activity.content.state &&
          ($0.1 == activity.attributes.planned || ($0.1 <= now && activity.attributes.planned <= now))
      }) {
        wanted.remove(at: i)
      } else {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
      guard !Task.isCancelled else { return }
    }
    var limited = plans.count > 5
    for (state, fire) in wanted {
      guard !Task.isCancelled else { return }
      let attributes = CourseAttributes(planned: fire)
      let content = ActivityContent(state: state, staleDate: state.inClass ? state.end : state.start)
      do {
        if fire <= Date() {
          _ = try CourseActivity.request(attributes: attributes, content: content, pushType: nil)
        } else if #available(iOS 26.0, *) {
          let alert = AlertConfiguration(title: "课程提醒", body: "点按查看课程和教室", sound: .default)
          _ = try CourseActivity.request(attributes: attributes, content: content, pushType: nil,
                                          style: .standard, alertConfiguration: alert, start: fire)
        }
      } catch {
        limited = true
        break
      }
    }
    Self.scheduleCleanup()
    if #available(iOS 26.0, *) {
      status = limited ? "已优先安排最近课程。系统限制或签名可能影响部分提醒，回到应用可重新安排。"
        : plans.isEmpty ? "本周暂无待提醒课程。" : "已按本周课表安排提醒。"
    } else {
      status = "此系统仅能在应用打开时启动实时活动。"
    }
  }
}

struct CourseAlertDriver: ViewModifier {
  @EnvironmentObject private var session: Session
  @EnvironmentObject private var alerts: CourseAlerts
  @Environment(\.scenePhase) private var phase
  @AppStorage("courseAlerts") private var enabled = false
  @AppStorage("courseAdvance") private var minutes = 15
  @AppStorage("courseDuring") private var during = true

  func body(content: Content) -> some View {
    content.task(id: "\(session.mode)-\(phase)-\(enabled)-\(minutes)-\(during)-\(alerts.revision)") {
      guard session.mode != .starting else { return }
      if !enabled || session.mode == .guest || session.isDemo {
        if !session.isSignedIn || session.isDemo { alerts.clear() }
        await CourseAlerts.stop()
        return
      }
      guard phase == .active, session.mode == .campus else { return }
      while !Task.isCancelled {
        await alerts.reconcile(minutes: minutes, during: during)
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
      }
    }
  }
}

struct CourseAlertSettings: View {
  @EnvironmentObject private var alerts: CourseAlerts
  @EnvironmentObject private var session: Session
  @AppStorage("courseAlerts") private var enabled = false
  @AppStorage("courseAdvance") private var minutes = 15
  @AppStorage("courseDuring") private var during = true
  var body: some View {
    Form {
      Section {
        Toggle("灵动岛与锁屏提醒", isOn: $enabled)
        if enabled {
          Picker("提前提醒", selection: $minutes) {
            ForEach([5, 10, 15, 20, 30], id: \.self) { Text("\($0) 分钟").tag($0) }
          }
          Toggle("上课期间继续显示", isOn: $during)
        }
      } footer: {
        Text("提醒会在锁屏显示课名、教室和上课时间。打开应用可同步本周调课并安排后续课程。系统后台刷新可能延迟。")
      }
      if enabled {
        if session.isDemo { Text("体验模式不会创建真实提醒。") }
        else { Text(alerts.status.isEmpty ? "正在检查课表…" : alerts.status) }
      }
    }.navigationTitle("课程提醒")
  }
}
