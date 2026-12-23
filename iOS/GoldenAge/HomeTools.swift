import JinnianCore
import SwiftUI

extension Feature {
  static let smallDefaults = "阳光体育,社团,图书馆,考勤,活动积分,电费"
  static func homeItems(_ stored: String, small: Bool) -> [Feature] {
    var items = [Feature]()
    for item in selected(stored) + selected(small ? smallDefaults : defaults) {
      if !items.contains(item) { items.append(item) }
    }
    return Array(items.prefix(small ? 6 : 4))
  }
  var shortTitle: String {
    switch self {
    case .sport: return "阳光长跑"
    case .clubs: return "社团活动"
    case .library: return "座位预约"
    case .attendance: return "考勤历史"
    case .power: return "宿舍电费"
    default: return rawValue
    }
  }
  func hue(_ fallback: Color) -> Color {
    switch self {
    case .timetable, .attendance, .library: return .blue
    case .grades, .events, .clubs: return .indigo
    case .leave, .agenda: return .teal
    case .sport, .points, .power: return .orange
    default: return fallback
    }
  }
}

struct HomeLinks: View {
  @Environment(\.campusTheme) private var theme
  let rich: Bool
  @AppStorage("shortcuts") private var pinned = Feature.defaults
  @AppStorage("smallShortcuts") private var small = Feature.smallDefaults
  @State private var expanded = false
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    VStack(spacing: 14) {
      grid(false)
      HStack {
        if rich {
          Text("常用服务").font(.headline)
        } else {
          Button {
            expanded.toggle()
          } label: {
            HStack(spacing: 6) {
              Text("常用服务").font(.headline)
              Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.bold())
            }.frame(minHeight: 44)
          }.foregroundStyle(.primary).accessibilityValue(expanded ? "展开" : "收起")
            .accessibilityIdentifier("home.expand")
        }
        Spacer()
        NavigationLink { Shortcuts() } label: {
          Label("编辑", systemImage: "slider.horizontal.3").font(.subheadline).frame(minHeight: 44)
        }.accessibilityIdentifier("home.edit")
      }
      if rich || expanded { grid(true) }
    }
  }

  private func grid(_ compact: Bool) -> some View {
    let count = type.isAccessibilitySize ? (compact ? 1 : 2) : (compact ? 3 : 4)
    return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: count), spacing: 10) {
      ForEach(Feature.homeItems(compact ? small : pinned, small: compact)) { item in
        let title = compact ? item.shortTitle : item.rawValue
        let hue = item.hue(theme.color)
        NavigationLink {
          if item == .wallet { Wallet(direct: true) }
          else if compact && item == .library { Library(reserving: true) }
          else { FeaturePage(feature: item) }
        } label: {
          if compact {
            VStack(spacing: 7) {
              Image(systemName: item.icon).font(.title3).foregroundStyle(hue)
              Text(title).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 76)
            .padding(.vertical, 4)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
          } else {
            VStack(spacing: 9) {
              Image(systemName: item.icon).font(.title2).foregroundStyle(hue)
                .frame(width: 52, height: 52)
                .background(hue.opacity(0.11), in: RoundedRectangle(cornerRadius: 17))
              Text(title).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity, minHeight: 72)
          }
        }.buttonStyle(.plain).accessibilityLabel(title)
      }
    }
  }
}

struct Shortcuts: View {
  @AppStorage("shortcuts") private var pinned = Feature.defaults
  @AppStorage("smallShortcuts") private var small = Feature.smallDefaults
  @AppStorage("richHome") private var rich = false
  @AppStorage("localWeather") private var localWeather = false
  @AppStorage("homeBalance") private var balance = false
  @AppStorage("homeElectric") private var electric = false
  var body: some View {
    List {
      Section("首页模式") {
        Picker("首页模式", selection: $rich) {
          Text("精简").tag(false)
          Text("丰富").tag(true)
        }.pickerStyle(.segmented)
        if rich {
          Toggle("显示校园卡余额", isOn: $balance)
          Toggle("显示宿舍余量", isOn: $electric)
        }
      }
      Section {
        Toggle("使用所在地区天气", isOn: $localWeather)
        Link("天气数据 · Open-Meteo", destination: URL(string: "https://open-meteo.com/")!)
      } footer: {
        Text("默认使用金华校区。开启后会向 Open-Meteo 发送约到 0.1 度的经纬度，无法定位时使用校区天气。")
      }
      LinkEditor(small: false, stored: $pinned)
      LinkEditor(small: true, stored: $small)
    }
    .navigationTitle("首页常用")
    .toolbar { EditButton() }
  }
}

private struct LinkEditor: View {
  let small: Bool
  @Binding var stored: String
  private var items: [Feature] { Feature.homeItems(stored, small: small) }
  private func save(_ values: [Feature]) { stored = values.map(\.rawValue).joined(separator: ",") }
  var body: some View {
    Section {
      ForEach(items, id: \.self) { item in
        Menu {
          ForEach(Feature.allCases.filter { !items.contains($0) }) { replacement in
            Button(small ? replacement.shortTitle : replacement.rawValue, systemImage: replacement.icon) {
              save(items.map { $0 == item ? replacement : $0 })
            }
          }
        } label: {
          HStack {
            Label(small ? item.shortTitle : item.rawValue, systemImage: item.icon)
            Spacer()
            Image(systemName: "chevron.up.chevron.down").font(.caption)
          }
        }
      }.onMove { source, index in
        var next = items
        next.move(fromOffsets: source, toOffset: index)
        save(next)
      }
    } header: {
      Text(small ? "六个小按钮" : "四个大按钮")
    } footer: {
      Button(small ? "恢复默认小按钮" : "恢复默认大按钮") {
        stored = small ? Feature.smallDefaults : Feature.defaults
      }.frame(minHeight: 44)
    }
  }
}

struct HomeBalances: View {
  @EnvironmentObject private var session: Session
  @AppStorage("homeBalance") private var balance = false
  @AppStorage("homeElectric") private var electric = false
  let refresh: Int
  var body: some View {
    if balance || electric {
      VStack(spacing: 12) {
        if balance {
          Query(.wallet, refresh: refresh) { account in
            LabeledContent("校园卡余额", value: CardHistory.balance(account.field("balance")))
          }
        }
        if electric {
          if let room = session.homeRoom {
            Query(.power, room, refresh: refresh) { data in
              LabeledContent("宿舍余量", value: data.field("rest", data.text.isEmpty ? "—" : data.text))
            }
          }
          NavigationLink(session.homeRoom == nil ? "选择宿舍查看余量" : "更换宿舍") { PowerLevel() }
        }
      }.monospacedDigit().privacySensitive()
    }
  }
}
