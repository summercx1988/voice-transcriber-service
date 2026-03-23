import Foundation
import AVFoundation

actor AudioRecorder {
    private var audioEngine: AVAudioEngine?
    private var isRecording: Bool = false
    private var startTime: Date?
    private var audioBuffers: [AVAudioPCMBuffer] = []
    private var recordingFormat: AVAudioFormat?
    private var onTranscript: ((String, Bool) -> Void)?
    private var transcriptionTimer: Task<Void, Never>?
    private var lastTranscribedFrames: AVAudioFrameCount = 0
    
    var duration: Double {
        guard let start = startTime else { return 0 }
        return Date().timeIntervalSince(start)
    }
    
    func startRecording(onTranscript: @escaping (String, Bool) -> Void) async throws {
        guard !isRecording else {
            throw RecorderError.alreadyRecording
        }
        
        self.onTranscript = onTranscript
        
        audioEngine = AVAudioEngine()
        guard let audioEngine = audioEngine else {
            throw RecorderError.engineCreationFailed
        }
        
        let inputNode = audioEngine.inputNode
        recordingFormat = inputNode.outputFormat(forBus: 0)
        
        print("[AudioRecorder] Input format: \(String(describing: recordingFormat))")
        
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: recordingFormat) { [weak self] buffer, _ in
            Task { [weak self] in
                await self?.processAudioBuffer(buffer)
            }
        }
        
        audioEngine.prepare()
        try audioEngine.start()
        
        isRecording = true
        startTime = Date()
        audioBuffers = []
        lastTranscribedFrames = 0
        
        print("[AudioRecorder] Started recording, warming up...")
        
        try await Task.sleep(nanoseconds: 500_000_000)
        
        print("[AudioRecorder] Recording ready, starting transcription")
        
        startTranscriptionLoop()
    }
    
    private func startTranscriptionLoop() {
        transcriptionTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                
                guard let self = self, await self.isRecording else { break }
                
                await self.performTranscription()
            }
        }
    }
    
    private func performTranscription() async {
        guard !audioBuffers.isEmpty, let format = recordingFormat else { return }
        
        var totalFrames: AVAudioFrameCount = 0
        for buffer in audioBuffers {
            totalFrames += buffer.frameLength
        }
        
        let newFrames = totalFrames - lastTranscribedFrames
        guard newFrames > 16000 else { return }
        
        print("[AudioRecorder] Transcribing \(newFrames) new frames...")
        
        guard let tempFile = createTempWAVFile(from: lastTranscribedFrames, to: totalFrames) else {
            print("[AudioRecorder] Failed to create temp file")
            return
        }
        
        defer {
            try? FileManager.default.removeItem(at: tempFile)
        }
        
        if let text = await transcribeFile(tempFile.path) {
            print("[AudioRecorder] Transcription result: \(text)")
            onTranscript?(text, false)
        }
        
        lastTranscribedFrames = totalFrames
    }
    
    private func createTempWAVFile(from startFrame: AVAudioFrameCount, to endFrame: AVAudioFrameCount) -> URL? {
        guard let format = recordingFormat else { return nil }
        
        var outputBuffers: [AVAudioPCMBuffer] = []
        var currentFrame: AVAudioFrameCount = 0
        
        for buffer in audioBuffers {
            if currentFrame >= endFrame { break }
            if currentFrame + buffer.frameLength <= startFrame {
                currentFrame += buffer.frameLength
                continue
            }
            
            let offset = currentFrame < startFrame ? startFrame - currentFrame : 0
            let availableFrames = buffer.frameLength - offset
            
            if availableFrames > 0 && currentFrame + availableFrames <= endFrame {
                if let copy = createCopy(of: buffer, offset: Int(offset), count: Int(availableFrames), format: format) {
                    outputBuffers.append(copy)
                }
            }
            
            currentFrame += buffer.frameLength
        }
        
        guard !outputBuffers.isEmpty else { return nil }
        
        var totalFrames: AVAudioFrameCount = 0
        for buffer in outputBuffers {
            totalFrames += buffer.frameLength
        }
        
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames) else {
            return nil
        }
        
        outputBuffer.frameLength = totalFrames
        
        var offset: AVAudioFrameCount = 0
        for buffer in outputBuffers {
            if let src = buffer.floatChannelData, let dst = outputBuffer.floatChannelData {
                for channel in 0..<Int(format.channelCount) {
                    memcpy(dst[channel].advanced(by: Int(offset)), src[channel], Int(buffer.frameLength) * MemoryLayout<Float>.size)
                }
            }
            offset += buffer.frameLength
        }
        
        let tempDir = FileManager.default.temporaryDirectory
        let tempFile = tempDir.appendingPathComponent("temp_\(UUID().uuidString).wav")
        
        guard let wavData = createWAVData(from: outputBuffer) else {
            return nil
        }
        
        do {
            try wavData.write(to: tempFile)
            return tempFile
        } catch {
            print("[AudioRecorder] Failed to write temp file: \(error)")
            return nil
        }
    }
    
    private func createCopy(of buffer: AVAudioPCMBuffer, offset: Int, count: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
            return nil
        }
        
        copy.frameLength = AVAudioFrameCount(count)
        
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for channel in 0..<Int(format.channelCount) {
                memcpy(dst[channel], src[channel].advanced(by: offset), count * MemoryLayout<Float>.size)
            }
        }
        
        return copy
    }
    
    private func transcribeFile(_ path: String) async -> String? {
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var environment = ProcessInfo.processInfo.environment
                environment["GGML_NO_METAL"] = "1"
                
                let process = Process()
                let whisperExecutableURL = URL(fileURLWithPath: Config.shared.whisperCppPath)
                process.executableURL = whisperExecutableURL
                process.currentDirectoryURL = whisperExecutableURL.deletingLastPathComponent()
                process.environment = environment
                
                let args = [
                    "-m", Config.shared.modelPath,
                    "-f", path,
                    "-l", "zh",
                    "-t", "4",
                    "--no-timestamps",
                    "--split-on-word",
                    "--prompt", "普通话，中文，股票投资"
                ]
                
                process.arguments = args
                
                let outputPipe = Pipe()
                let errorPipe = Pipe()
                process.standardOutput = outputPipe
                process.standardError = errorPipe
                
                do {
                    try process.run()
                    process.waitUntilExit()
                    
                    let stdoutData = outputPipe.fileHandleForReading.readDataToEndOfFile()
                    let stdoutStr = String(data: stdoutData, encoding: .utf8) ?? ""
                    
                    let stderrData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                    let stderrStr = String(data: stderrData, encoding: .utf8) ?? ""
                    
                    print("[AudioRecorder] Whisper stdout: '\(stdoutStr.prefix(500))'")
                    print("[AudioRecorder] Whisper stderr: '\(stderrStr.prefix(1000))'")
                    
                    let combinedOutput = stdoutStr + "\n" + stderrStr
                    let text = Self.parseWhisperOutputStatic(combinedOutput)
                    print("[AudioRecorder] Parsed text: '\(text ?? "(nil)")'")
                    continuation.resume(returning: text)
                } catch {
                    print("[AudioRecorder] Transcription error: \(error)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }
    
    private static func parseWhisperOutputStatic(_ output: String) -> String? {
        let lines = output.components(separatedBy: "\n")
        var textParts: [String] = []
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            
            if trimmed.hasPrefix("[") && trimmed.contains("-->") && trimmed.contains("]") {
                let pattern = "\\[\\d+:\\d+:\\d+\\.\\d+\\s*-->\\s*\\d+:\\d+:\\d+\\.\\d+\\]\\s*(.+)$"
                if let regex = try? NSRegularExpression(pattern: pattern),
                   let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                   let range = Range(match.range(at: 1), in: trimmed) {
                    let text = String(trimmed[range]).trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty {
                        textParts.append(text)
                    }
                }
            } else if !trimmed.hasPrefix("[") && !trimmed.hasPrefix("whisper") && !trimmed.hasPrefix("ggml") && !trimmed.hasPrefix("system") && !trimmed.contains("=") && trimmed.count > 1 {
                textParts.append(trimmed)
            }
        }
        
        let result = textParts.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? nil : result
    }
    
    func stopRecording() -> Data? {
        guard isRecording else { return nil }
        
        transcriptionTimer?.cancel()
        transcriptionTimer = nil
        
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        
        isRecording = false
        onTranscript = nil
        
        print("[AudioRecorder] Stopped recording. Duration: \(duration)s, Buffers: \(audioBuffers.count)")
        
        return convertToWAV()
    }
    
    private func processAudioBuffer(_ buffer: AVAudioPCMBuffer) async {
        guard let format = recordingFormat else { return }
        
        if let copy = createCopy(of: buffer, format: format) {
            audioBuffers.append(copy)
        }
    }
    
    private func createCopy(of buffer: AVAudioPCMBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameCapacity) else {
            return nil
        }
        
        copy.frameLength = buffer.frameLength
        
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for channel in 0..<Int(format.channelCount) {
                memcpy(dst[channel], src[channel], Int(buffer.frameLength) * MemoryLayout<Float>.size)
            }
        }
        
        return copy
    }
    
    private func convertToWAV() -> Data? {
        guard !audioBuffers.isEmpty, let format = recordingFormat else {
            print("[AudioRecorder] No audio buffers to convert")
            return nil
        }
        
        let channels = format.channelCount
        let bitsPerSample: UInt16 = 16
        
        var totalFrames: AVAudioFrameCount = 0
        for buffer in audioBuffers {
            totalFrames += buffer.frameLength
        }
        
        print("[AudioRecorder] Converting \(audioBuffers.count) buffers, total frames: \(totalFrames)")
        
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames) else {
            print("[AudioRecorder] Failed to create output buffer")
            return nil
        }
        
        outputBuffer.frameLength = totalFrames
        
        var offset: AVAudioFrameCount = 0
        for buffer in audioBuffers {
            if let src = buffer.floatChannelData, let dst = outputBuffer.floatChannelData {
                for channel in 0..<Int(channels) {
                    let frameCount = Int(buffer.frameLength)
                    memcpy(dst[channel].advanced(by: Int(offset)), src[channel], frameCount * MemoryLayout<Float>.size)
                }
            }
            offset += buffer.frameLength
        }
        
        guard let wavData = createWAVData(from: outputBuffer) else {
            print("[AudioRecorder] Failed to create WAV data")
            return nil
        }
        
        print("[AudioRecorder] WAV data created: \(wavData.count) bytes")
        return wavData
    }
    
    private func createWAVData(from buffer: AVAudioPCMBuffer) -> Data? {
        guard let floatData = buffer.floatChannelData else { return nil }
        
        let sampleRate = buffer.format.sampleRate
        let channels = buffer.format.channelCount
        let frameLength = buffer.frameLength
        let bitsPerSample: UInt16 = 16
        
        let bytesPerSample = bitsPerSample / 8
        let blockAlign = UInt32(channels) * UInt32(bytesPerSample)
        let byteRate = UInt32(sampleRate) * blockAlign
        let dataSize = UInt32(frameLength) * blockAlign
        let fileSize = 36 + dataSize
        
        var wavData = Data()
        
        wavData.append(contentsOf: "RIFF".utf8)
        wavData.append(contentsOf: withUnsafeBytes(of: fileSize.littleEndian) { Array($0) })
        wavData.append(contentsOf: "WAVE".utf8)
        
        wavData.append(contentsOf: "fmt ".utf8)
        wavData.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) })
        wavData.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) })
        wavData.append(contentsOf: withUnsafeBytes(of: UInt16(channels).littleEndian) { Array($0) })
        wavData.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Array($0) })
        wavData.append(contentsOf: withUnsafeBytes(of: UInt32(byteRate).littleEndian) { Array($0) })
        wavData.append(contentsOf: withUnsafeBytes(of: UInt16(blockAlign).littleEndian) { Array($0) })
        wavData.append(contentsOf: withUnsafeBytes(of: bitsPerSample.littleEndian) { Array($0) })
        
        wavData.append(contentsOf: "data".utf8)
        wavData.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Array($0) })
        
        for i in 0..<Int(frameLength) {
            for channel in 0..<Int(channels) {
                let sample = floatData[channel][i]
                let intSample = Int16(max(-1.0, min(1.0, sample)) * Float(Int16.max))
                wavData.append(contentsOf: withUnsafeBytes(of: intSample.littleEndian) { Array($0) })
            }
        }
        
        return wavData
    }
}

enum RecorderError: Error, LocalizedError {
    case alreadyRecording
    case engineCreationFailed
    case permissionDenied
    
    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "Already recording"
        case .engineCreationFailed:
            return "Failed to create audio engine"
        case .permissionDenied:
            return "Microphone permission denied"
        }
    }
}
