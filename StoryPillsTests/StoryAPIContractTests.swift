import XCTest
@testable import StoryPills

/// Contract tests: the app must decode exactly what the backend sends.
/// The JSON here is copied from the shapes in supabase/functions/chapters/index.ts and the
/// columns StoryAPI selects from PostgREST.
final class StoryAPIContractTests: XCTestCase {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    // MARK: chapters function reply

    func test_IOS_C01_decodesTheChaptersFunctionReply() throws {
        let json = """
        { "storyId": "aaaaaaaa-aaaa-4aaa-8aaa-000000000001", "status": "in_progress",
          "chapter": { "number": 1, "genre": "Mystery", "title": "The Dark Lamp", "kicker": "Something stirs",
                       "paragraphs": ["One.", "Two."], "summary": "Recap.", "events": ["A", "B", "C"] } }
        """
        let reply = try decode(StoryAPI.WrittenChapter.self, json)
        XCTAssertEqual(reply.storyId, "aaaaaaaa-aaaa-4aaa-8aaa-000000000001")
        XCTAssertEqual(reply.status, "in_progress")
        let chapter = reply.chapter.model
        XCTAssertEqual(chapter.title, "The Dark Lamp")
        XCTAssertEqual(chapter.kicker, "Something stirs")
        XCTAssertEqual(chapter.text, ["One.", "Two."])
        XCTAssertEqual(chapter.summary, "Recap.")
        XCTAssertEqual(chapter.events, ["A", "B", "C"])
    }

    func test_IOS_C02_missingChapterFieldFailsLoudly() {
        let json = #"{ "storyId": "x", "status": "completed", "chapter": { "number": 1, "genre": "Mystery" } }"#
        XCTAssertThrowsError(try decode(StoryAPI.WrittenChapter.self, json))
    }

    // MARK: Library rows (stories table)

    private func savedStory(journey: [String], total: Int, status: String) throws -> StoryAPI.SavedStory {
        let journeyJSON = journey.map { "\"\($0)\"" }.joined(separator: ",")
        return try decode(StoryAPI.SavedStory.self, """
        { "id": "s1", "title": "The Lighthouse", "description": "A keeper hears a voice.", "opening": "The lamp went dark.",
          "motif": "door", "tags": ["sea"], "length_name": "Short Story", "total_chapters": \(total),
          "journey": [\(journeyJSON)], "status": "\(status)" }
        """)
    }

    func test_IOS_C03_inProgressStoryBecomesALibraryBook() throws {
        let book = try savedStory(journey: ["Horror", "Romance"], total: 4, status: "in_progress").book
        XCTAssertEqual(book.status, .inProgress)
        XCTAssertEqual(book.progress, 50)
        XCTAssertEqual(book.chapterLabel, "Chapter 2 of 4")
        XCTAssertEqual(book.meta, "Horror · Short Story")
        XCTAssertEqual(book.genre, .horror)
        XCTAssertEqual(book.journey, [.horror, .romance])
    }

    func test_IOS_C04_completedStory() throws {
        let book = try savedStory(journey: ["Mystery", "Mystery", "Humor", "Fantasy"], total: 4, status: "completed").book
        XCTAssertEqual(book.status, .completed)
        XCTAssertEqual(book.progress, 100)
        XCTAssertEqual(book.chapterLabel, "4 chapters · Completed")
    }

    func test_IOS_C05_unknownGenresAreSkippedNotCrashed() throws {
        // e.g. a genre added on the server before the app knows it (NFR-M3 remote config).
        let book = try savedStory(journey: ["Sci-Fi", "Romance"], total: 4, status: "in_progress").book
        XCTAssertEqual(book.journey, [.romance])
        XCTAssertEqual(book.genre, .romance)
    }

    func test_IOS_C06_conceptAndLengthAreRestored() throws {
        let saved = try savedStory(journey: ["Mystery"], total: 4, status: "in_progress")
        XCTAssertEqual(saved.concept.title, "The Lighthouse")
        XCTAssertEqual(saved.concept.motif, .door)
        XCTAssertEqual(saved.concept.tags, ["sea"])
        XCTAssertEqual(saved.length, StoryLength.all[0])
    }

    func test_IOS_C07_unknownMotifFallsBackToMoon() throws {
        let saved = try decode(StoryAPI.SavedStory.self, """
        { "id": "s1", "title": "T", "description": "D", "opening": "O", "motif": "sword", "tags": [],
          "length_name": "Novel", "total_chapters": 12, "journey": [], "status": "in_progress" }
        """)
        XCTAssertEqual(saved.concept.motif, .moon)
        XCTAssertEqual(saved.book.progress, 0)
        XCTAssertEqual(saved.book.meta, "Story · Novel")
    }

    // MARK: Errors shown to the reader

    func test_IOS_C08_errorMessagesAreFriendly() {
        XCTAssertEqual(StoryAPIError.unreachable.errorDescription, "Couldn't reach the story server. Check your internet connection.")
        XCTAssertEqual(StoryAPIError.server("The storyteller is busy.").errorDescription, "The storyteller is busy.")
    }

    func test_IOS_C09_statsDefaultToZero() {
        let stats = StoryAPI.StoryStats()
        XCTAssertEqual(stats.likes, 0)
        XCTAssertEqual(stats.comments, 0)
        XCTAssertFalse(stats.liked)
    }

    func test_IOS_C10_statsForNoStoriesSkipsTheNetwork() async throws {
        // Returns before building any request.
        let stats = try await StoryAPI.shared.stats(storyIDs: [])
        XCTAssertTrue(stats.isEmpty)
    }

    func test_IOS_C11_feedPageSize() {
        XCTAssertEqual(StoryAPI.feedPageSize, 10)
    }
}
