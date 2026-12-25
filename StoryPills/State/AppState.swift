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
    /// Like and comment counts of published stories, from the database.
    @Published private var storyStats: [String: StoryAPI.StoryStats] = [:]
    /// Loaded comment threads, by story id.
    @Published private(set) var commentThreads: [String: [ReaderComment]] = [:]
    /// The last like or comment that failed to save.
    @Published var socialError: String?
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

    // MARK: Age check

    /// Story Pills is for adults. Set once the birth date entered before sign-up passes; the
    /// date itself is never stored or sent.
    @Published private(set) var ageConfirmed = false
    private static let ageBlockedKey = "story-pills-age-blocked-at"

    /// True for a day after an under-18 birth date, so going back doesn't allow a second guess.
    /// It expires so that an adult who picked the wrong year isn't locked out for good.
    @Published private(set) var ageBlocked = AppState.isAgeBlocked()

    private static func isAgeBlocked() -> Bool {
        guard let since = UserDefaults.standard.object(forKey: ageBlockedKey) as? Date else { return false }
        return Date().timeIntervalSince(since) < 24 * 60 * 60
    }

    func refreshAgeBlock() { ageBlocked = Self.isAgeBlocked() }

    func checkAge(birthDate: Date) {
        let age = Calendar(identifier: .gregorian).dateComponents([.year], from: birthDate, to: Date()).year ?? 0
        if age >= 18 {
            ageConfirmed = true
        } else {
            UserDefaults.standard.set(Date(), forKey: Self.ageBlockedKey)
            ageBlocked = true
        }
    }

    /// Where email links send the user. Must be listed under Authentication → URL Configuration
    /// → Redirect URLs in the Supabase dashboard.
    static let authRedirect = URL(string: "storypills://auth-callback")!
    /// Password-reset emails use their own path so the app knows to ask for a new password.
    static let resetRedirect = URL(string: "storypills://reset-password")!

    /// Creates an account. Returns false when Supabase wants the email confirmed first.
    func signUp(name: String, email: String, password: String) async throws -> Bool {
        let response = try await supabase.auth.signUp(email: email, password: password, data: ["name": .string(name), "confirmed_18_plus": .bool(true)], redirectTo: Self.authRedirect)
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
        ageConfirmed = false // the next sign-up may be someone else
        communityFilter = nil
        communityCursor = nil
        communityLoading = false
        communityLoaded = false
        communityError = nil
        selectedCommunity = nil
        readingCommunity = nil
        publishedIDs = []
        storyStats = [:]
        commentThreads = [:]
        socialError = nil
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
            let stories = try await api.communityFeed(genre: nil, before: nil, limit: 3).stories
            communityHighlights = stories
            await loadStats(for: stories.map(\.id))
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
            await loadStats(for: page.stories.map(\.id))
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
            await loadStats(for: page.stories.map(\.id))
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

    // MARK: Likes and comments

    func isLiked(_ storyID: String) -> Bool { storyStats[storyID]?.liked ?? false }
    func likeCount(_ storyID: String) -> Int { storyStats[storyID]?.likes ?? 0 }

    func commentCount(_ storyID: String) -> Int {
        commentThreads[storyID]?.count ?? storyStats[storyID]?.comments ?? 0
    }

    func comments(for storyID: String) -> [ReaderComment] { commentThreads[storyID] ?? [] }

    /// Only published stories take new likes and comments.
    func isPublic(_ storyID: String) -> Bool {
        publishedIDs.contains(storyID)
            || readingCommunity?.id == storyID
            || communityFeed.contains { $0.id == storyID }
            || communityHighlights?.contains { $0.id == storyID } == true
    }

    /// Refreshes counts for these stories. Failures keep the counts already shown.
    func loadStats(for storyIDs: [String]) async {
        let owner = supabase.auth.currentUser?.id
        guard let stats = try? await api.stats(storyIDs: storyIDs), owner == supabase.auth.currentUser?.id else { return }
        storyStats.merge(stats) { _, new in new }
    }

    func toggleLike(storyID: String) {
        let before = storyStats[storyID] ?? StoryAPI.StoryStats()
        var after = before
        after.liked.toggle()
        after.likes = max(0, before.likes + (after.liked ? 1 : -1))
        storyStats[storyID] = after
        socialError = nil
        Task {
            do {
                try await api.setLiked(after.liked, storyID: storyID)
            } catch {
                if storyStats[storyID] == after { storyStats[storyID] = before }
                socialError = "Couldn't save your like. \(error.localizedDescription)"
            }
        }
    }

    func loadComments(storyID: String) async {
        let owner = supabase.auth.currentUser?.id
        do {
            let comments = try await api.comments(storyID: storyID)
            guard owner == supabase.auth.currentUser?.id else { return }
            commentThreads[storyID] = comments
            storyStats[storyID]?.comments = comments.count
        } catch {
            if !Self.isCancellation(error) { socialError = error.localizedDescription }
        }
    }

    func postComment(storyID: String, text: String, chapter: Int, genre: Genre, spoiler: Bool, parentID: Int?) async throws {
        let comment = try await api.postComment(storyID: storyID, text: text, chapter: chapter, genre: genre, spoiler: spoiler, parentID: parentID)
        var thread = commentThreads[storyID] ?? []
        if !thread.contains(where: { $0.id == comment.id }) { thread.append(comment) }
        commentThreads[storyID] = thread
        storyStats[storyID]?.comments = thread.count
    }

    func deleteComment(_ comment: ReaderComment, storyID: String) {
        socialError = nil
        Task {
            do {
                try await api.deleteComment(id: comment.id)
                // Replies go with it (on delete cascade).
                commentThreads[storyID]?.removeAll { $0.id == comment.id || $0.parentId == comment.id }
                if let count = commentThreads[storyID]?.count { storyStats[storyID]?.comments = count }
            } catch {
                socialError = "Couldn't delete the comment. \(error.localizedDescription)"
            }
        }
    }

    func toggleCommentLike(_ comment: ReaderComment, storyID: String) {
        let liked = !comment.liked
        updateComment(comment.id, storyID: storyID) { $0.liked = liked; $0.likes = max(0, $0.likes + (liked ? 1 : -1)) }
        socialError = nil
        Task {
            do {
                try await api.setCommentLiked(liked, commentID: comment.id)
            } catch {
                updateComment(comment.id, storyID: storyID) { $0.liked = !liked; $0.likes = max(0, $0.likes + (liked ? -1 : 1)) }
                socialError = "Couldn't save your like. \(error.localizedDescription)"
            }
        }
    }

    // MARK: Safety

    /// True for your own content, which can't be reported or blocked.
    func isMe(_ userID: String) -> Bool {
        supabase.auth.currentUser?.id.uuidString.lowercased() == userID.lowercased()
    }

    func report(_ target: ReportTarget, reason: ReportReason, details: String) async throws {
        try await api.report(target, reason: reason, details: details)
    }

    /// The database already hides reported content from this reader; this updates what is on
    /// screen. Separate from `report` so the thank-you message can finish first.
    func hideReported(_ target: ReportTarget) {
        switch target {
        case .story(let story):
            hideStories { $0.id == story.id }
        case .comment(let comment, let storyID):
            hideComments(in: storyID) { $0.id == comment.id }
        }
    }

    func block(userID: String, name: String) async throws {
        try await api.block(userID: userID, name: name)
        hideStories { $0.authorID == userID }
        for storyID in Array(commentThreads.keys) {
            hideComments(in: storyID) { $0.authorID == userID }
        }
    }

    func unblock(_ reader: BlockedReader) async throws {
        try await api.unblock(userID: reader.id)
    }

    func blockedReaders() async throws -> [BlockedReader] {
        try await api.blockedReaders()
    }

    /// Deletes the account on the server, then signs out here.
    func deleteAccount() async throws {
        try await api.deleteAccount()
        logout()
        profile = UserProfile(name: "", email: "")
        authMode = .signup
    }

    /// Drops hidden stories at once, and leaves one that is open.
    private func hideStories(_ hidden: (CommunityStory) -> Bool) {
        communityFeed.removeAll(where: hidden)
        communityHighlights?.removeAll(where: hidden)
        let previewing = screen == .communityPreview && selectedCommunity.map(hidden) == true
        let reading = screen == .reading && readingCommunity.map(hidden) == true
        if previewing || reading { go(.community) }
    }

    /// Drops hidden comments and their replies.
    private func hideComments(in storyID: String, _ hidden: (ReaderComment) -> Bool) {
        guard let thread = commentThreads[storyID] else { return }
        let gone = Set(thread.filter(hidden).map(\.id))
        let kept = thread.filter { comment in
            if let parentId = comment.parentId, gone.contains(parentId) { return false }
            return !gone.contains(comment.id)
        }
        commentThreads[storyID] = kept
        storyStats[storyID]?.comments = kept.count
    }

    /// A local-only change, such as revealing a spoiler.
    func updateComment(_ id: Int, storyID: String, _ change: (inout ReaderComment) -> Void) {
        guard let index = commentThreads[storyID]?.firstIndex(where: { $0.id == id }) else { return }
        change(&commentThreads[storyID]![index])
    }
}
