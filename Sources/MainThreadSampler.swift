import Foundation
#if canImport(Darwin)
import Darwin
#endif

@_silgen_name("swift_demangle")
private func swiftDemangle(_ mangled: UnsafePointer<CChar>?, _ length: UInt, _ output: UnsafeMutablePointer<CChar>?, _ outputLength: UnsafeMutablePointer<UInt>?, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

/// Diagnose: liest aus einem anderen Thread den Aufrufstapel des (blockierten) Hauptthreads.
/// Der Hauptthread wird nur für das Kopieren der Rücksprungadressen angehalten (kein malloc, keine Sperren);
/// das Auflösen der Namen passiert erst nach dem Fortsetzen.
final class MainThreadSampler: @unchecked Sendable {
    private static let capacity = 32
    #if arch(arm64) && canImport(Darwin)
    private let port: mach_port_t
    private let low: UInt
    private let top: UInt
    private let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: MainThreadSampler.capacity)

    /// Muss auf dem Hauptthread erzeugt werden.
    init?() {
        guard Thread.isMainThread else { return nil }
        port = mach_thread_self()
        let main = pthread_main_thread_np()
        top = UInt(bitPattern: pthread_get_stackaddr_np(main))
        low = top &- UInt(pthread_get_stacksize_np(main))
    }

    func sample() -> String {
        var depth = 0
        guard thread_suspend(port) == KERN_SUCCESS else { return "" }
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
        let status = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(port, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &count)
            }
        }
        if status == KERN_SUCCESS {
            buffer[depth] = UInt(state.__pc); depth += 1
            buffer[depth] = UInt(state.__lr); depth += 1
            var fp = UInt(state.__fp)
            while depth < Self.capacity, fp >= low, fp &+ 16 <= top, fp % 8 == 0 {
                let frame = UnsafePointer<UInt>(bitPattern: fp)!
                let next = frame[0], ret = frame[1]
                if ret == 0 { break }
                buffer[depth] = ret; depth += 1
                if next <= fp { break }
                fp = next
            }
        }
        thread_resume(port)
        return (0..<depth).map { describe(buffer[$0]) }.joined(separator: "\n")
    }

    private func describe(_ address: UInt) -> String {
        var info = Dl_info()
        guard let pointer = UnsafeRawPointer(bitPattern: address), dladdr(pointer, &info) != 0 else { return "  ?" }
        let image = info.dli_fname.map { String(cString: $0).split(separator: "/").last.map(String.init) ?? "" } ?? ""
        guard let raw = info.dli_sname else { return "  \(image)+0x\(String(address &- UInt(bitPattern: info.dli_fbase), radix: 16))" }
        var name = String(cString: raw)
        if let demangled = swiftDemangle(raw, UInt(strlen(raw)), nil, nil, 0) {
            name = String(cString: demangled)
            free(demangled)
        }
        return "  \(image) \(String(name.prefix(130)))"
    }
    #else
    init?() { return nil }
    func sample() -> String { "" }
    #endif
}
