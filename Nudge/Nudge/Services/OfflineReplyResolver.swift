import Foundation

/// 离线时仅执行意图明确的短回复，保留其他原话供用户稍后处理。
nonisolated enum OfflineReplyResolver {
  enum Resolution: Sendable, Equatable {
    case markDone
    case snooze(seconds: TimeInterval, label: String)
    case dismiss
    case unrecognized
  }

  static func resolve(_ text: String) -> Resolution {
    let reply = text.lowercased().trimmingCharacters(
      in: .whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "。.!！~～")))
    switch reply {
    case "不做了", "取消", "取消提醒", "不用了", "不用提醒了", "cancel", "skip":
      return .dismiss
    default:
      break
    }
    if reply.wholeMatch(
      of: #/(?:(?:我)?(?:已经|已)?(?:发了|发完了|做了|做完了|搞定|好了|完成|弄完了|办完了)[啦了]?|done|finished|sent)/#) != nil
    {
      return .markDone
    }

    guard
      let command = reply.wholeMatch(
        of:
          #/(?:(?:还没完成|还没好|没做完|还没)[，, ]*)?(?:请|帮我)?(?:推迟|延后|再过|过|再等|等|snooze|in)?\s*(.+?)(?:以后|之后|后)?(?:再)?(?:叫我|提醒我|提醒|说)?/#
      ),
      let duration = parseDuration(String(command.1))
    else { return .unrecognized }
    return .snooze(seconds: duration.seconds, label: duration.label)
  }

  /// 在线改期兜底也使用相同的单位解析，避免把事项名称中的数字当作时长。
  static func extractDuration(from text: String) -> (seconds: TimeInterval, label: String)? {
    let input = text.lowercased()
    let matches = input.matches(
      of:
        #/(?:[0-9]+|[一二两三四五六七八九十]+|半)\s*(?:个半|个)?(?:小时|分钟|秒钟?|分(?!享|析|数)|hours?\b|hrs?\b|h\b|minutes?\b|mins?\b|m\b|seconds?\b|secs?\b|s\b)/#
    )
    guard matches.count == 1, let match = matches.first else { return nil }
    if let previous = input[..<match.range.lowerBound].last,
      ".点零百千万".contains(previous)
    {
      return nil
    }
    return parseDuration(String(match.0))
  }

  static func parseDuration(_ text: String) -> (seconds: TimeInterval, label: String)? {
    if text == "半小时" || text == "半个小时" { return (1800, "半小时") }
    guard
      let match = text.wholeMatch(
        of:
          #/([0-9]+|[一二两三四五六七八九十]+)\s*(个半|个)?(小时|分钟|秒钟?|分|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)/#
      ),
      let n = number(String(match.1)), (1...87600).contains(n)
    else { return nil }
    if match.2 != nil && match.3 != "小时" { return nil }
    switch match.3.first {
    case "小", "h":
      if match.2 == "个半" { return (Double(n) * 3600 + 1800, "\(n) 个半小时") }
      return (Double(n) * 3600, "\(n) 小时")
    case "分", "m":
      return (Double(n) * 60, "\(n) 分钟")
    default:
      return (Double(n), "\(n) 秒")
    }
  }

  static func number(_ raw: String) -> Int? {
    if let value = Int(raw) { return value }
    let digits = [
      "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
      "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    let parts = raw.components(separatedBy: "十")
    if parts.count == 1 { return digits[raw] }
    guard parts.count == 2,
      let tens = parts[0].isEmpty ? 1 : digits[parts[0]],
      let ones = parts[1].isEmpty ? 0 : digits[parts[1]]
    else { return nil }
    return tens * 10 + ones
  }
}
