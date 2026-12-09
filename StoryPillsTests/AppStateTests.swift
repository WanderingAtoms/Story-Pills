import XCTest
@testable import StoryPills

/// Unit tests for the reading loop and navigation in State/AppState.swift.
/// Every test here stays offline: none of them reach a path that calls Supabase.
@MainActor
final class AppStateTests: XCTestCase {

    private var app: AppState!

    override func setUp() async throws {
        app = AppState()
    }

    private func chapter(_ n: Int) -> Chapter {
        Chapter(title: "Chapter \(n)", kicker: "", text: ["Text \(n)"])
    }

    /// Waits for the background chapter task to finish.
    private func waitFor(_ condition: @escaping () -> Bool, timeout: TimeInterval = 3) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: Start-up

    func test_IOS_S01_firstLaunchShowsOnboarding_returningVisitorSeesLogin() throws {
        try XCTSkipIf(supabase.auth.currentUser != nil, "a session is saved on this simulator")
        UserDefaults.standard.removeObject(forKey: "story-pills-onboarding")
        XCTAssertEqual(AppState().screen, .onboarding(1))
        UserDefaults.standard.set("complete", forKey: "story-pills-onboarding")
        XCTAssertEqual(AppState().screen, .auth)
    }

    func test_IOS_S02_openAuthRemembersOnboardingIsDone() {
        UserDefaults.standard.removeObject(forKey: "story-pills-onboarding")
        app.openAuth(.signup)
        XCTAssertEqual(app.screen, .auth)
        XCTAssertEqual(app.authMode, .signup)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "story-pills-onboarding"), "complete")
    }

    // MARK: Create flow

    func test_IOS_S03_continueFromHomeStartsTheJourneyWithTheChosenGenre() {
        app.genre = .horror
        app.searchQuery = "old text"
        app.continueFromHome()
        XCTAssertEqual(app.journey, [.horror])
        XCTAssertEqual(app.searchQuery, "")
        XCTAssertEqual(app.screen, .storyIdea)
    }

    func test_IOS_S04_choosingAPillAddsItToTheJourneyAndStartsWriting() {
        app.journey = [.mystery]
        app.choosePill(.romance)
        XCTAssertEqual(app.genre, .romance)
        XCTAssertEqual(app.journey, [.mystery, .romance])
        XCTAssertEqual(app.screen, .generating)
    }

    // MARK: Reading loop (US-08, US-09, US-10)

    func test_IOS_S05_nextOnAWrittenChapterJustTurnsThePage() {
        app.storyChapters = [chapter(1), chapter(2), chapter(3)]
        app.journey = [.mystery, .humor, .horror]
        app.chapter = 1
        app.screen = .reading
        XCTAssertTrue(app.nextChapterIsWritten)
        app.nextFromReading()
        XCTAssertEqual(app.chapter, 2)
        XCTAssertEqual(app.genre, .humor, "genre follows the pill chosen for that chapter")
        XCTAssertEqual(app.screen, .reading)
    }

    func test_IOS_S06_nextOnTheNewestChapterAsksForAPill() {
        app.length = StoryLength.all[0] // 4 chapters
        app.storyChapters = [chapter(1), chapter(2)]
        app.chapter = 2
        XCTAssertFalse(app.nextChapterIsWritten)
        app.nextFromReading()
        XCTAssertEqual(app.screen, .pills)
    }

    func test_IOS_S07_nextOnTheLastChapterShowsTheEnding() {
        app.length = StoryLength.all[0]
        app.storyChapters = (1...4).map(chapter)
        app.chapter = 4
        app.nextFromReading()
        XCTAssertEqual(app.screen, .ending)
    }

    func test_IOS_S08_communityStoryReturnsToTheFeedInsteadOfAskingForAPill() {
        app.readingCommunity = CommunityStory(id: "c1", title: "T", author: "A", genres: [.mystery], summary: "", opening: "",
                                              motif: .moon, length: StoryLength.all[0], publishedAt: Date())
        app.storyChapters = [chapter(1)]
        app.chapter = 1
        app.nextFromReading()
        XCTAssertEqual(app.screen, .community)
    }

    // MARK: Loading screens and errors (US-14)

    func test_IOS_S09_writingWithoutAStoryIdeaShowsAnErrorInsteadOfHanging() async {
        app.go(.storyLoading)
        await waitFor { self.app.storyError != nil }
        XCTAssertEqual(app.storyError, "Pick a story idea first.")
        XCTAssertEqual(app.screen, .storyLoading, "stays on the loading screen with Try Again")
    }

    func test_IOS_S10_nextChapterWithoutASavedStoryShowsAnError() async {
        app.selectedConcept = SampleData.storyConcepts[0]
        app.currentStoryID = nil
        app.chapter = 1
        app.go(.generating)
        await waitFor { self.app.storyError != nil }
        XCTAssertEqual(app.storyError, "Open the story again to continue it.")
    }

    func test_IOS_S11_cancelWhileWritingUndoesThePill() {
        app.journey = [.mystery]
        app.choosePill(.horror)
        app.cancelGeneration()
        XCTAssertEqual(app.journey, [.mystery])
        XCTAssertEqual(app.screen, .pills)
        XCTAssertNil(app.storyError)
    }

    func test_IOS_S12_cancelNeverRemovesTheFirstPill() {
        app.journey = [.mystery]
        app.screen = .generating
        app.cancelGeneration()
        XCTAssertEqual(app.journey, [.mystery])
    }

    func test_IOS_S13_cancelWhileLoadingChapterOneGoesBackToLength() {
        app.screen = .storyLoading
        app.cancelGeneration()
        XCTAssertEqual(app.screen, .storyLength)
    }

    func test_IOS_S14_restartClearsTheStory() {
        app.chapter = 3
        app.journey = [.horror, .humor, .romance]
        app.storyChapters = [chapter(1)]
        app.currentStoryID = "s1"
        app.selectedConcept = SampleData.storyConcepts[0]
        app.restart()
        XCTAssertEqual(app.chapter, 1)
        XCTAssertEqual(app.journey, [.mystery])
        XCTAssertTrue(app.storyChapters.isEmpty)
        XCTAssertNil(app.currentStoryID)
        XCTAssertNil(app.selectedConcept)
        XCTAssertEqual(app.screen, .home)
    }

    // MARK: Library and journey (US-12, US-17)

    func test_IOS_S15_openBookShowsDetails() {
        let book = SampleData.libraryBooks[1]
        app.openBook(book)
        XCTAssertEqual(app.selectedBook, book)
        XCTAssertEqual(app.screen, .details)
    }

    func test_IOS_S16_journeyIsCompleteFromTheEndingOrAFinishedBook() {
        app.openJourney(back: .ending)
        XCTAssertTrue(app.journeyCompleted)
        XCTAssertEqual(app.journeyBack, .ending)

        let inProgress = SampleData.libraryBooks.first { $0.status == .inProgress }!
        app.selectedBook = inProgress
        app.openJourney(back: .details, bookJourney: inProgress.journey)
        XCTAssertFalse(app.journeyCompleted)
        XCTAssertEqual(app.journey, inProgress.journey)
        XCTAssertEqual(app.screen, .journey)
    }

    func test_IOS_S17_readingAnUnknownBookDoesNothing() async {
        app.selectedBook = SampleData.libraryBooks[0] // not in the (empty) saved list
        app.screen = .details
        await app.readBook()
        XCTAssertEqual(app.screen, .details)
    }

    // MARK: Community and privacy

    func test_IOS_S18_onlyPublishedStoriesAcceptLikesAndComments() {
        XCTAssertFalse(app.isPublic("mine"))
        app.publishedIDs = ["mine"]
        XCTAssertTrue(app.isPublic("mine"))
        let story = CommunityStory(id: "feed", title: "T", author: "A", genres: [], summary: "", opening: "",
                                   motif: .moon, length: StoryLength.all[0], publishedAt: Date())
        app.communityFeed = [story]
        XCTAssertTrue(app.isPublic("feed"))
        app.communityFeed = []
        app.communityHighlights = [story]
        XCTAssertTrue(app.isPublic("feed"))
        XCTAssertFalse(app.isPublic("someone-elses-private-story"))
    }

    func test_IOS_S19_countsDefaultToZeroBeforeLoading() {
        XCTAssertEqual(app.likeCount("x"), 0)
        XCTAssertEqual(app.commentCount("x"), 0)
        XCTAssertFalse(app.isLiked("x"))
        XCTAssertTrue(app.comments(for: "x").isEmpty)
    }

    func test_IOS_S20_logoutClearsEveryonesDataFromMemory() {
        app.libraryBooks = SampleData.libraryBooks
        app.currentStoryID = "s1"
        app.storyChapters = [chapter(1)]
        app.publishedIDs = ["s1"]
        app.communityFeed = [CommunityStory(id: "c", title: "T", author: "A", genres: [], summary: "", opening: "",
                                            motif: .moon, length: StoryLength.all[0], publishedAt: Date())]
        app.communityLoaded = true
        app.logout()
        XCTAssertTrue(app.libraryBooks.isEmpty)
        XCTAssertNil(app.currentStoryID)
        XCTAssertTrue(app.storyChapters.isEmpty)
        XCTAssertTrue(app.publishedIDs.isEmpty)
        XCTAssertTrue(app.communityFeed.isEmpty)
        XCTAssertFalse(app.communityLoaded)
        XCTAssertNil(app.communityHighlights)
        XCTAssertEqual(app.authMode, .login)
        XCTAssertEqual(app.screen, .auth)
    }

    func test_IOS_S21_authRedirectsUseTheAppScheme() {
        XCTAssertEqual(AppState.authRedirect.scheme, "storypills")
        XCTAssertEqual(AppState.resetRedirect.scheme, "storypills")
        XCTAssertNotEqual(AppState.authRedirect.host, AppState.resetRedirect.host,
                          "the app tells reset links apart by host")
    }
}
