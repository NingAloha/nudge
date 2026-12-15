import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// 保留原有聊天草稿。识别、编辑和选择都在独立的临时预览中进行。
struct ImageScheduleButton: View {
  @Environment(AppEnvironment.self) private var environment
  @State private var pickingFile = false
  @State private var pickingPhoto = false
  @State private var photo: PhotosPickerItem?
  @Environment(ImageScheduleImport.self) private var importer
  var body: some View {
    @Bindable var importer = importer
    Menu {
      Button("选择图片文件", systemImage: "folder") { pickingFile = true }
      Button("从相册选择", systemImage: "photo.on.rectangle") { pickingPhoto = true }
      Button("粘贴图片", systemImage: "doc.on.clipboard") {
        importer.read {
          #if os(macOS)
            let data =
              NSPasteboard.general.data(forType: .png) ?? NSPasteboard.general.data(forType: .tiff)
          #else
            let data = UIPasteboard.general.image?.pngData()
          #endif
          guard let data else { throw ScheduleImage.Failure.unreadable }
          return data
        }
      }
    } label: {
      Image(systemName: "plus")
        .font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
        .frame(width: ComposerLayout.buttonSide, height: ComposerLayout.buttonSide)
        .contentShape(Rectangle())
    }
    #if os(macOS)
      .menuStyle(.button)
    #endif
    .buttonStyle(.plain)
    .disabled(importer.reading)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("从图片提取日程")
    .help("选择或粘贴图片，也可以将图片拖入对话")
    .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
      switch result {
      case .success(let url): importer.read { try ScheduleImage.readFile(url) }
      case .failure(let failure): importer.fail(failure.localizedDescription)
      }
    }
    .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images)
    .onChange(of: photo) { _, value in
      guard let value else { return }
      photo = nil
      importer.read {
        guard let data = try await value.loadTransferable(type: Data.self) else {
          throw ScheduleImage.Failure.unreadable
        }
        return data
      }
    }
    .sheet(isPresented: $importer.showingPreview) {
      ImageSchedulePreview(original: importer.text)
    }
    .onChange(of: environment.dataResetID) { _, _ in importer.cancel() }
    .onDisappear { importer.cancel() }
  }
}

private struct ImageSchedulePreview: View {
  @Environment(AppEnvironment.self) private var environment
  @Environment(\.dismiss) private var dismiss
  @Environment(ImageScheduleImport.self) private var importer
  @State private var text: String
  @State private var rows: [ImageScheduleDraft]
  @State private var excluded = Set<Int>()
  @State private var failure: String?
  @State private var edited = false

  init(original: String) {
    _text = State(initialValue: original)
    _rows = State(initialValue: ImageScheduleDraft.extract(original))
  }

  private var selected: [ImageScheduleDraft] { rows.filter { !excluded.contains($0.id) } }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextEditor(text: $text)
            .frame(minHeight: 110, maxHeight: 200)
            .accessibilityLabel("识别文字，可修改")
            .onChange(of: text) { _, _ in
              edited = true
              failure = nil
            }
          if edited {
            Button("重新提取日程") {
              rows = ImageScheduleDraft.extract(text)
              excluded = []
              edited = false
            }
          }
        } header: {
          Text(importer.model == nil ? "本机识别文字" : "模型提取结果")
        } footer: {
          Text("请核对日期、时间和名称，缺少信息的行不会导入。可改为「12月23日 14:00 项目讨论」。时间段按开始时刻提醒。")
        }
        if !edited {
          Section("待添加 · \(selected.count)/\(rows.count)") {
            if rows.isEmpty { Text("没有找到时间完整的未来日程，请在上方补充或修正。").foregroundStyle(.secondary) }
            ForEach(rows) { row in
              Toggle(
                isOn: Binding(
                  get: { !excluded.contains(row.id) },
                  set: { enabled in
                    if enabled { excluded.remove(row.id) } else { excluded.insert(row.id) }
                    failure = nil
                  })
              ) {
                VStack(alignment: .leading, spacing: 3) {
                  Text(row.title)
                  Text(row.description).font(.caption).foregroundStyle(.secondary)
                }
              }
            }
          }
        }
        if let failure { Text(failure).foregroundStyle(.secondary) }
      }
      .formStyle(.grouped)
      .navigationTitle("从图片添加日程")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("添加 \(selected.count) 项") {
            do {
              try environment.orchestrator.importImageSchedule(selected)
              dismiss()
            } catch let question as NudgeKernel.Clarification { failure = question.question } catch
            { failure = "未能保存，请重试。" }
          }.disabled(edited || selected.isEmpty || environment.orchestrator.isProcessing)
        }
      }
    }
    #if os(macOS)
      .frame(minWidth: 450, idealWidth: 490, minHeight: 440, idealHeight: 540)
    #endif
  }
}

/// 在时间线里展示本窗口最近一张图片。缩略图与识别原文只保留在内存中。
struct ImageScheduleTurn: View {
  @Environment(AppEnvironment.self) private var environment
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let importer: ImageScheduleImport

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Spacer(minLength: 40)
        if let thumbnail = importer.thumbnail {
          Image(decorative: thumbnail, scale: 1)
            .resizable().scaledToFit()
            .frame(maxWidth: 210, maxHeight: 190)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityElement()
            .accessibilityLabel("发送的日程图片")
        } else {
          Label("图片", systemImage: "photo")
            .padding(12)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        }
      }
      VStack(alignment: .leading, spacing: 10) {
        if importer.reading {
          HStack(spacing: 12) {
            if reduceMotion {
              Text(importer.model == nil ? "正在读取图片…" : "正在用模型读取图片…")
            } else {
              TimelineView(.periodic(from: .now, by: 0.4)) { context in
                let count = Int(context.date.timeIntervalSinceReferenceDate * 2.5) % 3 + 1
                HStack(spacing: 0) {
                  Text(importer.model == nil ? "正在读取图片" : "正在用模型读取图片")
                  Text(String(repeating: ".", count: count)).frame(width: 22, alignment: .leading)
                }
              }
              .accessibilityElement(children: .ignore)
              .accessibilityLabel("正在读取图片")
            }
            Button("取消") { importer.cancel() }.buttonStyle(.borderless)
          }
        } else {
          if importer.fallback {
            Text("模型未能提取日程，已改用本机识别。").font(.caption).foregroundStyle(.secondary)
          }
          Text(importer.error ?? ImageScheduleDraft.reply(for: importer.rows))
            .fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 12) {
            Button("先不加") { importer.cancel() }.buttonStyle(.borderless)
            if !importer.text.isEmpty {
              Button("核对内容") { importer.showingPreview = true }.buttonStyle(.borderless)
              if !importer.rows.isEmpty {
                Button(importer.rows.count == 1 ? "添加" : "选择日程") {
                  if importer.rows.count > 1 {
                    importer.showingPreview = true
                    return
                  }
                  do {
                    try environment.orchestrator.importImageSchedule(importer.rows)
                  } catch let question as NudgeKernel.Clarification {
                    importer.error = question.question
                  } catch {
                    importer.error = "没能保存，请重试。"
                  }
                }
                .buttonStyle(.borderedProminent)
                .disabled(environment.orchestrator.isProcessing)
              }
            }
          }
        }
      }
      .padding(.horizontal, 14).padding(.vertical, 10)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
      .padding(.trailing, 28)
    }
  }
}
