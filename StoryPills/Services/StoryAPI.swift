import Foundation

/// Talks to the Story Pill backend in `backend/`. The backend holds the Claude API key;
/// the app never sees it.
struct StoryAPI {
    static let shared = StoryAPI()

    /// Set `StoryAPIBaseURL` in Info.plist to point at a deployed server.
    /// The simulator can reach the backend on your Mac at localhost.
    let baseURL: URL = {
        let value = Bundle.main.object(forInfoDictionaryKey: "StoryAPIBaseURL") as? String
        return URL(string: value ?? "") ?? URL(string: "http://localhost:3000")!
    }()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120 // a chapter can take ~30s or more to write
        return URLSession(configuration: config)
    }()

    // MARK: Endpoints

    func concept(genre: Genre, topic: String?) async throws -> StoryConcept {
        struct Body: Encodable { let genre: String; let topic: String?; let count: Int }
        struct Reply: Decodable { let concepts: [ConceptDTO] }
        let reply: Reply = try await post("api/concepts", Body(genre: genre.rawValue, topic: topic, count: 1))
        guard let first = reply.concepts.first else { throw StoryAPIError.server("No story was returned.") }
        return first.model
    }

    func chapter(
        concept: StoryConcept,
        genre: Genre,
        number: Int,
        total: Int,
        previous: [(chapter: Chapter, genre: Genre)]
    ) async throws -> Chapter {
        struct ConceptBody: Encodable { let title, description, opening: String }
        struct Previous: Encodable { let title, summary, genre: String }
        struct Body: Encodable {
            let concept: ConceptBody
            let genre: String
            let chapterNumber: Int
            let totalChapters: Int
            let previousChapters: [Previous]
        }
        struct Reply: Decodable { let title, kicker, summary: String; let paragraphs, events: [String] }

        let body = Body(
            concept: ConceptBody(title: concept.title, description: concept.description, opening: concept.opening),
            genre: genre.rawValue,
            chapterNumber: number,
            totalChapters: total,
            previousChapters: previous.map { Previous(title: $0.chapter.title, summary: $0.chapter.summary, genre: $0.genre.rawValue) }
        )
        let reply: Reply = try await post("api/chapters", body)
        return Chapter(title: reply.title, kicker: reply.kicker, text: reply.paragraphs, summary: reply.summary, events: reply.events)
    }

    // MARK: Plumbing

    private struct ConceptDTO: Decodable {
        let title, description, opening, motif: String
        let tags: [String]
        var model: StoryConcept {
            StoryConcept(title: title, description: description, opening: opening, motif: Motif(rawValue: motif) ?? .moon, tags: tags)
        }
    }

    private struct ErrorReply: Decodable { let error: String }

    private func post<Body: Encodable, Reply: Decodable>(_ path: String, _ body: Body) async throws -> Reply {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw StoryAPIError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw StoryAPIError.unreachable }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(ErrorReply.self, from: data))?.error
            throw StoryAPIError.server(message ?? "The storyteller had a problem (\(http.statusCode)).")
        }
        return try JSONDecoder().decode(Reply.self, from: data)
    }
}

enum StoryAPIError: LocalizedError {
    case unreachable
    case server(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: "Couldn't reach the story server. Is the backend running?"
        case .server(let message): message
        }
    }
}
