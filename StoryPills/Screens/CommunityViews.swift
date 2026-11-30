import SwiftUI

// MARK: - Community feed

struct CommunityView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette
    @State private var commentStory: CommunityStory?

    var body: some View {
        ScreenScroll(bottomInset: 110) {
            TopBar()
            HeadingBlock(eyebrow: "Read what others created", eyebrowIcon: nil, line1: "Stories From", line2: "Other Readers")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("All", genre: nil)
                    ForEach(Genre.allCases) { genre in chip(genre.name, genre: genre) }
                }
            }
            .padding(.bottom, 14)

            LazyVStack(spacing: 16) {
                ForEach(app.communityFeed) { story in
                    feedCard(story)
                        .onAppear {
                            if story.id == app.communityFeed.last?.id { Task { await app.loadMoreCommunity() } }
                        }
                }
                if app.communityLoading {
                    LoadingDots().frame(maxWidth: .infinity).padding(.vertical, 12)
                } else if let error = app.communityError {
                    VStack(spacing: 10) {
                        Text(error).font(Theme.body(14)).foregroundStyle(palette.muted).multilineTextAlignment(.center)
                        Button("Try Again") { Task { await app.loadCommunity(genre: app.communityFilter) } }
                            .font(Theme.body(14, .semibold)).foregroundStyle(Theme.lilac).buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 30)
                } else if app.communityFeed.isEmpty && app.communityLoaded {
                    Text(emptyMessage)
                        .font(Theme.body(14)).foregroundStyle(palette.muted).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity).padding(.vertical, 30)
                }
            }
        }
        // Own task: SwiftUI cancels the refresh action when the view updates mid-load.
        .refreshable { await Task { await app.loadCommunity(genre: app.communityFilter) }.value }
        .task { await app.loadCommunity(genre: app.communityFilter) }
        .sheet(item: $commentStory) { story in
            CommentsSheet(
                comments: app.comments(for: story.id),
                chapter: 1,
                genre: story.genres.first ?? .mystery,
                simple: true
            )
        }
    }

    private var emptyMessage: String {
        if let genre = app.communityFilter { return "No \(genre.name.lowercased()) stories yet." }
        return "No stories yet. Finish one and be the first to publish!"
    }

    private func chip(_ title: String, genre: Genre?) -> some View {
        let selected = app.communityFilter == genre
        return Button(title) { Task { await app.loadCommunity(genre: genre) } }
            .font(Theme.body(13, .semibold))
            .foregroundStyle(selected ? .white : palette.muted)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(selected ? AnyShapeStyle(Theme.primaryGradient) : AnyShapeStyle(palette.surface), in: Capsule())
            .overlay(Capsule().stroke(palette.surfaceBorder))
            .buttonStyle(.plain)
    }

    private func feedCard(_ story: CommunityStory) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AvatarBadge(initials: story.initials, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(story.author).font(Theme.body(13, .semibold)).foregroundStyle(palette.text)
                    Text(story.sharedAgo).font(Theme.body(11)).foregroundStyle(palette.faint)
                }
                Spacer()
                Image(systemName: "ellipsis").foregroundStyle(palette.faint)
            }
            MotifArt(motif: story.motif, accent: story.genres.first?.summaryAccent ?? Theme.violet)
                .frame(height: 170)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(story.title).font(Theme.heading(16, .bold)).foregroundStyle(palette.text).lineLimit(1)
                    Text(story.length.name).font(Theme.body(11)).foregroundStyle(palette.faint)
                }
                Spacer()
                Image(systemName: "book").foregroundStyle(palette.muted)
            }
            GenrePath(genres: story.genres, size: 10)
            Text("\(story.opening) \(story.summary)")
                .font(Theme.body(13)).foregroundStyle(palette.muted).lineLimit(3)
            HStack(spacing: 8) {
                Button { app.toggleLike(storyID: story.id) } label: {
                    Label("\(app.likeCount(story.id))", systemImage: app.isLiked(story.id) ? "heart.fill" : "heart")
                        .foregroundStyle(app.isLiked(story.id) ? Genre.romance.accent : palette.text)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .glassCard(cornerRadius: 12)
                }
                Button { commentStory = story } label: {
                    Label("\(app.commentCount(story.id))", systemImage: "bubble.left")
                        .foregroundStyle(palette.text)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .glassCard(cornerRadius: 12)
                }
                Spacer()
                Button("Read Story") { app.openCommunityStory(story) }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Theme.primaryGradient, in: RoundedRectangle(cornerRadius: 12))
            }
            .font(Theme.body(12, .semibold))
            .buttonStyle(.plain)
        }
        .padding(14)
        .glassCard(cornerRadius: 22)
    }
}

// MARK: - Community story preview ("Take a peek inside")

struct CommunityPreviewView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette

    @State private var opening = false

    var body: some View {
        if let story = app.selectedCommunity { preview(story) }
    }

    private func preview(_ story: CommunityStory) -> some View {
        ScreenScroll {
            TopBar(title: "Story opening", onBack: { app.go(.community) })
            HeadingBlock(eyebrow: "Take a peek inside", line1: "Take a Peek", line2: "Inside ✨")

            VStack(alignment: .leading, spacing: 0) {
                MotifArt(motif: story.motif, accent: story.genres.first?.summaryAccent ?? Theme.violet, cornerRadius: 0)
                    .frame(height: 180)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Created by \(story.author)".uppercased()).font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(Theme.eyebrow)
                    Text(story.title).font(Theme.heading(22)).tracking(-0.7).foregroundStyle(palette.text)
                    Text(story.summary).font(Theme.body(14)).foregroundStyle(palette.muted)
                    HStack {
                        Rectangle().fill(palette.surfaceBorder).frame(height: 1)
                        Text("✦").foregroundStyle(Theme.lilac)
                        Rectangle().fill(palette.surfaceBorder).frame(height: 1)
                    }
                    .padding(.vertical, 6)
                    Text("OPENING SCENE").font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(palette.faint)
                    Text("“\(story.opening)”").font(Theme.reading).italic().foregroundStyle(palette.text.opacity(0.9)).lineSpacing(6)
                }
                .padding(18)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .glassCard(cornerRadius: 24)

            VStack(spacing: 10) {
                if let error = app.communityError {
                    Text(error).font(Theme.body(13)).foregroundStyle(palette.muted)
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
                Button {
                    opening = true
                    Task { await app.readCommunityStory(); opening = false }
                } label: { PrimaryLabel(title: opening ? "Opening…" : "Read Story", systemImage: "book") }
                    .buttonStyle(.primary)
                    .disabled(opening)
                Button("Back to Community") { app.go(.community) }
                    .buttonStyle(.secondary)
            }
            .padding(.top, 20)
        }
    }
}

// MARK: - Publish / unpublish one of your completed stories

struct PublishButton: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette
    let storyID: String
    @State private var confirming = false
    @State private var working = false
    @State private var error: String?

    private var published: Bool { app.publishedIDs.contains(storyID) }

    private var title: String {
        if working { return published ? "Removing…" : "Publishing…" }
        return published ? "Remove from Community" : "Publish to Community"
    }

    var body: some View {
        VStack(spacing: 8) {
            if published {
                Label("Published to the community", systemImage: "checkmark")
                    .font(Theme.body(12, .semibold)).foregroundStyle(Genre.fantasy.accent)
            }
            Button(title) { confirming = true }
                .buttonStyle(.secondary)
                .disabled(working)
            if let error {
                Text(error).font(Theme.body(12)).foregroundStyle(palette.muted).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .alert(published ? "Remove from the community?" : "Publish this story?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            if published {
                Button("Remove", role: .destructive) { submit(false) }
            } else {
                Button("Publish") { submit(true) }
            }
        } message: {
            Text(published
                ? "Other readers won't be able to open it anymore. It stays in your library."
                : "Every Story Pills reader will be able to read the whole story and see your profile name. You can remove it at any time.")
        }
    }

    private func submit(_ publish: Bool) {
        working = true
        error = nil
        Task {
            do { try await app.setPublished(publish, storyID: storyID) }
            catch { self.error = error.localizedDescription }
            working = false
        }
    }
}
