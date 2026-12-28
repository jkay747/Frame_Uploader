// Checks the parts of the AI agent that need no microphone, frame or network. From the repository's root:
//   swiftc Checks/Agent/main.swift PixtureFrame/Agent/WakeTracker.swift PixtureFrame/Agent/AgentClients.swift -o /tmp/agent-checks && /tmp/agent-checks
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}

let start = Date(timeIntervalSince1970: 1_800_000_000)
func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

// MARK: Wake phrase

do {
    var t = WakeTracker(phrase: "Hey Frame")
    check(t.heard("what a nice frame", at: at(0)) == nil, "other talk doesn't wake it")
    check(t.tick(at: at(5)) == nil, "nothing happens while waiting")
    check(t.heard("what a nice frame hey frame", at: at(6)) == .woke, "wakes on the phrase")
    _ = t.heard("what a nice frame Hey, Frame! What's the weather", at: at(7))
    check(t.tick(at: at(8)) == nil, "waits while the speaker may go on")
    _ = t.heard("what a nice frame Hey, Frame! What's the weather tomorrow?", at: at(8.2))
    check(t.tick(at: at(9.5)) == nil, "each new word restarts the wait")
    check(t.tick(at: at(10.1)) == .question("What's the weather tomorrow?"), "gives the question as written")
    check(!t.isCollecting, "back to waiting")
}
do {
    var t = WakeTracker(phrase: "Hey Frame")
    check(t.heard("Hey frames who won", at: at(0)) == .woke, "one wrong letter still wakes it")
    check(t.tick(at: at(2)) == .question("who won"), "question said in one breath")
}
do {
    var t = WakeTracker(phrase: "Hey Frame")
    _ = t.heard("hey frame", at: at(0))
    check(t.tick(at: at(6)) == nil, "gives time to start")
    check(t.tick(at: at(7.1)) == .gaveUp, "gives up when nothing is asked")
    _ = t.heard("hey frame never mind", at: at(10))
    check(t.tick(at: at(12)) == .gaveUp, "never mind")
}
do {
    var t = WakeTracker(phrase: "Hey Frame")
    _ = t.heard("hey frame how far is", at: at(0))
    _ = t.heard("the", at: at(1))
    _ = t.heard("the moon", at: at(1.5))
    check(t.tick(at: at(4)) == .question("how far is the moon"), "a new transcript mid-question keeps the start")
}
do {
    var t = WakeTracker(phrase: "Hey Frame")
    _ = t.heard("hey frame how far", at: at(0))
    t.recognizerRestarted()
    _ = t.heard("is the moon", at: at(1))
    check(t.tick(at: at(3)) == .question("how far is the moon"), "a restarted recogniser keeps the start")
}
do {
    var t = WakeTracker(phrase: "Hey Frame")
    _ = t.heard("hey frame what", at: at(0))
    _ = t.heard("hey framed what time is it", at: at(1))
    check(t.tick(at: at(3)) == .question("what time is it"), "a revised wake phrase isn't part of the question")
}
check(WakeTracker.problem(with: "Frame") != nil, "one word is refused")
check(WakeTracker.problem(with: "  ") != nil, "blank is refused")
check(WakeTracker.problem(with: "Hey Frame") == nil, "the default phrase is fine")
check(!WakeTracker.isOneEditApart("frame", "friend"), "friend isn't frame")

// MARK: Answers

check(AgentText.plain("## Weather\n\n**Sunny**, 72°F ([nws](https://weather.gov/x)).\n\n* Bring *shade*\n- See [this](https://a.b)") ==
      "Weather\nSunny, 72°F.\n• Bring shade\n• See this", "Markdown is tidied")
check(AgentText.plain("<think>hmm\nok</think>\nFour.") == "Four.", "local models' reasoning is dropped")
check(AgentText.plain("5 * 3 * 2 = 30") == "5 * 3 * 2 = 30", "sums are left alone")

check(AgentClient.chatURL("localhost:11434/v1/") == "http://localhost:11434/v1/chat/completions", "address is completed")
check(AgentClient.chatURL("https://x.io/v1/chat/completions") == "https://x.io/v1/chat/completions", "full address is kept")
check(AgentClient.chatURL(" ") == nil, "blank address")

final class Fake {
    var replies: [(Int, String)]
    var sent: [URLRequest] = []
    init(_ replies: [(Int, String)]) { self.replies = replies }
    func body(_ i: Int) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: sent[i].httpBody ?? Data())) as? [String: Any] ?? [:]
    }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        sent.append(request)
        let reply = replies.removeFirst()
        return (Data(reply.1.utf8), reply.0)
    }
}
func client(_ provider: AgentProvider, _ fake: Fake, model: String? = nil) -> AgentClient {
    AgentClient(provider: provider, model: model ?? provider.models.first ?? "llama", apiKey: "KEY", baseURL: "localhost:1/v1", place: "Park City, Utah", send: fake.send)
}

do {
    let fake = Fake([(200, #"{"output":[{"type":"web_search_call"},{"type":"message","content":[{"type":"output_text","text":"Sunny.","annotations":[{"type":"url_citation","url":"https://www.weather.gov/a","title":"NWS"}]}]}]}"#)])
    let answer = try await client(.openAI, fake).ask("weather?")
    check(answer.text == "Sunny." && answer.sources.first?.site == "weather.gov", "ChatGPT answer and source")
    check(fake.sent[0].value(forHTTPHeaderField: "Authorization") == "Bearer KEY" && fake.body(0)["input"] as? String == "weather?", "ChatGPT request")
    check((fake.body(0)["instructions"] as? String ?? "").contains("Park City, Utah"), "the town is passed on")
}
do {
    let fake = Fake([
        (200, #"{"stop_reason":"pause_turn","container":{"id":"c1"},"content":[{"type":"text","text":"Let me look."},{"type":"server_tool_use","id":"s"}]}"#),
        (200, #"{"stop_reason":"end_turn","content":[{"type":"web_search_tool_result","content":[]},{"type":"text","text":"It's "},{"type":"text","text":"sunny.","citations":[{"url":"https://weather.gov/b","title":"NWS"}]}]}"#),
    ])
    let answer = try await client(.claude, fake).ask("weather?")
    check(answer.text == "It's sunny." && answer.sources.count == 1, "Claude answer without the preamble")
    check(fake.sent.count == 2 && fake.body(1)["container"] as? String == "c1" && (fake.body(1)["messages"] as? [Any])?.count == 2, "a paused Claude turn is resumed")
    check(fake.body(0)["fallbacks"] as? String == "default" && fake.sent[0].value(forHTTPHeaderField: "anthropic-beta") != nil, "Opus asks for a fallback")
}
do {
    let fake = Fake([(200, #"{"stop_reason":"end_turn","content":[{"type":"text","text":"Hi."}]}"#)])
    _ = try await client(.claude, fake, model: "claude-haiku-5-5").ask("hi")
    check(fake.body(0)["fallbacks"] == nil, "Haiku doesn't")
}
do {
    let fake = Fake([(200, #"{"candidates":[{"content":{"parts":[{"text":"thinking","thought":true},{"text":"Four."}]}}]}"#)])
    let answer = try await client(.gemini, fake).ask("2+2")
    check(answer.text == "Four." && fake.sent[0].url?.absoluteString.hasSuffix("/models/gemini-3.8-flash:generateContent") == true, "Gemini")
}
do {
    let fake = Fake([(200, #"{"choices":[{"message":{"content":"Four."}}]}"#)])
    let answer = try await client(.custom, fake).ask("2+2")
    check(answer.text == "Four." && fake.sent[0].url?.absoluteString == "http://localhost:1/v1/chat/completions", "own agent")
}
for (status, body, expected) in [(401, #"{"error":{"message":"bad key"}}"#, "API key"), (429, "{}", "out of credit"), (404, "{}", "model"), (200, "<html>", "isn't an answer"), (200, "{}", "empty")] {
    do {
        _ = try await client(.openAI, Fake([(status, body)])).ask("x")
        check(false, "error \(status)")
    } catch {
        check((error as? AgentError)?.errorDescription?.contains(expected) == true, "error \(status) is explained")
    }
}

print(failures == 0 ? "All passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
