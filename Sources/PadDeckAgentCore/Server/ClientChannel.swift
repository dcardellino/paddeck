import Foundation
import PadDeckKit

/// A connected client's link: the native app's TLS-PSK connection or the web panel's WebSocket.
protocol ClientChannel: AnyObject, Sendable {
    func send(_ message: AgentMessage, completion: (@Sendable (Bool) -> Void)?)
    func close()
    var lastReceived: Date { get }
}

extension ClientChannel {
    func send(_ message: AgentMessage) { send(message, completion: nil) }
}

extension PeerConnection: ClientChannel where Incoming == ClientMessage, Outgoing == AgentMessage {}

/// The web panel's WebSocket, speaking the same JSON messages as the native app.
final class WebClientChannel: ClientChannel, @unchecked Sendable {
    let socket: WebSocket
    private let encoder = Wire.makeEncoder()

    init(socket: WebSocket) {
        self.socket = socket
    }

    func send(_ message: AgentMessage, completion: (@Sendable (Bool) -> Void)?) {
        guard let data = try? encoder.encode(message), let text = String(data: data, encoding: .utf8) else {
            completion?(false)
            return
        }
        socket.send(text: text, completion: completion)
    }

    func close() { socket.close() }

    var lastReceived: Date { socket.lastReceived }
}

/// One connected client.
final class ClientSession: @unchecked Sendable {
    let id = UUID()
    let channel: any ClientChannel
    let kind: DeviceKind
    /// Web sessions prove who they are with a token before their hello.
    var authenticatedDeviceID: String?
    var deviceID: String?
    var deviceName: String?
    var topics: Set<Topic> = []
    var sentArtworkID: String?

    init(channel: any ClientChannel, kind: DeviceKind) {
        self.channel = channel
        self.kind = kind
    }
}
