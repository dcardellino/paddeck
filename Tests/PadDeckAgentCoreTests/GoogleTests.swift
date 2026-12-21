import Foundation
import Testing
@testable import PadDeckAgentCore
@testable import PadDeckKit

/// Gmail and Google Calendar. Everything runs against `FakeGoogle` on 127.0.0.1: no test reaches Google.
@Suite struct GoogleTests {
    // MARK: Sign-in pieces

    @Test func pkceMatchesTheRFCExample() {
        // RFC 7636, appendix B.
        #expect(GoogleOAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
                == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let (verifier, challenge) = GoogleOAuth.pkce()
        #expect(verifier.count == 43)
        #expect(verifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        #expect(GoogleOAuth.challenge(for: verifier) == challenge)
        #expect(GoogleOAuth.pkce().verifier != verifier)
    }

    @Test func readsTheClientFileGoogleCloudGives() throws {
        let installed = #"""
        {"installed":{"client_id":"123-abc.apps.googleusercontent.com","project_id":"personal-mode-app",
        "auth_uri":"https://accounts.google.com/o/oauth2/auth","token_uri":"https://oauth2.googleapis.com/token",
        "client_secret":"GOCSPX-secret","redirect_uris":["http://localhost"]}}
        """#
        let client = try GoogleClient(downloaded: Data(installed.utf8))
        #expect(client.id == "123-abc.apps.googleusercontent.com")
        #expect(client.secret == "GOCSPX-secret")

        let flat = try GoogleClient(downloaded: Data(#"{"client_id":" 9-x.apps.googleusercontent.com ","client_secret":""}"#.utf8))
        #expect(flat.id == "9-x.apps.googleusercontent.com")
        #expect(flat.secret == nil)

        let web = #expect(throws: GoogleError.self) {
            try GoogleClient(downloaded: Data(#"{"web":{"client_id":"1-w.apps.googleusercontent.com"}}"#.utf8))
        }
        #expect(web?.localizedDescription.contains("Desktop app") == true)
        #expect(throws: GoogleError.self) { try GoogleClient(downloaded: Data("not json".utf8)) }
        #expect(throws: GoogleError.self) { try GoogleClient(downloaded: Data(#"{"installed":{}}"#.utf8)) }
        #expect(throws: GoogleError.self) { try GoogleClient(id: "my-project", secret: nil) }
        #expect(throws: GoogleError.self) { try GoogleClient(id: ".apps.googleusercontent.com", secret: nil) }
    }

    @Test func signInAddressAsksForReadOnlyAccessThatLasts() throws {
        let client = try GoogleClient(id: "123-abc.apps.googleusercontent.com", secret: "s3cret")
        let url = GoogleOAuth.authorizationURL(endpoints: .google, client: client, redirect: "http://127.0.0.1:5555",
                                               state: "st", challenge: "ch", scopes: GoogleScope.requested)
        #expect(url.absoluteString.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth?"))
        let query = Self.query(url)
        #expect(query["client_id"] == client.id)
        #expect(query["redirect_uri"] == "http://127.0.0.1:5555")
        #expect(query["response_type"] == "code")
        #expect(query["code_challenge"] == "ch")
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["state"] == "st")
        #expect(query["access_type"] == "offline")
        #expect(query["prompt"] == "consent")
        #expect(query["scope"] == "openid email https://www.googleapis.com/auth/gmail.metadata "
                + "https://www.googleapis.com/auth/calendar.calendarlist.readonly "
                + "https://www.googleapis.com/auth/calendar.events.readonly")
        #expect(query["client_secret"] == nil)
        #expect(!url.absoluteString.contains("s3cret"))
    }

    @Test func tokenAnswers() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let tokens = try GoogleOAuth.tokens(status: 200, data: Self.json([
            "access_token": "a", "expires_in": 3599, "refresh_token": "r", "token_type": "Bearer",
            "scope": "email \(GoogleScope.gmail)", "id_token": FakeGoogle.idToken(email: "jane@example.com"),
        ] as [String: Any]), now: now)
        #expect(tokens == GoogleTokens(accessToken: "a", expires: now.addingTimeInterval(3599), refreshToken: "r",
                                       scopes: ["email", GoogleScope.gmail], email: "jane@example.com"))
        // A refresh keeps the refresh token and what was allowed.
        let refreshed = try GoogleOAuth.tokens(status: 200, data: Self.json(["access_token": "b", "expires_in": 60] as [String: Any]))
        #expect(refreshed.refreshToken == nil)
        #expect(refreshed.scopes == nil)

        func failure(_ status: Int, _ body: [String: Any]) -> GoogleError? {
            do {
                _ = try GoogleOAuth.tokens(status: status, data: Self.json(body))
                return nil
            } catch {
                return error as? GoogleError
            }
        }
        let revoked = failure(400, ["error": "invalid_grant", "error_description": "Token has been expired or revoked."])
        #expect(revoked?.kind == "rejected")
        #expect(revoked?.localizedDescription
                == "Google no longer accepts PadDeck's sign-in (Token has been expired or revoked). Sign in again.")
        #expect(failure(400, ["error": "invalid_grant", "error_description": "."])?.localizedDescription
                == "Google no longer accepts PadDeck's sign-in. Sign in again.")
        #expect(failure(401, ["error": "invalid_client", "error_description": "The OAuth client was not found."])?.kind
                == "rejected")
        #expect(failure(401, ["error": "deleted_client"])?.kind == "rejected")
        #expect(failure(503, ["error": "backend_error"])?.kind == "unavailable")
        #expect(failure(400, ["error": "invalid_request"])?.kind == "signInFailed")
        #expect(failure(200, ["token_type": "Bearer"])?.kind == "unavailable")
    }

    @Test func apiErrorsSayWhatToDo() throws {
        let disabled = GoogleHTTP.apiError(status: 403, data: Self.json(FakeGoogle.serviceDisabled), api: .gmail)
        #expect(disabled.kind == "unavailable")
        #expect(disabled.localizedDescription.contains(GoogleAPI.gmail.libraryURL))
        let scope = GoogleHTTP.apiError(status: 403, data: Self.json(["error": [
            "code": 403, "message": "Request had insufficient authentication scopes.", "status": "PERMISSION_DENIED",
            "errors": [["reason": "insufficientPermissions"]],
            "details": [["reason": "ACCESS_TOKEN_SCOPE_INSUFFICIENT"]],
        ] as [String: Any]]), api: .calendar)
        #expect(scope.kind == "notAllowed")
        #expect(scope.localizedDescription.contains("calendars"))
        #expect(GoogleHTTP.apiError(status: 429, data: Data(), api: .gmail).kind == "unavailable")
        let other = GoogleHTTP.apiError(status: 500, data: Self.json(["error": ["message": "Backend Error"]]),
                                        api: .calendar)
        #expect(other.localizedDescription == "The Google Calendar API answered with an error (Backend Error).")
    }

    // MARK: Gmail

    @Test func sendersAndSubjects() {
        func encoded(_ text: String, _ charset: String = "UTF-8") -> String {
            "=?\(charset)?B?\(Data(text.utf8).base64EncodedString())?="
        }
        #expect(GmailReader.senderName(#""Doe, Jane" <jane@example.com>"#) == "Doe, Jane")
        #expect(GmailReader.senderName("Jane Doe <jane@example.com>") == "Jane Doe")
        #expect(GmailReader.senderName(#""Say \"hi\"" <a@example.com>"#) == #"Say "hi""#)
        #expect(GmailReader.senderName("<jane@example.com>") == "jane@example.com")
        #expect(GmailReader.senderName("jane@example.com") == "jane@example.com")
        #expect(GmailReader.senderName("jane@example.com (Jane Doe)") == "Jane Doe")
        #expect(GmailReader.senderName("\(encoded("Jürgen Müller")) <j@example.com>") == "Jürgen Müller")
        #expect(GmailReader.senderName("  ") == "Unknown sender")

        #expect(GmailReader.decodeEncodedWords("=?ISO-8859-1?Q?Gr=FC=DFe_aus_K=F6ln?=") == "Grüße aus Köln")
        #expect(GmailReader.decodeEncodedWords("=?UTF-8?Q?a?= =?UTF-8?Q?b?=") == "ab")
        #expect(GmailReader.decodeEncodedWords("Re: \(encoded("Café", "utf-8")) ok") == "Re: Café ok")
        #expect(GmailReader.decodeEncodedWords("=?x-unknown?Q?caf=C3=A9?=") == "café")
        #expect(GmailReader.decodeEncodedWords("=?UTF-8*en?Q?hi?=") == "hi")
        #expect(GmailReader.decodeEncodedWords("50% off =? today") == "50% off =? today")
        #expect(GmailReader.decodeEncodedWords("Plain subject") == "Plain subject")
    }

    @Test func messageFromItsHeaders() throws {
        let message = try JSONDecoder().decode(GmailReader.Message.self, from: Data(#"""
        {"id":"m1","threadId":"t1","labelIds":["INBOX","UNREAD"],"internalDate":"1766223000000",
         "payload":{"headers":[{"name":"from","value":"Jane <jane@example.com>"},{"name":"SUBJECT","value":"  "}]}}
        """#.utf8))
        let mail = GmailReader.mailMessage(message, account: "me+work@example.com")
        #expect(mail == MailMessage(id: "m1", thread: "t1", from: "Jane", subject: "(no subject)",
                                    date: Date(timeIntervalSince1970: 1_766_223_000),
                                    url: "https://mail.google.com/mail/?authuser=me%2Bwork%40example.com#inbox/t1"))
    }

    @Test func newestUnreadMessagePerConversation() {
        let items = [("a", "t1"), ("b", "t2"), ("c", "t1"), ("d", "t3")]
            .map { GmailReader.MessageList.Item(id: $0.0, threadId: $0.1) }
        #expect(GmailReader.newestPerConversation(items, limit: 2).map(\.id) == ["a", "b"])
        #expect(GmailReader.newestPerConversation(items, limit: 10).map(\.id) == ["a", "b", "d"])
        #expect(GmailReader.newestPerConversation([], limit: 10).isEmpty)
    }

    // MARK: Google Calendar

    @Test func calendarEvents() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let entry = GoogleCalendarReader.Entry(id: "jane@example.com", summary: "jane@example.com",
                                               summaryOverride: "Jane", backgroundColor: "#9fe1e7", selected: true,
                                               hidden: nil, primary: true, deleted: nil)
        func event(_ json: String) throws -> CalendarEvent? {
            GoogleCalendarReader.event(try JSONDecoder().decode(GoogleCalendarReader.Event.self, from: Data(json.utf8)),
                                       in: entry, calendar: calendar)
        }
        let timed = try #require(try event(#"""
        {"id":"e1","status":"confirmed","summary":"Standup","location":" Room 4 ",
         "start":{"dateTime":"2026-12-21T09:30:00+01:00"},"end":{"dateTime":"2026-12-21T09:45:00.000+01:00"}}
        """#))
        #expect(timed == CalendarEvent(id: "google:jane@example.com:e1", title: "Standup",
                                       start: Date(timeIntervalSince1970: 1_797_841_800),
                                       end: Date(timeIntervalSince1970: 1_797_842_700), isAllDay: false,
                                       calendar: "Jane", color: "#9FE1E7", location: "Room 4",
                                       calendarID: "google:jane@example.com"))

        let allDay = try #require(try event(#"{"id":"e2","summary":"Holiday","start":{"date":"2026-12-24"},"end":{"date":"2026-12-25"}}"#))
        #expect(allDay.isAllDay)
        #expect(allDay.start == calendar.date(from: DateComponents(year: 2026, month: 12, day: 24)))
        #expect(allDay.end == calendar.date(from: DateComponents(year: 2026, month: 12, day: 25)))
        #expect(allDay.location == nil)

        #expect(try event(#"{"id":"e3","status":"cancelled"}"#) == nil)
        #expect(try event(#"{"id":"e4","eventType":"workingLocation","start":{"date":"2026-12-21"},"end":{"date":"2026-12-22"}}"#) == nil)
        #expect(try event(#"""
        {"id":"e5","summary":"Declined","attendees":[{"email":"jane@example.com","self":true,"responseStatus":"declined"}],
         "start":{"dateTime":"2026-12-21T10:00:00Z"},"end":{"dateTime":"2026-12-21T11:00:00Z"}}
        """#) == nil)
        #expect(try event(#"""
        {"id":"e6","summary":"Others declined","attendees":[{"self":true,"responseStatus":"accepted"},{"responseStatus":"declined"}],
         "start":{"dateTime":"2026-12-21T10:00:00Z"},"end":{"dateTime":"2026-12-21T11:00:00Z"}}
        """#) != nil)
        #expect(try event(#"{"id":"e7","summary":"No times"}"#) == nil)

        func shown(_ json: String) throws -> Bool {
            try JSONDecoder().decode(GoogleCalendarReader.Entry.self, from: Data(json.utf8)).isShown
        }
        #expect(try shown(#"{"id":"a","selected":true}"#))
        #expect(try shown(#"{"id":"b","primary":true}"#))
        #expect(try !shown(#"{"id":"c"}"#))
        #expect(try !shown(#"{"id":"d","selected":true,"hidden":true}"#))
        #expect(try !shown(#"{"id":"e","selected":true,"deleted":true}"#))
        // Not ticked, but in the list: a widget can choose it.
        let unticked = try JSONDecoder().decode(GoogleCalendarReader.Entry.self, from: Data(#"{"id":"f"}"#.utf8))
        #expect(unticked.isListed && !unticked.isShown)
        #expect(!CalendarSelection.everything.reads(unticked))
        #expect(CalendarSelection(chosen: ["google:f"]).reads(unticked))
        #expect(!CalendarSelection(chosen: ["mac:f"]).reads(unticked))
        #expect(GoogleCalendarReader.color("#zzzzzz") == nil)
        #expect(GoogleCalendarReader.color(nil) == nil)
    }

    @Test func macAndGoogleEventsShowOnce() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func event(_ id: String, _ title: String, _ start: TimeInterval, _ end: TimeInterval, allDay: Bool = false,
                   in calendar: String) -> CalendarEvent {
            CalendarEvent(id: id, title: title, start: now.addingTimeInterval(start), end: now.addingTimeInterval(end),
                          isAllDay: allDay, calendar: "", color: nil, location: nil, calendarID: calendar)
        }
        let mac = [event("m1", "Standup", 600, 1500, in: "mac:work"),
                   event("m2", "Holiday", -3600, 82_799, allDay: true, in: "mac:home"),
                   event("m3", "Over", -7200, -3600, in: "mac:work")]
        // The same account in the Mac's Calendar too: EventKit ends all-day events a second before midnight.
        let google = [event("g1", "standup ", 600, 1500, in: "google:jane"),
                      event("g2", "Holiday", -3600, 82_800, allDay: true, in: "google:jane"),
                      event("g3", "Lunch", 3600, 7200, in: "google:jane"),
                      event("g4", "Over too", -7200, -60, in: "google:jane"),
                      // One meeting in two Google calendars, and again in the first.
                      event("g5", "Review", 9000, 9900, in: "google:jane"),
                      event("g6", "Review", 9000, 9900, in: "google:team"),
                      event("g7", "Review", 9000, 9900, in: "google:jane")]
        let merged = Agent.merge(mac, google, now: now)
        #expect(merged.map(\.id) == ["m2", "m1", "g3", "g5"])
        // Shown once, but in each calendar's widget.
        #expect(merged.map(\.alsoIn) == [["google:jane"], ["google:jane"], nil, ["google:team"]])
        #expect(Agent.merge(mac, google, now: now, limit: 2).map(\.id) == ["m2", "m1"])
        #expect(Agent.merge([], google, now: now).map(\.id) == ["g2", "g1", "g3", "g5"])

        // From a calendar that isn't ticked in Google Calendar: only for widgets that chose it, unless it's in
        // another calendar too.
        var market = event("h1", "Market", 3600, 7200, in: "google:holidays")
        market.onlyIfChosen = true
        var lunch = event("h2", "Lunch", 3600, 7200, in: "google:holidays")
        lunch.onlyIfChosen = true
        let ticked = Agent.merge([], [market, lunch, event("g3", "Lunch", 3600, 7200, in: "google:jane")], now: now)
        #expect(ticked.map(\.id) == ["h1", "h2"])
        #expect(ticked.map(\.onlyIfChosen) == [true, nil])
        #expect(ticked.map(\.alsoIn) == [nil, ["google:jane"]])
    }

    @Test func calendarChoicesForTheEditor() throws {
        let entries = try JSONDecoder().decode([GoogleCalendarReader.Entry].self, from: Data(#"""
        [{"id": "team@group.calendar.google.com", "summary": "Team", "backgroundColor": "#f83a22", "selected": true},
         {"id": "holidays@group.v.calendar.google.com", "summary": "Holidays", "backgroundColor": "#16a765"},
         {"id": "jane@example.com", "summary": "jane@example.com", "summaryOverride": "Jane", "primary": true},
         {"id": "gone@group.calendar.google.com", "summary": "Gone", "selected": true, "deleted": true},
         {"id": "hidden@group.calendar.google.com", "summary": "Hidden", "selected": true, "hidden": true},
         {"id": "nameless@group.calendar.google.com"}]
        """#.utf8))
        let choices = GoogleCalendarReader.choices(entries, account: "jane@example.com")
        // The primary calendar first, then by name; not the deleted or hidden ones.
        #expect(choices.map(\.name) == ["Jane", "Holidays", "nameless@group.calendar.google.com", "Team"])
        #expect(choices.map(\.inAll) == [true, false, false, true])
        #expect(choices.first == CalendarChoice(id: "google:jane@example.com", name: "Jane", color: nil,
                                                source: .google, account: "jane@example.com", inAll: true))
        #expect(choices[1].color == "#16A765")
        #expect(CalendarChoices(calendars: choices, macAccess: .unavailable).shownByAll
                == ["google:jane@example.com", "google:team@group.calendar.google.com"])
    }

    // MARK: The service, against a stand-in for Google

    @Test func signsInThroughTheBrowserThenReadsGmailAndCalendars() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, recorder) = try Self.service(fake)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(await service.status().mail == .notConnected)
        try await service.setClient(try GoogleClient(id: FakeGoogle.clientID, secret: "fake-secret"))

        let browser = Browser()
        let email = try await service.signIn { browser.signIn(at: $0, fake: fake) }
        #expect(email == "jane@example.com")
        try await eventually { browser.page?.contains("PadDeck is connected to Google") == true }
        let opened = try #require(browser.opened)
        #expect(opened.absoluteString.hasPrefix(fake.base.absoluteString + "authorize?"))
        let redirect = try #require(Self.query(opened)["redirect_uri"])
        #expect(redirect.hasPrefix("http://127.0.0.1:"))
        // The exchange proved it started the sign-in (PKCE) and named the client.
        let exchange = try #require(fake.sync { $0.exchanged })
        #expect(exchange["client_id"] == FakeGoogle.clientID)
        #expect(exchange["client_secret"] == "fake-secret")
        #expect(exchange["redirect_uri"] == redirect)
        // The listener is gone once the sign-in ends.
        await #expect(throws: (any Error).self) {
            _ = try await URLSession(configuration: .ephemeral).data(from: URL(string: redirect)!)
        }

        // Saved for the user only.
        let account = try #require(service.store.settings.account)
        #expect(account.email == "jane@example.com")
        #expect(account.refreshToken == "refresh-1")
        #expect(account.allows(GoogleScope.gmail) && account.allowsCalendar)
        let attributes = try FileManager.default.attributesOfItem(atPath: service.store.url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // Signing in reads both right away.
        try await eventually { recorder.mail.last?.unread != nil }
        let mail = try #require(recorder.mail.last)
        #expect(mail.state == .ok)
        #expect(mail.account == "jane@example.com")
        #expect(mail.unread == 2)
        #expect(mail.messages.map(\.subject) == ["Lunch on Friday?", "Your order has shipped"])
        #expect(mail.messages.map(\.from) == ["Jürgen Müller", "shop@example.com"])
        #expect(mail.messages.first?.url == "https://mail.google.com/mail/?authuser=jane%40example.com#inbox/t-lunch")
        try await eventually { recorder.calendar.last?.updated != nil }
        let events = try #require(recorder.calendar.last?.events)
        // Not the hidden calendar's, not the declined one.
        #expect(events.map(\.title) == ["Standup", "Team offsite"])
        #expect(events.map(\.calendar) == ["Jane", "Team"])
        let status = await service.status()
        #expect(status.account == "jane@example.com")
        #expect(status.mail == .ok && status.calendar == .ok && status.problem == nil && !status.signingIn)
        // Only Gmail's labels and headers: no message contents, no searching.
        let requests = fake.sync { $0.requests }
        #expect(requests.contains { $0.contains("format=metadata") })
        #expect(!requests.contains { $0.contains("format=full") || $0.contains("format=raw") || $0.contains("q=") })
    }

    @Test func newAccessTokenWhenGoogleStopsTakingTheOldOne() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, recorder) = try Self.service(fake, signedIn: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        await service.refreshMail(force: true)
        #expect(recorder.mail.last?.unread == 2)
        #expect(fake.sync { $0.refreshes } == 1)
        #expect(fake.sync { $0.metadataFetches } == 2)
        // Messages read before aren't fetched again, and the access token is kept.
        await service.refreshMail(force: true)
        #expect(fake.sync { $0.metadataFetches } == 2)
        #expect(fake.sync { $0.refreshes } == 1)

        fake.sync { $0.access = "access-2" }
        await service.refreshMail(force: true)
        #expect(fake.sync { $0.refreshes } == 2)
        #expect(recorder.mail.last?.state == .ok)

        // Gmail and the calendars both refused at once: one new token for both.
        fake.sync { $0.access = "access-3" }
        async let mail: Void = service.refreshMail(force: true)
        async let calendar: Void = service.refreshCalendar(force: true)
        _ = await (mail, calendar)
        #expect(fake.sync { $0.refreshes } == 3)
        #expect(recorder.mail.last?.state == .ok)
        #expect(recorder.calendar.last?.state == .ok)
    }

    @Test func refusedSignInAsksToSignInAgain() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, recorder) = try Self.service(fake, signedIn: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        fake.sync { $0.refuseRefresh = true }
        await service.refreshMail(force: true)
        #expect(recorder.mail.last?.state == .signInAgain)
        #expect(recorder.calendar.last?.state == .signInAgain)
        #expect(service.store.settings.account?.rejected?.contains("Sign in again") == true)
        let status = await service.status()
        #expect(status.mail == .signInAgain && status.calendar == .signInAgain)
        #expect(recorder.statuses.last?.mail == .signInAgain)
        // Nothing keeps trying.
        let refreshes = fake.sync { $0.refreshes }
        await service.refreshCalendar(force: true)
        await service.refreshMail(force: true)
        #expect(fake.sync { $0.refreshes } == refreshes)

        // Signing in again starts over.
        fake.sync {
            $0.refuseRefresh = false
            $0.refreshToken = "refresh-2"
        }
        let browser = Browser()
        _ = try await service.signIn { browser.signIn(at: $0, fake: fake) }
        #expect(service.store.settings.account?.rejected == nil)
        #expect(service.store.settings.account?.refreshToken == "refresh-2")
        try await eventually { recorder.mail.last?.state == .ok && recorder.mail.last?.unread == 2 }
        // The old sign-in wasn't revoked: that could end the new one too.
        #expect(fake.sync { $0.revoked }.isEmpty)
    }

    @Test func disconnectSignsOutAtGoogle() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, recorder) = try Self.service(fake, signedIn: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        await service.refreshMail(force: true)
        try await service.disconnect()
        #expect(fake.sync { $0.revoked } == ["refresh-1"])
        #expect(service.store.settings.account == nil)
        #expect(service.store.settings.client?.id == FakeGoogle.clientID)
        #expect(recorder.mail.last == MailSnapshot(state: .notConnected))
        #expect(recorder.calendar.last == GoogleCalendarUpdate(state: .notConnected))
        let saved = try String(contentsOf: service.store.url, encoding: .utf8)
        #expect(!saved.contains("refresh-1"))
        #expect(await service.status().account == nil)
    }

    @Test func choosingAnotherClientEndsTheSignIn() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, _) = try Self.service(fake, signedIn: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // The same client again keeps it.
        try await service.setClient(try GoogleClient(id: FakeGoogle.clientID, secret: "new-secret"))
        #expect(service.store.settings.account != nil)
        try await service.setClient(try GoogleClient(id: "999-other.apps.googleusercontent.com", secret: nil))
        #expect(service.store.settings.account == nil)
        #expect(fake.sync { $0.revoked } == ["refresh-1"])
    }

    @Test func turnedOffAPISaysWhereToTurnItOnAndKeepsWhatWasRead() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, recorder) = try Self.service(fake, signedIn: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        await service.refreshMail(force: true)
        fake.sync { $0.gmailDisabled = true }
        await service.refreshMail(force: true)
        let mail = try #require(recorder.mail.last)
        #expect(mail.state == .unavailable)
        #expect(mail.unread == 2)
        #expect(mail.messages.count == 2)
        #expect(mail.problem?.contains(GoogleAPI.gmail.libraryURL) == true)
        #expect(await service.status().problem == mail.problem)

        // Back on: the problem goes away.
        fake.sync { $0.gmailDisabled = false }
        await service.refreshMail(force: true)
        #expect(recorder.mail.last?.state == .ok)
        #expect(recorder.mail.last?.problem == nil)
    }

    @Test func signInsThatDontFinish() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, _) = try Self.service(fake)
        defer { try? FileManager.default.removeItem(at: folder) }
        await #expect(throws: GoogleError.noClient) { _ = try await service.signIn { _ in } }
        try await service.setClient(try GoogleClient(id: FakeGoogle.clientID, secret: nil))

        // Not allowed in the browser.
        let denied = Browser()
        let refusal = await #expect(throws: GoogleError.self) {
            _ = try await service.signIn { denied.answer($0, with: ["error": "access_denied"]) }
        }
        #expect(refusal?.localizedDescription.contains("wasn’t allowed") == true)
        try await eventually { denied.page?.contains("PadDeck isn’t connected") == true }

        // An answer for another sign-in is turned away; Cancel ends this one.
        let stale = Browser()
        let waiting = Task { try await service.signIn { stale.answer($0, with: ["code": "code-1"], state: "old") } }
        try await eventually { stale.page?.contains("out of date") == true }
        #expect(await service.status().signingIn)
        await service.cancelSignIn()
        await #expect(throws: GoogleError.cancelled) { _ = try await waiting.value }
        #expect(await service.status().signingIn == false)

        // A code Google won't trade.
        let wrong = Browser()
        await #expect(throws: GoogleError.self) {
            _ = try await service.signIn { wrong.signIn(at: $0, fake: fake, code: "stolen") }
        }
        try await eventually { wrong.page?.contains("PadDeck couldn’t connect") == true }

        // Nobody comes back.
        await service.setTimings(mail: 60, calendar: 300, freshness: 20, signIn: 0.3)
        let timeout = await #expect(throws: GoogleError.self) { _ = try await service.signIn { _ in } }
        #expect(timeout?.localizedDescription.contains("too long") == true)
        #expect(service.store.settings.account == nil)
    }

    @Test func readsOnlyWhileAnIPadShowsIt() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, recorder) = try Self.service(fake, signedIn: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        await service.setTimings(mail: 0.2, calendar: 0.2, freshness: 0)
        await service.start()

        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(fake.sync { $0.requests }.isEmpty)

        service.setInterest(mail: true, calendar: false)
        try await eventually { fake.sync { $0.requests.filter { $0.hasSuffix("labels/INBOX") }.count } >= 2 }
        #expect(!fake.sync { $0.requests }.contains { $0.contains("calendar/v3") })
        #expect(recorder.mail.last?.unread == 2)

        service.setInterest(mail: false, calendar: true)
        try await eventually { recorder.calendar.last?.updated != nil }
        service.setInterest(mail: false, calendar: false)
        try await Task.sleep(nanoseconds: 300_000_000)
        let count = fake.sync { $0.requests.count }
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(fake.sync { $0.requests.count } == count)
        await service.stop()
    }

    @Test func readsTheCalendarsTheScreensShow() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, recorder) = try Self.service(fake, signedIn: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let team = "google:team@group.calendar.google.com"
        let holidays = "google:holidays@group.v.calendar.google.com"

        // Widgets that chose calendars: one ticked in Google Calendar, one that isn't, and one of the Mac's.
        service.setCalendarSelection(CalendarSelection(chosen: [team, holidays, "mac:work"]))
        await service.refreshCalendar(force: true)
        var events = try #require(recorder.calendar.last?.events)
        #expect(events.map(\.title) == ["Team offsite", "Holiday market"])
        #expect(events.map(\.calendarID) == [team, holidays])
        // "All calendars" leaves out the holidays, which aren't ticked in Google Calendar.
        #expect(events.map(\.onlyIfChosen) == [nil, true])
        #expect(!fake.sync { $0.requests }.contains { $0.contains("/calendars/jane") })

        // Another widget shows all calendars.
        service.setCalendarSelection(CalendarSelection(all: true, chosen: [holidays]))
        await service.refreshCalendar()
        events = try #require(recorder.calendar.last?.events)
        #expect(events.map(\.title) == ["Standup", "Team offsite", "Holiday market"])
        // Never the calendar hidden from Google Calendar's list.
        #expect(!fake.sync { $0.requests }.contains { $0.contains("/calendars/hidden") })

        // The editor offers every calendar in the list.
        let choices = await service.calendarChoices()
        #expect(choices.state == .ok && choices.account == "jane@example.com" && choices.problem == nil)
        #expect(choices.calendars.map(\.name) == ["Jane", "Holidays", "Team"])
        #expect(choices.calendars.map(\.inAll) == [true, false, true])
        #expect(choices.calendars.map(\.id) == ["google:jane@example.com", holidays, team])

        // Google not answering: what's known, and why it's not more.
        fake.sync { $0.calendarFails = true }
        let failed = await service.calendarChoices()
        #expect(failed.state == .unavailable)
        #expect(failed.problem == "The Google Calendar API answered with an error (Backend Error).")
        #expect(failed.calendars.map(\.name) == ["Jane", "Holidays", "Team"])
    }

    @Test func readsAgainWhenTheScreensChooseOtherCalendars() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, recorder) = try Self.service(fake, signedIn: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        await service.setTimings(mail: 60, calendar: 300, freshness: 20)
        await service.start()
        service.setInterest(mail: false, calendar: true)
        try await eventually { recorder.calendar.last?.events.map(\.title) == ["Standup", "Team offsite"] }

        service.setCalendarSelection(CalendarSelection(chosen: ["google:holidays@group.v.calendar.google.com"]))
        try await eventually { recorder.calendar.last?.events.map(\.title) == ["Holiday market"] }
        await service.stop()
    }

    /// `paddeck-agent google connect` runs in another process; a running agent notices the file.
    @Test func noticesASignInFromAnotherProcess() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let (service, folder, recorder) = try Self.service(fake)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await service.setClient(try GoogleClient(id: FakeGoogle.clientID, secret: nil))
        await service.start()
        service.setInterest(mail: true, calendar: true)
        #expect(recorder.mail.last?.state == .notConnected)

        try GoogleAccountStore(url: service.store.url).update {
            $0.account = GoogleAccount(email: "jane@example.com", refreshToken: "refresh-1", scopes: GoogleScope.requested)
        }
        try await eventually(timeout: 8) { recorder.mail.last?.unread == 2 && recorder.calendar.last?.updated != nil }
        #expect(recorder.statuses.last?.account == "jane@example.com")

        // Signed out elsewhere too.
        try GoogleAccountStore(url: service.store.url).update { $0.account = nil }
        try await eventually(timeout: 8) { recorder.mail.last?.state == .notConnected }
        await service.stop()
    }

    @Test func signInWithoutCalendarBoxesTicked() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        fake.sync { $0.scope = "openid email \(GoogleScope.gmail)" }
        let (service, folder, recorder) = try Self.service(fake)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await service.setClient(try GoogleClient(id: FakeGoogle.clientID, secret: nil))
        let browser = Browser()
        _ = try await service.signIn { browser.signIn(at: $0, fake: fake) }
        try await eventually { recorder.mail.last?.unread == 2 }
        #expect(recorder.calendar.last?.state == .notAllowed)
        #expect(recorder.calendar.last?.problem?.contains("Connect again") == true)
        #expect(!fake.sync { $0.requests }.contains { $0.contains("calendar/v3") })
    }

    // MARK: Through the agent to the panel

    @Test func panelGetsMailAndGoogleEventsButNeverTokens() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let client = try GoogleClient(id: FakeGoogle.clientID, secret: "fake-secret")
        let harness = try await WebPanelEndToEndTests.start { options, folder in
            options.googleEnabled = true
            options.googleEndpoints = .local(fake.base)
            try GoogleAccountStore(url: folder.appendingPathComponent(GoogleAccountStore.fileName)).update {
                $0.client = client
                $0.account = GoogleAccount(email: "jane@example.com", refreshToken: "refresh-1",
                                           scopes: GoogleScope.requested)
            }
        }
        defer { harness.stop() }
        let status = try await harness.events.first { event -> GoogleStatus? in
            if case .googleChanged(let status) = event, status.account != nil { return status }
            return nil
        }
        #expect(status.account == "jane@example.com")
        // Nothing is read before an iPad shows it.
        #expect(fake.sync { $0.requests }.isEmpty)

        let (paired, answer) = try await harness.post("api/pair", json: ["code": harness.pairing.code,
                                                                         "name": "Test iPad", "model": "iPad"])
        #expect(paired == 200)
        let token = try #require(answer["token"] as? String)
        let socket = harness.session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(harness.web)/ws?token=\(token)")!)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        let messages = SocketReader(socket)
        try await socket.send(.string(#"{"hello":{"_0":{"deviceID":"","deviceName":"Test iPad","model":"iPad","systemVersion":"Safari","appVersion":"web test","protocolVersion":1}}}"#))
        _ = try await messages.next("welcome")
        try await socket.send(.string(#"{"subscribe":{"topics":["calendar","mail"]}}"#))

        let mail = try await messages.next("mail", matching: { ($0["unread"] as? Int) == 2 })
        #expect(mail["state"] as? String == "ok")
        #expect(mail["account"] as? String == "jane@example.com")
        let list = try #require(mail["messages"] as? [[String: Any]])
        #expect(list.map { $0["subject"] as? String } == ["Lunch on Friday?", "Your order has shipped"])
        #expect(list.first?["date"] is NSNumber)

        let calendar = try await messages.next("calendar", matching: { $0["googleUpdated"] != nil })
        #expect(calendar["google"] as? String == "ok")
        // Google's events alone: the harness keeps the agent away from this Mac's calendars.
        #expect(calendar["access"] as? String == "denied")
        let titles = (calendar["events"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
        #expect(titles == ["Standup", "Team offsite"])

        let sent = String(decoding: try JSONSerialization.data(withJSONObject: [mail, calendar]), as: UTF8.self)
        for secret in ["refresh-1", "access-1", "fake-secret"] { #expect(!sent.contains(secret)) }
    }

    /// Each Calendar widget shows the calendars chosen for it in the editor; the agent reads just those.
    @Test func agentReadsTheCalendarsTheScreensChose() async throws {
        let fake = try await FakeGoogle.start()
        defer { fake.stop() }
        let client = try GoogleClient(id: FakeGoogle.clientID, secret: "fake-secret")
        let team = "google:team@group.calendar.google.com"
        let holidays = "google:holidays@group.v.calendar.google.com"
        let harness = try await WebPanelEndToEndTests.start { options, folder in
            options.googleEnabled = true
            options.googleEndpoints = .local(fake.base)
            try GoogleAccountStore(url: folder.appendingPathComponent(GoogleAccountStore.fileName)).update {
                $0.client = client
                $0.account = GoogleAccount(email: "jane@example.com", refreshToken: "refresh-1",
                                           scopes: GoogleScope.requested)
            }
            // One widget shows Team; the other the holidays, which aren't ticked in Google Calendar.
            try PanelLayout(pages: [PanelPage(name: "Days", widgets: [
                PanelWidget(kind: "calendar", frame: GridRect(x: 0, y: 0, width: 6, height: 5),
                            portrait: GridRect(x: 0, y: 0, width: 8, height: 3), calendars: [team]),
                PanelWidget(kind: "calendar", frame: GridRect(x: 6, y: 0, width: 6, height: 5),
                            portrait: GridRect(x: 0, y: 3, width: 8, height: 3), calendars: [holidays]),
            ])]).fileData().write(to: folder.appendingPathComponent(LayoutStore.fileName))
        }
        defer { harness.stop() }

        let (paired, answer) = try await harness.post("api/pair", json: ["code": harness.pairing.code,
                                                                         "name": "Test iPad", "model": "iPad"])
        #expect(paired == 200)
        let token = try #require(answer["token"] as? String)
        let socket = harness.session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(harness.web)/ws?token=\(token)")!)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        let messages = SocketReader(socket)
        try await socket.send(.string(#"{"hello":{"_0":{"deviceID":"","deviceName":"Test iPad","model":"iPad","systemVersion":"Safari","appVersion":"web test","protocolVersion":1}}}"#))
        _ = try await messages.next("welcome")
        try await socket.send(.string(#"{"subscribe":{"topics":["calendar"]}}"#))

        func titles(_ calendar: [String: Any]) -> [String] {
            (calendar["events"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
        }
        let chosen = try await messages.next("calendar", matching: { $0["googleUpdated"] != nil })
        #expect(titles(chosen) == ["Team offsite", "Holiday market"])
        #expect((chosen["events"] as? [[String: Any]] ?? []).compactMap { $0["calendarID"] as? String } == [team, holidays])
        #expect(!fake.sync { $0.requests }.contains { $0.contains("/calendars/jane") })

        // What the editor offers: Google's calendars, and none of this Mac's (the harness keeps them off, so asking
        // for them doesn't reach macOS).
        let choices = await harness.agent.calendarChoices()
        #expect(choices.macAccess == .unavailable)
        #expect(await harness.agent.requestMacCalendarAccess() == .unavailable)
        #expect(choices.google == .ok && choices.googleAccount == "jane@example.com" && choices.googleProblem == nil)
        #expect(choices.calendars.map(\.id) == ["google:jane@example.com", holidays, team])

        // The first widget shows all calendars now: the ones ticked in Google Calendar, read right away. The
        // holidays are still read for the second, but not for widgets showing all calendars.
        var layout = harness.agent.layouts.layout()
        layout.pages[0].widgets[0].calendars = nil
        try harness.agent.layouts.save(layout)
        let all = try await messages.next("calendar", matching: { titles($0).contains("Standup") })
        #expect(titles(all) == ["Standup", "Team offsite", "Holiday market"])
        #expect((all["events"] as? [[String: Any]] ?? []).map { $0["onlyIfChosen"] as? Bool } == [nil, nil, true])

        // No widget chooses the holidays anymore: the agent stops reading them.
        layout.pages[0].widgets[1].calendars = nil
        try harness.agent.layouts.save(layout)
        let ticked = try await messages.next("calendar", matching: { !titles($0).contains("Holiday market") })
        #expect(titles(ticked) == ["Standup", "Team offsite"])
    }

    // MARK: Helpers

    static func service(_ fake: FakeGoogle, signedIn: Bool = false) throws -> (GoogleService, URL, GoogleRecorder) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paddeck-google-\(UUID().uuidString)")
        if signedIn {
            let client = try GoogleClient(id: FakeGoogle.clientID, secret: "fake-secret")
            try GoogleAccountStore(url: folder.appendingPathComponent(GoogleAccountStore.fileName)).update {
                $0.client = client
                $0.account = GoogleAccount(email: "jane@example.com", refreshToken: "refresh-1",
                                           scopes: GoogleScope.requested)
            }
        }
        let service = GoogleService(folder: folder, endpoints: .local(fake.base))
        let recorder = GoogleRecorder()
        service.setHandlers(mail: { recorder.record($0) }, calendar: { recorder.record($0) },
                            status: { recorder.record($0) })
        return (service, folder, recorder)
    }

    static func json(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    static func query(_ url: URL) -> [String: String] {
        var query: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        return query
    }
}

/// Waits until `condition` holds.
func eventually(timeout: TimeInterval = 5, _ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if try await condition() { return }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    throw TestFailure("Timed out after \(timeout) s")
}

extension GoogleError {
    /// The case, without its text.
    var kind: String {
        switch self {
        case .badClient: "badClient"
        case .noClient: "noClient"
        case .notSignedIn: "notSignedIn"
        case .signInFailed: "signInFailed"
        case .cancelled: "cancelled"
        case .rejected: "rejected"
        case .notAllowed: "notAllowed"
        case .unavailable: "unavailable"
        case .unauthorized: "unauthorized"
        }
    }
}

extension SocketReader {
    /// The next message of `type` that `matching` accepts; others of that type are dropped.
    func next(_ type: String, timeout: TimeInterval = 5, matching: ([String: Any]) -> Bool) async throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { throw TestFailure("No matching \(type) message within \(timeout) s") }
            let message = (try await next(type, timeout: left))["_0"] as? [String: Any] ?? [:]
            if matching(message) { return message }
        }
    }
}

final class GoogleRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _mail: [MailSnapshot] = []
    private var _calendar: [GoogleCalendarUpdate] = []
    private var _statuses: [GoogleStatus] = []

    func record(_ snapshot: MailSnapshot) { lock.withLock { _mail.append(snapshot) } }
    func record(_ update: GoogleCalendarUpdate) { lock.withLock { _calendar.append(update) } }
    func record(_ status: GoogleStatus) { lock.withLock { _statuses.append(status) } }

    var mail: [MailSnapshot] { lock.withLock { _mail } }
    var calendar: [GoogleCalendarUpdate] { lock.withLock { _calendar } }
    var statuses: [GoogleStatus] { lock.withLock { _statuses } }
}

/// Plays the browser: Google sends it back to PadDeck's address with a code and the state.
final class Browser: @unchecked Sendable {
    private let lock = NSLock()
    private var _opened: URL?
    private var _page: String?

    var opened: URL? { lock.withLock { _opened } }
    /// The page PadDeck showed when the browser came back.
    var page: String? { lock.withLock { _page } }

    /// Signs in at the fake: it'll trade `code` for tokens if the PKCE verifier matches this challenge.
    func signIn(at url: URL, fake: FakeGoogle, code: String = "code-1") {
        let query = GoogleTests.query(url)
        if code == "code-1" { fake.sync { $0.challenge = query["code_challenge"] } }
        answer(url, with: ["code": code, "scope": fake.sync { $0.scope }])
    }

    /// Comes back with these parameters, and the state from `url` unless `state` replaces it.
    func answer(_ url: URL, with parameters: [String: String], state: String? = nil) {
        lock.withLock { _opened = url }
        let query = GoogleTests.query(url)
        guard let redirect = query["redirect_uri"], var back = URLComponents(string: redirect) else { return }
        back.queryItems = [URLQueryItem(name: "state", value: state ?? query["state"])]
            + parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let target = back.url else { return }
        Task {
            guard let (data, _) = try? await URLSession(configuration: .ephemeral).data(from: target) else { return }
            self.lock.withLock { self._page = String(decoding: data, as: UTF8.self) }
        }
    }
}

/// Google's sign-in, Gmail and Calendar, as far as PadDeck uses them, on 127.0.0.1.
final class FakeGoogle: @unchecked Sendable {
    static let clientID = "1234-fake.apps.googleusercontent.com"

    struct State {
        /// The access token the APIs take; tokens hands it out.
        var access = "access-1"
        var refreshToken = "refresh-1"
        var refuseRefresh = false
        var scope = GoogleScope.requested.joined(separator: " ")
        var gmailDisabled = false
        /// The Calendar API answers with a server error.
        var calendarFails = false
        /// The challenge of the sign-in in progress.
        var challenge: String?

        var refreshes = 0
        var revoked: [String] = []
        var metadataFetches = 0
        /// API requests, as `GET path?query`; not the sign-in's.
        var requests: [String] = []
        var exchanged: [String: String]?
    }

    private let lock = NSLock()
    private var state = State()
    private var server: LocalHTTPServer?
    private(set) var base = URL(string: "http://127.0.0.1")!

    func sync<T>(_ body: (inout State) -> T) -> T {
        lock.withLock { body(&state) }
    }

    static func start() async throws -> FakeGoogle {
        let fake = FakeGoogle()
        let server = LocalHTTPServer(port: 0, queue: DispatchQueue(label: "fake-google")) { [weak fake] request, respond in
            guard let fake else { return respond(.text("Gone", status: 410)) }
            fake.handle(request, respond)
        }
        let listening = AsyncStream<Error?> { continuation in
            server.onListening = { error in
                continuation.yield(error)
                continuation.finish()
            }
        }
        try server.start()
        for await error in listening {
            if let error { throw error }
        }
        let port = try #require(server.listeningPort)
        fake.server = server
        fake.base = URL(string: "http://127.0.0.1:\(port)/")!
        return fake
    }

    func stop() {
        server?.stop()
    }

    static func idToken(email: String) -> String {
        let header = Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8).base64URLEncodedString()
        let claims = Data(#"{"iss":"https://accounts.google.com","email":"\#(email)","email_verified":true}"#.utf8)
            .base64URLEncodedString()
        return "\(header).\(claims).c2lnbmF0dXJl"
    }

    static var serviceDisabled: [String: Any] { ["error": [
        "code": 403, "status": "PERMISSION_DENIED",
        "message": "Gmail API has not been used in project 123 before or it is disabled.",
        "errors": [["reason": "accessNotConfigured", "domain": "usageLimits"]],
        "details": [["@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": "SERVICE_DISABLED"]],
    ] as [String: Any]] }

    /// Newest first: two unread in one conversation, one in another.
    static let inbox: [(id: String, thread: String, from: String, subject: String, ms: Int)] = [
        ("m3", "t-lunch", "=?UTF-8?B?SsO8cmdlbiBNw7xsbGVy?= <j@example.com>", "Lunch on Friday?", 1_766_220_000_000),
        ("m2", "t-lunch", "Jürgen Müller <j@example.com>", "Re: Lunch", 1_766_210_000_000),
        ("m1", "t-order", "<shop@example.com>", "Your order has shipped", 1_766_200_000_000),
    ]

    private func handle(_ request: HTTPRequest, _ respond: @escaping @Sendable (HTTPResponse) -> Void) {
        let form = Self.form(request.body)
        switch (request.method, request.path) {
        case ("POST", "/token"):
            respond(token(form))
        case ("POST", "/revoke"):
            sync { $0.revoked.append(form["token"] ?? "") }
            respond(.json([:] as [String: String]))
        case ("GET", _):
            respond(api(request))
        default:
            respond(.text("Not found", status: 404))
        }
    }

    private func token(_ form: [String: String]) -> HTTPResponse {
        sync { (state: inout State) -> HTTPResponse in
            let refused = HTTPResponse.json(["error": "invalid_grant", "error_description": "Bad Request"], status: 400)
            guard form["client_id"] == Self.clientID else {
                return .json(["error": "invalid_client", "error_description": "The OAuth client was not found."],
                             status: 401)
            }
            switch form["grant_type"] {
            case "authorization_code":
                guard form["code"] == "code-1", let verifier = form["code_verifier"], let challenge = state.challenge,
                      GoogleOAuth.challenge(for: verifier) == challenge,
                      form["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true else { return refused }
                state.exchanged = form
                state.challenge = nil
                return .json(["access_token": state.access, "expires_in": 3599, "refresh_token": state.refreshToken,
                              "scope": state.scope, "token_type": "Bearer",
                              "id_token": Self.idToken(email: "jane@example.com")] as [String: Any])
            case "refresh_token":
                state.refreshes += 1
                guard !state.refuseRefresh, form["refresh_token"] == state.refreshToken else { return refused }
                return .json(["access_token": state.access, "expires_in": 3599, "scope": state.scope,
                              "token_type": "Bearer"] as [String: Any])
            default:
                return .json(["error": "unsupported_grant_type"], status: 400)
            }
        }
    }

    private func api(_ request: HTTPRequest) -> HTTPResponse {
        let query = request.query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        let (access, disabled, calendarFails) = sync { (state: inout State) -> (String, Bool, Bool) in
            state.requests.append("GET \(request.path)\(query.isEmpty ? "" : "?\(query)")")
            return (state.access, state.gmailDisabled, state.calendarFails)
        }
        guard request.bearerToken == access else {
            return .json(["error": ["code": 401, "message": "Request had invalid authentication credentials.",
                                    "status": "UNAUTHENTICATED"] as [String: Any]], status: 401)
        }
        let path = request.path.removingPercentEncoding ?? request.path
        if path.hasPrefix("/gmail/"), disabled { return .json(Self.serviceDisabled, status: 403) }
        if path.hasPrefix("/calendar/"), calendarFails {
            return .json(["error": ["code": 500, "message": "Backend Error"] as [String: Any]], status: 500)
        }
        switch path {
        case "/gmail/v1/users/me/labels/INBOX":
            return .json(["id": "INBOX", "name": "INBOX", "type": "system", "threadsUnread": 2,
                          "messagesUnread": 3] as [String: Any])
        case "/gmail/v1/users/me/messages":
            guard request.query["labelIds"] != nil, request.query["q"] == nil else { return .text("Bad", status: 400) }
            return .json(["messages": Self.inbox.map { ["id": $0.id, "threadId": $0.thread] },
                          "resultSizeEstimate": Self.inbox.count] as [String: Any])
        case let message where message.hasPrefix("/gmail/v1/users/me/messages/"):
            let id = String(message.dropFirst("/gmail/v1/users/me/messages/".count))
            guard request.query["format"] == "metadata", let mail = Self.inbox.first(where: { $0.id == id }) else {
                return .json(["error": ["code": 404, "message": "Not Found"] as [String: Any]], status: 404)
            }
            sync { $0.metadataFetches += 1 }
            return .json(["id": mail.id, "threadId": mail.thread, "labelIds": ["INBOX", "UNREAD"],
                          "internalDate": String(mail.ms), "payload": ["headers": [
                              ["name": "From", "value": mail.from], ["name": "Subject", "value": mail.subject],
                          ]]] as [String: Any])
        case "/calendar/v3/users/me/calendarList":
            return .json(["items": [
                ["id": "jane@example.com", "summary": "jane@example.com", "summaryOverride": "Jane",
                 "backgroundColor": "#9fe1e7", "primary": true, "selected": true],
                ["id": "team@group.calendar.google.com", "summary": "Team", "backgroundColor": "#f83a22",
                 "selected": true],
                ["id": "hidden@group.calendar.google.com", "summary": "Hidden", "selected": true, "hidden": true],
                // In the list, not ticked: read only when a widget chooses it.
                ["id": "holidays@group.v.calendar.google.com", "summary": "Holidays", "backgroundColor": "#16a765"],
            ] as [[String: Any]]])
        case let events where events.hasPrefix("/calendar/v3/calendars/") && events.hasSuffix("/events"):
            let calendar = String(events.dropFirst("/calendar/v3/calendars/".count).dropLast("/events".count))
            guard request.query["singleEvents"] == "true", request.query["orderBy"] == "startTime",
                  let from = request.query["timeMin"].flatMap(GoogleCalendarReader.parseTimestamp),
                  request.query["timeMax"].flatMap(GoogleCalendarReader.parseTimestamp) != nil else {
                return .text("Bad", status: 400)
            }
            func at(_ hours: Double) -> String { GoogleCalendarReader.timestamp(from.addingTimeInterval(hours * 3600)) }
            let items: [[String: Any]] = switch calendar {
            case "jane@example.com": [
                ["id": "standup", "summary": "Standup", "start": ["dateTime": at(0.5)], "end": ["dateTime": at(0.75)]],
                ["id": "skip", "summary": "Declined", "start": ["dateTime": at(1)], "end": ["dateTime": at(2)],
                 "attendees": [["self": true, "responseStatus": "declined"] as [String: Any]]],
            ]
            case "team@group.calendar.google.com": [
                ["id": "offsite", "summary": "Team offsite", "start": ["dateTime": at(3)], "end": ["dateTime": at(5)]],
            ]
            case "holidays@group.v.calendar.google.com": [
                ["id": "market", "summary": "Holiday market", "start": ["dateTime": at(4)], "end": ["dateTime": at(6)]],
            ]
            default: [["id": "secret", "summary": "Hidden calendar", "start": ["dateTime": at(1)],
                       "end": ["dateTime": at(2)]]]
            }
            return .json(["items": items])
        default:
            return .json(["error": ["code": 404, "message": "Not Found"] as [String: Any]], status: 404)
        }
    }

    private static func form(_ body: Data) -> [String: String] {
        var fields: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            fields[name] = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? "") : ""
        }
        return fields
    }
}
