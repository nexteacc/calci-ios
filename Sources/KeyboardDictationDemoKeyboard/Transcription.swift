import Foundation
import zlib

func transcriptEdit(from previous: String, to next: String, appending delta: String? = nil) -> (deletions: Int, suffix: Substring) {
    let bytes = next.utf8
    if let delta, let boundary = bytes.index(bytes.endIndex, offsetBy: -delta.utf8.count, limitedBy: bytes.startIndex),
       let start = String.Index(boundary, within: next) {
        return (0, next[start...])
    } else if hasBytePrefix(next, prefix: previous),
              let start = String.Index(bytes.dropFirst(previous.utf8.count).startIndex, within: next) {
        return (0, next[start...])
    }
    var old = previous.startIndex
    var new = next.startIndex
    while old < previous.endIndex, new < next.endIndex, previous[old] == next[new] {
        previous.formIndex(after: &old)
        next.formIndex(after: &new)
    }
    return (previous[old...].count, next[new...])
}

private func hasBytePrefix(_ text: String, prefix: String) -> Bool {
    guard !prefix.isEmpty else { return true }
    var prefix = prefix
    var text = text
    return prefix.withUTF8 { a in
        text.withUTF8 { b in
            guard a.count <= b.count, let start = a.baseAddress, let other = b.baseAddress else { return false }
            return memcmp(start, other, a.count) == 0
        }
    }
}

struct TranscriptionEvent: Decodable {
    struct APIError: Decodable { let code: String? }
    let type: String
    let delta: String?
    let transcript: String?
    let error: APIError?
}

enum DoubaoWire {
    static func frame(_ type: UInt8, _ payload: Data) -> Data {
        var result = Data([0x11, type, type == 0x10 ? 0x10 : 0, 0])
        var size = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
        result.append(payload)
        return result
    }

    static func decode(_ bytes: Data) throws -> TranscriptionEvent {
        let start = bytes.startIndex
        guard bytes.count >= 8, bytes[start] >> 4 == 1 else { throw URLError(.cannotParseResponse) }
        let flags = bytes[start + 1] & 15
        let kind = bytes[start + 1] >> 4
        var offset = start + Int(bytes[start] & 15) * 4
        func word() throws -> UInt32 {
            guard offset >= start + 4, offset + 4 <= bytes.endIndex else { throw URLError(.cannotParseResponse) }
            defer { offset += 4 }
            return bytes[offset..<offset+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        if kind == 15 { throw NSError(domain: "DoubaoASR", code: Int(try word())) }
        guard kind == 9 else { throw URLError(.cannotParseResponse) }
        if flags & 1 != 0 { _ = try word() }
        if flags & 4 != 0 { _ = try word() }
        let size = Int(try word())
        guard size == bytes.endIndex - offset else { throw URLError(.cannotParseResponse) }
        var payload = bytes[offset...]
        switch bytes[start + 2] & 15 {
        case 0: break
        case 1: payload = try gunzip(payload)
        default: throw URLError(.cannotDecodeContentData)
        }
        struct Response: Decodable {
            struct Result: Decodable { let text: String? }
            let result: Result?
        }
        let text = try JSONDecoder().decode(Response.self, from: payload).result?.text
        return TranscriptionEvent(type: flags & 2 != 0 ? "conversation.item.input_audio_transcription.completed" : "snapshot", delta: nil, transcript: text, error: nil)
    }

    private static func gunzip(_ input: Data) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw URLError(.cannotDecodeContentData) }
        defer { inflateEnd(&stream) }
        return try input.withUnsafeBytes { raw in
            stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = UInt32(raw.count)
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 16384)
            while result.count < 4_194_304 {
                let status = buffer.withUnsafeMutableBufferPointer { out in
                    stream.next_out = out.baseAddress
                    stream.avail_out = UInt32(out.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                result.append(contentsOf: buffer.prefix(buffer.count - Int(stream.avail_out)))
                if status == Z_STREAM_END { return result }
                guard status == Z_OK else { break }
            }
            throw URLError(.cannotDecodeContentData)
        }
    }
}
