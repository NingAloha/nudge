import SwiftUI

struct ChatWelcomeView: View {
  var mark: Image = Image("NudgeMark")
  let isCompact: Bool
  let onSelect: (String) -> Void

  private let examples = [
    ("bell", "明早九点提醒我交报告"),
    ("checkmark.circle", "刚跑完步，记一下"),
    ("text.bubble", "今天还有什么要做？"),
  ]

  var body: some View {
    VStack(spacing: isCompact ? 10 : 24) {
      VStack(spacing: isCompact ? 6 : 12) {
        mark.resizable().interpolation(.high)
          .frame(width: isCompact ? 36 : 60, height: isCompact ? 36 : 60)
          .clipShape(RoundedRectangle(cornerRadius: isCompact ? 9 : 15, style: .continuous))
          .accessibilityHidden(true)
        Text("今天想记点什么？")
          .font(isCompact ? .headline : .title2.weight(.semibold))
          .accessibilityAddTraits(.isHeader)
        Text("说一句就好，拿不准的地方我会问你。")
          .font(isCompact ? .caption : .body)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }

      if !isCompact {
        VStack(spacing: 0) {
          ForEach(examples.indices, id: \.self) { index in
            let example = examples[index]
            if index > 0 { Divider().padding(.leading, 44) }
            Button {
              onSelect(example.1)
            } label: {
              HStack(spacing: 10) {
                Image(systemName: example.0)
                  .foregroundStyle(Color.accentColor)
                  .frame(width: 20)
                Text(example.1)
                  .multilineTextAlignment(.leading)
                  .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: "arrow.down.left")
                  .font(.caption.weight(.medium))
                  .foregroundStyle(.secondary)
              }
              .padding(.horizontal, 14)
              .padding(.vertical, 6)
              .frame(minHeight: 46)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(example.1)
            .accessibilityHint("填入输入框，编辑后发送")
            .help("填入输入框")
          }
        }
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
      }
    }
    .frame(maxWidth: 350)
    .padding(isCompact ? 12 : 24)
    .frame(maxWidth: .infinity)
  }
}
