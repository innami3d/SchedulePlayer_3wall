import AppKit
import AVFoundation
import ImageIO
import PlayerCore

@MainActor
final class MediaLibrary: ObservableObject {
    struct VisualFormat {
        let resolution: String?
        let fps: Double?
        let isVideo: Bool

        var description: String {
            let size = resolution ?? "解像度不明"
            return isVideo ? size + " · " + (fps.map { "\($0.formatted()) fps" } ?? "fps不明") : size
        }

        func warning(for project: PlayerProject) -> String? {
            var issues: [String] = []
            if let target = project.materialResolution, resolution != target {
                issues.append("\(resolution ?? "解像度不明")（指定 \(target)）")
            }
            // Allow rounded NTSC rates while distinguishing 29.97 from 30.
            if isVideo, let target = project.materialFPS, abs((fps ?? 0) - target) > 0.005 {
                issues.append("\(fps?.formatted() ?? "不明") fps（指定 \(target.formatted()) fps）")
            }
            return issues.isEmpty ? nil : issues.joined(separator: " · ")
        }
    }

    struct Prepared {
        let url: URL
        let asset: AVURLAsset?
        let duration: Double
        let hasAudio: Bool
        let codecs: String
        var format: VisualFormat? = nil
        var audioTracks: [AVAssetTrack] = []
    }
    enum State {
        case loading, ready(Prepared), failed(String)
        var title: String {
            switch self {
            case .loading: return "読み込み中"
            case .ready(let media): return media.asset == nil ? "準備完了" : String(format: "準備完了 · %.1f秒 · %@", media.duration, media.codecs)
            case .failed(let message): return "エラー：" + message
            }
        }
    }
    @Published private(set) var states: [URL: State] = [:]
    private var signatures: [URL: String] = [:]
    private var task: Task<Void, Never>?
    private var generation = 0
    private var preparing = false
    private let images = NSCache<NSURL, NSImage>()
    init() { images.totalCostLimit = 256 * 1024 * 1024 }
    var summary: String {
        let ready = states.values.filter { if case .ready = $0 { return true }; return false }.count
        let failed = states.values.filter { if case .failed = $0 { return true }; return false }.count
        return "素材 \(ready)/\(states.count) 準備完了" + (failed > 0 ? " · \(failed)件エラー" : "")
    }
    func prepared(_ url: URL) -> Prepared? { if case .ready(let media) = states[url] { return media }; return nil }
    func warnings(for project: PlayerProject) -> [String] {
        guard project.materialResolution != nil || project.materialFPS != nil else { return [] }
        return states.compactMap { url, state -> String? in
            guard case .ready(let media) = state, let issue = media.format?.warning(for: project) else { return nil }
            return "\(url.lastPathComponent) · \(issue)"
        }.sorted()
    }

    // NSImage may rasterize at the screen scale. Inspect the original pixels instead.
    private static func imageResolution(_ url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let rotated = (5...8).contains(info[kCGImagePropertyOrientation] as? Int ?? 1)
        return rotated ? "\(height)×\(width)" : "\(width)×\(height)"
    }

    func image(_ url: URL) -> NSImage? {
        if let cached = images.object(forKey: url as NSURL) { return cached }
        guard let image = NSImage(contentsOf: url), image.isValid else { return nil }
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let decoded = NSImage(cgImage: cg, size: image.size)
        images.setObject(decoded, forKey: url as NSURL, cost: cg.bytesPerRow * cg.height)
        return decoded
    }
    func prepare(project: PlayerProject, directory: URL?) {
        task?.cancel()
        generation += 1; let currentGeneration = generation; preparing = true
        let tracks = project.playlists.flatMap(\.tracks)
        var unique: [URL: MediaKind] = [:]
        for track in tracks { unique[track.resolvedURL(relativeTo: directory)] = track.kind }
        let retained = Set(unique.keys)
        states = states.filter { retained.contains($0.key) }; signatures = signatures.filter { retained.contains($0.key) }
        task = Task { [weak self] in
            guard let self else { return }
            defer { if generation == currentGeneration { preparing = false } }
            for (url, kind) in unique.sorted(by: { $0.key.path < $1.key.path }) {
                if Task.isCancelled { return }
                do {
                    let info = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
                    guard info.isRegularFile == true else { throw LibraryError.invalidFile }
                    let signature = "\(info.contentModificationDate?.timeIntervalSince1970 ?? 0):\(info.fileSize ?? 0)"
                    if signatures[url] == signature, prepared(url) != nil { continue }
                    states[url] = .loading; images.removeObject(forKey: url as NSURL)
                    if kind == .image {
                        guard image(url) != nil else { throw LibraryError.invalidImage }
                        let size = Self.imageResolution(url)
                        let format = VisualFormat(resolution: size, fps: nil, isVideo: false)
                        states[url] = .ready(Prepared(url: url, asset: nil, duration: 0, hasAudio: false, codecs: "画像", format: format))
                    } else {
                        let asset = AVURLAsset(url: url)
                        guard try await asset.load(.isPlayable) else { throw LibraryError.notPlayable }
                        let duration = try await asset.load(.duration).seconds
                        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                        let videoTracks = try await asset.loadTracks(withMediaType: .video)
                        guard duration.isFinite, duration > 0,
                              kind == .video ? !videoTracks.isEmpty : !audioTracks.isEmpty else { throw LibraryError.invalidFile }
                        var format: VisualFormat?
                        if kind == .video, let track = videoTracks.first {
                            let size = try? await track.load(.naturalSize)
                            let transform = (try? await track.load(.preferredTransform)) ?? .identity
                            let rect = size.map { CGRect(origin: .zero, size: $0).applying(transform) }
                            var resolution: String?
                            if let rect, rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 {
                                resolution = String(format: "%.0f×%.0f", rect.width, rect.height)
                            }
                            let rate = Double((try? await track.load(.nominalFrameRate)) ?? 0)
                            format = VisualFormat(resolution: resolution, fps: rate.isFinite && rate > 0 ? rate : nil, isVideo: true)
                        }
                        var codecs: [String] = []
                        for track in videoTracks + audioTracks {
                            for description in try await track.load(.formatDescriptions) {
                                let code = CMFormatDescriptionGetMediaSubType(description)
                                let bytes: [UInt8] = [UInt8((code >> 24) & 255), UInt8((code >> 16) & 255), UInt8((code >> 8) & 255), UInt8(code & 255)]
                                codecs.append(String(bytes: bytes, encoding: .ascii) ?? "不明")
                            }
                        }
                        guard !Task.isCancelled else { return }
                        states[url] = .ready(Prepared(url: url, asset: asset, duration: duration, hasAudio: !audioTracks.isEmpty,
                                                      codecs: Array(Set(codecs)).sorted().joined(separator: " / "), format: format, audioTracks: audioTracks))
                    }
                    signatures[url] = signature
                } catch {
                    guard !Task.isCancelled else { return }
                    states[url] = .failed(error.localizedDescription)
                }
            }
        }
    }
    func refreshIfChanged(project: PlayerProject, directory: URL?) {
        guard !preparing else { return }
        for track in project.playlists.flatMap(\.tracks) {
            let url = track.resolvedURL(relativeTo: directory)
            if let info = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) {
                let signature = "\(info.contentModificationDate?.timeIntervalSince1970 ?? 0):\(info.fileSize ?? 0)"
                if signature != signatures[url] { prepare(project: project, directory: directory); return }
            } else if case .ready = states[url] {
                prepare(project: project, directory: directory); return
            }
        }
    }
    enum LibraryError: LocalizedError {
        case invalidFile, invalidImage, notPlayable
        var errorDescription: String? {
            switch self {
            case .invalidFile: return "ファイルが存在しないか、有効な再生時間・トラックがありません。"
            case .invalidImage: return "画像を読み込めません。"
            case .notPlayable: return "この形式・コーデックをAVFoundationで再生できません。"
            }
        }
    }
}
