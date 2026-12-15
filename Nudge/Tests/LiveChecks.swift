import Foundation

@main
struct LiveChecks {
  @MainActor static func main() async throws {
    let env = ProcessInfo.processInfo.environment
    let args = CommandLine.arguments
    guard args.count == 4, let rounds = Int(args[1]), rounds > 0,
      let key = env["NUDGE_API_KEY"], !key.isEmpty,
      let base = env["NUDGE_BASE_URL"], let url = URL(string: base),
      url.host != nil, url.user == nil, url.password == nil,
      url.scheme == "https" || ["localhost", "127.0.0.1"].contains(url.host ?? ""),
      let model = env["NUDGE_MODEL"], !model.isEmpty
    else {
      print("请检查轮数、API Key、模型名和 HTTPS Base URL。")
      exit(2)
    }
    let config = AIClientConfiguration(
      baseURL: base, apiKey: key, model: model,
      preferStructuredOutputs: url.host != "api.deepseek.com", timeoutInterval: 30)
    var inputs = AgentTrials.unclear + AgentTrials.clear
    if !args[2].isEmpty {
      let extra = try String(contentsOfFile: args[2], encoding: .utf8)
      inputs += extra.split(whereSeparator: \.isNewline).map(String.init)
    }
    let client = OpenAIClient(session: URLSession(configuration: .ephemeral))
    let report = try FileHandle(forWritingTo: URL(fileURLWithPath: args[3]))
    defer { try? report.close() }
    var counts: [String: Int] = [:]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    print("模型 \(model)，每轮 \(inputs.count) 条，共 \(rounds) 轮。报告 \(args[3])")
    for round in 1...rounds {
      for (index, input) in inputs.enumerated() {
        let result = try await AgentTrials.evaluate(input, configuration: config, client: client)
        counts[result.outcome, default: 0] += 1
        let row = Record(round: round, model: model, result: result)
        try report.write(contentsOf: encoder.encode(row) + Data([10]))
        print(
          "[\(round) · \(index+1)/\(inputs.count)] \(result.outcome) \(input)  \(result.elapsedMs)ms"
        )
        if result.outcome == "api_error" {
          print("API 请求失败，已停止。请检查配置、额度或限流。")
          exit(2)
        }
      }
    }
    print(counts)
    if counts.keys.contains(where: { $0 != "pass" }) { exit(1) }
  }
  struct Record: Encodable {
    let round: Int
    let model: String
    let result: AgentTrials.Result
  }
}
