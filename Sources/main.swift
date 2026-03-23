import Foundation
import AVFoundation

@main
struct VoiceTranscriberService {
    static func main() async throws {
        print("========================================")
        print("  Voice Transcriber Service v1.0.0")
        print("========================================")
        
        let config = Config.shared
        print("[Config] Port: \(config.port)")
        print("[Config] Model: \(config.modelPath)")
        print("[Config] Audio Storage: \(config.audioStoragePath)")
        
        let processManager = ProcessManager()
        
        guard await processManager.checkSingleInstance() else {
            print("[Error] Another instance is already running")
            exit(1)
        }
        
        await processManager.writePID()
        
        let recorder = AudioRecorder()
        let whisperEngine = WhisperEngine(config: config)
        let audioStorage = AudioStorage(config: config)
        
        let server = WebSocketServer(
            config: config,
            recorder: recorder,
            whisperEngine: whisperEngine,
            audioStorage: audioStorage
        )
        
        signal(SIGTERM) { _ in
            print("[Main] Received SIGTERM")
            exit(0)
        }
        
        signal(SIGINT) { _ in
            print("[Main] Received SIGINT")
            exit(0)
        }
        
        print("[Main] Starting server on port \(config.port)...")
        
        try await server.start()
    }
}
