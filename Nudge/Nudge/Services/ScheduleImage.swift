import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers
import Vision

/// 原图只在本机解码。限制解码分辨率，避免大截图占用过多内存。
nonisolated enum ScheduleImage {
  enum Failure: LocalizedError {
    case unreadable, empty, tooLarge
    var errorDescription: String? {
      switch self {
      case .unreadable: "无法读取图片，请换一张清晰的截图。"
      case .empty: "没有识别到文字，请裁剪日程区域后重试。"
      case .tooLarge: "图片超过 20 MB，请先裁剪日程区域。"
      }
    }
  }

  static let limit = 20 * 1024 * 1024

  /// 编辑器有时会把拖放的文件转成路径。阻止误发，不根据普通文本自动读取文件。
  static func containsImagePath(_ text: String) -> Bool {
    guard text.contains("/") && text.contains(".") else { return false }
    return text.contains(
      #/(?:file:\/\/|\/(?:private|var|Users|Volumes|tmp|home)\/|~\/)[^\n]+\.(?i:png|jpe?g|heic|heif|tiff?|webp|gif|bmp|avif)(?![A-Za-z0-9])/#
    )
  }

  /// 拖放回调返回前就向系统申请数据，避免临时访问权限失效。
  @MainActor static func droppedData(_ provider: NSItemProvider) -> AsyncThrowingStream<Data, Error>
  {
    AsyncThrowingStream { stream in
      let file = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
      let type: UTType = file ? .fileURL : .image
      let progress = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) {
        data, _ in
        do {
          guard let data else { throw Failure.unreadable }
          if file {
            guard let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL,
              UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
            else { throw Failure.unreadable }
            stream.yield(try readFile(url))
          } else {
            guard data.count <= limit else { throw Failure.tooLarge }
            stream.yield(data)
          }
          stream.finish()
        } catch { stream.finish(throwing: error) }
      }
      stream.onTermination = { if case .cancelled = $0 { progress.cancel() } }
    }
  }

  static func readFile(_ url: URL) throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= limit else {
      throw Failure.tooLarge
    }
    return try Data(contentsOf: url, options: .mappedIfSafe)
  }

  /// 只编码校正方向后的像素，不携带原文件的定位和设备信息。
  @concurrent static func jpeg(_ data: Data) async throws -> Data {
    let image = try decode(data, maximum: 2560)
    let encoded = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        encoded, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw Failure.unreadable }
    CGImageDestinationAddImage(
      destination, image,
      [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw Failure.unreadable }
    return encoded as Data
  }

  @concurrent static func thumbnail(_ data: Data) async throws -> CGImage {
    try decode(data, maximum: 480)
  }

  private static func decode(_ data: Data, maximum: Int) throws -> CGImage {
    guard data.count <= limit else { throw Failure.tooLarge }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maximum,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw Failure.unreadable }
    return image
  }

  @concurrent static func recognize(_ data: Data) async throws -> String {
    try Task.checkCancellation()
    let image = try decode(data, maximum: 3200)
    try Task.checkCancellation()
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = [
      Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US"),
    ]
    let observations = try await request.perform(on: image)
    try Task.checkCancellation()

    // 表格中的时间与标题经常是不同文本框。只合并基线接近的文字，再按从左到右排序。
    let boxes = observations.compactMap { observation -> (CGRect, String)? in
      guard let text = observation.topCandidates(1).first?.string else { return nil }
      return (observation.boundingBox.cgRect, text)
    }.sorted { $0.0.midY > $1.0.midY }
    guard !boxes.isEmpty else { throw Failure.empty }
    var rows: [[(CGRect, String)]] = []
    for box in boxes {
      if let first = rows.last?.first,
        abs(first.0.midY - box.0.midY) < min(first.0.height, box.0.height) * 0.45
      {
        rows[rows.count - 1].append(box)
      } else {
        rows.append([box])
      }
    }
    return rows.map { row in
      row.sorted { $0.0.minX < $1.0.minX }.map(\.1).joined(separator: " ")
    }.joined(separator: "\n")
  }
}

/// 主对话持有临时识别任务。菜单和拖放共用取消、预览与错误处理。
@MainActor @Observable
final class ImageScheduleImport {
  private let client: OpenAIClient
  private let configuration: @MainActor () -> AIClientConfiguration?
  private(set) var fallback = false
  private(set) var model: String?

  init(client: OpenAIClient, configuration: @escaping @MainActor () -> AIClientConfiguration?) {
    self.client = client
    self.configuration = configuration
  }

  private(set) var started: Date?
  private(set) var thumbnail: CGImage?
  private(set) var rows: [ImageScheduleDraft] = []
  var showingPreview = false
  private(set) var reading = false
  private var task: Task<Void, Never>?
  private(set) var text = ""
  var error: String?

  func cancel() {
    task?.cancel()
    task = nil
    fallback = false
    model = nil
    started = nil
    thumbnail = nil
    rows = []
    showingPreview = false
    text = ""
    reading = false
    error = nil
  }

  func receive(_ providers: [NSItemProvider]) -> Bool {
    guard !reading, !showingPreview else { return false }
    guard providers.count == 1, let provider = providers.first else {
      fail("请一次拖入一张图片。")
      return false
    }
    let data = ScheduleImage.droppedData(provider)
    read {
      for try await image in data { return image }
      throw ScheduleImage.Failure.unreadable
    }
    return true
  }

  func fail(_ message: String) {
    cancel()
    started = .now
    error = message
  }

  func read(_ load: @escaping @MainActor () async throws -> Data) {
    cancel()
    started = .now
    let config = configuration()
    model = config?.imageModel
    reading = true
    task = Task {
      guard !Task.isCancelled else { return }
      defer { if !Task.isCancelled { reading = false } }
      do {
        let data = try await load()
        try Task.checkCancellation()
        let preview = try await ScheduleImage.thumbnail(data)
        try Task.checkCancellation()
        thumbnail = preview
        if let config {
          do {
            let result = try await client.imageSchedule(data, configuration: config)
            try Task.checkCancellation()
            let candidates = ImageScheduleDraft.extract(result)
            if !candidates.isEmpty {
              text = result
              rows = candidates
              return
            }
          } catch {
            try Task.checkCancellation()
          }
          fallback = true
          model = nil
        }
        let result = try await ScheduleImage.recognize(data)
        try Task.checkCancellation()
        text = result
        rows = ImageScheduleDraft.extract(result)
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}
