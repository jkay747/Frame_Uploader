import Foundation

/// Follows a running speech transcript: waits for the wake phrase, then collects the question said after it
/// until the speaker stops. Knows nothing about audio, so it can be checked with plain text.
struct WakeTracker {
    enum Event: Equatable {
        /// The wake phrase was heard; a question should follow.
        case woke
        /// The speaker finished their question.
        case question(String)
        /// Nothing was asked after the wake phrase, or the speaker said "never mind".
        case gaveUp
    }

    /// How long the speaker has to be quiet for the question to be finished.
    static let endOfSpeech: TimeInterval = 1.8
    /// How long to wait for a question to start.
    static let noQuestion: TimeInterval = 7
    /// The longest question.
    static let longest: TimeInterval = 30

    private let phrase: [String]
    private(set) var isCollecting = false
    private(set) var question = ""

    private var lastWords: [String] = []
    private var lastChange = Date.distantPast
    private var wokeAt = Date.distantPast
    /// Where the question starts in the current transcript: right after the wake phrase, or at the start
    /// once the recogniser has begun a new transcript partway through the question.
    private var questionStart = 0
    /// What was asked in transcripts that have ended.
    private var earlier = ""

    init(phrase: String) {
        self.phrase = Self.words(phrase).map(\.plain)
    }

    /// Why this can't be a wake phrase, or nil if it's fine.
    static func problem(with phrase: String) -> String? {
        let words = words(phrase).map(\.plain)
        if words.isEmpty { return String(localized: "Type a wake phrase.") }
        if words.count < 2 || words.joined().count < 6 {
            return String(localized: "Use at least two words, such as “Hey Frame”. A short word would set it off by accident.")
        }
        return nil
    }

    /// The transcript so far. Call it for every update.
    mutating func heard(_ text: String, at now: Date) -> Event? {
        let words = Self.words(text)
        let plain = words.map(\.plain)
        guard !plain.isEmpty, plain != lastWords else { return nil }
        let previous = lastWords
        lastWords = plain
        lastChange = now

        if !isCollecting {
            guard let end = Self.end(of: phrase, in: plain) else { return nil }
            isCollecting = true
            wokeAt = now
            questionStart = end
            earlier = ""
            question = Self.join(words.dropFirst(end))
            return .woke
        }

        if let end = Self.end(of: phrase, in: plain) {
            questionStart = end
        } else if plain.first != previous.first, plain.count < previous.count {
            // Recognisers start a new transcript after a pause. Keep what was asked before it.
            startNewTranscript()
        }
        let current = Self.join(words.dropFirst(questionStart))
        question = [earlier, current].filter { !$0.isEmpty }.joined(separator: " ")
        return nil
    }

    /// Call a few times a second: notices when the speaker has stopped.
    mutating func tick(at now: Date) -> Event? {
        guard isCollecting else { return nil }
        if question.isEmpty {
            guard now.timeIntervalSince(wokeAt) >= Self.noQuestion else { return nil }
            reset()
            return .gaveUp
        }
        guard now.timeIntervalSince(lastChange) >= Self.endOfSpeech || now.timeIntervalSince(wokeAt) >= Self.longest else { return nil }
        let asked = question
        reset()
        let plain = Self.words(asked).map(\.plain).joined(separator: " ")
        return Self.cancelPhrases.contains(plain) ? .gaveUp : .question(asked)
    }

    /// What calls off a question: the English words, and the ones in the app's language.
    private static let cancelPhrases: Set<String> = {
        let own = String(localized: "never mind, nevermind, cancel, stop", comment: "Spoken words that call off a question, separated by commas")
        let all = ["never mind", "nevermind", "cancel", "stop"] + own.components(separatedBy: ",")
        return Set(all.map { words($0).map(\.plain).joined(separator: " ") })
    }()

    /// The recogniser was restarted: its next transcript starts from nothing.
    mutating func recognizerRestarted() {
        lastWords = []
        if isCollecting { startNewTranscript() }
    }

    /// Nothing has been said for this long.
    func quiet(for seconds: TimeInterval, at now: Date) -> Bool {
        now.timeIntervalSince(lastChange) >= seconds
    }

    private mutating func startNewTranscript() {
        earlier = question
        questionStart = 0
    }

    private mutating func reset() {
        isCollecting = false
        question = ""
        earlier = ""
        questionStart = 0
        lastWords = []
    }

    // MARK: - Words

    /// Words as written, with a plain form (lowercase, no accents or punctuation) to compare.
    static func words(_ text: String) -> [(written: String, plain: String)] {
        text.split(whereSeparator: \.isWhitespace).compactMap { word in
            let folded = String(word).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            let plain = String(folded.filter { $0.isLetter || $0.isNumber })
            return plain.isEmpty ? nil : (String(word), plain)
        }
    }

    private static func join(_ words: ArraySlice<(written: String, plain: String)>) -> String {
        words.map(\.written).joined(separator: " ")
    }

    /// The index just after the last place `phrase` appears in `words`, allowing one wrong letter in
    /// longer words ("frames" or "flame" for "frame").
    static func end(of phrase: [String], in words: [String]) -> Int? {
        guard !phrase.isEmpty, words.count >= phrase.count else { return nil }
        for start in stride(from: words.count - phrase.count, through: 0, by: -1) {
            let matches = zip(phrase, words[start...]).allSatisfy { wanted, said in
                wanted == said || (wanted.count >= 5 && isOneEditApart(wanted, said))
            }
            if matches { return start + phrase.count }
        }
        return nil
    }

    static func isOneEditApart(_ a: String, _ b: String) -> Bool {
        let long = Array(a.count >= b.count ? a : b), short = Array(a.count >= b.count ? b : a)
        guard long.count - short.count <= 1 else { return false }
        var i = 0
        while i < short.count, long[i] == short[i] { i += 1 }
        if long.count == short.count { return long.dropFirst(i + 1).elementsEqual(short.dropFirst(i + 1)) }
        return long.dropFirst(i + 1).elementsEqual(short.dropFirst(i))
    }
}
