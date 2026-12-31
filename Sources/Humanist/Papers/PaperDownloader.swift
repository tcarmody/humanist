import Foundation

/// Fetches lists and papers. arXiv asks programs for one request at a time,
/// three seconds apart, so everything from it waits in one line.
actor PaperDownloader {
    static let shared = PaperDownloader()

    struct Page: Sendable {
        var data: Data
        /// After redirects.
        var url: URL
        var status: Int
    }

    private let session: URLSession
    private let pause: Duration
    /// Pictures of a page being fetched follow each other sooner, as they
    /// do in a browser.
    private let picturePause: Duration
    private var last: Task<Void, Never>?
    private var nextStart = ContinuousClock.now

    init(
        session: URLSession? = nil, pause: Duration = .seconds(3),
        picturePause: Duration = .milliseconds(350)
    ) {
        if let session { self.session = session } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpAdditionalHeaders = ["User-Agent": "Humanist/1.0"]
            configuration.timeoutIntervalForRequest = 60
            self.session = URLSession(configuration: configuration)
        }
        self.pause = pause
        self.picturePause = picturePause
    }

    /// Any answer but an error from the server, "not found" included.
    func page(at url: URL, isPicture: Bool = false) async throws -> Page {
        guard url.host()?.hasSuffix("arxiv.org") == true else {
            return try await fetch(url)
        }
        let previous = last
        let task = Task { () throws -> Page in
            await previous?.value
            try Task.checkCancellation()
            let start = isPicture ? nextStart - (pause - picturePause) : nextStart
            try await Task.sleep(until: start, clock: .continuous)
            defer { nextStart = .now + pause }
            return try await fetch(url)
        }
        last = Task { _ = await task.result }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// The contents, where anything but success is an error.
    func data(at url: URL, isPicture: Bool = false) async throws -> Data {
        let page = try await page(at: url, isPicture: isPicture)
        guard page.status == 200 else {
            throw PaperError("\(url.host() ?? "The site") answered with error \(page.status).")
        }
        return page.data
    }

    private func fetch(_ url: URL) async throws -> Page {
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        let site = url.host() ?? "The site"
        if status == 429 || status == 503 {
            throw PaperError("\(site) is busy. Try again in a few minutes.")
        }
        if status >= 500 {
            throw PaperError("\(site) has a problem at the moment (error \(status)).")
        }
        return Page(data: data, url: response.url ?? url, status: status)
    }
}
