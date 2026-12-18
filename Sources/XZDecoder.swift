import Foundation
import Compression

/// Entpackt `.xz`-Dateien (EPG/Playlist) per Apple-Compression (LZMA), streamend auf Platte.
enum XZDecoder {
    static let magic: [UInt8] = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]

    static func isXZ(_ head: Data) -> Bool {
        head.count >= magic.count && Array(head.prefix(magic.count)) == magic
    }

    static func decompressFile(_ inputURL: URL, maxOutputSize: Int) throws -> URL {
        guard let input = try? FileHandle(forReadingFrom: inputURL) else { throw AppError.decoding("XZ-Datei konnte nicht gelesen werden") }
        defer { try? input.close() }
        let outputURL = inputURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".xmltv")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputURL)

        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummy.deallocate() }
        var stream = compression_stream(dst_ptr: dummy, dst_size: 0, src_ptr: UnsafePointer(dummy), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else {
            try? output.close()
            try? FileManager.default.removeItem(at: outputURL)
            throw AppError.decoding("XZ-Daten konnten nicht gelesen werden")
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 512 * 1024
        let outChunk = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { outChunk.deallocate() }
        var total = 0
        var finished = false

        do {
            while !finished {
                let data = try input.read(upToCount: chunkSize) ?? Data()
                let isLast = data.isEmpty
                if isLast && total == 0 { throw AppError.decoding("XZ-Daten sind unvollständig") }
                try data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
                    let base = buf.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(dummy)
                    stream.src_ptr = base
                    stream.src_size = data.count
                    repeat {
                        stream.dst_ptr = outChunk
                        stream.dst_size = chunkSize
                        let flags = isLast ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                        let status = compression_stream_process(&stream, flags)
                        guard status != COMPRESSION_STATUS_ERROR else { throw AppError.decoding("XZ-Daten sind beschädigt") }
                        let produced = chunkSize - stream.dst_size
                        if produced > 0 {
                            output.write(Data(bytes: outChunk, count: produced))
                            total += produced
                            if total > maxOutputSize { throw AppError.network("XZ-Antwort ist zu groß") }
                        }
                        if status == COMPRESSION_STATUS_END { finished = true }
                    } while !finished && (stream.src_size > 0 || stream.dst_size == 0)
                }
                if isLast && !finished { throw AppError.decoding("XZ-Daten sind unvollständig") }
            }
            try output.close()
            return outputURL
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
    }
}
