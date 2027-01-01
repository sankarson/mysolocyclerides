import SwiftUI
import UIKit

/// Downloads and decodes the site's images, sharing one download between everything
/// that wants the same image. Unlike AsyncImage, a download carries on when the view
/// that asked for it goes away, so turning pages quickly doesn't throw work away;
/// `cancel` drops the ones that are no longer worth finishing.
@MainActor
final class ImageStore {
    static let shared = ImageStore()

    private struct Download {
        let id = UUID()
        let task: Task<UIImage, Error>
    }

    private let images = NSCache<NSURL, UIImage>()
    private var downloads: [URL: Download] = [:]

    private init() {
        images.totalCostLimit = 200 << 20  // bytes of decoded pixels
    }

    func cached(_ url: URL) -> UIImage? {
        images.object(forKey: url as NSURL)
    }

    func image(for url: URL) async throws -> UIImage {
        if let image = cached(url) { return image }
        if let download = downloads[url] { return try await download.task.value }

        let download = Download(task: Task { try await Self.fetch(url) })
        downloads[url] = download
        defer {
            // A cancelled download may already have been replaced by a new one.
            if downloads[url]?.id == download.id { downloads[url] = nil }
        }
        let image = try await download.task.value
        images.setObject(image, forKey: url as NSURL,
                         cost: Int(image.size.width * image.scale * image.size.height * image.scale) * 4)
        return image
    }

    func cancel(_ urls: [URL]) {
        for url in urls {
            downloads.removeValue(forKey: url)?.task.cancel()
        }
    }

    private nonisolated static func fetch(_ url: URL) async throws -> UIImage {
        // The timeout is for a stalled connection: it restarts whenever data arrives.
        let request = URLRequest(url: url, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let image = UIImage(data: data) else {
            throw URLError(.badServerResponse)
        }
        // Decode here rather than on the main thread when the page is first drawn.
        return await image.byPreparingForDisplay() ?? image
    }
}

/// Like AsyncImage, but keeps retrying until the image loads or the view goes away.
/// `content` gets the image once it has loaded, and whether loading is in trouble.
struct RemoteImage<Content: View>: View {
    let url: URL
    /// How long the view must stay around before its download starts.
    var settle: Duration = .zero
    @ViewBuilder let content: (_ image: Image?, _ isStruggling: Bool) -> Content

    @State private var loaded: UIImage?
    @State private var failures = 0

    var body: some View {
        content((loaded ?? ImageStore.shared.cached(url)).map { Image(uiImage: $0) }, failures >= 3)
            .task(id: url) { await load() }
    }

    private func load() async {
        loaded = ImageStore.shared.cached(url)
        failures = 0
        if loaded == nil { try? await Task.sleep(for: settle) }

        while loaded == nil, !Task.isCancelled {
            do {
                loaded = try await ImageStore.shared.image(for: url)
            } catch {
                // Being cancelled (flipped past) isn't a failure, just try again if still here.
                let wasCancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                if !wasCancelled { failures += 1 }
                try? await Task.sleep(for: .seconds(min(pow(2, Double(max(failures - 1, 0))), 15)))
            }
        }
    }
}

/// A photobook page: shows its thumbnail straight away, then the full page once it arrives.
struct PageImage<Page: View>: View {
    let book: Book
    let page: Int
    let width: Int
    @ViewBuilder let content: (Image) -> Page

    var body: some View {
        RemoteImage(url: book.pageURL(page, width: width), settle: .milliseconds(120)) { image, isStruggling in
            if let image {
                content(image)
            } else {
                ZStack {
                    RemoteImage(url: book.thumbnailURL(page)) { thumbnail, _ in
                        if let thumbnail {
                            thumbnail.resizable().scaledToFit()
                        } else {
                            Color.clear
                        }
                    }
                    VStack(spacing: 12) {
                        ProgressView()
                        if isStruggling {
                            Label("Slow connection, still trying…", systemImage: "wifi.exclamationmark")
                                .font(.footnote)
                        }
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

extension Book {
    /// Gives the connection to `page`: stops downloading pages that have been flipped
    /// past, then, once `page` itself is in, fetches its neighbours so turning is instant.
    @MainActor
    func load(around page: Int, width: Int) async {
        let store = ImageStore.shared
        store.cancel((0..<pageCount)
            .filter { !(page - 1...page + 2).contains($0) }
            .map { pageURL($0, width: width) })

        try? await Task.sleep(for: .milliseconds(120))
        for index in [page, page + 1, page - 1, page + 2] where (0..<pageCount).contains(index) {
            if Task.isCancelled { return }
            _ = try? await store.image(for: pageURL(index, width: width))
        }
    }
}
