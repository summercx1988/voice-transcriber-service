import Foundation

actor AudioStorage {
    let config: Config
    
    init(config: Config) {
        self.config = config
    }
    
    func save(_ data: Data) async throws -> String {
        let directory = config.ensureAudioDirectory()
        
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
        let timestamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        
        let filename = "recording_\(timestamp).wav"
        let url = directory.appendingPathComponent(filename)
        
        let wavData = createWAVHeader(data: data)
        try wavData.write(to: url)
        
        print("[AudioStorage] Saved: \(url.path)")
        
        await cleanupOldFiles()
        
        return url.path
    }
    
    private func createWAVHeader(data: Data) -> Data {
        let sampleRate: UInt32 = 16000
        let channels: UInt32 = 1
        let bitsPerSample: UInt32 = 16
        let byteRate = sampleRate * channels * bitsPerSample / 8
        let blockAlign: UInt32 = channels * bitsPerSample / 8
        let dataSize = UInt32(data.count)
        let fileSize = 36 + dataSize
        
        var header = Data()
        
        header.append(contentsOf: "RIFF".utf8)
        header.append(contentsOf: withUnsafeBytes(of: fileSize.littleEndian) { Array($0) })
        header.append(contentsOf: "WAVE".utf8)
        
        header.append(contentsOf: "fmt ".utf8)
        header.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt16(channels).littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: sampleRate.littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: byteRate.littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt16(blockAlign).littleEndian) { Array($0) })
        header.append(contentsOf: withUnsafeBytes(of: UInt16(bitsPerSample).littleEndian) { Array($0) })
        
        header.append(contentsOf: "data".utf8)
        header.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Array($0) })
        
        var wavData = header
        wavData.append(data)
        
        return wavData
    }
    
    private func cleanupOldFiles() async {
        let directory = config.ensureAudioDirectory()
        
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        
        let wavFiles = files
            .filter { $0.pathExtension == "wav" }
            .sorted { 
                let date1 = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let date2 = try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                return (date1 ?? Date.distantPast) > (date2 ?? Date.distantPast)
            }
        
        if wavFiles.count > config.maxAudioFiles {
            let toDelete = wavFiles.suffix(from: config.maxAudioFiles)
            for file in toDelete {
                try? FileManager.default.removeItem(at: file)
                print("[AudioStorage] Deleted old file: \(file.lastPathComponent)")
            }
        }
    }
}
