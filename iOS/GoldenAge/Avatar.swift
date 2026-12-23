import CryptoKit
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

struct AvatarView: View {
  let owner: String
  @State private var avatar: UIImage?
  @State private var menu = false
  @State private var picker = false
  @State private var selection: PhotosPickerItem?
  @State private var draft: Draft?
  @State private var loading = false
  @State private var failed = false

  private struct Draft: Identifiable {
    let id = UUID()
    let image: UIImage
  }

  private var file: URL {
    let key = SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
    return URL.applicationSupportDirectory.appending(path: "avatar-\(key).jpg")
  }

  var body: some View {
    Button { menu = true } label: {
      Group {
        if let avatar {
          Image(uiImage: avatar).resizable().scaledToFill()
        } else {
          Image(systemName: "person.crop.circle.fill").font(.system(size: 52)).foregroundStyle(.tint)
        }
      }
      .frame(width: 52, height: 52).clipShape(Circle())
      .overlay { if loading { ProgressView() } }
    }
    .buttonStyle(.plain).disabled(loading || owner.isEmpty)
    .accessibilityLabel("更换头像")
    .onAppear { avatar = UIImage(contentsOfFile: file.path) }
    .confirmationDialog("更换头像", isPresented: $menu, titleVisibility: .visible) {
      Button("从相册选择") { picker = true }
      if avatar != nil {
        Button("恢复默认头像", role: .destructive) { save(nil) }
      }
      Button("取消", role: .cancel) {}
    }
    .photosPicker(isPresented: $picker, selection: $selection, matching: .images)
    .task(id: selection) {
      guard let selection else { return }
      loading = true
      defer { loading = false; self.selection = nil }
      do {
        guard let data = try await selection.loadTransferable(type: Data.self),
          let image = await Self.thumbnail(data)
        else { throw CocoaError(.fileReadCorruptFile) }
        if !Task.isCancelled { draft = Draft(image: image) }
      } catch {
        if !Task.isCancelled { failed = true }
      }
    }
    .fullScreenCover(item: $draft) { item in
      AvatarCropper(image: item.image) { result in
        draft = nil
        save(result)
      }
    }
    .alert("头像更新失败", isPresented: $failed) {
      Button("好", role: .cancel) {}
    } message: { Text("请检查照片和可用存储空间后重试。") }
  }

  private nonisolated static func thumbnail(_ data: Data) async -> UIImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 2048,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { return nil }
    return UIImage(cgImage: cg)
  }

  private func save(_ image: UIImage?) {
    do {
      if let image {
        guard let data = image.jpegData(compressionQuality: 0.9) else {
          throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
      } else {
        try FileManager.default.removeItem(at: file)
      }
      avatar = image
    } catch { failed = true }
  }
}

private struct AvatarCropper: View {
  let image: UIImage
  let finish: (UIImage) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var zoom: CGFloat = 1
  @State private var offset = CGSize.zero
  @GestureState private var pinch: CGFloat = 1
  @GestureState private var drag = CGSize.zero

  // 位移以裁剪框边长为单位，预览和导出共用同一套坐标。
  private func layout(_ scale: CGFloat, _ shift: CGSize) -> (CGSize, CGSize) {
    let ratio = scale / min(image.size.width, image.size.height)
    let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
    let x = max(0, (size.width - 1) / 2)
    let y = max(0, (size.height - 1) / 2)
    return (size, CGSize(width: min(x, max(-x, shift.width)), height: min(y, max(-y, shift.height))))
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 20) {
        GeometryReader { geo in
          let side = max(1, min(geo.size.width, geo.size.height))
          let scale = min(6, max(1, zoom * pinch))
          let shift = CGSize(width: offset.width + drag.width / side, height: offset.height + drag.height / side)
          let (size, pos) = layout(scale, shift)
          ZStack {
            Image(uiImage: image).resizable()
              .frame(width: size.width * side, height: size.height * side)
              .offset(x: pos.width * side, y: pos.height * side)
            Circle().stroke(.white.opacity(0.85), lineWidth: 1)
          }
          .frame(width: side, height: side).clipped().contentShape(Rectangle())
          .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
            .onEnded { value in
              offset = layout(zoom, CGSize(width: offset.width + value.translation.width / side,
                height: offset.height + value.translation.height / side)).1
            })
          .simultaneousGesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in
              zoom = min(6, max(1, zoom * value.magnification))
              offset = layout(zoom, offset).1
            })
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        Text("拖动照片，双指缩放").foregroundStyle(.secondary)
        Slider(value: Binding(get: { zoom }, set: { value in
          zoom = value
          offset = layout(value, offset).1
        }), in: 1...6).accessibilityLabel("缩放照片")
      }
      .padding().background(Color.black).navigationTitle("调整头像").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { Button("完成") { finish(render()) } }
      }
    }.preferredColorScheme(.dark)
  }

  private func render() -> UIImage {
    let (size, pos) = layout(zoom, offset)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format).image { _ in
      image.draw(in: CGRect(x: (0.5 + pos.width - size.width / 2) * 512,
        y: (0.5 + pos.height - size.height / 2) * 512, width: size.width * 512, height: size.height * 512))
    }
  }
}
