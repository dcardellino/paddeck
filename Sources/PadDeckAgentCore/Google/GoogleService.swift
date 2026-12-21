import Foundation
import PadDeckKit

/// What the menu-bar app and the command line show about the Google connection.
public struct GoogleStatus: Sendable, Equatable {
    /// The OAuth client's ID, once one is chosen.
    public var client: String?
    /// The connected account's address.
    public var account: String?
    public var mail: GoogleState
    public var calendar: GoogleState
    /// What went wrong last, in words.
    public var problem: String?
    /// A sign-in is waiting for the browser.
    public var signingIn: Bool
}

/// Google's calendar events, for the agent to show with the Mac's.
public struct GoogleCalendarUpdate: Sendable, Equatable {
    public var state: GoogleState
    public var account: String?
    public var events: [CalendarEvent]
    /// When the calendars were last read.
    public var updated: Date?
    public var problem: String?

    public init(state: GoogleState, account: String? = nil, events: [CalendarEvent] = [], updated: Date? = nil,
                problem: String? = nil) {
        self.state = state
        self.account = account
        self.events = events
        self.updated = updated
        self.problem = problem
    }
}

/// Reads Gmail and Google Calendar for the connected account while an iPad shows them: Gmail every minute, the
/// calendars every five minutes. Tokens stay on the Mac; iPads get only what their widgets show.
public actor GoogleService {
    public nonisolated let store: GoogleAccountStore
    private let endpoints: GoogleEndpoints
    private let http = GoogleHTTP()
    private nonisolated let hooks = GoogleHooks()
    private nonisolated let interest = GoogleInterest()

    private var running = false
    private var watcher: Task<Void, Never>?
    private var mailLoop: Task<Void, Never>?
    private var calendarLoop: Task<Void, Never>?
    /// The account the states below are for.
    private var account: GoogleAccount?
    private var access: (token: String, expires: Date, refreshToken: String)?
    private var refreshing: Task<GoogleTokens, Error>?
    private var mail = MailSnapshot(state: .notConnected)
    private var calendar = GoogleCalendarUpdate(state: .notConnected)
    /// The calendars `calendar` has the events of.
    private var calendarRead = CalendarSelection.everything
    /// The calendar list as last read, for the screen editor.
    private var calendarList: (account: String, calendars: [GoogleCalendarReader.Entry])?
    /// Messages read before, by ID: their headers don't change.
    private var known: [String: MailMessage] = [:]
    private var signIn: GoogleSignIn?
    private var lastStatus: GoogleStatus?

    private var mailInterval: TimeInterval = 60
    private var calendarInterval: TimeInterval = 300
    /// An iPad coming back to a page within this long gets what's known instead of a new read.
    private var freshness: TimeInterval = 20
    private var signInTimeout: TimeInterval = 300

    public init(folder: URL, endpoints: GoogleEndpoints = .google) {
        let store = GoogleAccountStore(url: folder.appendingPathComponent(GoogleAccountStore.fileName))
        self.store = store
        self.endpoints = endpoints
        let settings = store.settings
        let account = settings.client == nil ? nil : settings.account
        self.account = account
        mail = Self.initialMail(account)
        calendar = Self.initialCalendar(account)
    }

    /// Set before `start`. Called from the service's own executor, in order.
    public nonisolated func setHandlers(mail: @escaping @Sendable (MailSnapshot) -> Void,
                                        calendar: @escaping @Sendable (GoogleCalendarUpdate) -> Void,
                                        status: @escaping @Sendable (GoogleStatus) -> Void) {
        hooks.set(mail: mail, calendar: calendar, status: status)
    }

    /// For tests.
    func setTimings(mail: TimeInterval, calendar: TimeInterval, freshness: TimeInterval, signIn: TimeInterval = 300) {
        mailInterval = mail
        calendarInterval = calendar
        self.freshness = freshness
        signInTimeout = signIn
    }

    public func start() {
        guard !running else { return }
        running = true
        store.reload()
        settingsChanged(readNow: false)
        // What the agent shows until the first read.
        hooks.publish(mail)
        hooks.publish(calendar)
        publishStatus()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                await self.checkFile()
            }
        }
        updateLoops()
    }

    public func stop() {
        running = false
        watcher?.cancel()
        watcher = nil
        mailLoop?.cancel()
        mailLoop = nil
        calendarLoop?.cancel()
        calendarLoop = nil
        signIn?.cancel()
    }

    /// Which services iPads show right now. The newest call wins, whatever order its work runs in.
    public nonisolated func setInterest(mail: Bool, calendar: Bool) {
        guard interest.set(mail: mail, calendar: calendar) else { return }
        Task { await self.updateLoops() }
    }

    /// Which calendars the screens show. The newest call wins, whatever order its work runs in.
    public nonisolated func setCalendarSelection(_ selection: CalendarSelection) {
        guard interest.setCalendars(selection) else { return }
        Task { await self.calendarSelectionChanged() }
    }

    public func status() -> GoogleStatus {
        makeStatus()
    }

    public func mailSnapshot() -> MailSnapshot { mail }

    public func calendarUpdate() -> GoogleCalendarUpdate { calendar }

    // MARK: Connecting

    /// Saves the OAuth client. Another client than before ends the old sign-in.
    public func setClient(_ client: GoogleClient) async throws {
        let previous = store.settings
        try store.update { settings in
            if settings.client?.id != client.id { settings.account = nil }
            settings.client = client
        }
        settingsChanged(readNow: false)
        publishStatus()
        if previous.client?.id != client.id, let old = previous.account {
            await GoogleOAuth.revoke(old.refreshToken, endpoints: endpoints, http: http)
        }
    }

    /// Signs in through the browser, which `open` shows. Returns the account's address.
    public func signIn(open: @escaping @Sendable (URL) -> Void) async throws -> String {
        guard let client = store.settings.client else { throw GoogleError.noClient }
        signIn?.cancel()
        let flow = GoogleSignIn(client: client, endpoints: endpoints, http: http, timeout: signInTimeout)
        signIn = flow
        publishStatus()
        do {
            let tokens = try await flow.run(open: open)
            if signIn === flow { signIn = nil }
            guard let refreshToken = tokens.refreshToken else {
                throw GoogleError.signInFailed("Google didn’t give PadDeck a lasting sign-in. Try again.")
            }
            let email = tokens.email ?? "your Google account"
            try store.update {
                $0.account = GoogleAccount(email: email, refreshToken: refreshToken,
                                           scopes: tokens.scopes ?? GoogleScope.requested)
            }
            settingsChanged(readNow: true)
            access = (tokens.accessToken, tokens.expires, refreshToken)
            publishStatus()
            return email
        } catch {
            if signIn === flow { signIn = nil }
            publishStatus()
            throw error
        }
    }

    public func cancelSignIn() {
        signIn?.cancel()
    }

    /// Ends the sign-in at Google and forgets it. The OAuth client stays, for connecting again.
    public func disconnect() async throws {
        signIn?.cancel()
        guard let account = store.settings.account else { return }
        try store.update { $0.account = nil }
        settingsChanged(readNow: false)
        publishStatus()
        await GoogleOAuth.revoke(account.refreshToken, endpoints: endpoints, http: http)
    }

    // MARK: Reading

    private func updateLoops() {
        guard running else { return }
        let wanted = interest.value
        if wanted.mail {
            if mailLoop == nil {
                mailLoop = Task { [weak self] in
                    while !Task.isCancelled {
                        guard let self else { return }
                        await self.refreshMail()
                        try? await Task.sleep(nanoseconds: UInt64(await self.mailInterval * 1_000_000_000))
                    }
                }
            }
        } else {
            mailLoop?.cancel()
            mailLoop = nil
        }
        if wanted.calendar {
            if calendarLoop == nil {
                calendarLoop = Task { [weak self] in
                    while !Task.isCancelled {
                        guard let self else { return }
                        await self.refreshCalendar()
                        try? await Task.sleep(nanoseconds: UInt64(await self.calendarInterval * 1_000_000_000))
                    }
                }
            }
        } else {
            calendarLoop?.cancel()
            calendarLoop = nil
        }
    }

    private func checkFile() {
        if store.reload() {
            settingsChanged(readNow: false)
            publishStatus()
        }
    }

    /// Reads Gmail, unless it was read moments ago.
    func refreshMail(force: Bool = false) async {
        guard let account, account.rejected == nil, account.allows(GoogleScope.gmail) else { return }
        if !force, mail.state == .ok, let updated = mail.updated, Date().timeIntervalSince(updated) < freshness {
            return
        }
        let reader = GmailReader(http: http, endpoints: endpoints)
        let known = self.known
        do {
            let inbox = try await withAccessToken { token in
                try await reader.read(token: token, account: account.email, known: known)
            }
            guard self.account == account else { return }
            self.known = Dictionary(inbox.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            mail = MailSnapshot(state: .ok, account: account.email, unread: inbox.unread, messages: inbox.messages,
                                updated: Date())
        } catch {
            guard self.account == account, !(error is CancellationError) else { return }
            if rejected(error, account: account) { return }
            (mail.state, mail.problem) = Self.describe(error)
        }
        hooks.publish(mail)
        publishStatus()
    }

    /// Reads the calendars, unless they were read moments ago.
    func refreshCalendar(force: Bool = false) async {
        guard let account, account.rejected == nil, account.allowsCalendar else { return }
        let selection = interest.calendars
        if !force, calendar.state == .ok, let updated = calendar.updated, calendarRead == selection,
           Date().timeIntervalSince(updated) < freshness {
            return
        }
        let reader = GoogleCalendarReader(http: http, endpoints: endpoints)
        let window = Self.window(now: Date())
        do {
            let read = try await withAccessToken { token in
                try await reader.read(token: token, from: window.start, to: window.end, selection: selection)
            }
            guard self.account == account else { return }
            calendarList = (account.email, read.calendars)
            // The screens changed meanwhile: the read for the new ones says what to show.
            guard interest.calendars == selection else { return }
            calendar = GoogleCalendarUpdate(state: .ok, account: account.email, events: read.events, updated: Date())
            calendarRead = selection
        } catch {
            guard self.account == account, !(error is CancellationError) else { return }
            if rejected(error, account: account) { return }
            (calendar.state, calendar.problem) = Self.describe(error)
        }
        hooks.publish(calendar)
        publishStatus()
    }

    /// Reads the calendars for new screens right away, while an iPad shows them.
    private func calendarSelectionChanged() async {
        guard running, interest.value.calendar else { return }
        await refreshCalendar(force: true)
    }

    /// The Google calendars there are to choose from, for the screen editor: read now, or as last read when Google
    /// can't be reached.
    public func calendarChoices() async -> (state: GoogleState, account: String?, calendars: [CalendarChoice],
                                            problem: String?) {
        guard let account else { return (.notConnected, nil, [], nil) }
        let initial = Self.initialCalendar(account)
        guard initial.state == .ok else { return (initial.state, account.email, [], initial.problem) }
        let reader = GoogleCalendarReader(http: http, endpoints: endpoints)
        do {
            let calendars = try await withAccessToken { token in try await reader.list(token: token) }
            guard self.account == account else { return await calendarChoices() }
            calendarList = (account.email, calendars)
            return (.ok, account.email, GoogleCalendarReader.choices(calendars, account: account.email), nil)
        } catch {
            guard self.account == account else { return await calendarChoices() }
            if rejected(error, account: account) { return (calendar.state, account.email, [], calendar.problem) }
            let (state, problem) = Self.describe(error)
            let known = calendarList?.account == account.email ? calendarList?.calendars ?? [] : []
            return (state, account.email, GoogleCalendarReader.choices(known, account: account.email), problem)
        }
    }

    /// What's left of today, and tomorrow: the same as the Mac's calendars.
    static func window(now: Date, calendar: Calendar = .current) -> (start: Date, end: Date) {
        let end = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: now))
            ?? now.addingTimeInterval(2 * 86_400)
        return (now, end)
    }

    private func withAccessToken<T: Sendable>(_ body: @Sendable (String) async throws -> T) async throws -> T {
        let token = try await accessToken()
        do {
            return try await body(token)
        } catch GoogleError.unauthorized {
            // Expired early, or revoked: one new token, one more try. (Unless the other service got one meanwhile.)
            if access?.token == token { access = nil }
            return try await body(try await accessToken())
        }
    }

    private func accessToken() async throws -> String {
        guard let account, let client = store.settings.client else { throw GoogleError.notSignedIn }
        if let access, access.refreshToken == account.refreshToken, access.expires.timeIntervalSinceNow > 60 {
            return access.token
        }
        // Gmail and the calendars may both need one at once: one refresh for both.
        if let refreshing { return try await refreshing.value.accessToken }
        let endpoints = self.endpoints
        let http = self.http
        let task = Task {
            try await GoogleOAuth.refresh(account.refreshToken, client: client, endpoints: endpoints, http: http)
        }
        refreshing = task
        defer { refreshing = nil }
        let tokens = try await task.value
        if self.account?.refreshToken == account.refreshToken {
            access = (tokens.accessToken, tokens.expires, account.refreshToken)
        }
        return tokens.accessToken
    }

    /// When Google refused the sign-in itself, remembers that (so nothing keeps trying) and returns true.
    private func rejected(_ error: Error, account: GoogleAccount) -> Bool {
        guard case GoogleError.rejected(let reason) = error else { return false }
        do {
            try store.update { settings in
                if settings.account?.refreshToken == account.refreshToken { settings.account?.rejected = reason }
            }
            settingsChanged(readNow: false)
        } catch {
            // Not saved: at least stop trying, and say why, until the file changes.
            var refused = account
            refused.rejected = reason
            self.account = refused
            mail = Self.initialMail(refused)
            calendar = Self.initialCalendar(refused)
            hooks.publish(mail)
            hooks.publish(calendar)
        }
        publishStatus()
        return true
    }

    static func describe(_ error: Error) -> (GoogleState, String?) {
        switch error {
        case GoogleError.notAllowed(let text): (.notAllowed, text)
        case GoogleError.notSignedIn: (.notConnected, nil)
        case GoogleError.rejected(let text): (.signInAgain, text)
        default: (.unavailable, error.localizedDescription)
        }
    }

    // MARK: State

    /// Starts over when the account changed: a sign-in, a disconnect, Google refusing it, or another process.
    private func settingsChanged(readNow: Bool) {
        let settings = store.settings
        let account = settings.client == nil ? nil : settings.account
        guard account != self.account else { return }
        if account?.refreshToken != self.account?.refreshToken {
            access = nil
            known = [:]
        }
        if account?.email != self.account?.email { calendarList = nil }
        self.account = account
        mail = Self.initialMail(account)
        calendar = Self.initialCalendar(account)
        hooks.publish(mail)
        hooks.publish(calendar)
        guard running || readNow, let account, account.rejected == nil else { return }
        let wanted = interest.value
        if readNow || wanted.mail { Task { await self.refreshMail(force: true) } }
        if readNow || wanted.calendar { Task { await self.refreshCalendar(force: true) } }
    }

    static func initialMail(_ account: GoogleAccount?) -> MailSnapshot {
        guard let account else { return MailSnapshot(state: .notConnected) }
        if let rejected = account.rejected {
            return MailSnapshot(state: .signInAgain, account: account.email, problem: rejected)
        }
        guard account.allows(GoogleScope.gmail) else {
            return MailSnapshot(state: .notAllowed, account: account.email,
                                problem: "Gmail wasn’t allowed when PadDeck was connected. Connect again and leave "
                                    + "Gmail ticked.")
        }
        return MailSnapshot(state: .ok, account: account.email)
    }

    static func initialCalendar(_ account: GoogleAccount?) -> GoogleCalendarUpdate {
        guard let account else { return GoogleCalendarUpdate(state: .notConnected) }
        if let rejected = account.rejected {
            return GoogleCalendarUpdate(state: .signInAgain, account: account.email, problem: rejected)
        }
        guard account.allowsCalendar else {
            return GoogleCalendarUpdate(state: .notAllowed, account: account.email,
                                        problem: "Google Calendar wasn’t allowed when PadDeck was connected. Connect "
                                            + "again and leave both calendar boxes ticked.")
        }
        return GoogleCalendarUpdate(state: .ok, account: account.email)
    }

    private func makeStatus() -> GoogleStatus {
        let settings = store.settings
        let problems = [mail.state == .ok ? nil : mail.problem, calendar.state == .ok ? nil : calendar.problem]
        return GoogleStatus(client: settings.client?.id, account: settings.account?.email, mail: mail.state,
                            calendar: calendar.state, problem: problems.compactMap { $0 }.first,
                            signingIn: signIn != nil)
    }

    private func publishStatus() {
        let status = makeStatus()
        guard status != lastStatus else { return }
        lastStatus = status
        hooks.publish(status)
    }
}

/// The service's listeners.
final class GoogleHooks: @unchecked Sendable {
    private let lock = NSLock()
    private var mail: (@Sendable (MailSnapshot) -> Void)?
    private var calendar: (@Sendable (GoogleCalendarUpdate) -> Void)?
    private var status: (@Sendable (GoogleStatus) -> Void)?

    func set(mail: @escaping @Sendable (MailSnapshot) -> Void,
             calendar: @escaping @Sendable (GoogleCalendarUpdate) -> Void,
             status: @escaping @Sendable (GoogleStatus) -> Void) {
        lock.withLock {
            self.mail = mail
            self.calendar = calendar
            self.status = status
        }
    }

    func publish(_ snapshot: MailSnapshot) { lock.withLock { mail }?(snapshot) }
    func publish(_ update: GoogleCalendarUpdate) { lock.withLock { calendar }?(update) }
    func publish(_ status: GoogleStatus) { lock.withLock { self.status }?(status) }
}

/// Which services iPads show, and which calendars the screens show, set from the agent's queue.
final class GoogleInterest: @unchecked Sendable {
    private let lock = NSLock()
    private var mail = false
    private var calendar = false
    private var selection = CalendarSelection.everything

    var value: (mail: Bool, calendar: Bool) { lock.withLock { (mail, calendar) } }

    var calendars: CalendarSelection { lock.withLock { selection } }

    /// Returns whether it changed.
    func setCalendars(_ selection: CalendarSelection) -> Bool {
        lock.withLock {
            guard selection != self.selection else { return false }
            self.selection = selection
            return true
        }
    }

    /// Returns whether anything changed.
    func set(mail: Bool, calendar: Bool) -> Bool {
        lock.withLock {
            defer {
                self.mail = mail
                self.calendar = calendar
            }
            return mail != self.mail || calendar != self.calendar
        }
    }
}
