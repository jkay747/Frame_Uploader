import Foundation

/// The AI agents a question can go to. Each uses the user's own key, billed by that company.
enum AgentProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAI
    case claude
    case gemini
    /// Anything that speaks OpenAI's chat completions format: Ollama or LM Studio on this network,
    /// OpenRouter, or the user's own agent.
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAI: return "ChatGPT (OpenAI)"
        case .claude: return "Claude (Anthropic)"
        case .gemini: return "Gemini (Google)"
        case .custom: return String(localized: "My own agent")
        }
    }

    /// The name on the answer card.
    var shortTitle: String {
        switch self {
        case .openAI: return "ChatGPT"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .custom: return String(localized: "My agent")
        }
    }

    /// The first is the default. Any other model ID can be typed in.
    var models: [String] {
        switch self {
        case .openAI: return ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6-luna"]
        case .claude: return ["claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"]
        case .gemini: return ["gemini-3.8-flash"]
        case .custom: return []
        }
    }

    var keyPage: URL? {
        switch self {
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .claude: return URL(string: "https://platform.claude.com/settings/keys")
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")
        case .custom: return nil
        }
    }

    var note: String {
        switch self {
        case .openAI, .claude:
            return String(localized: "Can search the web, so it can answer about weather, news and scores. Uses an API key, billed separately from a \(shortTitle) subscription.")
        case .gemini:
            return String(localized: "Answers from what the model knows; it doesn't search the web here, so it can't tell you today's weather or news. Uses a Gemini API key.")
        case .custom:
            return String(localized: "Any agent with an OpenAI-style chat address, such as Ollama or LM Studio on this network, OpenRouter, or one you run yourself.")
        }
    }
}

struct AgentSource: Codable, Hashable, Sendable {
    var title: String
    var url: String

    /// "nytimes.com", for the card.
    var site: String {
        let host = URL(string: url)?.host ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

struct AgentAnswer: Equatable, Sendable {
    var text: String
    var sources: [AgentSource] = []
}

enum AgentError: LocalizedError, Equatable {
    case notSetUp(String)
    case refused(String)
    case display(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp(let text), .refused(let text), .display(let text): return text
        }
    }
}

/// Asks one question and returns the answer.
struct AgentClient {
    typealias Transport = (URLRequest) async throws -> (Data, Int)

    var provider: AgentProvider
    var model: String
    var apiKey: String
    /// For `custom`: e.g. "http://localhost:11434/v1".
    var baseURL = ""
    /// The user's town, for weather and "near me".
    var place = ""
    var timeZone = TimeZone.current
    var send: Transport

    func ask(_ question: String, now: Date = Date()) async throws -> AgentAnswer {
        let answer: AgentAnswer
        switch provider {
        case .openAI: answer = try Self.parseOpenAI(try await post(openAIRequest(question, now: now)))
        case .claude: answer = try await askClaude(question, now: now)
        case .gemini: answer = try Self.parseGemini(try await post(geminiRequest(question, now: now)))
        case .custom: answer = try Self.parseChat(try await post(chatRequest(question, now: now)))
        }
        let text = AgentText.plain(answer.text)
        guard !text.isEmpty else { throw AgentError.refused(String(localized: "\(provider.shortTitle) sent back an empty answer. Try asking again.")) }
        return AgentAnswer(text: text, sources: answer.sources)
    }

    /// What the agent is told about where its answer goes.
    func instructions(now: Date) -> String {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = timeZone
        clock.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm a"
        var text = """
            Someone asked this question out loud at home, and your answer will be shown on a picture frame on the wall, read from across the room. \
            Answer in the language of the question, in at most 60 words. Use plain sentences, or up to five short lines starting with "- " for a list. \
            Don't use headings, bold, tables, links or emoji, and don't end with a question, because they can't reply. \
            The question came through speech recognition, so read past misheard words. \
            It is \(clock.string(from: now)) (\(timeZone.identifier)).
            """
        let town = place.trimmingCharacters(in: .whitespacesAndNewlines)
        if !town.isEmpty { text += " The home is in \(town)." }
        return text
    }

    // MARK: - OpenAI

    /// https://developers.openai.com/api/docs/guides/tools-web-search
    func openAIRequest(_ question: String, now: Date) throws -> URLRequest {
        try request("https://api.openai.com/v1/responses", headers: ["Authorization": "Bearer \(apiKey)"], body: [
            "model": model,
            "instructions": instructions(now: now),
            "input": question,
            "tools": [["type": "web_search"]],
            "store": false,
        ])
    }

    static func parseOpenAI(_ json: [String: Any]) throws -> AgentAnswer {
        var answer = AgentAnswer(text: "")
        for item in json["output"] as? [[String: Any]] ?? [] where item["type"] as? String == "message" {
            for part in item["content"] as? [[String: Any]] ?? [] {
                if part["type"] as? String == "refusal" {
                    throw AgentError.refused(String(localized: "ChatGPT declined to answer that."))
                }
                guard part["type"] as? String == "output_text" else { continue }
                answer.text += part["text"] as? String ?? ""
                for note in part["annotations"] as? [[String: Any]] ?? [] { answer.add(note) }
            }
        }
        return answer
    }

    // MARK: - Claude

    private static let claudeResumes = 4

    func claudeRequest(messages: [[String: Any]], container: String?, now: Date) throws -> URLRequest {
        var headers = ["x-api-key": apiKey, "anthropic-version": "2026-10-21"]
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16_000,
            "system": instructions(now: now),
            "messages": messages,
            // A spoken question wants a quick answer.
            "output_config": ["effort": "low"],
            "tools": [[
                "type": "web_search_20260318", "name": "web_search", "max_uses": 3,
                "user_location": ["type": "approximate", "timezone": timeZone.identifier],
            ] as [String: Any]],
        ]
        if let container { body["container"] = container }
        // If the model's safety check declines by mistake, Anthropic passes the question to another model.
        // Haiku and older models don't take this.
        if ["claude-opus-5", "claude-fable-5", "claude-sonnet-5-"].contains(where: model.hasPrefix) {
            headers["anthropic-beta"] = "server-side-fallback-2026-07-01"
            body["fallbacks"] = "default"
        }
        return try request("https://api.anthropic.com/v1/messages", headers: headers, body: body)
    }

    private func askClaude(_ question: String, now: Date) async throws -> AgentAnswer {
        var messages: [[String: Any]] = [["role": "user", "content": question]]
        var container: String?
        for _ in 0..<Self.claudeResumes {
            let json = try await post(claudeRequest(messages: messages, container: container, now: now))
            container = (json["container"] as? [String: Any])?["id"] as? String ?? container
            // A long search pauses the turn: send it back as it is and Claude carries on.
            guard json["stop_reason"] as? String == "pause_turn", let content = json["content"] else {
                return try Self.parseClaude(json)
            }
            messages.append(["role": "assistant", "content": content])
        }
        throw AgentError.refused(String(localized: "Claude took too long searching the web. Try asking again."))
    }

    static func parseClaude(_ json: [String: Any]) throws -> AgentAnswer {
        if json["stop_reason"] as? String == "refusal" {
            throw AgentError.refused(String(localized: "Claude declined to answer that."))
        }
        var answer = AgentAnswer(text: "")
        for block in json["content"] as? [[String: Any]] ?? [] {
            let type = block["type"] as? String ?? ""
            if type == "text" {
                answer.text += block["text"] as? String ?? ""
                for note in block["citations"] as? [[String: Any]] ?? [] { answer.add(note) }
            } else if type == "server_tool_use" || type.hasSuffix("tool_result") {
                // Anything said before a search ("Let me look that up") isn't the answer.
                answer = AgentAnswer(text: "")
            }
        }
        return answer
    }

    // MARK: - Gemini

    /// Google Search grounding is left off: Google's terms want its search suggestions shown with every
    /// grounded answer, and a picture on a frame can't show working links.
    func geminiRequest(_ question: String, now: Date) throws -> URLRequest {
        let name = model.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._"))) ?? model
        return try request("https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent", headers: ["x-goog-api-key": apiKey], body: [
            "system_instruction": ["parts": [["text": instructions(now: now)]]],
            "contents": [["role": "user", "parts": [["text": question]]] as [String: Any]],
        ])
    }

    static func parseGemini(_ json: [String: Any]) throws -> AgentAnswer {
        if (json["promptFeedback"] as? [String: Any])?["blockReason"] != nil {
            throw AgentError.refused(String(localized: "Gemini declined to answer that."))
        }
        let candidate = (json["candidates"] as? [[String: Any]])?.first
        let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        return AgentAnswer(text: text)
    }

    // MARK: - Any OpenAI-style agent

    func chatRequest(_ question: String, now: Date) throws -> URLRequest {
        guard let url = Self.chatURL(baseURL) else {
            throw AgentError.notSetUp(String(localized: "Enter your agent's address, such as http://localhost:11434/v1."))
        }
        var body: [String: Any] = [
            "messages": [
                ["role": "system", "content": instructions(now: now)],
                ["role": "user", "content": question],
            ],
            "stream": false,
        ]
        if !model.isEmpty { body["model"] = model }
        return try request(url, headers: apiKey.isEmpty ? [:] : ["Authorization": "Bearer \(apiKey)"], body: body)
    }

    /// The chat address for whatever was typed: "localhost:11434/v1", with or without the last part.
    static func chatURL(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        if !text.hasSuffix("/chat/completions") { text += "/chat/completions" }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme ?? ""), url.host?.isEmpty == false else { return nil }
        return text
    }

    static func parseChat(_ json: [String: Any]) throws -> AgentAnswer {
        let message = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        return AgentAnswer(text: message?["content"] as? String ?? "")
    }

    // MARK: - Sending

    private func request(_ address: String, headers: [String: String], body: [String: Any]) throws -> URLRequest {
        guard let url = URL(string: address) else { throw AgentError.notSetUp(String(localized: "That address isn't valid.")) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func post(_ request: URLRequest) async throws -> [String: Any] {
        let (data, status) = try await send(request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let who = provider.shortTitle
        guard (200..<300).contains(status) else {
            let detail = (json?["error"] as? [String: Any])?["message"] as? String ?? json?["error"] as? String
            let tail = detail.map { String(localized: " \(who) said: \($0.prefix(300))") } ?? ""
            switch status {
            case 401, 403: throw AgentError.refused(String(localized: "\(who) didn't accept the API key. Check it in the AI Agent window.\(tail)"))
            case 404: throw AgentError.refused(String(localized: "\(who) doesn't know the model “\(model)”, or the address is wrong.\(tail)"))
            case 429: throw AgentError.refused(String(localized: "\(who) is turning requests away: too many at once, or the account is out of credit.\(tail)"))
            default: throw AgentError.refused(String(localized: "\(who) answered with error \(status).\(tail)"))
            }
        }
        guard let json else { throw AgentError.refused(String(localized: "\(who) sent something that isn't an answer. Check the address.")) }
        return json
    }
}

private extension AgentAnswer {
    mutating func add(_ citation: [String: Any]) {
        guard let url = citation["url"] as? String, url.hasPrefix("http"), !sources.contains(where: { $0.url == url }) else { return }
        sources.append(AgentSource(title: citation["title"] as? String ?? url, url: url))
    }
}

/// Tidies an answer for a picture: agents write Markdown even when asked not to.
enum AgentText {
    static func plain(_ markdown: String) -> String {
        var text = markdown
        func replace(_ pattern: String, _ with: String) {
            text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        // Reasoning some local models print before the answer.
        replace("(?s)<think>.*?</think>", "")
        // Citations such as ([site](https://…)), then other links.
        replace("\\s*\\(\\[[^\\]]*\\]\\([^)]*\\)\\)", "")
        replace("!?\\[([^\\]]*)\\]\\([^)]*\\)", "$1")
        replace("(?m)^\\s{0,3}#{1,6}\\s+", "")
        replace("\\*\\*|__|`+", "")
        replace("(?m)^\\s*[*•-]\\s+", "• ")
        replace("(?<![\\w*])\\*(?=\\S)([^*\\n]+)(?<=\\S)\\*(?![\\w*])", "$1")
        replace("[ \\t]+(\\n|$)", "$1")
        replace("\\n{2,}", "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
