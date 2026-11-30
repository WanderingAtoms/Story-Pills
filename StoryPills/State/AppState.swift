import SwiftUI
import Supabase

/// Every screen in the prototype. Mirrors the `Screen` union in App.tsx.
enum Screen: Hashable {
    case onboarding(Int)
    case auth
    case newPassword     // opened from a password-reset email
    case home            // "length" in the prototype: genre picker + community row
    case storyIdea
    case storyLength
    case storyLoading
    case reading
    case pills
    case generating
    case ending
    case library
    case details
    case journey
    case profile
    case community
    case communityPreview

    /// Screens that show the floating bottom tab bar.
    var showsTabBar: Bool {
        switch self {
        case .home, .community, .library, .profile: true
        default: false
        }
    }
}

enum AuthMode { case signup, login, forgot }

/// Central app state. Ported from the `App` component's useState hooks and handlers.
@MainActor
final class AppState: ObservableObject {
    @Published var screen: Screen
    @Published var authMode: AuthMode = .signup
    @Published var profile: UserProfile
    @Published var length = StoryLength.all[0]
    @Published var genre: Genre = .mystery
    @Published var chapter = 1
    @Published var searchQuery = ""
    @Published var searchBatch = 0
    @Published var selectedConcept: StoryConcept?
    @Published var selectedCommunity: CommunityStory?
    /// The community story in the reader, or nil when reading one of your own.
    @Published var readingCommunity: CommunityStory?
    @Published var readerComments = SampleData.readerComments
    @Published var communityFeed: [CommunityStory] = []
    /// Home row; nil until the first load finishes.
    @Published var communityHighlights: [CommunityStory]?
    @Published var communityFilter: Genre?
    @Published var communityLoading = false
    @Published var communityError: String?
    /// False until the feed has loaded once, so "no stories yet" doesn't flash first.
    @Published var communityLoaded = false
    @Published private var communityCursor: String?
    /// Bumped on every reload so a slow, outdated reply can't overwrite a newer one.
    private var feedRequest = 0
    /// Your own stories that are published.
    @Published var publishedIDs: Set<String> = []
    @Published private var likedStories: Set<String> = []
    @Published var communityComments: [String: [ReaderComment]] = [:]
    @Published var journey: [Genre] = [.mystery]
    @Published var selectedBook = SampleData.libraryBooks[0]
    @Published var journeyBack: Screen = .ending
    @Published var journeyCompleted = true
    /// Chapters written by the backend for the current story (index 0 = chapter 1).
    @Published var storyChapters: [Chapter] = []
    /// Set when the backend fails; the loading screens show it with Try Again.
    @Published var storyError: String?
    /// Database id of the story being read, once chapter 1 is saved.
    @Published var currentStoryID: String?
    /// The signed-in user's saved stories (Library).
    @Published var libraryBooks: [LibraryBook] = []
    @Published var libraryError: String?
    private var savedStories: [String: StoryAPI.SavedStory] = [:]

    @AppStorage("story-pills-light-theme") var lightTheme = false

    private let onboardingKey = "story-pills-onboarding"
    private var pendingTask: Task<Void, Never>?
    private var conceptTask: Task<StoryConcept, Error>?
    private let api = StoryAPI.shared

    init() {
        let defaults = UserDefaults.standard
        // Supabase keeps the session in the Keychain and refreshes it automatically.
        if let user = supabase.auth.currentUser {
            profile = Self.profile(from: user)
            screen = .home
        } else {
            profile = UserProfile(name: "Alex Morgan", email: "alex@example.com")
            screen = defaults.string(forKey: onboardingKey) == "complete" ? .auth : .onboarding(1)
        }
    }

    func go(_ next: Screen) {
        withAnimation(.easeInOut(duration: 0.3)) { screen = next }
        scheduleAutoAdvance(for: next)
    }

    /// Loading screens ask the backend for the next chapter, then open the reader.
    private func scheduleAutoAdvance(for next: Screen) {
        pendingTask?.cancel()
        guard next == .storyLoading || next == .generating else { return }
        storyError = nil
        pendingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let number = next == .storyLoading ? 1 : self.chapter + 1
                if number == 1 { self.storyChapters = [] }
                let written = try await self.writeChapter(number)
                guard !Task.isCancelled, self.screen == next else { return }
                self.storyChapters = Array(self.storyChapters.prefix(number - 1)) + [written]
                self.chapter = number
                self.go(.reading)
            } catch {
                guard !Task.isCancelled, self.screen == next else { return }
                self.storyError = error.localizedDescription
            }
        }
    }

    private func writeChapter(_ number: Int) async throws -> Chapter {
        let concept: StoryConcept
        if let selectedConcept {
            concept = selectedConcept
        } else if let conceptTask {
            concept = try await conceptTask.value
            selectedConcept = concept
        } else {
            throw StoryAPIError.server("Pick a story idea first.")
        }
        let chapterGenre = journey.indices.contains(number - 1) ? journey[number - 1] : genre
        let written: StoryAPI.WrittenChapter
        if number == 1 {
            written = try await api.startStory(concept: concept, length: length, genre: chapterGenre)
        } else if let currentStoryID {
            written = try await api.nextChapter(storyID: currentStoryID, genre: chapterGenre)
        } else {
            throw StoryAPIError.server("Open the story again to continue it.")
        }
        currentStoryID = written.storyId
        return written.chapter.model
    }

    /// "Try Again" on a loading screen.
    func retryGeneration() {
        if selectedConcept == nil { requestConcept() }
        scheduleAutoAdvance(for: screen)
    }

    /// "Cancel" on a loading screen.
    func cancelGeneration() {
        pendingTask?.cancel()
        storyError = nil
        if screen == .storyLoading {
            go(.storyLength)
        } else {
            if journey.count > 1 { journey.removeLast() }
            go(.pills)
        }
    }

    private var pendingTopic: String?

    /// Starts writing the story idea in the background while the reader picks a length.
    private func requestConcept() {
        let genre = self.genre
        let topic = pendingTopic
        let api = self.api
        conceptTask = Task { try await api.concept(genre: genre, topic: topic) }
    }

    // MARK: Auth

    func openAuth(_ mode: AuthMode) {
        UserDefaults.standard.set("complete", forKey: onboardingKey)
        authMode = mode
        go(.auth)
    }

    /// Where email links send the user. Must be listed under Authentication → URL Configuration
    /// → Redirect URLs in the Supabase dashboard.
    static let authRedirect = URL(string: "storypills://auth-callback")!
    /// Password-reset emails use their own path so the app knows to ask for a new password.
    static let resetRedirect = URL(string: "storypills://reset-password")!

    /// Creates an account. Returns false when Supabase wants the email confirmed first.
    func signUp(name: String, email: String, password: String) async throws -> Bool {
        let response = try await supabase.auth.signUp(email: email, password: password, data: ["name": .string(name)], redirectTo: Self.authRedirect)
        guard case .session(let session) = response else { return false }
        finishSignIn(session.user)
        return true
    }

    func logIn(email: String, password: String) async throws {
        let session = try await supabase.auth.signIn(email: email, password: password)
        finishSignIn(session.user)
    }

    func sendPasswordReset(email: String) async throws {
        try await supabase.auth.resetPasswordForEmail(email, redirectTo: Self.resetRedirect)
    }

    /// Called when a confirmation link opens the app: signs the user straight in.
    func handleAuthLink(_ url: URL) async {
        do {
            let session = try await supabase.auth.session(from: url)
            if url.host == Self.resetRedirect.host {
                // Signed in by the reset link; now ask for the new password.
                profile = Self.profile(from: session.user)
                go(.newPassword)
            } else {
                finishSignIn(session.user)
            }
        } catch {
            // e.g. the link was opened on a different device than the one that signed up.
            authMode = .login
            go(.auth)
        }
    }

    func setNewPassword(_ password: String) async throws {
        let user = try await supabase.auth.update(user: UserAttributes(password: password))
        finishSignIn(user)
    }

    private func finishSignIn(_ user: User) {
        profile = Self.profile(from: user)
        UserDefaults.standard.set("complete", forKey: onboardingKey)
        go(.home)
    }

    private static func profile(from user: User) -> UserProfile {
        let email = user.email ?? ""
        let name = user.userMetadata["name"]?.stringValue ?? email.split(separator: "@").first.map(String.init) ?? "Reader"
        return UserProfile(name: name, email: email)
    }

    func logout() {
        Task { try? await supabase.auth.signOut() }
        libraryBooks = []
        savedStories = [:]
        currentStoryID = nil
        storyChapters = []
        feedRequest += 1 // drop any feed reply still on its way
        communityFeed = []
        communityHighlights = nil
        communityFilter = nil
        communityCursor = nil
        communityLoading = false
        communityLoaded = false
        communityError = nil
        selectedCommunity = nil
        readingCommunity = nil
        publishedIDs = []
        likedStories = []
        communityComments = [:]
        authMode = .login
        go(.auth)
    }

    // MARK: Story flow

    func continueFromHome() {
        journey = [genre]
        searchQuery = ""
        go(.storyIdea)
    }

    func startFromTopic(_ topic: String, surprise: Bool = false) {
        let clean = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        searchQuery = surprise ? "surprise" : topic
        searchBatch = surprise ? searchBatch + 1 : 0
        // The backend writes the title, summary and opening while the reader picks a length.
        selectedConcept = nil
        currentStoryID = nil
        readingCommunity = nil
        pendingTopic = surprise || clean.isEmpty ? nil : clean
        requestConcept()
        storyChapters = []
        journey = [genre]
        chapter = 1
        go(.storyLength)
    }

    /// Chapters that are already written are simply read in order; only a new one needs a pill.
    var nextChapterIsWritten: Bool { chapter < storyChapters.count }

    func nextFromReading() {
        if nextChapterIsWritten {
            chapter += 1
            if journey.indices.contains(chapter - 1) { genre = journey[chapter - 1] }
        } else if readingCommunity != nil {
            go(.community)
        } else {
            go(chapter >= length.chapters ? .ending : .pills)
        }
    }

    func choosePill(_ value: Genre) {
        genre = value
        journey.append(value)
        go(.generating)
    }

    func restart() {
        chapter = 1
        journey = [.mystery]
        genre = .mystery
        selectedConcept = nil
        conceptTask = nil
        storyChapters = []
        currentStoryID = nil
        readingCommunity = nil
        searchQuery = ""
        go(.home)
    }

    // MARK: Library

    func openBook(_ book: LibraryBook) {
        selectedBook = book
        go(.details)
    }

    func openJourney(back: Screen, bookJourney: [Genre]? = nil) {
        journeyBack = back
        journeyCompleted = back == .ending || (back == .details && selectedBook.status == .completed)
        if back == .details, let bookJourney { journey = bookJourney }
        go(.journey)
    }

    func loadLibrary() async {
        do {
            let stories = try await api.library()
            savedStories = Dictionary(uniqueKeysWithValues: stories.map { ($0.id, $0) })
            libraryBooks = stories.filter { !$0.journey.isEmpty }.map(\.book)
            libraryError = nil
            // Kept separate so the Library still loads if the community can't be reached.
            if let ids = try? await api.publishedStoryIDs() { publishedIDs = ids }
        } catch {
            libraryError = error.localizedDescription
        }
    }

    /// Opens a saved story: completed stories start at chapter 1, in-progress ones at the latest chapter.
    func readBook() async {
        guard let saved = savedStories[selectedBook.id] else { return }
        do {
            let chapters = try await api.chapters(storyID: saved.id)
            guard !chapters.isEmpty else { return }
            pendingTask?.cancel()
            conceptTask = nil
            currentStoryID = saved.id
            readingCommunity = nil
            selectedConcept = saved.concept
            length = saved.length
            journey = selectedBook.journey
            storyChapters = chapters
            chapter = selectedBook.status == .completed ? 1 : chapters.count
            genre = journey.indices.contains(chapter - 1) ? journey[chapter - 1] : (journey.last ?? .mystery)
            go(.reading)
        } catch {
            libraryError = error.localizedDescription
        }
    }

    // MARK: Community

    /// Newest stories for the Home row.
    func loadCommunityHighlights() async {
        do {
            communityHighlights = try await api.communityFeed(genre: nil, before: nil, limit: 3).stories
        } catch {
            // The row keeps what it had; the Community tab shows errors.
        }
    }

    /// Loads the first page for a genre (nil = all), replacing the feed.
    func loadCommunity(genre: Genre?) async {
        feedRequest += 1
        let request = feedRequest
        if genre != communityFilter {
            communityFeed = []
            communityCursor = nil
        }
        communityFilter = genre
        communityLoading = true
        communityError = nil
        do {
            let page = try await api.communityFeed(genre: genre, before: nil)
            guard request == feedRequest else { return }
            communityFeed = page.stories
            communityLoaded = true
            communityCursor = page.nextCursor
        } catch {
            guard request == feedRequest else { return }
            if !Self.isCancellation(error) { communityError = error.localizedDescription }
        }
        communityLoading = false
    }

    /// Appends the next page when the reader reaches the end of the feed.
    func loadMoreCommunity() async {
        guard !communityLoading, let cursor = communityCursor else { return }
        let request = feedRequest
        communityLoading = true
        communityError = nil
        do {
            let page = try await api.communityFeed(genre: communityFilter, before: cursor)
            guard request == feedRequest else { return }
            let known = Set(communityFeed.map(\.id))
            communityFeed += page.stories.filter { !known.contains($0.id) }
            communityCursor = page.nextCursor
        } catch {
            guard request == feedRequest else { return }
            if !Self.isCancellation(error) { communityError = error.localizedDescription }
        }
        communityLoading = false
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    func openCommunityStory(_ story: CommunityStory) {
        selectedCommunity = story
        communityError = nil
        go(.communityPreview)
    }

    func readCommunityStory() async {
        guard let story = selectedCommunity else { return }
        communityError = nil
        do {
            let chapters = try await api.chapters(storyID: story.id)
            // The reader may have gone back (or logged out) while this was loading.
            guard screen == .communityPreview, selectedCommunity?.id == story.id else { return }
            guard !chapters.isEmpty else {
                communityError = "This story is no longer available."
                return
            }
            pendingTask?.cancel()
            conceptTask = nil
            selectedConcept = nil
            currentStoryID = nil
            readingCommunity = story
            storyChapters = chapters
            length = StoryLength(name: story.length.name, chapters: chapters.count, time: story.length.time, blurb: story.length.blurb)
            journey = story.genres
            genre = story.genres.first ?? .mystery
            chapter = 1
            go(.reading)
        } catch {
            guard screen == .communityPreview, selectedCommunity?.id == story.id else { return }
            communityError = error.localizedDescription
        }
    }

    func setPublished(_ publish: Bool, storyID: String) async throws {
        let owner = supabase.auth.currentUser?.id
        let published = try await api.setPublished(publish, storyID: storyID)
        guard owner == supabase.auth.currentUser?.id else { return }
        if published {
            publishedIDs.insert(storyID)
        } else {
            publishedIDs.remove(storyID)
            communityFeed.removeAll { $0.id == storyID }
            communityHighlights?.removeAll { $0.id == storyID }
        }
    }

    // Likes and comments are not saved to the backend yet: they last until the app closes.

    func toggleLike(storyID: String) {
        if likedStories.remove(storyID) == nil { likedStories.insert(storyID) }
    }

    func isLiked(_ storyID: String) -> Bool { likedStories.contains(storyID) }
    func likeCount(_ storyID: String) -> Int { isLiked(storyID) ? 1 : 0 }
    func commentCount(_ storyID: String) -> Int { communityComments[storyID]?.count ?? 0 }

    /// Comments for one community story.
    func comments(for storyID: String) -> Binding<[ReaderComment]> {
        Binding(get: { self.communityComments[storyID] ?? [] }, set: { self.communityComments[storyID] = $0 })
    }
}
