import Foundation

struct Config: Codable {
    var port: Int = 8765
    var modelPath: String = ""
    var audioStoragePath: String = ""
    var whisperCppPath: String = ""
    var maxAudioFiles: Int = 100
    var idleTimeout: Int = 1800
    
    static let shared = Config.load()
    
    static func load() -> Config {
        var config = Config()
        let fileManager = FileManager.default
        
        let executablePath = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
        
        let parentPath = executablePath.deletingLastPathComponent()

        let appRootCandidates = [
            parentPath,
            parentPath.appendingPathComponent("stock-notes-app")
        ]

        let appRootPath = appRootCandidates.first {
            fileManager.fileExists(atPath: $0.appendingPathComponent("data").path)
        } ?? appRootCandidates[1]
        
        config.audioStoragePath = appRootPath
            .appendingPathComponent("data")
            .appendingPathComponent("audio")
            .appendingPathComponent("temp")
            .path
        
        config.whisperCppPath = executablePath
            .appendingPathComponent("whisper.cpp")
            .appendingPathComponent("main")
            .path
        
        config.modelPath = executablePath
            .appendingPathComponent("whisper.cpp")
            .appendingPathComponent("models")
            .appendingPathComponent("ggml-medium.bin")
            .path
        
        let configFile = FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".voice-transcriber")
            .appendingPathComponent("config.json")
        
        if let data = try? Data(contentsOf: configFile),
           let loaded = try? JSONDecoder().decode(Config.self, from: data) {
            config.port = loaded.port
            
            if !loaded.modelPath.isEmpty {
                config.modelPath = resolvePath(loaded.modelPath, basePath: parentPath)
            }
            
            if !loaded.audioStoragePath.isEmpty {
                config.audioStoragePath = resolvePath(loaded.audioStoragePath, basePath: parentPath)
            }
            
            if !loaded.whisperCppPath.isEmpty {
                config.whisperCppPath = resolvePath(loaded.whisperCppPath, basePath: parentPath)
            }
            
            config.maxAudioFiles = loaded.maxAudioFiles
            config.idleTimeout = loaded.idleTimeout
        }
        
        return config
    }
    
    private static func resolvePath(_ path: String, basePath: URL) -> String {
        if path.hasPrefix("/") {
            return path
        }
        
        if path.hasPrefix("~/") {
            let homePath = FileManager.default.homeDirectoryForCurrentUser.path
            return (URL(fileURLWithPath: homePath).appendingPathComponent(String(path.dropFirst(2)))).standardizedFileURL.path
        }
        
        return (basePath.appendingPathComponent(path)).standardizedFileURL.path
    }
    
    func ensureAudioDirectory() -> URL {
        let url = URL(fileURLWithPath: audioStoragePath)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
