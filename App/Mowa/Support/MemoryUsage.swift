import Darwin

/// The app's memory footprint, the figure iOS uses to decide when to end an app
/// (the same number Xcode's memory gauge shows). For NFR-5: memory must stay flat
/// over long sessions.
enum MemoryUsage {
    /// Physical footprint in megabytes, or nil if the kernel call fails.
    static func footprintMB() -> Double? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        // task_self_trap() returns the same port as mach_task_self_, without reading
        // that C global (which Swift 6 flags as shared mutable state).
        let task = task_self_trap()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(task, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Double(info.phys_footprint) / 1_048_576
    }
}
