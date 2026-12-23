import AVFoundation
import JinnianCore
import PhotosUI
import SwiftUI
import Vision
import UIKit

struct CourseSign: View {
  let lesson: Lesson
  @EnvironmentObject private var session: Session
  @State private var signingLesson: Lesson?
  @State private var submitted = false

  var body: some View {
    Section {
      Button(submitted ? "请核对考勤记录" : "签到", systemImage: "checkmark.circle") {
        signingLesson = lesson
      }.disabled(!lesson.canSign || submitted || session.writing)
    } footer: {
      if !lesson.canSign { Text("学校未提供这节课的完整签到信息，请使用官方端。") }
    }
    .modifier(SignWindow(lesson: $signingLesson, submitted: $submitted))
  }
}

struct SignWindow: ViewModifier {
  @Binding var lesson: Lesson?
  @Binding var submitted: Bool
  @AppStorage("centeredCourseSign") private var centered = true

  func body(content: Content) -> some View {
    if centered {
      content.fullScreenCover(item: $lesson) { item in
        CourseSignForm(lesson: item, submitted: $submitted, centered: true)
          .presentationBackground(.clear)
      }
      .transaction(value: lesson?.id) { $0.disablesAnimations = true }
    } else {
      content.sheet(item: $lesson) { item in
        CourseSignForm(lesson: item, submitted: $submitted, centered: false)
      }
    }
  }
}

struct CourseSignForm: View {
  let lesson: Lesson
  @Binding var submitted: Bool
  let centered: Bool
  @EnvironmentObject private var session: Session
  @Environment(\.dismiss) private var dismiss
  @FocusState private var enteringCode: Bool
  @State private var code = ""
  @State private var scanned = false
  @State private var scanning = false
  @State private var message = ""
  @State private var busy = false
  @State private var success = false
  @State private var appeared = false
  @State private var failures = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Group {
      if centered { dialog } else { bottomForm }
    }
    .interactiveDismissDisabled(busy)
    .fullScreenCover(isPresented: $scanning, onDismiss: {
      if centered && !scanned && !submitted { enteringCode = true }
    }) {
      ScannerView(courseCode: { raw in
        scanning = false
        guard (try? lesson.signFields(raw, scanned: true)) != nil else {
          fail("无法作为课堂码使用，请核对课程并重新扫描。")
          return
        }
        code = raw
        scanned = true
      })
    }
  }

  private var bottomForm: some View {
    NavigationStack {
      Form {
        Section {
          Line(lesson.title, "\(lesson.day) · \(lesson.periods) 节 · \(lesson.room)")
        } footer: {
          Text("请在课堂现场操作。如学校要求定位或限制距离，请用官方端完成定位签到。本版无法核实距离。")
        }
        if !submitted {
          Section {
            if scanned {
              Label("已识别课堂码", systemImage: "qrcode")
              Button("改用数字签到") { code = ""; scanned = false }
            } else {
              SecureField("请输入签到码", text: $code)
                .focused($enteringCode)
                .keyboardType(.numberPad).privacySensitive().accessibilityLabel("签到码")
            }
            Button("扫码签到", systemImage: "qrcode.viewfinder") {
              enteringCode = false
              code = ""
              message = ""
              scanning = true
            }
          }
          Button(session.isDemo ? "模拟签到" : "确认签到", action: submit)
            .disabled(code.isEmpty || session.writing)
        }
        if busy { ProgressView("正在提交…") }
        if !message.isEmpty { Text(message) }
        if submitted { Button("返回") { dismiss() } }
      }
      .disabled(busy)
      .scrollDismissesKeyboard(.interactively)
      .onAppear { if !scanned && !submitted { enteringCode = true } }
      .navigationTitle("课堂签到").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("关闭") { dismiss() }.disabled(busy) }
    }
  }

  private var dialog: some View {
    GeometryReader { proxy in
      ScrollView {
        VStack(spacing: 14) {
          Text(session.isDemo ? "模拟签到" : "课堂签到").font(.subheadline).foregroundStyle(.secondary)
          Text(lesson.title).font(.title3.bold())
          Text("\(lesson.day) · \(lesson.periods) 节 · \(lesson.room)").font(.caption)
          if success {
            Image(systemName: "checkmark.circle.fill")
              .font(.system(size: 52)).foregroundStyle(.green)
              .transition(.scale.combined(with: .opacity))
          } else if !submitted {
            if scanned {
              Label("已识别课堂码", systemImage: "qrcode")
              Button("确认签到", action: submit).buttonStyle(.borderedProminent)
              Button("改用数字签到") { code = ""; scanned = false; enteringCode = true }
            } else {
              digits
              if !busy {
                Text("输满四位自动提交，需定位时请使用官方端。")
                .font(.caption).foregroundStyle(.secondary)
                Button("扫码签到", systemImage: "qrcode.viewfinder") {
                  enteringCode = false
                  code = ""
                  message = ""
                  scanning = true
                }.frame(minHeight: 44)
              }
            }
          }
          if busy { ProgressView(message.isEmpty ? "正在提交…" : "正在核对考勤…") }
          else if !message.isEmpty { Text(message).font(.subheadline) }
          if !busy && !success {
            Divider()
            Button(submitted ? "完成" : "取消") { dismiss() }.frame(minHeight: 44)
          }
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
        .scaleEffect(appeared || reduceMotion ? 1 : 0.94)
        .opacity(appeared ? 1 : 0)
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
      }.scrollBounceBehavior(.basedOnSize)
    }
    .background(Color.black.opacity(0.28).ignoresSafeArea())
    .task {
      await Task.yield()
      withAnimation(.easeOut(duration: 0.18)) { appeared = true }
      if !scanned && !submitted && !busy { enteringCode = true }
    }
    .task(id: success) {
      guard success else { return }
      try? await Task.sleep(for: .milliseconds(1200))
      if !Task.isCancelled { dismiss() }
    }
  }

  private var digits: some View {
    HStack(spacing: 10) {
      ForEach(0..<4, id: \.self) { index in
        let active = enteringCode && index == code.count
        Text(String(code.dropFirst(index).prefix(1)))
          .font(.system(size: 28, weight: .semibold, design: .rounded))
          .frame(maxWidth: 56, minHeight: 60)
          .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
          .overlay {
            RoundedRectangle(cornerRadius: 14)
              .stroke(active ? Color.accentColor : Color.secondary.opacity(0.18), lineWidth: active ? 2 : 1)
          }
      }
    }
    .accessibilityHidden(true)
    .overlay {
      TextField("", text: $code)
        .keyboardType(.numberPad).focused($enteringCode)
        .foregroundStyle(.clear).tint(.clear).frame(height: 60)
        .accessibilityLabel("四位签到码，输满自动提交")
        .onChange(of: code) { _, value in
          guard !scanned, !busy, !submitted, !value.isEmpty else { return }
          guard value.count <= 4, value.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            fail("请输入四位数字。")
            return
          }
          message = ""
          if value.count == 4 { submit() }
        }
    }
    .privacySensitive()
    .disabled(busy)
    .keyframeAnimator(initialValue: CGFloat.zero, trigger: failures) { view, offset in
      view.offset(x: reduceMotion ? 0 : offset)
    } keyframes: { _ in
      LinearKeyframe(CGFloat(-6), duration: 0.06)
      LinearKeyframe(CGFloat(6), duration: 0.08)
      LinearKeyframe(CGFloat.zero, duration: 0.06)
    }
  }

  private func fail(_ reason: String) {
    message = reason
    UINotificationFeedbackGenerator().notificationOccurred(.error)
    if centered {
      code = ""
      scanned = false
      failures += 1
      enteringCode = true
    }
  }

  private func submit() {
    guard !busy && !submitted else { return }
    guard let fields = try? lesson.signFields(code, scanned: scanned) else {
      fail("请检查签到码及课程信息。")
      return
    }
    enteringCode = false
    busy = true
    message = ""
    code = ""
    scanned = false
    Task { @MainActor in
      var unknown = false
      var confirmed = false
      defer { busy = false }
      do {
        try await session.load(.signCourse, fields)
        submitted = true
        confirmed = session.isDemo
        message = session.isDemo ? "本地模拟签到成功" : "学校已受理，正在核对考勤记录…"
      } catch {
        unknown = error as? CampusError == .unknownResult
        submitted = unknown
        guard unknown else {
          busy = false
          fail(error.localizedDescription)
          return
        }
        message = "提交结果未知，请核对考勤记录，勿重复提交。"
      }
      if submitted && !session.isDemo {
        let history = try? await session.load(.attendance, pageFields())
        if let history, let result = lesson.attendanceStatus(in: history) {
          confirmed = ["已到", "迟到"].contains(result)
          message = "本节课的考勤记录显示「\(result)」。"
          if ["旷课", "缺勤"].contains(result) {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
          }
        } else if !unknown {
          message = "学校已返回成功，最近考勤中暂未匹配到本节课。请稍后查看考勤历史，勿重复提交。"
        }
      }
      UINotificationFeedbackGenerator().notificationOccurred(confirmed ? .success : .warning)
      if confirmed && centered {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.32)) { success = true }
      }
    }
  }
}

struct ScannerView: View {
  var courseCode: ((String) -> Void)? = nil
  @EnvironmentObject private var session: Session
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var cameraAllowed = false
  @State private var cameraError = ""
  @State private var torch = false
  @State private var album = false
  @State private var photo: PhotosPickerItem?
  @State private var busy = false
  @State private var prompt: Prompt?
  @State private var destination: Destination?
  @State private var submitted = Set<String>()
  @GestureState private var pull: CGFloat = 0

  private struct Prompt: Identifiable {
    let id = UUID()
    let alert: Alert
    init(_ alert: Alert) { self.alert = alert }
  }
  private enum Destination: Identifiable {
    case event(String), link(URL)
    var id: String {
      switch self {
      case .event(let value): return value
      case .link(let url): return url.absoluteString
      }
    }
  }

  private var ready: Bool {
    !busy && !album && photo == nil && destination == nil && prompt == nil && phase == .active
  }

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      if cameraAllowed && cameraError.isEmpty && phase == .active && destination == nil && !album && photo == nil {
        QRPreview(torch: torch, scanning: ready && pull == 0) { raw in
          guard ready else { return }
          accept(raw)
        } failure: { message in
          torch = false
          cameraError = message
        } torchUnavailable: {
          torch = false
          if ready { notice("手电筒暂不可用，仍可继续扫码") }
        }
        .ignoresSafeArea()
        if !busy {
          GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height) * 0.67
            ForEach(0..<4, id: \.self) { index in
              Path { path in
                path.move(to: CGPoint(x: 0, y: 23))
                path.addLine(to: .zero)
                path.addLine(to: CGPoint(x: 23, y: 0))
              }
              .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round))
              .frame(width: side, height: side)
              .rotationEffect(.degrees(Double(index) * 90))
              .position(x: geo.size.width / 2, y: geo.size.height * 0.45)
            }
          }.allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      VStack(spacing: 18) {
        Spacer()
        if busy {
          ProgressView().tint(.white).accessibilityLabel("处理中")
        } else if !cameraError.isEmpty {
          Text(cameraError).multilineTextAlignment(.center).padding()
          if !cameraAllowed {
            Button("打开设置") {
              if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
          }
        }
        Spacer()
        HStack {
          Button { torch.toggle() } label: {
            Image(systemName: torch ? "flashlight.on.fill" : "flashlight.off.fill")
              .foregroundStyle(torch ? Color.yellow : .white)
          }
          .accessibilityLabel(torch ? "关闭手电筒" : "打开手电筒")
          .disabled(!cameraAllowed || !cameraError.isEmpty || AVCaptureDevice.default(for: .video)?.hasTorch != true)
          Spacer()
          Button {
            torch = false
            album = true
          } label: { Image(systemName: "photo.on.rectangle") }
          .accessibilityLabel("从相册选取二维码")
        }
        .font(.title2).buttonStyle(ScanControl()).padding(.horizontal, 54).disabled(!ready)
        Text("下滑退出").font(.footnote).shadow(radius: 3).padding(.bottom, 12)
      }
    }
    .foregroundStyle(.white)
    .contentShape(Rectangle())
    .offset(y: reduceMotion ? 0 : pull)
    .animation(.easeOut(duration: 0.18), value: pull == 0)
    .simultaneousGesture(
      DragGesture(minimumDistance: 12)
        .updating($pull) { value, offset, _ in
          if ready && value.translation.height > abs(value.translation.width) {
            offset = value.translation.height
          }
        }
        .onEnded { value in
          let dy = value.translation.height
          if ready && dy > abs(value.translation.width)
            && (dy > 100 || (dy > 32 && value.predictedEndTranslation.height > 220)) {
            dismiss()
          }
        })
    .accessibilityAction(.escape) { if !busy { dismiss() } }
    .toolbar(.hidden, for: .navigationBar, .tabBar)
    .presentationBackground(.clear)
    .task(id: phase) {
      guard phase == .active else { torch = false; return }
      cameraAllowed = await AVCaptureDevice.requestAccess(for: .video)
      cameraError = cameraAllowed ? "" : "请允许使用相机，或从相册选取二维码。"
    }
    .photosPicker(isPresented: $album, selection: $photo, matching: .images)
    .task(id: photo) {
      guard let photo else { return }
      busy = true
      defer { busy = false; self.photo = nil }
      do {
        guard let data = try await photo.loadTransferable(type: Data.self) else { throw CampusError.malformed }
        let raw = try await Task.detached(priority: .userInitiated) { () -> String? in
          let request = VNDetectBarcodesRequest()
          request.symbologies = [.qr]
          try VNImageRequestHandler(data: data, options: [:]).perform([request])
          guard request.results?.count == 1 else { return nil }
          return request.results?.first?.payloadStringValue
        }.value
        guard let raw, !raw.isEmpty else { notice("请选择只含一个清晰二维码的图片"); return }
        accept(raw)
      } catch { notice("无法读取图片，请重新选取") }
    }
    .alert(item: $prompt) { $0.alert }
    .sheet(item: $destination, onDismiss: { dismiss() }) { target in
      switch target {
      case .event(let id):
        NavigationStack {
          EventInfo(id: id).toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("完成") { destination = nil }
            }
          }
        }
      case .link(let url): SchoolBrowser(url: url, session: session)
      }
    }
  }

  private func notice(_ title: String, exit: Bool = false) {
    prompt = Prompt(Alert(title: Text(title), dismissButton: .default(Text("好")) {
      if exit { dismiss() }
    }))
  }

  private func confirm(_ title: String, _ message: String, _ label: String, action: @escaping () -> Void) {
    prompt = Prompt(Alert(title: Text(title), message: Text(message),
      primaryButton: .default(Text(label), action: action), secondaryButton: .cancel(Text("取消"))))
  }

  private func accept(_ raw: String) {
    torch = false
    if let courseCode {
      confirm("课堂签到", "将此二维码带回课程页面核对，尚未提交签到。", "使用课堂码") { courseCode(raw) }
      return
    }
    switch CampusScan(raw) {
    case .detail(let id):
      confirm("活动分享", "是否查看该活动？", "查看详情") { destination = .event(id) }
    case .web(let url):
      confirm("打开学校链接", url.host ?? "学校网页", "打开") { destination = .link(url) }
    case .activity(let scan):
      let label = scan.action
      let detail = session.isDemo ? "仅改变本次体验数据。" : "将以本人身份向学校提交活动\(label)。"
      confirm("活动" + label, detail, session.isDemo ? "模拟" + label : "确认" + label) {
        submit(scan)
      }
    case .text(let value):
      confirm("扫描结果", String(value.prefix(400)) + (value.count > 400 ? "…" : ""), "复制全文") {
        UIPasteboard.general.string = value
      }
    case .unsupported:
      notice("暂不支持此二维码，未执行任何操作")
    }
  }

  private func submit(_ scan: ActivityScan) {
    guard !busy else { return }
    let key = scan.endpoint.rawValue + ":" + scan.id
    guard !submitted.contains(key) else { notice("请先核对活动记录，避免重复提交"); return }
    busy = true
    Task { @MainActor in
      defer { busy = false }
      do {
        try await session.load(scan.endpoint, ["id": scan.id])
        submitted.insert(key)
        notice((session.isDemo ? "本地模拟 · " : "") + scan.action + "成功", exit: true)
      } catch {
        let unknown = error as? CampusError == .unknownResult
        if unknown { submitted.insert(key) }
        notice(error.localizedDescription, exit: unknown)
      }
    }
  }
}

private struct ScanControl: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.frame(width: 58, height: 58)
      .background(.ultraThinMaterial, in: Circle())
      .overlay(Circle().stroke(.white.opacity(0.25)))
      .environment(\.colorScheme, .dark)
      .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
  }
}

private final class QRSurface: UIView {
  override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
  var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private struct QRPreview: UIViewRepresentable {
  let torch: Bool
  let scanning: Bool
  let receive: (String) -> Void
  let failure: (String) -> Void
  let torchUnavailable: () -> Void

  func makeCoordinator() -> Reader { Reader(self) }

  func makeUIView(context: Context) -> QRSurface {
    let surface = QRSurface()
    surface.preview.videoGravity = .resizeAspectFill
    surface.preview.session = context.coordinator.session
    context.coordinator.start()
    return surface
  }

  func updateUIView(_ uiView: QRSurface, context: Context) {
    let reader = context.coordinator
    let changed = reader.owner.torch != torch
    reader.owner = self
    if changed { reader.setTorch(torch) }
  }

  static func dismantleUIView(_ uiView: QRSurface, coordinator: Reader) {
    coordinator.stop()
    uiView.preview.session = nil
  }

  // 设备操作串行执行，识别回调与 SwiftUI 状态更新只在主线程进行。
  final class Reader: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private static let queue = DispatchQueue(label: "campus.qr.camera")
    let session = AVCaptureSession()
    private var device: AVCaptureDevice?
    var owner: QRPreview
    private var stopped = false
    private var lastCode: String?
    private var lastSeen: TimeInterval = 0

    init(_ owner: QRPreview) { self.owner = owner }

    func start() {
      Self.queue.async { [self] in
        let output = AVCaptureMetadataOutput()
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
          let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input)
        else { fail(); return }
        session.addInput(input)
        guard session.canAddOutput(output) else { fail(); return }
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else { fail(); return }
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        device = camera
        session.startRunning()
        if !session.isRunning { fail() }
      }
    }

    private func fail() {
      DispatchQueue.main.async { [weak self] in
        guard let self, !self.stopped else { return }
        self.owner.failure("相机暂不可用，请从相册选取二维码。")
      }
    }

    func setTorch(_ on: Bool) {
      Self.queue.async { [self] in
        guard let device, device.hasTorch else { return }
        do {
          try device.lockForConfiguration()
          defer { device.unlockForConfiguration() }
          let mode: AVCaptureDevice.TorchMode = on ? .on : .off
          guard device.isTorchModeSupported(mode), !on || device.isTorchAvailable else {
            throw CampusError.refused
          }
          device.torchMode = mode
        } catch {
          DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.owner.torchUnavailable()
          }
        }
      }
    }

    func stop() {
      stopped = true
      setTorch(false)
      Self.queue.async { [self] in session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
      guard !stopped, objects.count == 1,
        let raw = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
        !raw.isEmpty else { return }
      // 弹窗期间继续记录上次看见的时间，取消后须移开原码才能再次触发。
      let now = ProcessInfo.processInfo.systemUptime
      if raw == lastCode && now - lastSeen < 1 {
        lastSeen = now
        return
      }
      guard owner.scanning else { return }
      lastCode = raw
      lastSeen = now
      owner.receive(raw)
    }
  }
}
