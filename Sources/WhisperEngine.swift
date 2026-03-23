import Foundation

actor WhisperEngine {
    let config: Config
    private var process: Process?
    private var inputPipe: Pipe?
    private var outputPipe: Pipe?
    private var isProcessing: Bool = false
    
    init(config: Config) {
        self.config = config
    }
    
    func transcribeFile(_ path: String) async throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: config.whisperCppPath)
        task.currentDirectoryURL = URL(fileURLWithPath: config.whisperCppPath).deletingLastPathComponent()
        
        let args = [
            "-m", config.modelPath,
            "-f", path,
            "-l", "zh",
            "--split-on-word"
        ]
        
        task.arguments = args
        
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        task.standardOutput = outputPipe
        task.standardError = errorPipe
        
        try task.run()
        task.waitUntilExit()

        guard task.terminationStatus == 0 else {
            let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let errorOutput = String(data: errorData, encoding: .utf8) ?? ""
            throw NSError(
                domain: "WhisperEngine",
                code: Int(task.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: errorOutput.isEmpty ? "whisper.cpp exited with code \(task.terminationStatus)" : errorOutput]
            )
        }
        
        let stdoutData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let output = (String(data: stdoutData, encoding: .utf8) ?? "") + "\n" + (String(data: stderrData, encoding: .utf8) ?? "")
        
        let text = parseWhisperOutput(output)
        if !text.isEmpty {
            return text
        }

        throw NSError(
            domain: "WhisperEngine",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "whisper.cpp did not return any transcript text"]
        )
    }
    
    private func parseWhisperOutput(_ output: String) -> String {
        var results: [String] = []
        
        let lines = output.components(separatedBy: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }

            let pattern = "\\[\\d+:\\d+:\\d+\\.\\d+\\s*-->\\s*\\d+:\\d+:\\d+\\.\\d+\\]\\s*(.+)$"
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               let range = Range(match.range(at: 1), in: trimmed) {
                results.append(String(trimmed[range]).trimmingCharacters(in: .whitespaces))
                continue
            }

            if isLogLine(trimmed) {
                continue
            }

            results.append(trimmed)
        }
        
        return results.joined(separator: " ")
    }

    private func isLogLine(_ line: String) -> Bool {
        let logPrefixes = [
            "whisper_",
            "whisper_print_timings:",
            "ggml_",
            "system_info:",
            "main:",
            "output_",
            "error:",
            "init:",
            "load time",
            "decode time",
            "encode time",
            "sample time",
            "batchd time",
            "prompt time",
            "total time"
        ]

        return logPrefixes.contains { line.hasPrefix($0) }
    }
}
