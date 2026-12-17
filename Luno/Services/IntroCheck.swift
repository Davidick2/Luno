import AVFoundation
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

/// Only user-selected local files. Hash decoded sample planes in fixed blocks,
/// independent of codec, file metadata, album art and read boundaries.
enum IntroCheck {
    struct Signature:Equatable, Sendable {
        let rate:Double
        let channels:Int
        let digests:[Data]
    }
    enum Failure:LocalizedError {
        case short, silent, format, sameFile
        var errorDescription:String? {
            switch self {
            case .short: return "Потрібні два файли завдовжки щонайменше 30 секунд."
            case .silent: return "Уривок містить лише тишу. Перевірити запис неможливо."
            case .format: return "Не вдалося прочитати аудіо з цього файла."
            case .sameFile: return "Вибери інший файл для порівняння."
            }
        }
    }

    static func signature(_ url:URL) throws -> Signature {
        guard url.isFileURL else { throw Failure.format }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        guard (8000...384000).contains(format.sampleRate), (1...8).contains(channels),
              let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:4096) else { throw Failure.format }
        var frames = Int((format.sampleRate * 30).rounded())
        var digest = Array(repeating:SHA256(),count:channels)
        var sound = false
        while frames > 0 {
            try Task.checkCancellation()
            try file.read(into:buffer,frameCount:AVAudioFrameCount(min(frames,4096)))
            let count = Int(buffer.frameLength)
            guard count > 0 else { throw Failure.short }
            guard let planes = buffer.floatChannelData else { throw Failure.format }
            for channel in 0..<channels {
                let samples = UnsafeBufferPointer(start:planes[channel],count:count)
                if !sound { sound = samples.contains { abs($0) > 0.00001 } }
                digest[channel].update(bufferPointer:UnsafeRawBufferPointer(samples))
            }
            frames -= count
        }
        guard sound else { throw Failure.silent }
        return Signature(rate:format.sampleRate,channels:channels,digests:digest.map { Data($0.finalize()) })
    }

    static func compare(_ first:URL,_ second:URL) async throws -> String {
        guard first.standardizedFileURL != second.standardizedFileURL else { throw Failure.sameFile }
        let lhs = try signature(first)
        let rhs = try signature(second)
        guard lhs.channels == rhs.channels && lhs.rate == rhs.rate else {
            return "Частота або кількість каналів відрізняються. Точне порівняння PCM неможливе."
        }
        if lhs == rhs { return "Перші 30 секунд збігаються за декодованими семплами всіх каналів." }
        return "Семпли відрізняються. Причиною може бути інша версія, компресія, гучність або зсув початку."
    }
}

struct IntroCompareButton:View {
    let source:URL
    @State private var picking = false
    @State private var reference:URL?
    @State private var note:String?
    @State private var checking = false

    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Button { picking = true } label: {
                Label("Звірити перші 30 секунд",systemImage:"waveform.badge.magnifyingglass")
            }.buttonStyle(.borderless).disabled(checking)
            if checking { ProgressView() }
            Text(note ?? "Вибери еталонний аудіофайл у «Файлах». Порівняння відбувається на iPhone.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.audio, UTType(filenameExtension:"flac") ?? .audio]) { result in
            if case let .success(url) = result { reference = url }
            else if case let .failure(error) = result { note = error.localizedDescription }
        }
        .task(id:reference) {
            guard let reference else { return }
            checking = true
            defer { checking = false; self.reference = nil }
            do { note = try await IntroCheck.compare(source,reference) }
            catch { if !Task.isCancelled { note = error.localizedDescription } }
        }
    }
}
