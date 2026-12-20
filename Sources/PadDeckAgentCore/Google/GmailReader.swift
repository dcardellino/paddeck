import Foundation
import PadDeckKit

/// Reads the inbox: Gmail's count of unread conversations and the newest of them, by sender, subject and date. With
/// the `gmail.metadata` scope Gmail gives labels and headers only, never message contents.
struct GmailReader: Sendable {
    let http: GoogleHTTP
    let endpoints: GoogleEndpoints

    /// The most conversations the widget gets.
    static let shown = 12

    struct Inbox: Sendable, Equatable {
        var unread: Int
        var messages: [MailMessage]
    }

    /// `known` holds messages read before, by ID, which aren't fetched again.
    func read(token: String, account: String, known: [String: MailMessage]) async throws -> Inbox {
        let label = try await http.get(Label.self, GoogleOAuth.url(endpoints.gmail, "labels/INBOX"), token: token,
                                       api: .gmail)
        let list = try await http.get(MessageList.self, GoogleOAuth.url(endpoints.gmail, "messages", query: [
            ("labelIds", "INBOX"), ("labelIds", "UNREAD"), ("maxResults", "40"),
        ]), token: token, api: .gmail)
        let picked = Self.newestPerConversation(list.messages ?? [], limit: Self.shown)
        let http = self.http
        let endpoints = self.endpoints
        let messages = try await withThrowingTaskGroup(of: (Int, MailMessage?).self) { group in
            for (index, item) in picked.enumerated() {
                if let cached = known[item.id] {
                    group.addTask { (index, cached) }
                    continue
                }
                group.addTask {
                    let url = GoogleOAuth.url(endpoints.gmail, "messages/\(GoogleOAuth.escape(item.id))", query: [
                        ("format", "metadata"), ("metadataHeaders", "From"), ("metadataHeaders", "Subject"),
                    ])
                    do {
                        let message = try await http.get(Message.self, url, token: token, api: .gmail)
                        return (index, Self.mailMessage(message, account: account))
                    } catch GoogleError.unavailable {
                        // Gone since it was listed, for example: the next read tries again.
                        return (index, nil)
                    }
                }
            }
            var found = [MailMessage?](repeating: nil, count: picked.count)
            for try await (index, message) in group { found[index] = message }
            return found.compactMap { $0 }
        }
        return Inbox(unread: label.threadsUnread ?? messages.count, messages: messages)
    }

    // MARK: Gmail's answers

    struct Label: Decodable {
        var threadsUnread: Int?
        var messagesUnread: Int?
    }

    struct MessageList: Decodable {
        struct Item: Decodable, Sendable, Equatable {
            var id: String
            var threadId: String
        }

        var messages: [Item]?
    }

    struct Message: Decodable {
        struct Payload: Decodable {
            var headers: [Header]?
        }

        struct Header: Decodable {
            var name: String
            var value: String
        }

        var id: String
        var threadId: String
        /// Milliseconds since 1970, as a string.
        var internalDate: String?
        var payload: Payload?
    }

    // MARK: Parsing

    /// The list is newest first; each conversation keeps its newest unread message.
    static func newestPerConversation(_ items: [MessageList.Item], limit: Int) -> [MessageList.Item] {
        var threads = Set<String>()
        var picked: [MessageList.Item] = []
        for item in items where threads.insert(item.threadId).inserted {
            picked.append(item)
            if picked.count == limit { break }
        }
        return picked
    }

    static func mailMessage(_ message: Message, account: String) -> MailMessage {
        let headers = message.payload?.headers ?? []
        func header(_ name: String) -> String? {
            headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        let subject = decodeEncodedWords(header("Subject") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let date = message.internalDate.flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return MailMessage(id: message.id, thread: message.threadId, from: senderName(header("From") ?? ""),
                           subject: subject.isEmpty ? "(no subject)" : subject, date: date,
                           url: link(account: account, thread: message.threadId))
    }

    /// Opens the conversation in Gmail, in this account when the browser is signed in to several.
    static func link(account: String, thread: String) -> String {
        "https://mail.google.com/mail/?authuser=\(GoogleOAuth.escape(account))#inbox/\(GoogleOAuth.escape(thread))"
    }

    /// The name in a From header, or the address when it gives no name: `"Doe, Jane" <jane@example.com>` is
    /// `Doe, Jane`, `<jane@example.com>` is `jane@example.com`.
    static func senderName(_ header: String) -> String {
        let decoded = decodeEncodedWords(header).trimmingCharacters(in: .whitespacesAndNewlines)
        if decoded.hasSuffix(">"), let open = decoded.lastIndex(of: "<") {
            let name = unquote(String(decoded[..<open]))
            let address = decoded[decoded.index(after: open)..<decoded.index(before: decoded.endIndex)]
                .trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? address : name
        }
        // The old form: jane@example.com (Jane Doe)
        if decoded.hasSuffix(")"), let open = decoded.firstIndex(of: "(") {
            let comment = decoded[decoded.index(after: open)..<decoded.index(before: decoded.endIndex)]
                .trimmingCharacters(in: .whitespaces)
            if !comment.isEmpty { return comment }
        }
        return decoded.isEmpty ? "Unknown sender" : unquote(decoded)
    }

    private static func unquote(_ text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespaces)
        if name.count >= 2, name.hasPrefix("\""), name.hasSuffix("\"") {
            name = String(name.dropFirst().dropLast())
            name = name.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// Decodes RFC 2047 encoded words (`=?UTF-8?B?…?=`, `=?ISO-8859-1?Q?…?=`), in case Gmail leaves them in a header.
    /// Space between two encoded words is dropped, as the RFC says.
    static func decodeEncodedWords(_ text: String) -> String {
        guard text.contains("=?") else { return text }
        let source = text as NSString
        var result = ""
        var last = 0
        var previousEncoded = false
        for match in encodedWord.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let between = source.substring(with: NSRange(location: last, length: match.range.location - last))
            if !(previousEncoded && between.allSatisfy(\.isWhitespace)) { result += between }
            if let decoded = decodeWord(charset: source.substring(with: match.range(at: 1)),
                                        encoding: source.substring(with: match.range(at: 2)).uppercased(),
                                        payload: source.substring(with: match.range(at: 3))) {
                result += decoded
                previousEncoded = true
            } else {
                result += source.substring(with: match.range)
                previousEncoded = false
            }
            last = match.range.location + match.range.length
        }
        return result + source.substring(from: last)
    }

    private static let encodedWord = try! NSRegularExpression(pattern: #"=\?([^?\s]+)\?([BbQq])\?([^?\s]*)\?="#)

    private static func decodeWord(charset: String, encoding: String, payload: String) -> String? {
        var bytes: [UInt8] = []
        if encoding == "B" {
            var base64 = payload
            if base64.count % 4 != 0 { base64 += String(repeating: "=", count: 4 - base64.count % 4) }
            guard let data = Data(base64Encoded: base64) else { return nil }
            bytes = Array(data)
        } else {
            let source = Array(payload.utf8)
            var index = 0
            while index < source.count {
                let byte = source[index]
                if byte == UInt8(ascii: "_") {
                    bytes.append(0x20)
                } else if byte == UInt8(ascii: "="), index + 2 < source.count,
                          let value = UInt8(String(decoding: source[index + 1...index + 2], as: UTF8.self), radix: 16) {
                    bytes.append(value)
                    index += 2
                } else {
                    bytes.append(byte)
                }
                index += 1
            }
        }
        // RFC 2231 allows a language after an asterisk: UTF-8*en.
        let name = charset.split(separator: "*").first.map(String.init) ?? charset
        let foundation = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        let encoding = foundation == kCFStringEncodingInvalidId ? String.Encoding.utf8
            : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(foundation))
        return String(data: Data(bytes), encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
    }
}
