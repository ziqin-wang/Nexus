import Foundation

/// Where a project is on the way from an idea to a published result.
public enum ResearchStage: String, Codable, Sendable, CaseIterable, Hashable {
    case idea, experimenting, writing, review, done

    public var title: String {
        switch self {
        case .idea: L("Idea")
        case .experimenting: L("Experimenting")
        case .writing: L("Writing")
        case .review: L("Under Review")
        case .done: L("Finished")
        }
    }
}

/// Something to do next. A milestone is a date that matters: a submission, a talk, a report.
public struct ResearchTodo: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var title: String
    public var due: Date?
    public var isMilestone: Bool
    public var createdAt: Date
    public var doneAt: Date?

    public init(id: UUID = UUID(), title: String, due: Date? = nil, isMilestone: Bool = false, createdAt: Date = Date(), doneAt: Date? = nil) {
        self.id = id
        self.title = title
        self.due = due
        self.isMilestone = isMilestone
        self.createdAt = createdAt
        self.doneAt = doneAt
    }

    public var isOpen: Bool { doneAt == nil }

    /// Whole days until it is due (negative when late).
    public func daysLeft(now: Date, calendar: Calendar = .current) -> Int? {
        guard let due else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: due)).day
    }
}

/// A dated entry in the project's log. Key entries stand out and lead the report.
public struct ResearchNote: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var date: Date
    public var text: String
    public var isKey: Bool

    public init(id: UUID = UUID(), date: Date = Date(), text: String, isKey: Bool = false) {
        self.id = id
        self.date = date
        self.text = text
        self.isKey = isKey
    }
}

/// A web page, or a file or folder on this Mac.
public struct ResearchLink: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var title: String
    public var target: String

    public init(id: UUID = UUID(), title: String, target: String) {
        self.id = id
        self.title = title
        self.target = target
    }

    public var isWeb: Bool { target.hasPrefix("http://") || target.hasPrefix("https://") }

    public static func make(_ raw: String, title: String = "") throws -> ResearchLink {
        var target = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.hasPrefix("~/") { target = NSHomeDirectory() + target.dropFirst() }
        var name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.hasPrefix("/") {
            target = try InputValidator.filePath(target)
            if name.isEmpty { name = (target as NSString).lastPathComponent }
        } else {
            if !target.contains("://") { target = "https://" + target }
            guard let url = URL(string: target), let host = url.host(), host.contains("."), target.count <= 2_000,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw ValidationError.invalidURL }
            if name.isEmpty { name = host.replacingOccurrences(of: "www.", with: "") }
        }
        return ResearchLink(title: try InputValidator.displayName(name, field: "Title", maxLength: 80), target: target)
    }
}

/// The metric a project is judged by, and which way is better.
public struct ResearchGoal: Codable, Sendable, Hashable {
    public var metric: String
    public var higherIsBetter: Bool

    public init(metric: String, higherIsBetter: Bool) {
        self.metric = metric
        self.higherIsBetter = higherIsBetter
    }
}

/// A question worth answering, with what is to be done next, what was learned, and where things are.
/// Its experiments live in their own list and refer to it by name.
public struct ResearchProject: Codable, Identifiable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var question: String
    public var stage: ResearchStage
    /// Set aside for now: never flagged as stalled, listed last.
    public var onHold: Bool
    public var createdAt: Date
    public var todos: [ResearchTodo]
    public var notes: [ResearchNote]
    public var links: [ResearchLink]
    /// nil: worked out from the experiments.
    public var goal: ResearchGoal?
    public var baselineID: UUID?

    public init(id: UUID = UUID(), name: String, question: String = "", stage: ResearchStage = .experimenting, onHold: Bool = false, createdAt: Date = Date(), todos: [ResearchTodo] = [], notes: [ResearchNote] = [], links: [ResearchLink] = [], goal: ResearchGoal? = nil, baselineID: UUID? = nil) {
        self.id = id
        self.name = name
        self.question = question
        self.stage = stage
        self.onHold = onHold
        self.createdAt = createdAt
        self.todos = todos
        self.notes = notes
        self.links = links
        self.goal = goal
        self.baselineID = baselineID
    }

    /// Tolerant: only the name is required, so files from other versions keep loading.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        question = (try? c.decode(String.self, forKey: .question)) ?? ""
        stage = (try? c.decode(ResearchStage.self, forKey: .stage)) ?? .experimenting
        onHold = (try? c.decode(Bool.self, forKey: .onHold)) ?? false
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
        todos = (try? c.decode([ResearchTodo].self, forKey: .todos)) ?? []
        notes = (try? c.decode([ResearchNote].self, forKey: .notes)) ?? []
        links = (try? c.decode([ResearchLink].self, forKey: .links)) ?? []
        goal = try? c.decodeIfPresent(ResearchGoal.self, forKey: .goal)
        baselineID = try? c.decodeIfPresent(UUID.self, forKey: .baselineID)
    }

    /// Being worked on right now.
    public var isActive: Bool { !onHold && stage != .done }

    /// Open items: dated ones first by date, the rest in the order they were added.
    public var openTodos: [ResearchTodo] {
        todos.filter(\.isOpen).sorted { a, b in
            switch (a.due, b.due) {
            case (let x?, let y?): x == y ? a.createdAt < b.createdAt : x < y
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): a.createdAt < b.createdAt
            }
        }
    }

    public var nextMilestone: ResearchTodo? { openTodos.first { $0.isMilestone && $0.due != nil } }

    public func validated() throws -> ResearchProject {
        var copy = self
        copy.name = try InputValidator.displayName(name, field: "Project", maxLength: 60)
        copy.question = try InputValidator.optionalText(question, field: "Question", maxLength: 1_000)
        copy.todos = try todos.map { var t = $0; t.title = try InputValidator.displayName(t.title, field: "Title", maxLength: 300); return t }
        copy.notes = try notes.map { var n = $0; n.text = try InputValidator.optionalText(n.text, field: "Notes", maxLength: 20_000); return n }
            .filter { !$0.text.isEmpty }
        return copy
    }
}
