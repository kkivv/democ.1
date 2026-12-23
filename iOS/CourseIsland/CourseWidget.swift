import ActivityKit
import SwiftUI
import WidgetKit

@main
struct CourseWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: CourseAttributes.self) { context in
      let view = CoursePresentation(context)
      HStack(spacing: 14) {
        Image(systemName: view.symbol).font(.title2).foregroundStyle(.teal)
        VStack(alignment: .leading, spacing: 3) {
          Text(view.state.course).font(.headline).lineLimit(1)
          Text(view.state.room).font(.subheadline).lineLimit(2)
          Text(view.state.range).font(.caption).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 4) {
          Text(view.label).font(.caption)
          view.countdown.font(.headline).frame(maxWidth: 86, alignment: .trailing)
        }
      }.padding().widgetURL(view.state.link)
    } dynamicIsland: { context in
      let view = CoursePresentation(context)
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label(view.label, systemImage: view.symbol).foregroundStyle(.mint).font(.subheadline)
        }
        DynamicIslandExpandedRegion(.trailing) {
          view.countdown.font(.headline).frame(width: 90)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(alignment: .leading, spacing: 5) {
            Text(view.state.course).font(.headline).lineLimit(2)
            Text(view.state.room).font(.subheadline).lineLimit(2)
            Text(view.state.range).font(.caption).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      } compactLeading: {
        Image(systemName: view.symbol).foregroundStyle(.mint)
      } compactTrailing: {
        view.countdown.font(.caption2.weight(.medium)).frame(width: 52)
      } minimal: {
        Image(systemName: view.symbol).foregroundStyle(.mint)
      }
      .widgetURL(view.state.link)
      .keylineTint(.mint)
    }
  }
}

private struct CoursePresentation {
  let state: CourseAttributes.ContentState
  let current: Bool
  let finished: Bool
  init(_ context: ActivityViewContext<CourseAttributes>) {
    let data = context.state
    state = data
    let now = Date()
    current = data.inClass || now >= data.start || context.isStale
    finished = now >= data.end || (context.isStale && data.inClass) || (current && !data.during)
  }
  var symbol: String { finished ? "checkmark.circle" : current ? "book.fill" : "bell.fill" }
  var label: String { finished ? "提醒结束" : current ? "距下课" : "距上课" }
  @ViewBuilder var countdown: some View {
    if finished { Text("已结束").font(.caption) }
    else {
      let deadline = current ? state.end : state.start
      Text(timerInterval: min(Date(), deadline)...deadline, countsDown: true)
        .monospacedDigit().multilineTextAlignment(.trailing).lineLimit(1).minimumScaleFactor(0.7)
    }
  }
}
