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
            .select("story_id, user_id, author_name, title, description, opening, motif, length_name, total_chapters, genres, published_at")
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

    // MARK: Likes and comments (tables in 20261208000000_likes_comments.sql; RLS checks who may write)

    /// Like and comment counts for published stories, and which of them the reader has liked.
    func stats(storyIDs: [String]) async throws -> [String: StoryStats] {
        guard !storyIDs.isEmpty else { return [:] }
        struct CountRow: Decodable { let story_id: String; let like_count, comment_count: Int }
        struct LikeRow: Decodable { let story_id: String }
        async let countRows: [CountRow] = supabase.from("story_social_counts")
            .select("story_id, like_count, comment_count")
            .in("story_id", values: storyIDs)
            .execute()
            .value
        async let likeRows: [LikeRow] = myLikes(table: "story_likes", column: "story_id", ids: storyIDs)
        let liked = Set(try await likeRows.map(\.story_id))
        var stats: [String: StoryStats] = [:]
        for row in try await countRows {
            stats[row.story_id] = StoryStats(likes: row.like_count, comments: row.comment_count, liked: liked.contains(row.story_id))
        }
        return stats
    }

    func setLiked(_ liked: Bool, storyID: String) async throws {
        if liked {
            struct Row: Encodable { let story_id: String }
            // user_id defaults to the signed-in user. Liking twice is harmless.
            try await supabase.from("story_likes")
                .upsert(Row(story_id: storyID), onConflict: "story_id,user_id", returning: .minimal, ignoreDuplicates: true)
                .execute()
        } else {
            guard let userID = supabase.auth.currentUser?.id else { return }
            try await supabase.from("story_likes")
                .delete(returning: .minimal)
                .eq("story_id", value: storyID)
                .eq("user_id", value: userID)
                .execute()
        }
    }

    /// Every comment on a story, oldest first.
    func comments(storyID: String) async throws -> [ReaderComment] {
        let rows: [CommentRow] = try await supabase.from("story_comments_with_likes")
            .select(CommentRow.columns + ", like_count")
            .eq("story_id", value: storyID)
            .order("id")
            .execute()
            .value
        struct LikeRow: Decodable { let comment_id: Int }
        let likes: [LikeRow] = try await myLikes(table: "comment_likes", column: "comment_id", ids: rows.map { String($0.id) })
        let liked = Set(likes.map(\.comment_id))
        return rows.map { $0.model(liked: liked.contains($0.id)) }
    }

    func postComment(storyID: String, text: String, chapter: Int, genre: Genre, spoiler: Bool, parentID: Int?) async throws -> ReaderComment {
        struct Body: Encodable {
            let story_id, body, genre: String
            let chapter: Int
            let spoiler: Bool
            let parent_id: Int?
        }
        // The database sets the author and their name, so only the comment itself is sent.
        let row: CommentRow = try await supabase.from("story_comments")
            .insert(Body(story_id: storyID, body: text, genre: genre.rawValue, chapter: chapter, spoiler: spoiler, parent_id: parentID))
            .select(CommentRow.columns)
            .single()
            .execute()
            .value
        return row.model(liked: false)
    }

    func deleteComment(id: Int) async throws {
        try await supabase.from("story_comments").delete(returning: .minimal).eq("id", value: id).execute()
    }

    func setCommentLiked(_ liked: Bool, commentID: Int) async throws {
        if liked {
            struct Row: Encodable { let comment_id: Int }
            try await supabase.from("comment_likes")
                .upsert(Row(comment_id: commentID), onConflict: "comment_id,user_id", returning: .minimal, ignoreDuplicates: true)
                .execute()
        } else {
            guard let userID = supabase.auth.currentUser?.id else { return }
            try await supabase.from("comment_likes")
                .delete(returning: .minimal)
                .eq("comment_id", value: commentID)
                .eq("user_id", value: userID)
                .execute()
        }
    }

    // MARK: Safety (20261225225950_safety.sql)

    /// Reports a community story or comment. The database hides it from this reader afterwards.
    func report(_ target: ReportTarget, reason: ReportReason, details: String) async throws {
        struct Params: Encodable {
            let p_story_id: String
            let p_reason: String
            let p_comment_id: Int?
            let p_details: String
        }
        let params: Params
        switch target {
        case .story(let story):
            params = Params(p_story_id: story.id, p_reason: reason.rawValue, p_comment_id: nil, p_details: details)
        case .comment(let comment, let storyID):
            params = Params(p_story_id: storyID, p_reason: reason.rawValue, p_comment_id: comment.id, p_details: details)
        }
        try await supabase.rpc("report_content", params: params).execute()
    }

    /// Hides two readers' stories and comments from each other.
    func block(userID: String, name: String) async throws {
        struct Row: Encodable { let blocked_id, blocked_name: String }
        let shown = String(name.prefix(60))
        try await supabase.from("user_blocks")
            .upsert(Row(blocked_id: userID, blocked_name: shown.isEmpty ? "Reader" : shown),
                    onConflict: "blocker_id,blocked_id", returning: .minimal, ignoreDuplicates: true)
            .execute()
    }

    func unblock(userID: String) async throws {
        try await supabase.from("user_blocks").delete(returning: .minimal).eq("blocked_id", value: userID).execute()
    }

    func blockedReaders() async throws -> [BlockedReader] {
        struct Row: Decodable { let blocked_id, blocked_name: String }
        let rows: [Row] = try await supabase.from("user_blocks")
            .select("blocked_id, blocked_name")
            .order("created_at", ascending: false)
            .execute()
            .value
        return rows.map { BlockedReader(id: $0.blocked_id, name: $0.blocked_name) }
    }

    /// Permanently deletes the signed-in user and everything they made.
    func deleteAccount() async throws {
        try await supabase.rpc("delete_account").execute()
    }

    /// The signed-in user's rows in a likes table, for the given ids.
    private func myLikes<Row: Decodable>(table: String, column: String, ids: [String]) async throws -> [Row] {
        guard let userID = supabase.auth.currentUser?.id, !ids.isEmpty else { return [] }
        return try await supabase.from(table)
            .select(column)
            .eq("user_id", value: userID)
            .in(column, values: ids)
            .execute()
            .value
    }

    // MARK: Types

    struct StoryStats: Equatable {
        var likes = 0
        var comments = 0
        var liked = false
    }

    private struct CommentRow: Decodable {
        static let columns = "id, user_id, author_name, parent_id, chapter, genre, body, spoiler, created_at"

        let id: Int
        let user_id, author_name, genre, body, created_at: String
        let parent_id: Int?
        let chapter: Int
        let spoiler: Bool
        var like_count: Int?

        func model(liked: Bool) -> ReaderComment {
            let seconds = created_at.replacing(/\.\d+/, with: "")
            return ReaderComment(
                id: id,
                authorID: user_id,
                name: author_name,
                chapter: chapter,
                genre: Genre(rawValue: genre) ?? .mystery,
                createdAt: (try? Date(seconds, strategy: .iso8601)) ?? Date(),
                text: body,
                likes: like_count ?? 0,
                liked: liked,
                spoiler: spoiler,
                own: user_id.lowercased() == supabase.auth.currentUser?.id.uuidString.lowercased(),
                parentId: parent_id
            )
        }
    }

    struct FeedPage {
        let stories: [CommunityStory]
        /// nil when there is nothing older to load.
        let nextCursor: String?
    }

    private struct CommunityRow: Decodable {
        let story_id, user_id, author_name, title, description, opening, motif, length_name, published_at: String
        let total_chapters: Int
        let genres: [String]

        /// The exact database timestamp (microseconds matter), written with "Z" because a "+" is unsafe in a URL.
        var cursor: String { published_at.replacingOccurrences(of: "+00:00", with: "Z") }

        var model: CommunityStory {
            // Whole seconds are enough for "2h ago", and the plain ISO format rejects fractions.
            let seconds = published_at.replacing(/\.\d+/, with: "")
            return CommunityStory(
                id: story_id,
                authorID: user_id,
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
