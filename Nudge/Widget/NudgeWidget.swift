import SwiftUI
import WidgetKit

struct AgendaEntry: TimelineEntry {
  let date: Date
  let agenda: AgendaSnapshot?
}

struct AgendaProvider: TimelineProvider {
  func placeholder(in context: Context) -> AgendaEntry {
    AgendaEntry(
      date: .now,
      agenda: .init(
        count: 3,
        rows: [
          .init(title: "交实验报告", time: .now.addingTimeInterval(3600)),
          .init(title: "去图书馆还书", time: .now.addingTimeInterval(7200)),
          .init(title: "买咖啡豆", time: nil),
        ]))
  }

  func getSnapshot(in context: Context, completion: @escaping (AgendaEntry) -> Void) {
    completion(
      context.isPreview ? placeholder(in: context) : AgendaEntry(date: .now, agenda: .load()))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<AgendaEntry>) -> Void) {
    let now = Date.now
    let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(86400))
    let refresh = min(
      now.addingTimeInterval(3600), midnight > now ? midnight : now.addingTimeInterval(3600))
    completion(
      Timeline(entries: [AgendaEntry(date: now, agenda: .load())], policy: .after(refresh)))
  }
}

struct AgendaView: View {
  @Environment(\.widgetFamily) private var family
  let entry: AgendaEntry
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label("接下来", systemImage: "bubble.left.fill")
          .font(.headline).foregroundStyle(.indigo).widgetAccentable()
        Spacer()
        Text("\(entry.agenda?.count ?? 0)").font(.headline.monospacedDigit()).foregroundStyle(
          .secondary)
      }
      if let first = entry.agenda?.rows.first {
        if family == .systemSmall {
          Spacer(minLength: 0)
          Text(first.title).font(.headline).lineLimit(3).privacySensitive()
          time(first.time)
        } else {
          ForEach(Array((entry.agenda?.rows ?? []).prefix(3).enumerated()), id: \.offset) {
            _, row in
            HStack {
              Image(systemName: "circle").font(.caption).foregroundStyle(.secondary)
              Text(row.title).lineLimit(1).privacySensitive()
              Spacer(minLength: 4)
              time(row.time)
            }
          }
          Spacer(minLength: 0)
        }
      } else {
        Spacer(minLength: 0)
        Text(entry.agenda == nil ? "打开 Nudge 同步待办" : "暂时没有待办")
          .font(.subheadline).foregroundStyle(.secondary)
        Label("随手记一句", systemImage: "plus.bubble").font(.caption.bold())
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .containerBackground(.fill.tertiary, for: .widget)
  }

  @ViewBuilder func time(_ date: Date?) -> some View {
    if let date {
      let sameDay = Calendar.current.isDate(date, inSameDayAs: entry.date)
      Text(
        date, format: sameDay ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()
      )
      .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).privacySensitive()
    } else {
      Text("时间待定").font(.caption).foregroundStyle(.secondary)
    }
  }
}

@main
struct NudgeWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: AgendaSnapshot.kind, provider: AgendaProvider()) {
      AgendaView(entry: $0)
    }
    .configurationDisplayName("接下来")
    .description("看看下一件事，轻点打开 Nudge。")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}
