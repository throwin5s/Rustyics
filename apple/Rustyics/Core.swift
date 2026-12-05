import AVFoundation
import Accelerate
import Foundation

/// The Swift face of the Rust core in `src/`: waveform peaks, the wire format
/// lyric lines travel in, timing labels and `.lrc` files.
///
/// Everything here is a plain function, so the expensive parts can run off the
/// main thread.
enum Core {
    /// Reads the time formats the app shows: `1:05.24`, `1:05`, or raw
    /// seconds like `65.24`. Returns nil for anything else.
    static func parseTime(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        let seconds: Double?
        switch parts.count {
        case 1:
            seconds = Double(parts[0])
        case 2:
            if let minutes = Double(parts[0]), let rest = Double(parts[1]) {
                seconds = minutes * 60 + rest
            } else {
                seconds = nil
            }
        default:
            seconds = nil
        }
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    /// Read once, so the window can show which core it is running.
    static let version: String = {
        guard let pointer = ry_version() else { return "rustyics-core" }
        defer { ry_free(pointer) }
        return String(cString: pointer)
    }()

    // MARK: Labels

    /// `m:ss`, or `m:ss.xx` for a timestamp chip.
    static func formatTime(_ seconds: Double, hundredths: Bool = false) -> String {
        var buffer = [CChar](repeating: 0, count: 32)
        ry_format_time(seconds, hundredths ? 1 : 0, &buffer, Int32(buffer.count))
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Lines

    /// The wire format: `start<TAB>text` per line, untimed lines carrying -1.
    static func document(from lines: [LyricLine]) -> String {
        var out = ""
        for line in lines {
            let start = line.start.map { String(format: "%.3f", $0) } ?? "-1"
            let text = line.text
                .replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            out += "\(start)\t\(text)\n"
        }
        return out
    }

    static func parse(document: String) -> [LyricLine] {
        document.split(separator: "\n", omittingEmptySubsequences: true).compactMap { raw in
            let parts = raw.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, let start = Double(first) else { return nil }
            let text = parts.count > 1 ? String(parts[1]) : ""
            return LyricLine(text: text, start: start >= 0 ? start : nil)
        }
    }

    /// Splits plain lyrics into lines and spreads them evenly across `start..end`.
    static func spaceLines(_ plain: String, from start: Double, to end: Double) -> String? {
        plain.withCString { pointer in
            take(ry_space_lines(pointer, start, end))
        }
    }

    // MARK: Files

    static func lrc(for lines: [LyricLine], title: String, artist: String, offsetMs: Int) -> String? {
        let doc = document(from: lines)
        return doc.withCString { docPointer in
            title.withCString { titlePointer in
                artist.withCString { artistPointer in
                    take(ry_to_lrc(docPointer, titlePointer, artistPointer, Int32(offsetMs)))
                }
            }
        }
    }

    static func lines(fromLRC text: String) -> [LyricLine]? {
        text.withCString { pointer in
            guard let doc = take(ry_from_lrc(pointer)) else { return nil }
            return parse(document: doc)
        }
    }

    /// The `.lrc` tags the file carries: the names to fill empty fields with,
    /// and the offset the file was written with.
    static func tags(fromLRC text: String) -> (title: String?, artist: String?, offsetMs: Int?) {
        guard let raw = text.withCString({ take(ry_lrc_tags($0)) }) else { return (nil, nil, 0) }
        let parts = raw.components(separatedBy: "\t")
        let title = parts[0].isEmpty ? nil : parts[0]
        let artist = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
        let offset = parts.count > 2 ? Int(parts[2]) : nil
        return (title, artist, offset)
    }

    /// Reads a lyric file the way people actually saved it: UTF-8, the UTF-16 a
    /// Windows editor writes, or one of the legacy 8-bit pages old `.lrc` files
    /// use. Never fails on a file that exists.
    static func readText(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        if data.starts(with: [0xFF, 0xFE]),
           let text = String(data: data, encoding: .utf16LittleEndian) { return text }
        if data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16BigEndian) { return text }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
    }

    // MARK: Waveform

    /// Decodes `url` with AVFoundation in chunks and asks the core for `buckets`
    /// normalised peaks. Returns an empty array when the file cannot be decoded.
    static func peaks(at url: URL, buckets: Int) -> [Float] {
        guard buckets > 0, let file = try? AVAudioFile(forReading: url) else { return [] }
        let format = file.processingFormat
        guard file.length > 0, let handle = ry_peaks_new(file.length, Int32(buckets)) else { return [] }
        defer { ry_peaks_free(handle) }

        let chunk: AVAudioFrameCount = 1 << 16
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return [] }
        while file.framePosition < file.length {
            do {
                try file.read(into: buffer, frameCount: chunk)
            } catch {
                break
            }
            let frames = buffer.frameLength
            if frames == 0 { break }
            guard let channels = buffer.floatChannelData else { break }
            let channelCount = Int(format.channelCount)
            var planes = [UnsafePointer<Float>?](repeating: nil, count: channelCount)
            for channel in 0..<channelCount {
                planes[channel] = UnsafePointer(channels[channel])
            }
            planes.withUnsafeBufferPointer { raw in
                ry_peaks_push(handle, raw.baseAddress, Int32(channelCount), Int32(frames))
            }
        }

        var peaks = [Float](repeating: 0, count: buckets)
        peaks.withUnsafeMutableBufferPointer { raw in
            _ = ry_peaks_render(handle, raw.baseAddress, Int32(raw.count))
        }
        return peaks
    }

    // Analyzes the whole track: tempo and key do not change after the intro, and
    // reading to the end costs only a pass over the decoded samples.
    static func analyze(at url: URL) -> (bpm: Double?, key: String?) {
        guard let file = try? AVAudioFile(forReading: url) else { return (nil, nil) }
        let format = file.processingFormat
        let size = 4096
        let rate = format.sampleRate
        guard rate > 0, format.channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)),
              let setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)) else { return (nil, nil) }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        var previous = [Float](repeating: 0, count: size / 2)
        var onsets: [Double] = []
        var chroma = [Double](repeating: 0, count: 12)
        let limit = file.length
        while file.framePosition + AVAudioFramePosition(size) <= limit {
            do { try file.read(into: buffer, frameCount: AVAudioFrameCount(size)) } catch { return (nil, nil) }
            guard buffer.frameLength == size, let channels = buffer.floatChannelData else { return (nil, nil) }
            var samples = [Float](repeating: 0, count: size)
            for channel in 0..<Int(format.channelCount) {
                for i in 0..<size { samples[i] += channels[channel][i] / Float(format.channelCount) }
            }
            vDSP_vmul(samples, 1, window, 1, &samples, 1, vDSP_Length(size))
            var real = [Float](repeating: 0, count: size / 2)
            var imag = [Float](repeating: 0, count: size / 2)
            var powers = [Float](repeating: 0, count: size / 2)
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                    samples.withUnsafeBufferPointer { input in
                        input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, 12, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &powers, 1, vDSP_Length(size / 2))
                }
            }
            var flux = 0.0
            for i in 1..<(size / 2) {
                let magnitude = sqrt(powers[i])
                flux += Double(max(0, magnitude - previous[i]))
                previous[i] = magnitude
                let frequency = Double(i) * rate / Double(size)
                if frequency >= 65 && frequency <= 2000 {
                    let note = Int((69 + 12 * log2(frequency / 440)).rounded())
                    chroma[(note % 12 + 12) % 12] += Double(magnitude)
                }
            }
            onsets.append(flux)
        }
        var estimatedBPM: Double?
        if onsets.count > 20 {
            let mean = onsets.reduce(0, +) / Double(onsets.count)
            let centered = onsets.map { max(0, $0 - mean) }
            let frameRate = rate / Double(size)
            let low = max(1, Int(frameRate * 60 / 180))
            let high = min(onsets.count / 2, Int(frameRate * 60 / 70))
            if low <= high {
                var best = 0.0
                for lag in low...high {
                    var score = 0.0
                    for i in lag..<centered.count { score += centered[i] * centered[i - lag] }
                    // Divide by the overlap, or every shorter lag wins just by
                    // having more terms to add.
                    score /= Double(centered.count - lag)
                    if score > best { best = score; estimatedBPM = 60 * frameRate / Double(lag) }
                }
            }
        }
        let major = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let minor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        let names = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
        var key: String?
        var best = -Double.infinity
        let mean = chroma.reduce(0, +) / 12
        let centered = chroma.map { $0 - mean }
        if centered.contains(where: { abs($0) > 0.000001 }) {
            for root in 0..<12 {
                for (profile, mode) in [(major, "major"), (minor, "minor")] {
                    let profileMean = profile.reduce(0, +) / 12
                    let weights = profile.map { $0 - profileMean }
                    let norm = sqrt(weights.reduce(0) { $0 + $1 * $1 })
                    let score = (0..<12).reduce(0.0) { $0 + centered[($1 + root) % 12] * weights[$1] } / norm
                    if score > best { best = score; key = "\(names[root]) \(mode)" }
                }
            }
        }
        return (estimatedBPM, key)
    }

    static func keyReference(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
        guard let first = value.first, "ABCDEFGabcdefg".contains(first) else { return nil }
        var root = String(first).uppercased()
        var rest = String(value.dropFirst())
        if rest.first == "#" || rest.first == "b" { root += String(rest.removeFirst()) }
        let mode = rest.trimmingCharacters(in: .whitespaces).lowercased()
        guard ["", "major", "maj", "minor", "min", "m"].contains(mode) else { return nil }
        let roots = ["C":0,"B#":0,"C#":1,"Db":1,"D":2,"D#":3,"Eb":3,"E":4,"Fb":4,"E#":5,"F":5,"F#":6,"Gb":6,"G":7,"G#":8,"Ab":8,"A":9,"A#":10,"Bb":10,"B":11,"Cb":11]
        guard let index = roots[root] else { return nil }
        let minor = ["minor", "min", "m"].contains(mode)
        let names = ["C", "C#/Db", "D", "D#/Eb", "E", "F", "F#/Gb", "G", "G#/Ab", "A", "A#/Bb", "B"]
        let scale = (minor ? [0,2,3,5,7,8,10] : [0,2,4,5,7,9,11]).map { names[(index + $0) % 12] }.joined(separator: " · ")
        let relative = names[(index + (minor ? 3 : 9)) % 12]
        return "\(scale)  |  Relative \(minor ? "major" : "minor"): \(relative)"
    }

    // MARK: Helpers

    private static func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { ry_free(pointer) }
        return String(cString: pointer)
    }
}
