import Foundation

/// Read only the top level of the app's own File Sharing directory.
enum USBInbox {
    static let key = "luno.usb.completed.v1"
    static func stamp(_ file: URL) -> String? {
        guard ["flac","m4a","alac","mp3","aac","wav","aiff"].contains(file.pathExtension.lowercased()),
              !file.lastPathComponent.hasPrefix("."),
              let attrs = try? FileManager.default.attributesOfItem(atPath:file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let bytes = attrs[.size] as? NSNumber, bytes.int64Value > 0,
              let modified = attrs[.modificationDate] as? Date else { return nil }
        return "\(bytes)-\(modified.timeIntervalSince1970)"
    }
    static func snapshot(_ folder: URL) -> [URL:String] {
        let files = try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        var result = [URL:String]()
        for file in files ?? [] { result[file] = stamp(file) }
        return result
    }
}
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum MediaIssue: LocalizedError {
    case unsupported, missing, offline, failed, unsafe, locked, storage
    var errorDescription: String? {
        switch self {
        case .unsupported: return "Не вдалося прочитати аудіо. Перевірте формат, цілісність файлу й захист DRM."
        case .missing: return "Локальної копії немає. Імпортуйте або завантажте трек ще раз."
        case .offline: return "Для цього треку потрібен інтернет. Перевірте з’єднання й офлайн-режим."
        case .failed: return "Відтворення перервано. Перевірте з’єднання або формат треку."
        case .unsafe: return "Некоректна назва файлу."
        case .locked: return "Не вдалося прочитати медіатеку. Файл збережено без змін. Перезапустіть Luno."
        case .storage: return "До ліміту 500 МБ бракує місця. Звільни місце або слухай із сервера."
        }
    }
}

struct MediaStore: Sendable {
    let root: URL
    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("Luno", isDirectory: true)) {
        self.root = root
    }
    private var catalog: URL { root.appendingPathComponent("library-v1.json") }
    private var resumeFile: URL { root.appendingPathComponent("position-v1.json") }
    private struct ResumePoint: Codable {
        let checkpointID: UUID
        let entry: UUID
        let seconds: Double
    }

    // A few bytes every five seconds, even if the library contains thousands of tracks.
    func checkpoint(id: UUID, entry: UUID, seconds: Double) throws {
        guard seconds.isFinite, seconds >= 0 else { return }
        let data = try JSONEncoder().encode(ResumePoint(checkpointID: id, entry: entry, seconds: seconds))
        try data.write(to: resumeFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private var audioFolder: URL { root.appendingPathComponent("Audio", isDirectory: true) }
    private var coverFolder: URL { root.appendingPathComponent("Covers", isDirectory: true) }

    func prepare() throws {
        for folder in [root, audioFolder, coverFolder] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
    }

    func load() throws -> LibraryState {
        try prepare()
        guard FileManager.default.fileExists(atPath: catalog.path) else { return LibraryState() }
        var state = try JSONDecoder().decode(LibraryState.self, from: Data(contentsOf: catalog))
        try state.validateReferences()
        for (id, track) in state.tracks where track.fileName != nil && file(for: track) == nil {
            state.tracks[id]?.fileName = nil
            state.tracks[id]?.audio = AudioInfo()
        }
        // Songs from Drive that were played before 2.18 could not be saved yet.
        for (id, track) in state.tracks where track.isDrive { state.tracks[id]?.canDownload = true }
        // A missing, old or corrupt position file must never prevent access to music.
        if let revision = state.checkpointID,
           let data = try? Data(contentsOf: resumeFile),
           let point = try? JSONDecoder().decode(ResumePoint.self, from: data),
           point.checkpointID == revision, point.entry == state.queue.current?.id {
            state.queue.seconds = point.seconds
        }
        let tracks = state.tracks
        let offline = state.offline
        state.queue.restore(library: tracks) { key in
            guard let item = tracks[key] else { return false }
            return item.local || (!offline && (item.remoteID != nil || item.isPublicStream || item.directURL != nil))
        }
        return state
    }

    func save(_ state: LibraryState) throws {
        let data = try JSONEncoder().encode(state)
        try data.write(to: catalog, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func file(for track: Track) -> URL? {
        guard let name = track.fileName, name == (name as NSString).lastPathComponent,
              !["", ".", ".."].contains(name) else { return nil }
        let url = audioFolder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func art(_ id: String) -> URL {
        let name = id.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return coverFolder.appendingPathComponent(name + ".jpg")
    }

    func destination(ext: String) throws -> URL {
        let ext = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard (1...10).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter) })
        else { throw MediaIssue.unsafe }
        return audioFolder.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    // Only the private copy is used after the Files provider releases its URL.
    func importFile(_ source: URL) async throws -> Track {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let url = try destination(ext: source.pathExtension)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { original in
            do {
                let bytes = try original.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                guard bytes > 0, bytes <= StorageReport.measure(self).spaceForFiles else { throw MediaIssue.storage }
                try FileManager.default.copyItem(at: original, to: url)
            }
            catch { copyError = error }
        }
        do {
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }
            let name = source.deletingPathExtension().lastPathComponent
            guard StorageReport.measure(self).counted <= CacheLimit.budget - CacheLimit.reserve else { throw MediaIssue.storage }
            return try await inspect(url, base: Track(title: name, artist: "Невідомий виконавець"))
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func inspect(_ url: URL, base: Track) async throws -> Track {
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable), try await asset.load(.hasProtectedContent) == false,
              var audio = try await Self.probe(asset) else { throw MediaIssue.unsupported }
        // Check real decoding, not just the filename or a server-provided codec.
        let length: Double
        do {
            let file = try AVAudioFile(forReading: url)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)
            else { throw MediaIssue.unsupported }
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { throw MediaIssue.unsupported }
            if audio.lossless && audio.depth == nil,
               let depth = file.fileFormat.settings[AVEncoderBitDepthHintKey] as? Int, (1...64).contains(depth) {
                audio.depth = depth
            }
            length = Double(file.length) / file.processingFormat.sampleRate
        } catch {
            try Task.checkCancellation()
            length = try await Self.checkAssetReader(asset)
        }
        if audio.codec == "FLAC", audio.depth == nil, let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            // STREAMINFO starts at byte 8. Bits per sample occupies bits 103...107.
            if let bytes = try? handle.read(upToCount: 22), bytes.count == 22,
               bytes.prefix(4) == Data("fLaC".utf8), bytes[4] & 0x7f == 0 {
                audio.depth = Int((bytes[20] & 1) << 4 | bytes[21] >> 4) + 1
            }
        }
        var result = base
        result.audio = audio
        result.fileName = url.lastPathComponent
        result.ext = url.pathExtension
        if length.isFinite && length > 0 { result.duration = length }
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        for field in metadata {
            switch field.commonKey {
            case .commonKeyTitle:
                if let title = try? await field.load(.stringValue), !title.isEmpty { result.title = title }
            case .commonKeyArtist:
                if let artist = try? await field.load(.stringValue), !artist.isEmpty { result.artist = artist }
            case .commonKeyAlbumName:
                if let album = try? await field.load(.stringValue), !album.isEmpty { result.album = album }
            case .commonKeyArtwork:
                if let data = try? await field.load(.dataValue) {
                    result.hasArt = storeArt(data, for: base.id) || result.hasArt
                }
            default: break
            }
        }
        result = await FileTags.enriched(result,asset:asset)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: url.path)
        if result.networkSource {
            var url = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
        return result
    }

    // Some original uploads play through AVPlayer but AVAudioFile rejects their container.
    // Decode samples in memory; do not convert the file or infer its codec from the PCM output.
    static func checkAssetReader(_ asset: AVAsset) async throws -> Double {
        guard let track = try await asset.loadTracks(withMediaType:.audio).first else { throw MediaIssue.unsupported }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw MediaIssue.unsupported }
        let reader = try AVAssetReader(asset:asset)
        let output = AVAssetReaderTrackOutput(track:track,outputSettings:[AVFormatIDKey:kAudioFormatLinearPCM])
        guard reader.canAdd(output) else { throw MediaIssue.unsupported }
        reader.add(output)
        guard reader.startReading() else { throw MediaIssue.unsupported }
        defer { reader.cancelReading() }
        guard let sample = output.copyNextSampleBuffer(), CMSampleBufferDataIsReady(sample),
              CMSampleBufferGetNumSamples(sample) > 0, CMSampleBufferGetTotalSampleSize(sample) > 0
        else { throw MediaIssue.unsupported }
        return duration
    }

    static func probe(_ asset: AVAsset) async throws -> AudioInfo? {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let format = try await track.load(.formatDescriptions).first,
              let desc = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return nil }
        let codec: String
        switch desc.mFormatID {
        case kAudioFormatAppleLossless: codec = "ALAC"
        case kAudioFormatFLAC: codec = "FLAC"
        case kAudioFormatLinearPCM: codec = "PCM"
        case kAudioFormatMPEGLayer3: codec = "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: codec = "AAC"
        default:
            let bytes = withUnsafeBytes(of: desc.mFormatID.bigEndian) { Data($0) }
            codec = String(data: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
        }
        var bits = Int(desc.mBitsPerChannel)
        if bits == 0 && codec == "ALAC" {
            bits = [1: 16, 2: 20, 3: 24, 4: 32][Int(desc.mFormatFlags)] ?? 0
        }
        let bitrate = (try? await track.load(.estimatedDataRate)) ?? 0
        let rate = desc.mSampleRate
        return AudioInfo(codec: codec, rate: rate > 0 && rate < 1e7 ? Int(rate) : nil,
                         depth: bits > 0 ? bits : nil,
                         bitrate: bitrate > 0 && bitrate < 1e9 ? Int(bitrate) : nil, verified: true)
    }

    @discardableResult
    func storeArt(_ data: Data, for id: String) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 960
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return false }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, cg, [kCGImageDestinationLossyCompressionQuality: 0.87] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return false }
        do { try (jpeg as Data).write(to: art(id), options: .atomic); return true }
        catch { return false }
    }
}
