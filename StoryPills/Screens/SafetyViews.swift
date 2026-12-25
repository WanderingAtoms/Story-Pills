import SwiftUI

// MARK: - Story menu (report, block)

/// The "…" on a community story. Your own stories have nothing to report, so it stays hidden.
struct StoryMenu: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette
    let story: CommunityStory
    @State private var reporting: ReportTarget?
    @State private var confirmingBlock = false
    @State private var error: String?

    var body: some View {
        if !app.isMe(story.authorID) {
            Menu {
                Button("Report Story", systemImage: "flag") { reporting = .story(story) }
                Button("Block \(story.author)", systemImage: "hand.raised", role: .destructive) { confirmingBlock = true }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(palette.muted)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Story options")
            .sheet(item: $reporting) { ReportSheet(target: $0) }
            .blockAlert(name: story.author, isPresented: $confirmingBlock, onBlock: block)
            .alert("Couldn't block \(story.author)", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
        }
    }

    private func block() {
        Task {
            do { try await app.block(userID: story.authorID, name: story.author) }
            catch { self.error = error.localizedDescription }
        }
    }
}

extension View {
    func blockAlert(name: String, isPresented: Binding<Bool>, onBlock: @escaping () -> Void) -> some View {
        alert("Block \(name)?", isPresented: isPresented) {
            Button("Cancel", role: .cancel) {}
            Button("Block", role: .destructive, action: onBlock)
        } message: {
            Text("You won't see each other's stories or comments. They won't be told. You can unblock them from your profile.")
        }
    }
}

// MARK: - Report

struct ReportSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    let target: ReportTarget

    @State private var reason: ReportReason?
    @State private var details = ""
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?

    private var noun: String {
        switch target {
        case .story: "story"
        case .comment: "comment"
        }
    }

    var body: some View {
        SheetScaffold(eyebrow: "Community safety", title: sent ? "Report sent" : "Report this \(noun)") {
            if sent { thanks } else { form }
        }
        .onDisappear { if sent { app.hideReported(target) } }
    }

    private var thanks: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Thank you. We'll review it and remove it if it breaks our rules. You won't see this \(noun) anymore.")
                .font(Theme.body(15)).foregroundStyle(palette.muted)
            Button { dismiss() } label: { PrimaryLabel(title: "Done", systemImage: "checkmark") }
                .buttonStyle(.primary)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What's wrong with it? The author won't know who reported them.")
                .font(Theme.body(14)).foregroundStyle(palette.muted)
            VStack(spacing: 8) {
                ForEach(ReportReason.allCases) { option in
                    Button { reason = option } label: {
                        HStack {
                            Text(option.title).font(Theme.body(15, .semibold)).foregroundStyle(palette.text)
                            Spacer()
                            Image(systemName: reason == option ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(reason == option ? Theme.lilac : palette.faint)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                        .glassCard(cornerRadius: 14, tint: reason == option ? Theme.violet : nil, selected: reason == option)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(reason == option ? .isSelected : [])
                }
            }
            TextField("Anything else we should know? (optional)", text: $details, axis: .vertical)
                .lineLimit(2...5)
                .font(Theme.body(14))
                .foregroundStyle(palette.text)
                .padding(14)
                .glassCard(cornerRadius: 14)
                .onChange(of: details) { _, value in if value.count > 500 { details = String(value.prefix(500)) } }
            if let error {
                Text(error).font(Theme.body(13)).foregroundStyle(Genre.romance.accent)
            }
            Button(action: send) { PrimaryLabel(title: sending ? "Sending…" : "Send Report", systemImage: "flag") }
                .buttonStyle(.primary)
                .disabled(reason == nil || sending)
        }
    }

    private func send() {
        guard let reason, !sending else { return }
        sending = true
        error = nil
        Task {
            do {
                try await app.report(target, reason: reason, details: details)
                sent = true
            } catch {
                self.error = "Couldn't send your report. \(error.localizedDescription)"
            }
            sending = false
        }
    }
}

// MARK: - Blocked readers

struct BlockedReadersSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette
    @State private var readers: [BlockedReader]?
    @State private var working: String?
    @State private var error: String?

    var body: some View {
        SheetScaffold(eyebrow: "Community safety", title: "Blocked readers") {
            VStack(alignment: .leading, spacing: 10) {
                if let readers {
                    if readers.isEmpty {
                        Text("You haven't blocked anyone. To block a reader, tap the … on their story or comment.")
                            .font(Theme.body(14)).foregroundStyle(palette.muted)
                    }
                    ForEach(readers) { reader in
                        HStack(spacing: 12) {
                            AvatarBadge(initials: UserProfile(name: reader.name, email: "").initials, size: 34)
                            Text(reader.name).font(Theme.body(15, .semibold)).foregroundStyle(palette.text)
                            Spacer()
                            Button("Unblock") { unblock(reader) }
                                .font(Theme.body(13, .semibold)).foregroundStyle(Theme.lilac)
                                .frame(minHeight: 44)
                                .buttonStyle(.plain)
                                .disabled(working != nil)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .glassCard(cornerRadius: 14)
                    }
                } else if error == nil {
                    LoadingDots().frame(maxWidth: .infinity).padding(.vertical, 30)
                }
                if let error {
                    Text(error).font(Theme.body(13)).foregroundStyle(Genre.romance.accent)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            readers = try await app.blockedReaders()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func unblock(_ reader: BlockedReader) {
        working = reader.id
        error = nil
        Task {
            do {
                try await app.unblock(reader)
                readers?.removeAll { $0.id == reader.id }
            } catch {
                self.error = "Couldn't unblock \(reader.name). \(error.localizedDescription)"
            }
            working = nil
        }
    }
}

// MARK: - Delete account

struct DeleteAccountSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        SheetScaffold(eyebrow: app.profile.email, title: "Delete your account?") {
            VStack(alignment: .leading, spacing: 16) {
                Text("This permanently deletes your profile, every story in your library, anything you published, and your comments and likes. It can't be undone.")
                    .font(Theme.body(15)).foregroundStyle(palette.muted)
                if let error {
                    Text(error).font(Theme.body(13)).foregroundStyle(Genre.romance.accent)
                }
                Button(working ? "Deleting…" : "Delete My Account", role: .destructive) { confirming = true }
                    .buttonStyle(.secondary)
                    .disabled(working)
                Button("Keep My Account") { dismiss() }
                    .buttonStyle(.secondary)
                    .disabled(working)
            }
        }
        .interactiveDismissDisabled(working)
        .alert("Delete everything?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Account", role: .destructive, action: delete)
        } message: {
            Text("Your account and stories will be gone for good.")
        }
    }

    private func delete() {
        working = true
        error = nil
        Task {
            do {
                try await app.deleteAccount()
                dismiss()
            } catch {
                self.error = "Couldn't delete your account. \(error.localizedDescription)"
            }
            working = false
        }
    }
}

// MARK: - Privacy policy

struct PrivacyPolicySheet: View {
    @Environment(\.palette) private var palette

    var body: some View {
        SheetScaffold(eyebrow: "Last updated \(PrivacyPolicy.lastUpdated)", title: "Privacy Policy") {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(PrivacyPolicy.sections) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(section.title).font(Theme.heading(16, .bold)).foregroundStyle(palette.text)
                            .accessibilityAddTraits(.isHeader)
                        if let body = section.body { Text(body) }
                        ForEach(section.points, id: \.self) { point in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("•")
                                Text(point)
                            }
                        }
                    }
                }
            }
            .font(Theme.body(14))
            .foregroundStyle(palette.muted)
            .lineSpacing(3)
            .textSelection(.enabled)
        }
    }
}

// MARK: - Shared layout

/// Title, close button and scrolling content for the sheets above.
private struct SheetScaffold<Content: View>: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    let eyebrow: String
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow(text: eyebrow)
                    Text(title).font(Theme.heading(24)).tracking(-0.7).foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .foregroundStyle(palette.muted)
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.top, 24)
            .padding(.bottom, 12)
            ScrollView(showsIndicators: false) {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 24)
            }
        }
        .padding(.horizontal, 20)
        .background(AppBackground())
        .presentationDragIndicator(.visible)
    }
}
