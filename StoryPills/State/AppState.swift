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
    @Published var selectedCommunity = SampleData.communityStories[0]
    @Published var readerComments = SampleData.readerComments
    @Published var communityFeed = SampleData.communityStories
    @Published var communityComments = SampleData.communityComments()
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
            throw StoryAPIError.server("Community stories can't be continued yet.")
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
        pendingTopic = surprise || clean.isEmpty ? nil : clean
        requestConcept()
        storyChapters = []
        journey = [genre]
        chapter = 1
        go(.storyLength)
    }

    func nextFromReading() {
        go(chapter >= length.chapters ? .ending : .pills)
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
            selectedConcept = saved.concept
            length = saved.length
            journey = selectedBook.journey
            genre = journey.last ?? .mystery
            storyChapters = chapters
            chapter = selectedBook.status == .completed ? 1 : chapters.count
            go(.reading)
        } catch {
            libraryError = error.localizedDescription
        }
    }

    // MARK: Community

    func openCommunityStory(_ story: CommunityStory) {
        selectedCommunity = story
        go(.communityPreview)
    }

    func readCommunityStory() {
        let story = selectedCommunity
        storyChapters = []
        currentStoryID = nil
        selectedConcept = StoryConcept(title: story.title, description: story.summary, opening: story.opening, motif: story.motif, tags: story.genres.map { $0.name.lowercased() })
        genre = story.genres.first ?? .mystery
        journey = story.genres
        length = StoryLength.all[0]
        chapter = 1
        go(.reading)
    }

    func toggleLike(storyID: String) {
        guard let index = communityFeed.firstIndex(where: { $0.id == storyID }) else { return }
        communityFeed[index].likes += communityFeed[index].liked ? -1 : 1
        communityFeed[index].liked.toggle()
    }

    func incrementCommentCount(storyID: String) {
        guard let index = communityFeed.firstIndex(where: { $0.id == storyID }) else { return }
        communityFeed[index].comments += 1
    }
}
