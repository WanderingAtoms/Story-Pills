import XCTest
import SwiftUI
@testable import StoryPills

/// Unit tests for the plain data types in Models/Models.swift.
final class ModelsTests: XCTestCase {

    // MARK: Genre (US-06, US-09: the pills)

    func test_IOS_U01_sixGenresMatchTheBackendList() {
        // Must match GENRES in supabase/functions/_shared/storyteller.ts, or the server rejects the pill.
        XCTAssertEqual(Genre.allCases.map(\.rawValue), ["Mystery", "Romance", "Horror", "Fantasy", "Humor", "Adventure"])
    }

    func test_IOS_U02_everyPillHasNameIconAndTagline_soColorIsNeverTheOnlyClue() {
        for genre in Genre.allCases {
            XCTAssertFalse(genre.name.isEmpty, "\(genre) name")
            XCTAssertFalse(genre.symbol.isEmpty, "\(genre) symbol")
            XCTAssertFalse(genre.detail.isEmpty, "\(genre) tagline")
        }
        XCTAssertEqual(Set(Genre.allCases.map(\.symbol)).count, Genre.allCases.count, "symbols are distinct")
        XCTAssertEqual(Set(Genre.allCases.map(\.detail)).count, Genre.allCases.count, "taglines are distinct")
    }

    func test_IOS_U03_summaryAccentOnlyDiffersForHorror() {
        for genre in Genre.allCases where genre != .horror {
            XCTAssertEqual(genre.summaryAccent, genre.accent, "\(genre)")
        }
        XCTAssertNotEqual(Genre.horror.summaryAccent, Genre.horror.accent)
    }

    // MARK: StoryLength (US-03)

    func test_IOS_U04_builtInLengths() {
        XCTAssertEqual(StoryLength.all.map(\.name), ["Short Story", "Novella", "Novel"])
        XCTAssertEqual(StoryLength.all.map(\.chapters), [4, 8, 12])
        // The backend accepts 1 to 20 chapters (chapters/index.ts, stories.total_chapters check).
        XCTAssertTrue(StoryLength.all.allSatisfy { (1...20).contains($0.chapters) })
    }

    func test_IOS_U05_savedLengthMatchesABuiltInOne() {
        XCTAssertEqual(StoryLength.saved(name: "Novella", chapters: 8), StoryLength.all[1])
    }

    func test_IOS_U06_savedLengthFallsBackForUnknownOrChangedLengths() {
        // e.g. a story saved before chapter counts changed (remote config, NFR-M3).
        let old = StoryLength.saved(name: "Novella", chapters: 4)
        XCTAssertEqual(old.chapters, 4)
        XCTAssertEqual(old.name, "Novella")
        XCTAssertEqual(old.time, "4 chapters")
        XCTAssertNotEqual(old, StoryLength.all[1])
    }

    // MARK: UserProfile initials (avatars, comments)

    func test_IOS_U07_initials() {
        XCTAssertEqual(UserProfile(name: "Alex Morgan", email: "").initials, "AM")
        XCTAssertEqual(UserProfile(name: "maya", email: "").initials, "M")
        XCTAssertEqual(UserProfile(name: "Jordan Lee Park", email: "").initials, "JL")
        XCTAssertEqual(UserProfile(name: "  Leo   Chen  ", email: "").initials, "LC")
        XCTAssertEqual(UserProfile(name: "", email: "").initials, "")
        XCTAssertEqual(UserProfile(name: "Anonymous", email: "").initials, "A")
    }

    func test_IOS_U08_profileRoundTripsThroughCodable() throws {
        let profile = UserProfile(name: "Ava", email: "ava@example.com")
        let data = try JSONEncoder().encode(profile)
        XCTAssertEqual(try JSONDecoder().decode(UserProfile.self, from: data), profile)
    }

    // MARK: StoryDNA (US-17: the path of pills)

    func test_IOS_U09_dnaCountsAndPercentages() {
        let dna = StoryDNA(journey: [.fantasy, .fantasy, .fantasy, .mystery])
        XCTAssertEqual(dna.segments.map(\.genre), [.fantasy, .mystery])
        XCTAssertEqual(dna.segments.map(\.count), [3, 1])
        XCTAssertEqual(dna.segments.map(\.percentage), [75, 25])
        XCTAssertEqual(dna.title, "The Dream Weaver")
    }

    func test_IOS_U10_dnaClearLeaderGetsItsIdentity() {
        XCTAssertEqual(StoryDNA(journey: [.mystery]).title, "The Curious Detective")
        XCTAssertEqual(StoryDNA(journey: [.horror, .horror, .romance]).title, "The Fearless Wanderer")
        XCTAssertEqual(StoryDNA(journey: [.romance, .romance, .adventure]).title, "The Heart Chaser")
        XCTAssertEqual(StoryDNA(journey: [.adventure, .adventure, .fantasy]).title, "The Bold Explorer")
    }

    func test_IOS_U11_dnaTieIsThePlotTwister() {
        XCTAssertEqual(StoryDNA(journey: [.mystery, .romance]).title, "The Plot Twister")
        XCTAssertEqual(StoryDNA(journey: [.mystery, .romance, .horror, .fantasy]).title, "The Plot Twister")
    }

    func test_IOS_U12_dnaEmptyJourneyDoesNotCrash() {
        let dna = StoryDNA(journey: [])
        XCTAssertTrue(dna.segments.isEmpty)
        XCTAssertEqual(dna.title, "The Plot Twister")
    }

    /// FINDING F-06: Humor has no identity, so an all-Humor story is called "The Plot Twister",
    /// whose text says the reader "blended" genres.
    func test_IOS_U13_FINDING_humorOnlyStoryGetsTheBlendedIdentity() {
        let dna = StoryDNA(journey: [.humor, .humor, .humor])
        XCTAssertEqual(dna.segments.count, 1)
        XCTAssertEqual(dna.title, "The Plot Twister")
        XCTAssertTrue(dna.description.contains("blended"))
    }

    /// FINDING F-07: rounding can leave the DNA bar short of 100%.
    func test_IOS_U14_FINDING_percentagesCanSumTo99() {
        let dna = StoryDNA(journey: [.mystery, .romance, .horror])
        XCTAssertEqual(dna.segments.map(\.percentage).reduce(0, +), 99)
    }

    // MARK: Relative times on community cards and comments

    func test_IOS_U15_justNowForTheLastMinute() {
        let story = CommunityStory(id: "1", title: "T", author: "Ava Stone", genres: [.mystery], summary: "", opening: "",
                                   motif: .moon, length: StoryLength.all[0], publishedAt: Date().addingTimeInterval(-10))
        XCTAssertEqual(story.sharedAgo, "Just now")
        XCTAssertEqual(story.initials, "AS")
        let old = CommunityStory(id: "2", title: "T", author: "Ava", genres: [], summary: "", opening: "",
                                 motif: .moon, length: StoryLength.all[0], publishedAt: Date().addingTimeInterval(-7200))
        XCTAssertNotEqual(old.sharedAgo, "Just now")

        let comment = ReaderComment(id: 1, name: "Leo Chen", chapter: 1, genre: .humor, createdAt: Date(), text: "Hi", likes: 0)
        XCTAssertEqual(comment.time, "Just now")
        XCTAssertEqual(comment.initials, "LC")
        XCTAssertFalse(comment.spoiler)
        XCTAssertNil(comment.parentId)
    }

    // MARK: Screen

    func test_IOS_U16_tabBarOnlyOnTheFourMainScreens() {
        let withBar: [Screen] = [.home, .community, .library, .profile]
        let without: [Screen] = [.onboarding(1), .auth, .newPassword, .storyIdea, .storyLength, .storyLoading, .reading,
                                 .pills, .generating, .ending, .details, .journey, .communityPreview]
        XCTAssertTrue(withBar.allSatisfy(\.showsTabBar))
        XCTAssertTrue(without.allSatisfy { !$0.showsTabBar }, "reading screens stay distraction-free")
    }

    // MARK: Theme

    func test_IOS_U17_hexColorComponents() {
        let resolved = Color(hex: 0x966CFF).resolve(in: EnvironmentValues())
        XCTAssertEqual(Double(resolved.red), 0x96 / 255.0, accuracy: 0.01)
        XCTAssertEqual(Double(resolved.green), 0x6C / 255.0, accuracy: 0.01)
        XCTAssertEqual(Double(resolved.blue), 0xFF / 255.0, accuracy: 0.01)
    }
}
