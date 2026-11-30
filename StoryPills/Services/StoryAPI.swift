import Foundation
import Supabase

/// Shared Supabase client. The URL and publishable key come from Info.plist and are safe
/// to ship in the app; Row Level Security in the database decides what each user can see.
let supabase = SupabaseClient(
    supabaseURL: URL(string: Bundle.main.object(forInfoDictionaryKey: "SupabaseURL") as? String ?? "")!,
    supabaseKey: Bundle.main.object(forInfoDictionaryKey: "SupabaseKey") as? String ?? ""
)

/// Story generation (Edge Functions in `supabase/functions/`) and the reader's saved stories.
struct StoryAPI {
    static let shared = StoryAPI()

    // MARK: Writing

    func concept(genre: Genre, topic: String?) async throws -> StoryConcept {
        struct Body: Encodable { let genre: String; let topic: String?; let count: Int }
        struct Reply: Decodable { let concepts: [ConceptDTO] }
        let reply: Reply = try await invoke("concepts", Body(genre: genre.rawValue, topic: topic, count: 1))
        guard let first = reply.concepts.first else { throw StoryAPIError.server("No story was returned.") }
        return first.model
    }

    /// Creates the story in the database and writes chapter 1.
    func startStory(concept: StoryConcept, length: StoryLength, genre: Genre) async throws -> WrittenChapter {
        struct ConceptBody: Encodable { let title, description, opening, motif: String; let tags: [String] }
        struct StoryBody: Encodable { let concept: ConceptBody; let lengthName: String; let totalChapters: Int }
        struct Body: Encodable { let genre: String; let story: StoryBody }
        let body = Body(genre: genre.rawValue, story: StoryBody(
            concept: ConceptBody(title: concept.title, description: concept.description, opening: concept.opening,
                                 motif: concept.motif.rawValue, tags: concept.tags),
            lengthName: length.name,
            totalChapters: length.chapters
        ))
        return try await invoke("chapters", body)
    }

    /// Writes the next chapter of a saved story. The server reads the story so far from the database.
    func nextChapter(storyID: String, genre: Genre) async throws -> WrittenChapter {
        struct Body: Encodable { let genre: String; let storyId: String }
        return try await invoke("chapters", Body(genre: genre.rawValue, storyId: storyID))
    }

    // MARK: Library (read straight from the database; RLS limits it to the signed-in user)

    func library() async throws -> [SavedStory] {
        try await supabase.from("stories")
            .select("id, title, description, opening, motif, tags, length_name, total_chapters, journey, status")
            .order("updated_at", ascending: false)
            .execute()
            .value
    }

    func chapters(storyID: String) async throws -> [Chapter] {
        let rows: [ChapterDTO] = try await supabase.from("chapters")
            .select("number, genre, title, kicker, paragraphs, summary, events")
            .eq("story_id", value: storyID)
            .order("number")
            .execute()
            .value
        return rows.map(\.model)
    }

    // MARK: Community

    static let feedPageSize = 10

    /// One page of published stories, newest first. `before` is the previous page's `nextCursor`.
    func communityFeed(genre: Genre?, before cursor: String?, limit: Int = feedPageSize) async throws -> FeedPage {
        var query = supabase.from("community_stories")
            .select("story_id, author_name, title, description, opening, motif, length_name, total_chapters, genres, published_at")
        if let genre { query = query.contains("genres", value: [genre.rawValue]) }
        if let cursor { query = query.lt("published_at", value: cursor) }
        let rows: [CommunityRow] = try await query
            .order("published_at", ascending: false)
            .limit(limit)
            .execute()
            .value
        return FeedPage(stories: rows.map(\.model), nextCursor: rows.count == limit ? rows.last?.cursor : nil)
    }

    /// Ids of the signed-in user's own stories that are in the community.
    func publishedStoryIDs() async throws -> Set<String> {
        struct Row: Decodable { let story_id: String }
        guard let userID = supabase.auth.currentUser?.id else { return [] }
        let rows: [Row] = try await supabase.from("community_stories")
            .select("story_id")
            .eq("user_id", value: userID)
            .execute()
            .value
        return Set(rows.map(\.story_id))
    }

    /// Publishes a completed story, or takes it down. Returns whether it is now published.
    func setPublished(_ publish: Bool, storyID: String) async throws -> Bool {
        struct Body: Encodable { let storyId: String; let publish: Bool }
        struct Reply: Decodable { let published: Bool }
        let reply: Reply = try await invoke("publish", Body(storyId: storyID, publish: publish))
        return reply.published
    }

    // MARK: Types

    struct FeedPage {
        let stories: [CommunityStory]
        /// nil when there is nothing older to load.
        let nextCursor: String?
    }

    private struct CommunityRow: Decodable {
        let story_id, author_name, title, description, opening, motif, length_name, published_at: String
        let total_chapters: Int
        let genres: [String]

        /// The exact database timestamp (microseconds matter), written with "Z" because a "+" is unsafe in a URL.
        var cursor: String { published_at.replacingOccurrences(of: "+00:00", with: "Z") }

        var model: CommunityStory {
            // Whole seconds are enough for "2h ago", and the plain ISO format rejects fractions.
            let seconds = published_at.replacing(/\.\d+/, with: "")
            return CommunityStory(
                id: story_id,
                title: title,
                author: author_name,
                genres: genres.compactMap(Genre.init(rawValue:)),
                summary: description,
                opening: opening,
                motif: Motif(rawValue: motif) ?? .moon,
                length: StoryLength.saved(name: length_name, chapters: total_chapters),
                publishedAt: (try? Date(seconds, strategy: .iso8601)) ?? Date()
            )
        }
    }

    struct WrittenChapter: Decodable {
        let storyId: String
        let status: String
        let chapter: ChapterDTO
    }

    struct ChapterDTO: Decodable {
        let number: Int
        let genre: String
        let title, kicker, summary: String
        let paragraphs, events: [String]
        var model: Chapter { Chapter(title: title, kicker: kicker, text: paragraphs, summary: summary, events: events) }
    }

    struct SavedStory: Decodable {
        let id: String
        let title, description, opening, motif: String
        let tags: [String]
        let length_name: String
        let total_chapters: Int
        let journey: [String]
        let status: String

        var concept: StoryConcept {
            StoryConcept(title: title, description: description, opening: opening, motif: Motif(rawValue: motif) ?? .moon, tags: tags)
        }

        var length: StoryLength { .saved(name: length_name, chapters: total_chapters) }

        var book: LibraryBook {
            let genres = journey.compactMap(Genre.init(rawValue:))
            let done = status == "completed"
            return LibraryBook(
                id: id,
                title: title,
                meta: "\(genres.first?.name ?? "Story") · \(length_name)",
                status: done ? .completed : .inProgress,
                progress: Int(Double(journey.count) / Double(max(total_chapters, 1)) * 100),
                chapterLabel: done ? "\(total_chapters) chapters · Completed" : "Chapter \(journey.count) of \(total_chapters)",
                genre: genres.first ?? .mystery,
                summary: description,
                journey: genres
            )
        }
    }

    private struct ConceptDTO: Decodable {
        let title, description, opening, motif: String
        let tags: [String]
        var model: StoryConcept {
            StoryConcept(title: title, description: description, opening: opening, motif: Motif(rawValue: motif) ?? .moon, tags: tags)
        }
    }

    // MARK: Plumbing

    private struct ErrorReply: Decodable { let error: String }

    private func invoke<Body: Encodable, Reply: Decodable>(_ function: String, _ body: Body) async throws -> Reply {
        do {
            // A chapter can take ~30s to write, so allow up to 2 minutes.
            return try await supabase.functions.invoke(function, options: FunctionInvokeOptions(body: body, timeoutInterval: 120))
        } catch FunctionsError.httpError(let code, let data) {
            let message = (try? JSONDecoder().decode(ErrorReply.self, from: data))?.error
            throw StoryAPIError.server(message ?? "The storyteller had a problem (\(code)).")
        } catch is URLError {
            throw StoryAPIError.unreachable
        }
    }
}

enum StoryAPIError: LocalizedError {
    case unreachable
    case server(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: "Couldn't reach the story server. Check your internet connection."
        case .server(let message): message
        }
    }
}
