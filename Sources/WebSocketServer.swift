import Foundation
import Network
import CommonCrypto

enum MessageType: String, Codable {
    case start
    case stop
    case ping
    case transcribe_file
    case transcript
    case audio_saved
    case error
    case pong
    case status
}

struct ClientMessage: Codable {
    let type: MessageType
    let audioPath: String?
}

struct ServerMessage: Codable {
    let type: MessageType
    let text: String?
    let isFinal: Bool?
    let audioPath: String?
    let errorMessage: String?
    let status: StatusInfo?
    
    struct StatusInfo: Codable {
        let isRecording: Bool
        let duration: Double
        let memoryUsage: UInt64
    }
    
    static func transcript(_ text: String, isFinal: Bool) -> ServerMessage {
        ServerMessage(type: .transcript, text: text, isFinal: isFinal, audioPath: nil, errorMessage: nil, status: nil)
    }
    
    static func audioSaved(_ path: String) -> ServerMessage {
        ServerMessage(type: .audio_saved, text: nil, isFinal: nil, audioPath: path, errorMessage: nil, status: nil)
    }
    
    static func error(_ message: String) -> ServerMessage {
        ServerMessage(type: .error, text: nil, isFinal: nil, audioPath: nil, errorMessage: message, status: nil)
    }
    
    static func pong() -> ServerMessage {
        ServerMessage(type: .pong, text: nil, isFinal: nil, audioPath: nil, errorMessage: nil, status: nil)
    }
    
    static func status(isRecording: Bool, duration: Double, memoryUsage: UInt64) -> ServerMessage {
        ServerMessage(type: .status, text: nil, isFinal: nil, audioPath: nil, errorMessage: nil, 
                      status: StatusInfo(isRecording: isRecording, duration: duration, memoryUsage: memoryUsage))
    }
    
    func encode() -> Data? {
        guard let data = try? JSONEncoder().encode(self) else {
            return nil
        }
        print("[ServerMessage] Encoded to \(data.count) bytes")
        print("[ServerMessage] Hex: \(data.prefix(20).map { String(format: "%02X", $0) }.joined(separator: " "))")
        return data
    }
}

class WebSocketConnection {
    private var connection: NWConnection
    private var onMessage: ((Data) -> Void)?
    private var onDisconnect: (() -> Void)?
    private var buffer = Data()
    private var isWebSocket = false
    
    init(connection: NWConnection) {
        self.connection = connection
    }
    
    func setCallbacks(onMessage: @escaping (Data) -> Void, onDisconnect: @escaping () -> Void) {
        self.onMessage = onMessage
        self.onDisconnect = onDisconnect
    }
    
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                print("[WSConnection] Ready, waiting for handshake...")
                self?.receiveHTTPFirst()
            case .failed, .cancelled:
                print("[WSConnection] Disconnected")
                self?.onDisconnect?()
            default:
                break
            }
        }
        connection.start(queue: .main)
    }
    
    func stop() {
        connection.cancel()
    }
    
    private func receiveHTTPFirst() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            
            if let data = data, !data.isEmpty {
                if let request = String(data: data, encoding: .utf8) {
                    if request.hasPrefix("GET ") {
                        self.handleHandshake(request)
                        return
                    }
                }
            }
            
            if isComplete || error != nil {
                self.onDisconnect?()
            } else {
                self.receiveHTTPFirst()
            }
        }
    }
    
    private func handleHandshake(_ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        
        for line in lines.dropFirst() {
            if let colonIndex = line.firstIndex(of: ":") {
                let key = String(line[..<colonIndex]).trimmingCharacters(in: .whitespaces)
                let value = String(line[line.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
                headers[key.lowercased()] = value
            }
        }
        
        guard let key = headers["sec-websocket-key"] else {
            print("[WSConnection] No WebSocket key found")
            connection.cancel()
            return
        }
        
        let accept = generateAccept(key)
        
        let response = """
        HTTP/1.1 101 Switching Protocols\r
        Upgrade: websocket\r
        Connection: Upgrade\r
        Sec-WebSocket-Accept: \(accept)\r
        \r
        
        """
        
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { [weak self] error in
            if let error = error {
                print("[WSConnection] Handshake error: \(error)")
                self?.connection.cancel()
                return
            }
            
            print("[WSConnection] WebSocket handshake complete")
            self?.isWebSocket = true
            self?.receive()
        })
    }
    
    private func generateAccept(_ key: String) -> String {
        let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let combined = key + magic
        let data = Data(combined.utf8)
        
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes { buffer in
            _ = CC_SHA1(buffer.baseAddress, CC_LONG(buffer.count), &digest)
        }
        
        return Data(digest).base64EncodedString()
    }
    
    func send(_ data: Data) {
        guard isWebSocket else { return }

        print("[WSConnection] Direct send: \(data.count) bytes")

        connection.send(content: data, completion: .contentProcessed { error in
            if let error = error {
                print("[WSConnection] Send error: \(error)")
            }
        })
    }
    
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            
            if let data = data, !data.isEmpty {
                self.handleData(data)
            }
            
            if isComplete || error != nil {
                self.onDisconnect?()
                return
            }
            
            self.receive()
        }
    }
    
    private func handleData(_ data: Data) {
        guard data.count >= 2 else { return }
        
        let firstByte = data[0]
        let opcode = firstByte & 0x0F
        
        if opcode == 0x08 {
            print("[WSConnection] Close frame received")
            onDisconnect?()
            return
        }
        
        let secondByte = data[1]
        let masked = (secondByte & 0x80) != 0
        var payloadLen = Int(secondByte & 0x7F)
        var offset = 2
        
        if payloadLen == 126 {
            guard data.count >= 4 else { return }
            payloadLen = Int(data[2]) << 8 | Int(data[3])
            offset = 4
        } else if payloadLen == 127 {
            guard data.count >= 10 else { return }
            payloadLen = 0
            for i in 0..<8 {
                payloadLen = payloadLen << 8 | Int(data[2 + i])
            }
            offset = 10
        }
        
        let maskKey: [UInt8]
        if masked {
            guard data.count >= offset + 4 else { return }
            maskKey = Array(data[offset..<(offset + 4)])
            offset += 4
        } else {
            maskKey = []
        }
        
        guard data.count >= offset + payloadLen else { return }
        
        var payload = Array(data[offset..<(offset + payloadLen)])
        
        if masked {
            for i in 0..<payload.count {
                payload[i] ^= maskKey[i % 4]
            }
        }
        
        onMessage?(Data(payload))
    }
}

actor WebSocketServer {
    let config: Config
    let recorder: AudioRecorder
    let whisperEngine: WhisperEngine
    let audioStorage: AudioStorage
    
    private var listener: NWListener?
    private var connections: [WebSocketConnection] = []
    private var messageHandler: ((Data, WebSocketConnection) async -> Void)?
    private var disconnectHandler: ((WebSocketConnection) async -> Void)?
    
    init(config: Config, recorder: AudioRecorder, whisperEngine: WhisperEngine, audioStorage: AudioStorage) {
        self.config = config
        self.recorder = recorder
        self.whisperEngine = whisperEngine
        self.audioStorage = audioStorage
    }
    
    func setHandlers(
        messageHandler: @escaping ((Data, WebSocketConnection) async -> Void),
        disconnectHandler: @escaping ((WebSocketConnection) async -> Void)
    ) {
        self.messageHandler = messageHandler
        self.disconnectHandler = disconnectHandler
    }
    
    func start() async throws {
        self.messageHandler = { [weak self] data, connection in
            guard let self = self else { return }
            await self.handleMessage(data, connection: connection)
        }
        
        self.disconnectHandler = { [weak self] connection in
            guard let self = self else { return }
            await self.removeConnection(connection)
        }
        
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        
        let port = NWEndpoint.Port(rawValue: UInt16(config.port))!
        listener = try NWListener(using: parameters, on: port)
        
        listener?.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                print("[WebSocket] Server started on port \(self.config.port)")
            case .failed(let error):
                print("[WebSocket] Server failed: \(error)")
            default:
                break
            }
        }
        
        listener?.newConnectionHandler = { [weak self] connection in
            guard let self = self else { return }
            print("[WebSocket] New connection")
            
            let wsConnection = WebSocketConnection(connection: connection)
            
            wsConnection.setCallbacks(
                onMessage: { [weak self] data in
                    Task { [weak self] in
                        guard let self = self else { return }
                        await self.messageHandler?(data, wsConnection)
                    }
                },
                onDisconnect: { [weak self] in
                    Task { [weak self] in
                        guard let self = self else { return }
                        await self.disconnectHandler?(wsConnection)
                    }
                }
            )
            
            Task { [weak self] in
                if let self = self {
                    await self.addConnection(wsConnection)
                }
            }
            
            wsConnection.start()
        }
        
        listener?.start(queue: .main)
        
        print("[WebSocket] Waiting for connections...")
        
        try await Task.sleep(nanoseconds: UInt64.max)
    }
    
    private func addConnection(_ connection: WebSocketConnection) {
        connections.append(connection)
        print("[WebSocket] Client connected. Total: \(connections.count)")
    }
    
    private func removeConnection(_ connection: WebSocketConnection) {
        connections.removeAll { $0 === connection }
        print("[WebSocket] Client disconnected. Total: \(connections.count)")
    }
    
    private func handleMessage(_ data: Data, connection: WebSocketConnection) async {
        guard let message = try? JSONDecoder().decode(ClientMessage.self, from: data) else {
            send(.error("Invalid message format"), to: connection)
            return
        }
        
        switch message.type {
        case .start:
            await handleStartRecording(connection: connection)
        case .stop:
            await handleStopRecording(connection: connection)
        case .ping:
            send(.pong(), to: connection)
        case .transcribe_file:
            if let path = message.audioPath {
                await handleTranscribeFile(path: path, connection: connection)
            }
        default:
            break
        }
    }
    
    private func handleStartRecording(connection: WebSocketConnection) async {
        do {
            try await recorder.startRecording { text, isFinal in
                Task { [weak self] in
                    guard let self = self else { return }
                    await self.sendAsync(.transcript(text, isFinal: isFinal), to: connection)
                }
            }
            
            send(.status(isRecording: true, duration: 0, memoryUsage: getMemoryUsage()), to: connection)
            
        } catch {
            send(.error("Failed to start recording: \(error.localizedDescription)"), to: connection)
        }
    }
    
    private func handleStopRecording(connection: WebSocketConnection) async {
        let audioData = await recorder.stopRecording()
        
        if let data = audioData {
            do {
                let path = try await audioStorage.save(data)
                send(.audioSaved(path), to: connection)
            } catch {
                send(.error("Failed to save audio: \(error.localizedDescription)"), to: connection)
            }
        }
        
        send(.status(isRecording: false, duration: await recorder.duration, memoryUsage: getMemoryUsage()), to: connection)
    }
    
    private func handleTranscribeFile(path: String, connection: WebSocketConnection) async {
        do {
            let text = try await whisperEngine.transcribeFile(path)
            send(.transcript(text, isFinal: true), to: connection)
        } catch {
            send(.error("Transcription failed: \(error.localizedDescription)"), to: connection)
        }
    }
    
    private func sendAsync(_ message: ServerMessage, to connection: WebSocketConnection) async {
        send(message, to: connection)
    }
    
    private func send(_ message: ServerMessage, to connection: WebSocketConnection) {
        print("[WebSocket] Preparing to send message type: \(message.type)")

        guard var payload = message.encode() else {
            print("[WebSocket] Failed to encode message")
            return
        }

        print("[WebSocket] Encoded payload length: \(payload.count)")
        print("[WebSocket] Payload hex: \(payload.prefix(20).map { String(format: "%02X", $0) }.joined(separator: " "))")

        guard let payloadString = String(data: payload, encoding: .utf8) else {
            print("[WebSocket] Encoded payload is not valid UTF-8")
            print("[WebSocket] Payload bytes: \(payload.prefix(100))")
            return
        }

        print("[WebSocket] Sending message: \(payloadString)")
        print("[WebSocket] Payload size: \(payload.count) bytes")

        var frame = Data()
        frame.append(0x81)
        let len = payload.count

        if len < 126 {
            frame.append(UInt8(len))
        } else if len < 65536 {
            frame.append(126)
            frame.append(UInt8((len >> 8) & 0xFF))
            frame.append(UInt8(len & 0xFF))
        } else {
            frame.append(127)
            for i in (0..<8).reversed() {
                frame.append(UInt8((len >> (i * 8)) & 0xFF))
            }
        }

        print("[WebSocket] Before appending payload, frame length: \(frame.count)")
        print("[WebSocket] Frame hex: \(frame.map { String(format: "%02X", $0) }.joined(separator: " "))")

        frame.append(payload)

        print("[WebSocket] After appending payload, frame length: \(frame.count)")
        print("[WebSocket] Full frame hex: \(frame.map { String(format: "%02X", $0) }.joined(separator: " "))")

        connection.send(frame)
    }
    
    private func getMemoryUsage() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        
        let result = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { ptr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), ptr, &count)
            }
        }
        
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
