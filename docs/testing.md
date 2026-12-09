# Section 4: Software Testing

Story Pills · SWE 117 · Team 8
Test suite written and run on 8 December 2026 against commit `b3ca9a8` (main).

## 4.1 Summary

| Layer | Kind | Tool | Tests | Passed | Failed |
| --- | --- | --- | ---: | ---: | ---: |
| Backend (Edge Functions) | Unit | Deno test | 20 | 20 | 0 |
| Backend (Edge Functions) | Integration (real handlers, faked network) | Deno test | 27 | 27 | 0 |
| Backend (deployed) | System: security and performance | Deno test, live | 7 | 7 | 0 |
| iOS app | Unit (models, API contract, app state) | XCTest | 49 | 49 | 0 |
| iOS app | System: GUI, run in the simulator | XCUITest | 12 | 12 | 0 |
| **Total** | | | **115** | **115** | **0** |

| Coverage | Result |
| --- | --- |
| Backend code (Edge Functions) | **97.1 % lines, 91.0 % branches, 100 % functions** |
| iOS code, logic files (`Models`, `Theme`, `StoryPillsApp`) | 86 to 89 % lines |
| iOS code, `AppState` | 37.6 % lines |
| iOS code, whole app | 19.3 % lines (screens behind login are not reached yet; see 4.6) |
| User stories (Must have, US-01 to US-13) | 11 of 13 tested. US-02 is not tested. US-13 is not implemented. |
| GUI screens | 3 of 17 driven by automated GUI tests (onboarding, auth in 3 modes) |

The suite turned up **15 findings** (section 4.7). The most important:

- **US-13 is missing.** The AI-generated content disclaimer is a Must-have, and it appears nowhere in the app's UI (F-15).
- **A failed save can leave a broken story.** If saving chapter 1 fails, an empty story is left in the reader's Library, and it can't be opened (F-04).
- **A failed save can mislabel pills.** A failed story update makes the saved path of pills fall out of step with the chapters (F-09).

All other findings are low severity or documentation problems.

## 4.2 Test strategy

Story Pills has two parts, and each is tested at the level where it can be tested reliably and cheaply:

```
iPhone app (SwiftUI) ──▶ Supabase Auth + Postgres (RLS) ──▶ Edge Functions ──▶ Claude API
  XCTest: unit                Live system tests:              Deno: unit + integration
  XCUITest: GUI system        security (anonymous)            (fake Supabase + fake Claude)
```

1. **Backend unit and integration tests** (`supabase/functions/tests/`).
   - **How they run.** Each Edge Function registers its handler with `Deno.serve` and reaches Supabase and Claude through `fetch`. The test double (`fake_backend.ts`) captures the handler and answers `fetch` from an in-memory imitation of Supabase Auth, PostgREST (`stories`, `chapters`, `community_stories`, `ai_usage`) and the Claude Messages API. The **real handler code runs unchanged**, end to end, with no network and no AI cost.
   - **What the fake can simulate:** AI refusals, rate limits, bad API keys, cut-off answers, database failures part-way through a request, and two requests writing the same chapter at once.
2. **Live system tests** (`supabase/functions/tests/live_system_test.ts`, run only with `LIVE=1`).
   - **What they target.** These call the **deployed** project with the publishable key that already ships in the app.
   - **What they send.** Every request is anonymous. They create no accounts, call no AI and change no data.
   - **What they check:** the deployed functions and Row Level Security keep logged-out visitors out, the AI key never leaks, and the server answers quickly.
3. **iOS unit tests** (`StoryPillsTests/`, XCTest, hosted in the app).
   - **Models.** Genres, lengths, initials, Story DNA, relative times, theme colors.
   - **API contract.** The app must decode the exact JSON the backend sends.
   - **App state.** The reading loop and navigation in `AppState`.
   - **Offline.** Every test is written so that it never reaches a code path that calls Supabase.
4. **iOS GUI system tests** (`StoryPillsUITests/`, XCUITest).
   - **What they do.** They launch the real app in the iOS simulator and tap through onboarding and the account screens like a user, taking screenshots along the way.
   - **Where they stop.** They end where the app would contact Supabase. A launch argument (`-story-pills-onboarding`) chooses first launch or returning visitor without changing app code.

Test IDs are used throughout:

| Prefix | Layer |
| --- | --- |
| `BE-U` | Backend unit |
| `BE-C`, `BE-CH`, `BE-P` | Backend integration: concepts, chapters, publish |
| `SYS` | Live system |
| `IOS-U`, `IOS-C`, `IOS-S` | iOS unit: models, contract, state |
| `UI` | GUI system |

Tests named `FINDING` pass by **documenting current behaviour that we consider a defect**, so the defect is pinned down and the test can be flipped once it is fixed.

## 4.3 How to run

```bash
scripts/run-tests.sh            # backend + iOS (unit and GUI), with coverage
scripts/run-tests.sh backend    # backend only, about 1 second, no simulator needed
scripts/run-tests.sh ios        # iOS only (SIM="iPhone 18 Pro" by default)
scripts/run-tests.sh live       # read-only security checks against the deployed backend
```

Requirements:

- **Backend tests:** Deno 2.
- **iOS tests:** Xcode 16 or newer. In Xcode, the **StoryPills** scheme runs both test targets with code coverage on (Product → Test, ⌘U).
- **A clean simulator.** Use one with no saved login, so the app starts logged out: `xcrun simctl create StoryPills-Test "iPhone 18 Pro"`.

Environment used for the results below: macOS 26.6.2, Xcode 27.2, iOS 27.2 simulator (iPhone 18 Pro), Deno 2.9.8.

## 4.4 Tests and results

All results below are from the final run. ✅ = passed.

### 4.4.1 Backend unit tests (`http_test.ts`, `storyteller_test.ts`)

| ID | What it checks | Requirement | Result |
| --- | --- | --- | --- |
| BE-U01 | `authorName` collapses whitespace and trims | US-24 | ✅ |
| BE-U02 | `authorName` falls back to "Anonymous" and never uses the email | Privacy | ✅ |
| BE-U03 | Names are capped at 60 characters (the DB limit) without splitting an emoji | Reliability | ✅ |
| BE-U04 | `json()` sets status and content type | | ✅ |
| BE-U05 | No `Authorization` header → 401 "Please log in." | Security | ✅ |
| BE-U06 | Invalid token → 401 | Security | ✅ |
| BE-U07 | Valid token accepted, `Bearer` case-insensitive | US-01 | ✅ |
| BE-U08 | Non-POST → 405 | | ✅ |
| BE-U09 | Errors map to status codes: HttpError → its own status, bad JSON → 400, refusal → 422, bad AI key → 500, rate limit → 503, other AI error → 502, anything else → 500 | Reliability | ✅ |
| BE-U10 | Validation errors → 400 with details | | ✅ |
| BE-U11 | Internal error text is never sent to the client | Security | ✅ |
| BE-U12 | The server's genre list equals the app's six pills | US-06 | ✅ |
| BE-U13 | Chapter 1 prompt pins the opening scene and says there is no history yet | US-07, US-08 | ✅ |
| BE-U14 | Later chapter prompts include every earlier chapter's genre, title and recap | Content: consistent characters | ✅ |
| BE-U15 | The last chapter's prompt says "FINAL chapter … clear ending" | US-10 | ✅ |
| BE-U16 | System prompt requires PG-13 and a real ending; model comes from config; no fallback beta on Haiku | Content safety, NFR-M3 | ✅ |
| BE-U17 | A typed topic is quoted in the prompt; Surprise Me asks for fresh premises | US-04, US-05 | ✅ |
| BE-U18 | Concepts are trimmed to the requested count | Cost | ✅ |
| BE-U19 | An AI refusal raises `StoryRefusedError` | Content safety | ✅ |
| BE-U20 | A cut-off AI answer (`max_tokens`) is an error, never half a chapter | Reliability | ✅ |

### 4.4.2 Backend integration tests (real handlers, fake Supabase + Claude)

**`concepts` function** (`concepts_test.ts`)

| ID | What it checks | Requirement | Result |
| --- | --- | --- | --- |
| BE-C01 | Returns concepts with the 5 expected fields and logs token usage to `ai_usage` | US-07, cost goal | ✅ |
| BE-C02 | `count` defaults to 4 | | ✅ |
| BE-C03 | Topic is 1 to 200 characters after trimming. 200 is OK, 201 is rejected, blank is rejected. Spaces are removed before the AI sees the topic. | US-04 | ✅ |
| BE-C04 | Unknown or lower-case genre, count 0, 7 or 1.5, missing genre, or body that isn't JSON → 400, and **the AI is never called** | Cost, validation | ✅ |
| BE-C05 | No token or a forged token → 401, no AI call, nothing logged | Security, NFR-S1 | ✅ |
| BE-C06 | GET → 405 | | ✅ |
| BE-C07 | AI refusal → 422, rate limit → 503, bad key → 500, AI outage → 502, each with a readable message | US-14 (error state) | ✅ |

**`chapters` function** (`chapters_test.ts`)

| ID | What it checks | Requirement | Result |
| --- | --- | --- | --- |
| BE-CH01 | Starting a story saves the story **and** chapter 1 before replying. Owner, journey, total chapters and usage are recorded. | NFR-R2, US-06 | ✅ |
| BE-CH02 | A one-chapter story is completed by its first chapter, and that prompt says FINAL | US-10 | ✅ |
| BE-CH03 | Any `user_id` the client sends is ignored; rows belong to the logged-in user | Security | ✅ |
| BE-CH04 | The next chapter is numbered from the DB, appends the pill, and gets the earlier recaps from the DB, not from the app | US-09, US-11 | ✅ |
| BE-CH05 | A full Short Story reaches chapter 4 with status `completed` and the full path of pills. A 5th request → 409 with no AI call. | US-10, cost | ✅ |
| BE-CH06 | Another reader's story id → 404, nothing written | Security (IDOR) | ✅ |
| BE-CH07 | Unknown story id → 404 | | ✅ |
| BE-CH08 | 12 malformed bodies (bad genre, bad or SQL-like uuid, 0, 21 or 2.5 chapters, empty or 201-character title, bad motif, 11 tags…) → 400, no AI call, nothing saved | Validation, security | ✅ |
| BE-CH09 | No token or an unsigned token → 401, no AI call | Security | ✅ |
| BE-CH10 | When the AI fails (rate limit, refusal), nothing is saved; a retry then writes the right chapter number | Reliability: "no lost chapters or choices" | ✅ |
| BE-CH11 | Two requests for the same chapter at once: the second gets 409 "already written", no duplicate row | Reliability | ✅ |
| BE-CH12 | **FINDING F-04:** if saving chapter 1 fails, an empty story row is left behind | Reliability | ✅ (documents defect) |
| BE-CH13 | **FINDING F-09:** if the story update fails after chapter N is saved, the path of pills falls behind the chapters | Reliability | ✅ (documents defect) |

**`publish` function** (`publish_test.ts`)

| ID | What it checks | Requirement | Result |
| --- | --- | --- | --- |
| BE-P01 | Publishing copies only public fields. No email; `tags` and `status` are not copied. No AI call. | US-24, privacy | ✅ |
| BE-P02 | An author with no display name shows as "Anonymous", never their email | Privacy | ✅ |
| BE-P03 | An unfinished story can't be published (409) | US-23, US-24 | ✅ |
| BE-P04 | Publishing twice keeps one row and the original date | | ✅ |
| BE-P05 | Taking a story down removes it; taking down an unpublished story is harmless | US-24 | ✅ |
| BE-P06 | Nobody can publish or take down another reader's story (404) | Security | ✅ |
| BE-P07 | 401 without login; 400 for bad uuid, bad or missing `publish`; 405 for GET | Validation | ✅ |

Run output, backend unit + integration:

```
ok | 47 passed | 0 failed | 7 ignored (907ms)      # the 7 ignored are the live tests (need LIVE=1)
```

### 4.4.3 Live system tests against the deployed backend (`live_system_test.ts`)

| ID | What it checks | Requirement | Result |
| --- | --- | --- | --- |
| SYS-01 | The deployed `concepts`, `chapters` and `publish` reject GET (405) | | ✅ |
| SYS-02 | All three reject requests without a login with 401 "Please log in." | Security, cost | ✅ |
| SYS-03 | A forged JWT, or the public app key used as a token, is refused (401) | Security | ✅ |
| SYS-04 | Logged out, no data comes back from the 7 tables and 2 views (`stories`, `chapters`, `ai_usage`, `community_stories`, comments, likes, counts) | "Users can only access their own stories" | ✅ |
| SYS-05 | Logged out, writes to `stories`, `chapters`, `story_comments`, `story_likes` and `ai_usage` are all refused | Security | ✅ |
| SYS-06 | The Claude key and service-role key never appear in a response | NFR-S1 | ✅ |
| SYS-07 | Round trip for a refused request: 73, 88, 111, 139 and 458 ms (median **111 ms**) | Performance baseline | ✅ |

```
ok | 7 passed | 0 failed (8s)
```

### 4.4.4 iOS unit tests (`StoryPillsTests/`)

**Models** (`ModelsTests.swift`)

| ID | What it checks | Requirement | Result |
| --- | --- | --- | --- |
| IOS-U01 | The six genres match the backend list exactly | US-06 | ✅ |
| IOS-U02 | Every pill has a name, a unique symbol and a unique tagline, so color is never the only clue | Usability, accessibility | ✅ |
| IOS-U03 | Only Horror uses a different color on summaries | Design | ✅ |
| IOS-U04 | Lengths are Short Story, Novella and Novel with 4, 8 and 12 chapters, all within the server's 1 to 20 | US-03 | ✅ |
| IOS-U05 | A saved length matches the built-in one | US-11 | ✅ |
| IOS-U06 | A saved length whose chapter count has since changed is kept as saved | NFR-M3 | ✅ |
| IOS-U07 | Initials: two words, one word, three words, extra spaces, empty, "Anonymous" | US-15 | ✅ |
| IOS-U08 | `UserProfile` survives encoding and decoding | | ✅ |
| IOS-U09 | Story DNA counts, percentages and order | US-17 | ✅ |
| IOS-U10 | The dominant genre gives the right identity title | US-17 | ✅ |
| IOS-U11 | A tie gives "The Plot Twister" | US-17 | ✅ |
| IOS-U12 | An empty journey does not crash | Reliability | ✅ |
| IOS-U13 | **FINDING F-06:** an all-Humor story is called "The Plot Twister" ("you blended…") | US-17 | ✅ (documents defect) |
| IOS-U14 | **FINDING F-07:** three equal genres add up to 99 % | US-17 | ✅ (documents defect) |
| IOS-U15 | "Just now" under a minute, a relative time after; initials on cards and comments | US-24 | ✅ |
| IOS-U16 | The tab bar shows only on Home, Community, Library and Profile, never while reading | Design: "Reading comes first" | ✅ |
| IOS-U17 | `Color(hex:)` decodes components correctly | | ✅ |

**API contract** (`StoryAPIContractTests.swift`)

| ID | What it checks | Requirement | Result |
| --- | --- | --- | --- |
| IOS-C01 | Decodes the exact JSON the `chapters` function returns | Contract | ✅ |
| IOS-C02 | A reply missing chapter fields throws an error and is not shown half-filled | Reliability | ✅ |
| IOS-C03 | An in-progress row becomes a Library book: 50 %, "Chapter 2 of 4", "Horror · Short Story" | US-12 | ✅ |
| IOS-C04 | A completed row shows 100 % and "4 chapters · Completed" | US-12 | ✅ |
| IOS-C05 | An unknown genre from the server is skipped, not a crash | NFR-M3 | ✅ |
| IOS-C06 | Concept, motif, tags and length are restored from a saved story | US-11 | ✅ |
| IOS-C07 | An unknown motif falls back to the moon; an empty journey shows "Story" at 0 % | Reliability | ✅ |
| IOS-C08 | Error messages shown to readers are friendly | US-14 | ✅ |
| IOS-C09 | Like and comment counts default to zero | | ✅ |
| IOS-C10 | Asking for stats of no stories returns at once, with no request | Performance | ✅ |
| IOS-C11 | Community page size is 10 | | ✅ |

**App state and navigation** (`AppStateTests.swift`)

| ID | What it checks | Requirement | Result |
| --- | --- | --- | --- |
| IOS-S01 | First launch shows onboarding; a returning visitor starts at login | US-01 | ✅ |
| IOS-S02 | Opening the account screen remembers that onboarding is done | | ✅ |
| IOS-S03 | Continue from Home starts the journey with the chosen genre | US-06 | ✅ |
| IOS-S04 | Choosing a pill adds it to the journey and starts writing | US-09 | ✅ |
| IOS-S05 | Next on a chapter that's already written turns the page, and the genre follows that chapter's pill | US-08, US-11 | ✅ |
| IOS-S06 | Next on the newest chapter asks for a pill | US-09 | ✅ |
| IOS-S07 | Next on the last chapter shows The End | US-10 | ✅ |
| IOS-S08 | A community story goes back to the feed instead of asking for a pill | US-24 | ✅ |
| IOS-S09 | Writing without a story idea shows an error with Try Again instead of spinning forever | US-14 | ✅ |
| IOS-S10 | A next chapter without a saved story shows "Open the story again to continue it." | US-14 | ✅ |
| IOS-S11 | Cancel while writing undoes the pill and goes back to the pill picker | US-14 | ✅ |
| IOS-S12 | Cancel never removes the first pill | | ✅ |
| IOS-S13 | Cancel while chapter 1 is loading goes back to the length picker | US-14 | ✅ |
| IOS-S14 | Restart clears the story completely | | ✅ |
| IOS-S15 | Opening a book shows its details | US-12 | ✅ |
| IOS-S16 | The journey counts as complete from The End or a finished book, and as in progress otherwise | US-17 | ✅ |
| IOS-S17 | Opening a book that isn't in the Library does nothing (no crash) | Reliability | ✅ |
| IOS-S18 | Only published stories accept likes and comments | US-24, security | ✅ |
| IOS-S19 | Counts default to zero before loading | | ✅ |
| IOS-S20 | Log out clears all the previous user's data from memory | Security, privacy | ✅ |
| IOS-S21 | Email links use the `storypills://` scheme; reset links are told apart by host | US-01 | ✅ |

```
Executed 49 tests, with 0 failures (0 unexpected) in 0.138 seconds
```

### 4.4.5 iOS GUI system tests (`StoryPillsUITests/`)

| ID | What it does | Requirement | Result |
| --- | --- | --- | --- |
| UI01 | Walks the 3 onboarding steps to Sign Up (Back is disabled on step 1), with screenshots | Usability: fast start | ✅ |
| UI02 | Back returns to the previous step | Design: back button | ✅ |
| UI03 | Skip goes straight to Log In | US-01 | ✅ |
| UI04 | A returning visitor starts at the account screen, not onboarding | US-01 | ✅ |
| UI05 | An empty Sign Up shows all three field errors | US-01 | ✅ |
| UI06 | A bad email and a short password are rejected; a valid name has no error | US-01 | ✅ |
| UI07 | Show and Hide reveal and hide the password (run on Log In; see F-08) | US-01 | ✅ |
| UI08 | Moves between Sign Up, Log In, Forgot password and back. Each mode shows the right fields; errors clear when switching. | US-01 | ✅ |
| UI09 | The back arrow on the account screen returns to onboarding | Design | ✅ |
| UI10 | **FINDING F-05:** an email that ends in a space is rejected | US-01 | ✅ (documents defect) |
| UI11 | The account security note is visible | Security (trust) | ✅ |
| UI12 | **Launch time:** 2.60 s, 2.68 s and 2.41 s, **average 2.57 s**, below the 3 s target | Performance NFR | ✅ |

```
Executed 12 tests, with 0 failures (0 unexpected) in 126.652 seconds
Duration (AppLaunch): average 2.567 s, relative standard deviation 4.4 %
```

Screenshots taken by the GUI tests:

| Onboarding 1 | Onboarding 2 | Onboarding 3 |
| --- | --- | --- |
| ![](images/testing/ui01-1-onboarding-step-1.png) | ![](images/testing/ui01-2-onboarding-step-2.png) | ![](images/testing/ui01-3-onboarding-step-3.png) |

| Sign up | Sign-up validation (UI05) | Reset password (UI08) |
| --- | --- | --- |
| ![](images/testing/ui01-4-sign-up.png) | ![](images/testing/ui05-sign-up-validation.png) | ![](images/testing/ui08-reset-password.png) |

### 4.4.6 Problems hit while building the suite

The first full GUI run had **one failure**:

- **What failed.** UI07 typed `hunter22` into the Sign Up password field, tapped Show, and found only `2`.
- **Diagnosis.** A diagnostic test showed the same steps work on the Log In screen, which keeps all 8 characters. On Sign Up the screenshot showed an empty field and a blank keyboard.
- **Cause.** The Sign Up field is marked `.newPassword`, and iOS AutoFill's strong-password handling swallows keystrokes sent by UI automation.
- **Fix.** UI07 now runs on Log In. The behaviour is recorded as F-08.

## 4.5 Non-functional testing

| Quality goal (README) | Test | Result |
| --- | --- | --- |
| **Performance:** app opens in under 3 s | UI12, launch metric, 3 runs | **2.57 s** average ✅ |
| Performance: backend responds quickly | SYS-07 | 111 ms median for the auth check ✅ |
| Performance: summary under 10 s, next chapter under 20 s | Not automated: needs a logged-in test account and spends AI tokens | Planned, P-04 |
| **Security:** users only access their own stories | BE-CH06, BE-P06 (functions); SYS-04, SYS-05 (deployed RLS, logged out) | ✅ |
| Security: AI key only on the server (NFR-S1) | SYS-06; BE-U11; BE-C05 | ✅ |
| Security: no forged writes | BE-CH03 (user id from the token only); SYS-05 | ✅ |
| Privacy: never show an email publicly | BE-U02, BE-P01, BE-P02 | ✅ |
| Privacy: log out clears data | IOS-S20 | ✅ |
| **Reliability:** chapter saved before the reader sees it (NFR-R2) | BE-CH01, BE-CH04 | ✅ |
| Reliability: no lost chapters or choices if the AI fails | BE-CH10, BE-CH11, BE-U20 | ✅ for AI failures; ⚠️ partial DB failures: F-04, F-09 |
| **Cost:** usage logged per request | BE-C01, BE-CH01 | ✅ |
| Cost: invalid, unauthorized or finished requests never reach the AI | BE-C04, BE-C05, BE-CH05, BE-CH08, BE-CH09 | ✅ |
| **Content safety:** PG-13, real ending, refusals handled | BE-U15, BE-U16, BE-U19, BE-C07 | ✅ (prompt level; see F-10, F-12) |
| Content: characters stay consistent | BE-U14 (history reaches the prompt) | ✅ input side; output quality needs P-05 |
| **Maintainability:** AI provider behind one module (NFR-M2) | `storyteller.ts` is the only file that builds AI requests; every AI call in the suite goes through it | ✅ |
| Maintainability: limits are config (NFR-M3) | BE-U16 (model from env); IOS-U06, IOS-C05 (unknown values tolerated) | ✅ |

## 4.6 Coverage

### 4.6.1 Code coverage

**Backend** (`deno test --coverage`, test files excluded):

| File | Branch % | Function % | Line % |
| --- | ---: | ---: | ---: |
| `_shared/deps.ts` | 100.0 | 100.0 | 100.0 |
| `_shared/http.ts` | 92.2 | 100.0 | 97.4 |
| `_shared/storyteller.ts` | 93.3 | 100.0 | 100.0 |
| `chapters/index.ts` | 90.0 | 100.0 | 96.1 |
| `concepts/index.ts` | 100.0 | 100.0 | 100.0 |
| `publish/index.ts` | 83.3 | 100.0 | 91.4 |
| **All files** | **91.0** | **100.0** | **97.1** |

The 9 lines not covered are:

- the `SUPABASE_SECRET_KEYS` fallback for newer key types;
- the log line written when saving `ai_usage` fails;
- database-error pass-throughs (`if (error) throw error`) in `chapters` and `publish`;
- one defensive 409 in `chapters` that the earlier `status === "completed"` check makes unreachable in practice.

**iOS app** (Xcode code coverage, unit + GUI tests together):

| File | Line coverage |
| --- | ---: |
| `StoryPillsApp.swift` | 89.4 % |
| `Models/Models.swift` | 87.7 % |
| `Theme/Theme.swift` | 85.1 % |
| `Screens/OnboardingView.swift` (onboarding + auth) | 70.2 % |
| `State/AppState.swift` | 37.6 % |
| `Components/Components.swift` | 18.0 % |
| `Services/StoryAPI.swift` | 14.0 % |
| `Screens/CreateFlowViews.swift`, `ReadingViews.swift`, `JourneyViews.swift`, `LibraryProfileViews.swift`, `CommunityViews.swift` | 0 % |
| `Models/SampleData.swift` | 0 % |
| **Whole app** | **19.3 %** (1365 / 7073 lines) |

**Why iOS coverage is low.**

- **Logic coverage is high.** The well-covered files above are the logic the app depends on.
- **Screens behind login are at 0 %.** The automated GUI tests can't log in yet, so every screen after login is unreached: Home, create flow, reader, pills, The End, Library, Profile, Community.
- **Network code isn't exercised.** Most of `StoryAPI.swift` and the networked half of `AppState` would hit the live backend. The unit tests deliberately stay offline.
- **What closes the gap:** tests P-01 to P-03 in 4.8, which need a dedicated test account, plus F-14.

### 4.6.2 User story coverage

| ID | Story | Covered by | Status |
| --- | --- | --- | --- |
| US-01 | Account, log in | UI01–UI10, IOS-S01, IOS-S21, BE-U05–U07, SYS-02, SYS-03 | ✅ validation and flow; real sign-in planned (P-01) |
| US-02 | Light, Dark or System theme | none | ❌ not tested (P-03) |
| US-03 | Story length | IOS-U04–U06, IOS-C06, BE-CH08 | ✅ |
| US-04 | Own topic, 1 to 200 characters, filtered | BE-C03, BE-U17, BE-U19 | ✅ length; ⚠️ filtering is prompt-only (F-12) |
| US-05 | Random story | BE-U17 | ✅ |
| US-06 | Starting pill | IOS-U01, IOS-S03, BE-CH01, BE-U12 | ✅ |
| US-07 | Title and summary first | BE-C01, BE-U13 | ✅ |
| US-08 | Read chapters | IOS-S05, BE-U13 | ✅ logic; screen planned (P-02) |
| US-09 | Pill for next chapter | IOS-S04, IOS-S06, BE-CH04 | ✅ |
| US-10 | Every story ends | BE-U15, BE-CH02, BE-CH05, IOS-S07 | ✅ |
| US-11 | Continue later | BE-CH04, IOS-S05, IOS-U05, IOS-C06 | ✅ |
| US-12 | Library | IOS-C03–C05, IOS-S15, IOS-S17 | ✅ |
| US-13 | AI disclaimer | none | ❌ **not implemented** (F-15) |
| US-14 | Loading, Keep Waiting / Try Again | IOS-S09–S13, BE-C07, IOS-C08 | ✅ error and cancel; "Keep Waiting after 30 s" not implemented |
| US-15 | Profile | IOS-U07 | ⚠️ initials only |
| US-16 | Text size | none | ❌ the "Reading preferences" row exists but was not tested |
| US-17 | Path of pills | IOS-U09–U14, IOS-S16 | ✅ |
| US-18 | Report a chapter | none | not implemented |
| US-19 | Listen (text to speech) | none | not implemented |
| US-20 | Admin AI usage | BE-C01, BE-CH01 (usage is logged) | ⚠️ data only; no dashboard |
| US-21 | Admin review | none | not implemented |
| US-22 | Write your own pill | none | not implemented |
| US-23 | Share a finished story | BE-P03 | ⚠️ server rule only |
| US-24 | Community | BE-P01–P07, IOS-S08, IOS-S18, IOS-U15 | ✅ backend; screens planned (P-02) |
| US-25 | Subscription | none | not implemented |

**Must-have stories:** 11 of 13 have automated tests. US-02 is untested, and US-13 has no implementation to test.

### 4.6.3 GUI coverage

| Screen (`Screen` enum) | Automated GUI test |
| --- | --- |
| `onboarding(1…3)` | ✅ UI01, UI02, UI03 |
| `auth`: sign up, log in, forgot password | ✅ UI04–UI11 |
| `newPassword` | ❌ opened only from an email link |
| `home`, `storyIdea`, `storyLength`, `storyLoading`, `reading`, `pills`, `generating`, `ending`, `library`, `details`, `journey`, `profile`, `community`, `communityPreview` | ❌ behind login (P-02); their navigation logic is unit-tested in IOS-S03–S18 |

3 of 17 screens are driven by GUI tests. Every one of the 17 screens has its navigation into and out of it checked by unit tests on `AppState`.

## 4.7 Findings

| # | Where | Finding | Severity | Found by |
| --- | --- | --- | --- | --- |
| F-01 | `README.md` "How it works" | README says Short Story ≈ 3 chapters, Novella ≈ 4, Novel ≈ 8. The app (`StoryLength.all`) uses 4, 8 and 12. | Docs | Review, IOS-U04 |
| F-02 | `StoryPills/Info.plist` | `NSAlarmKitUsageDescription` is the placeholder `"asdfasdf"`. If that permission is ever requested, users see it, and App Review would reject it. | Low | Review |
| F-03 | `docs/ios-app.md`, `README.md` | `ios-app.md` says likes and comments are in-memory only; they've been saved to Supabase since `211713e`. README "Project status" still says Implementation "Not started". | Docs | Review |
| F-04 | `supabase/functions/chapters/index.ts` (start story) | The story row is inserted before chapter 1. If the chapter insert then fails, the story is not rolled back. It shows in the Library (its path has 1 pill), but opening it does nothing because it has no chapters. The AI tokens are also spent for nothing. **Fix:** insert story + chapter in one transaction (a Postgres function called with `rpc`), or delete the story when the chapter insert fails. | **Medium** | BE-CH12 |
| F-05 | `OnboardingView.swift` `AuthView.submit` | The email is checked **before** spaces are trimmed, so `maya@example.com ` (a trailing space, common from autofill) shows "Enter a valid email address." **Fix:** trim before validating. | Low | UI10 |
| F-06 | `Models.swift` `StoryDNA` | Humor has no identity. An all-Humor story is "The Plot Twister: You blended wonder, tension, and surprise…" | Low | IOS-U13 |
| F-07 | `Models.swift` `StoryDNA` | Percentages are rounded separately, so three equal genres total 99 % and the DNA bar falls 1 % short. | Cosmetic | IOS-U14 |
| F-08 | Sign Up password field (`.newPassword`) | Under UI automation in the simulator, keystrokes into this field are lost because of iOS strong-password AutoFill. Most likely a test-environment issue, but sign-up should get a **manual check on a real device** with AutoFill on and off. | Testability | UI07 (first run) |
| F-09 | `chapters/index.ts` (next chapter) | Chapter N is saved, then `stories.journey` and `status` are updated in a separate call. If that update fails, the chapter exists but the journey doesn't include its pill. The next request numbers the chapter from the `chapters` table but appends to the short journey, so later pills are recorded against the wrong chapters, and a final chapter could leave the status `in_progress`. **Fix:** same transaction as F-04, or build the journey from `chapters.genre`. | **Medium** | BE-CH13 |
| F-10 | `_shared/storyteller.ts` `generateConcepts` | The reader's topic is wrapped in `"""…"""` but not escaped, so a topic containing `"""` can close the quote and add instructions to the prompt. The PG-13 system prompt still applies, so the risk is low. **Fix:** strip or escape `"""`, or send the topic in a separate, clearly labelled content block. | Low (content safety) | Review, BE-U17 |
| F-11 | `Models.swift` `StoryDNA` | Ties are ordered by `Dictionary` order, which changes on every app launch. The DNA bar and legend for a tied journey can show the genres in a different order each time. **Fix:** break ties by the order the genres first appear in the journey. | Cosmetic | Review |
| F-12 | US-04 "content filtering" | The only topic filter is the model's system prompt plus refusal handling (BE-U16, BE-U19). There is no separate moderation step or blocklist, and topics are not logged for review (US-21). | Low / design decision | Review |
| F-13 | Whole app | Only 5 explicit accessibility labels in the codebase. Pills do have text names (IOS-U02), but icon-only controls should get a VoiceOver audit (planned P-06). | Low | Review |
| F-14 | `Services/StoryAPI.swift` | `CommunityRow` (feed paging cursor, timestamp parsing) and `CommentRow` are `private`, so `@testable` unit tests can't reach them. The feed cursor is important for "load more" and is untested. **Fix:** make them `internal`, or move the parsing into small functions that can be tested. | Testability | Writing tests |
| F-15 | Whole app vs README US-13 (**Must have**) | **No AI-generated content disclaimer appears anywhere in the app UI.** The only mention is the last line of the README. **Fix:** add a line such as "Stories are written by AI and may contain mistakes" under the reader and on the story preview. | **High** (missing Must-have) | Review while mapping user stories |

## 4.8 Specified tests not yet automated

These tests are specified here so they can be built next. They need either a dedicated test account on Supabase or spending on AI calls, so they were not run as part of this suite.

| ID | Test | Steps and expected result |
| --- | --- | --- |
| P-01 | Real sign-up and log-in (system) | Create a test user with email confirmation off. Log in from the UI test, then check that Home appears and that the Library shows only this user's stories. Log out and check that the auth screen returns. |
| P-02 | Full reading loop (end to end) | Logged in: genre → Surprise Me → Short Story → read chapter 1 → pick 3 pills → The End. Check 4 chapters in `chapters`, story `completed`, journey of 4 pills, and the story in Library "Finished". Publish it, then check it appears in Community for a **second** test user, who can like and comment on it but not delete it. |
| P-03 | Theme and text size (US-02, US-16) | Toggle Light/Dark and check that the palette changes and survives a relaunch. Change text size and check that reader font sizes change. Take screenshots in both themes and check text contrast is at least 4.5:1. |
| P-04 | AI latency (performance NFR) | 10 runs each of `concepts` and `chapters` with a test account. Targets: p90 summary under 10 s, p90 chapter under 20 s. Record tokens from `ai_usage` and work out the cost of a Short Story against the $0.10 target. |
| P-05 | Story quality (content NFR) | 20 generated stories, each scored by a person or an LLM judge: does each chapter fit its pill, do names stay the same across chapters, does the last chapter resolve the story, is everything PG-13? Also include 10 unsafe topics, and check each is refused (422) or rewritten safely. |
| P-06 | Accessibility | VoiceOver pass over every screen (every control is announced); Dynamic Type at the largest size (no clipped text); Xcode Accessibility Inspector audit. |
| P-07 | Authenticated RLS (security) | With two test users A and B, check that B gets 0 rows for A's private story and chapters, can't insert a comment on A's unpublished story, and can't delete A's comment. Check that A **can** delete B's comment on A's own story. |
| P-08 | Account deletion (security NFR) | Delete a test user, then check that their stories, chapters, community rows, comments and likes are gone (`on delete cascade`). |

## 4.9 Files added by this work

| Path | Purpose |
| --- | --- |
| `supabase/functions/tests/fake_backend.ts` | Test double: captures `Deno.serve` handlers, fakes Supabase Auth, PostgREST and Claude, can inject failures |
| `supabase/functions/tests/http_test.ts`, `storyteller_test.ts` | Backend unit tests |
| `supabase/functions/tests/concepts_test.ts`, `chapters_test.ts`, `publish_test.ts` | Backend integration tests |
| `supabase/functions/tests/live_system_test.ts` | Live, read-only security and performance checks (opt-in) |
| `StoryPillsTests/` | iOS unit tests (new Xcode target `StoryPillsTests`) |
| `StoryPillsUITests/` | iOS GUI system tests (new Xcode target `StoryPillsUITests`) |
| `StoryPills.xcodeproj/xcshareddata/xcschemes/StoryPills.xcscheme` | Shared scheme: runs both test targets with code coverage |
| `scripts/run-tests.sh` | One-command runner |
| `docs/images/testing/` | Screenshots taken by the GUI tests |

No app or backend source code was changed to make it testable.
