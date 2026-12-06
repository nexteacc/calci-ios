import Foundation

@main
enum TranscriptionChecks {
    static func main() throws {
        let values = ["", "a", "a\u{301}", "á", "\u{301}", "林", "中English", "🇨", "🇳", "🇨🇳", "👩🏽‍💻", "\u{200D}💻", "\r", "\n"]
        for before in values {
            for change in values {
                verify(before, change, delta: nil)
                verify(before, before + change, delta: change)
            }
        }
        let payload = Data(#"{"result":{"text":"林"}}"#.utf8)
        for flags: UInt8 in [0, 1, 2, 3] {
            var frame = DoubaoWire.frame(0x90 | flags, payload)
            if flags & 1 != 0 { frame.insert(contentsOf: [0, 0, 0, 1], at: 4) }
            let event = try DoubaoWire.decode(frame)
            precondition(event.transcript == "林")
            precondition(event.type == (flags & 2 == 0 ? "snapshot" : "conversation.item.input_audio_transcription.completed"))
            let sliced = (Data([0]) + frame).dropFirst()
            let fromSlice = try DoubaoWire.decode(sliced)
            precondition(fromSlice.transcript == event.transcript)
            for count in 0..<frame.count { precondition((try? DoubaoWire.decode(frame.prefix(count))) == nil) }
        }
        let gzip = Data(base64Encoded: "H4sIAAAAAAAC/6tWKkotLs0pUbKqVipJrQDSSs/mTVeqrQUAYbxMAxkAAAA=")!
        var compressed = DoubaoWire.frame(0x92, gzip)
        compressed[2] = 0x11
        let decoded = try DoubaoWire.decode(compressed)
        precondition(decoded.transcript == "林")
        compressed[compressed.endIndex - 1] ^= 0xff
        precondition((try? DoubaoWire.decode(compressed)) == nil)
        print("Unicode edits, binary frames, sliced data and truncation passed")
        if CommandLine.arguments.contains("--benchmark") { benchmark() }
    }

    static func verify(_ before: String, _ next: String, delta: String?) {
        let edit = transcriptEdit(from: before, to: next, appending: delta)
        let common = zip(before, next).prefix { $0 == $1 }.count
        precondition(edit.deletions == before.count - common)
        precondition(edit.suffix == next.dropFirst(common))
        precondition(before.dropLast(edit.deletions) + edit.suffix == next)
    }

    static func benchmark() {
        let tokens = ["今天", "用 Calci ", "测试", "实时转写", "👩🏽‍💻", "。"]
        for count in [12, 64, 256] {
            var samples: [(String, String, String)] = []
            var previous = ""
            for i in 0..<count {
                let delta = tokens[i % tokens.count]
                let next = previous + delta
                samples.append((previous, next, delta))
                previous = next
            }
            for mode in ["baseline", "delta", "snapshot"] {
                var timings: [Double] = []
                for _ in 0..<7 {
                    var checksum = 0
                    let start = DispatchTime.now().uptimeNanoseconds
                    for _ in 0..<10 {
                        for (old, new, delta) in samples {
                            if mode == "baseline" {
                                let common = zip(old, new).prefix { $0 == $1 }.count
                                checksum += old.count - common + String(new.dropFirst(common)).utf8.count
                            } else {
                                let edit = transcriptEdit(from: old, to: new, appending: mode == "delta" ? delta : nil)
                                checksum += edit.deletions + String(edit.suffix).utf8.count
                            }
                        }
                    }
                    timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 10_000)
                    precondition(checksum == previous.utf8.count * 10)
                }
                print("\(count) updates, \(mode), median microseconds per replay:", timings.sorted()[3])
            }
        }
    }
}
