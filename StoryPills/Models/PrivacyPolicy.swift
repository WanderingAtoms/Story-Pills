import Foundation

/// The privacy policy shown in the app. Keep it the same as `PRIVACY.md`, the public copy
/// that the App Store listing links to.
enum PrivacyPolicy {
    struct PolicySection: Identifiable {
        let title: String
        var body: String? = nil
        var points: [String] = []
        var id: String { title }
    }

    static let lastUpdated = "December 25, 2026"

    static let sections: [PolicySection] = [
        PolicySection(title: "Who we are", body: "Story Pills is an app for reading and creating interactive stories written with AI. It is published by Adam Starks. This policy explains what we collect, why, and the choices you have. Questions? Email info@wanderingatoms.app."),
        PolicySection(title: "What we collect", points: [
            "Account details: your name, email address and password. Passwords are stored in scrambled (hashed) form by our sign-in provider, so we can't read them.",
            "Your stories: the topics you type, the genres you pick, and the stories and chapters created for you.",
            "Community activity: stories you publish, comments, likes, the readers you block and the reports you send.",
            "Usage records: which kind of AI request was made, the AI model used and how much text it processed, so we can manage costs.",
            "Technical data: our hosting provider records information such as IP addresses and request times to run and protect the service.",
        ]),
        PolicySection(title: "How we use it", body: "We use this information to run your account, write and save your stories, show the community, keep readers safe, fix problems and control costs. We don't sell your information, show ads, or track you across other apps and websites."),
        PolicySection(title: "AI-written stories", body: "Stories are written by Claude, an AI model made by Anthropic. To write yours, we send Anthropic the topic you typed, the genres you picked and the story so far. We don't send your name or email address. Please don't put private information in story topics. AI stories can contain mistakes and shouldn't be relied on for facts or advice."),
        PolicySection(title: "What other readers can see", body: "Your stories are private unless you publish them. When you publish a story, every signed-in reader can see the whole story and your profile name. Comments also show your profile name. Your email address is never shown. You can take a published story down, or delete your comments, at any time."),
        PolicySection(title: "Who we share it with", points: [
            "Supabase hosts our database and sign-in system, and stores the information listed above.",
            "Anthropic processes story topics and story text to write chapters, and the comments, published stories and report notes that need checking.",
            "Apple distributes the app and may share crash and usage reports with us, depending on your device settings.",
            "We may also share information if the law requires it or to protect someone's safety.",
        ]),
        PolicySection(title: "Reporting and blocking", body: "You can report any community story or comment, and block any reader. New comments and published stories are checked automatically by Claude before other readers can see them, and so is anything readers report. Claude can keep a post hidden until a person reviews it. We may remove content or accounts that break our rules. If you think we got it wrong, email us. When you report something, we keep a copy of it with your reason so we can review it. We don't tell the author who reported them."),
        PolicySection(title: "How long we keep it", body: "We keep your information while you have an account. When you delete your account, your profile, stories, comments, likes and blocks are permanently deleted from our database. Reports you sent and AI usage records stay without your name attached. Copies may remain in our hosting provider's backups for a limited time."),
        PolicySection(title: "Your choices", points: [
            "Delete your account in the app: Profile, then Delete account.",
            "Ask for a copy of your information, or for a correction, by emailing us.",
            "Depending on where you live, you may have other legal rights over your information. Email us to use them.",
        ]),
        PolicySection(title: "Adults only", body: "Story Pills is for people aged 18 and older. We ask for your birth date before you sign up. It is checked on your device and is never saved or sent to us; your account only records that you passed the check. If we learn that someone under 18 has an account, we will delete it. If you think that has happened, email us."),
        PolicySection(title: "Changes to this policy", body: "If we change this policy, we'll update the date at the top. We'll tell you in the app or by email about important changes."),
    ]
}
