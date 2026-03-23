import Foundation

actor ProcessManager {
    private let pidFilePath = "/tmp/voice-transcriber.pid"
    
    func checkSingleInstance() -> Bool {
        if let existingPID = readPIDFile() {
            if isProcessRunning(pid: existingPID) {
                print("[ProcessManager] Another instance is running with PID: \(existingPID)")
                return false
            } else {
                print("[ProcessManager] Stale PID file found, cleaning up")
                try? FileManager.default.removeItem(atPath: pidFilePath)
            }
        }
        return true
    }
    
    func writePID() {
        let pid = ProcessInfo.processInfo.processIdentifier
        try? "\(pid)".write(toFile: pidFilePath, atomically: true, encoding: .utf8)
        print("[ProcessManager] PID: \(pid)")
    }
    
    func cleanup() {
        try? FileManager.default.removeItem(atPath: pidFilePath)
        print("[ProcessManager] Cleaned up")
    }
    
    private func readPIDFile() -> Int32? {
        guard let content = try? String(contentsOfFile: pidFilePath, encoding: .utf8),
              let pid = Int32(content.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return pid
    }
    
    private func isProcessRunning(pid: Int32) -> Bool {
        let result = kill(pid, 0)
        return result == 0 || errno != ESRCH
    }
    
    func getResourceUsage() -> (cpu: Double, memory: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        
        let result = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { ptr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), ptr, &count)
            }
        }
        
        let memory = result == KERN_SUCCESS ? info.phys_footprint : 0
        return (0, memory)
    }
}
