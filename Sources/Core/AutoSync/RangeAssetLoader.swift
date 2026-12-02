import Foundation
import AVFoundation
import UniformTypeIdentifiers

/// Lets AVFoundation read a file over HTTP by asking for byte ranges (the way a player does) so `AVAssetReader` can decode the sound
/// of it. `AVAssetReader` refuses an http address itself ("non-local URL"), but accepts an asset whose bytes come from a resource loader.
/// The page's Referer, User-Agent and cookies are sent with every request.
nonisolated final class RangeAssetLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let url: URL
    private let headers: [String: String]
    private let queue = DispatchQueue(label: "cineflix.autosync.loader")
    private var tasks: [AVAssetResourceLoadingRequest: Task<Void, Never>] = [:]
    private let chunk: Int64 = 512 * 1024
    /// Most bytes fetched for one file.
    static let budget: Int64 = 96 << 20
    private let lock = NSLock()
    private var length: Int64?
    private var bytesFetched: Int64 = 0

    init(url: URL, headers: [String: String]) {
        self.url = url
        self.headers = headers
    }

    /// Bytes fetched so far, for tests and diagnostics.
    var fetched: Int64 { lock.withLock { bytesFetched } }

    func makeAsset() -> AVURLAsset {
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        let asset = AVURLAsset(url: URL(string: "cineflix-sync://stream/file.\(ext)")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func cancelAll() {
        queue.async { self.tasks.values.forEach { $0.cancel() }; self.tasks.removeAll() }
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url?.scheme == "cineflix-sync" else { return false }
        tasks[request] = Task { [weak self] in await self?.serve(request) }
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: request)?.cancel()
    }

    private struct Refused: Error {}

    private func request(_ from: Int64, _ to: Int64) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: 30)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        return req
    }

    private func get(_ from: Int64, _ to: Int64) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: request(from, to))
        guard (resp as? HTTPURLResponse)?.statusCode == 206 else { throw Refused() }
        let over = lock.withLock { () -> Bool in bytesFetched += Int64(data.count); return bytesFetched > Self.budget }
        // A file with no usable index is read through: that stops before it costs the viewer's data plan.
        if over { throw Refused() }
        return data
    }

    /// The file's size, from a 2 byte range request. A server that does not do ranges answers with the whole file: that is turned down
    /// at once, without reading it.
    private func totalLength() async throws -> Int64 {
        if let known = lock.withLock({ length }) { return known }
        let (_, resp) = try await URLSession.shared.bytes(for: request(0, 1))
        guard let http = resp as? HTTPURLResponse, http.statusCode == 206,
              let range = http.value(forHTTPHeaderField: "Content-Range"), let slash = range.lastIndex(of: "/"),
              let total = Int64(range[range.index(after: slash)...]), total > 0 else { throw Refused() }
        lock.withLock { length = total }
        return total
    }

    private var layoutTask: Task<MP4Layout?, Never>?

    /// The file's index (read once), or nil when there is none to use.
    private func layout(size: Int64) -> Task<MP4Layout?, Never> {
        lock.withLock {
            if let layoutTask { return layoutTask }
            let task = Task<MP4Layout?, Never> { [self] in
                await MP4Layout.read(size: size) { offset, count in try await get(offset, offset + count - 1) }
            }
            layoutTask = task
            return task
        }
    }

    /// Something to hand AVFoundation: bytes from the server, or zeros for media data that is not the sound (the reader never looks at it).
    private struct Piece {
        var start: Int64
        var end: Int64
        var real: Bool
    }

    private func nextPiece(_ pos: Int64, _ end: Int64, _ layout: MP4Layout?) -> Piece {
        guard let layout else { return Piece(start: pos, end: min(end, pos + chunk), real: true) }
        if let m = layout.mdat.first(where: { pos >= $0.offset && pos < $0.end }) {
            let limit = min(end, m.end)
            if let a = layout.audio(after: pos), a.offset < limit {
                if pos < a.offset { return Piece(start: pos, end: min(a.offset, limit, pos + 1 << 20), real: false) }
                return Piece(start: pos, end: min(a.end, limit, pos + chunk), real: true)
            }
            return Piece(start: pos, end: min(limit, pos + 1 << 20), real: false)
        }
        let nextMdat = layout.mdat.map(\.offset).filter { $0 > pos }.min() ?? end
        return Piece(start: pos, end: min(end, nextMdat, pos + chunk), real: true)
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) async {
        var pending: [(piece: Piece, task: Task<Data, Error>?)] = []
        defer { pending.forEach { $0.task?.cancel() } }
        do {
            let size = try await totalLength()
            if let info = request.contentInformationRequest {
                info.contentType = UTType(filenameExtension: url.pathExtension)?.identifier ?? UTType.mpeg4Movie.identifier
                info.contentLength = size
                info.isByteRangeAccessSupported = true
            }
            guard let data = request.dataRequest else { queue.async { request.finishLoading() }; return }
            let layout = await layout(size: size).value
            var offset = data.currentOffset
            let end = data.requestsAllDataToEndOfResource ? size : min(size, data.requestedOffset + Int64(data.requestedLength))
            var next = offset
            while offset < end {
                // A few pieces are fetched ahead.
                while pending.count < 6, next < end {
                    let piece = nextPiece(next, end, layout)
                    pending.append((piece, piece.real ? Task { [self] in try await get(piece.start, piece.end - 1) } : nil))
                    next = piece.end
                }
                let (piece, task) = pending.removeFirst()
                let bytes = try await task?.value ?? Data(count: Int(piece.end - piece.start))
                try Task.checkCancellation()
                guard bytes.count == Int(piece.end - piece.start) else { throw Refused() }
                queue.async { data.respond(with: bytes) }
                offset = piece.end
            }
            queue.async { request.finishLoading(); self.tasks[request] = nil }
        } catch is CancellationError {
        } catch {
            queue.async { request.finishLoading(with: error); self.tasks[request] = nil }
        }
    }
}
