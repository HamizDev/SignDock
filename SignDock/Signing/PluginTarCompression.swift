import Compression
import Foundation
import libzstd
import zlib

enum PluginTarCompression {
    private static let chunkSize = 64 * 1024

    static func write(_ input: Data, format: String, to file: URL) throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw invalid() }
        let destination = try FileHandle(forWritingTo: file)
        defer { try? destination.close() }
        var count = 0
        func append(_ bytes: UnsafeRawBufferPointer) throws {
            try Task.checkCancellation()
            guard bytes.count <= PluginArchive.maximumExpandedBytes - count else {
                throw DockError.invalid("DEB 插件包展开超过 256 MB。")
            }
            try destination.write(contentsOf: Data(bytes))
            count += bytes.count
        }

        if format == "data.tar" {
            guard input.count <= PluginArchive.maximumExpandedBytes else { throw invalid() }
            try destination.write(contentsOf: input)
            return
        }
        let output = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { output.deallocate() }
        try input.withUnsafeBytes { source in
            switch format {
            case "data.tar.gz": try gunzip(source, output, append)
            case "data.tar.xz": try unxz(source, output, append)
            case "data.tar.zst": try unzstd(source, output, append)
            default: throw DockError.invalid("DEB 的数据压缩格式不受支持。可使用 TAR、gzip、XZ 或 Zstandard。")
            }
        }
    }

    private static func gunzip(_ source: UnsafeRawBufferPointer, _ output: UnsafeMutablePointer<UInt8>,
                               _ append: (UnsafeRawBufferPointer) throws -> Void) throws {
        var stream = z_stream()
        guard inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw invalid() }
        defer { inflateEnd(&stream) }
        stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: UInt8.self).baseAddress)
        stream.avail_in = UInt32(source.count)
        while true {
            let before = stream.avail_in
            stream.next_out = output
            stream.avail_out = UInt32(chunkSize)
            let status = inflate(&stream, Z_NO_FLUSH)
            let written = chunkSize - Int(stream.avail_out)
            try append(UnsafeRawBufferPointer(start: output, count: written))
            if status == Z_STREAM_END, stream.avail_in == 0 { return }
            guard status == Z_OK, written > 0 || stream.avail_in < before else { throw invalid() }
        }
    }

    private static func unxz(_ source: UnsafeRawBufferPointer, _ output: UnsafeMutablePointer<UInt8>,
                             _ append: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard let base = source.bindMemory(to: UInt8.self).baseAddress else { throw invalid() }
        var stream = compression_stream(dst_ptr: output, dst_size: chunkSize, src_ptr: base, src_size: source.count, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else { throw invalid() }
        defer { compression_stream_destroy(&stream) }
        stream.src_ptr = base
        stream.src_size = source.count
        while true {
            let before = stream.src_size
            stream.dst_ptr = output
            stream.dst_size = chunkSize
            let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
            let written = chunkSize - stream.dst_size
            try append(UnsafeRawBufferPointer(start: output, count: written))
            if status == COMPRESSION_STATUS_END, stream.src_size == 0 { return }
            guard status == COMPRESSION_STATUS_OK, written > 0 || stream.src_size < before else { throw invalid() }
        }
    }

    private static func unzstd(_ source: UnsafeRawBufferPointer, _ output: UnsafeMutablePointer<UInt8>,
                               _ append: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard let context = ZSTD_createDCtx() else { throw invalid() }
        defer { ZSTD_freeDCtx(context) }
        // Bound the decoder window as well as the streamed output.
        guard ZSTD_isError(ZSTD_DCtx_setParameter(context, ZSTD_d_windowLogMax, 26)) == 0 else { throw invalid() }
        var input = ZSTD_inBuffer(src: source.baseAddress, size: source.count, pos: 0)
        while true {
            let before = input.pos
            var destination = ZSTD_outBuffer(dst: output, size: chunkSize, pos: 0)
            let remaining = ZSTD_decompressStream(context, &destination, &input)
            guard ZSTD_isError(remaining) == 0 else { throw invalid() }
            try append(UnsafeRawBufferPointer(start: output, count: destination.pos))
            if remaining == 0, input.pos == input.size { return }
            guard destination.pos > 0 || input.pos > before else { throw invalid() }
        }
    }

    private static func invalid() -> DockError { .invalid("DEB 的压缩载荷不完整或已损坏。") }
}
