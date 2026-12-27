import Foundation

/// Gets the current public prices. Asked only after the user has turned on price updates.
public protocol PriceDownloading: Sendable {
  func download() async throws -> OnlinePrices
  /// The project's own signed package as it was delivered; nil as long as none is published.
  func package() async throws -> Data?
}
extension PriceDownloading {
  public func package() async throws -> Data? { nil }
}

/// Plain downloads of whole public files, always the same ones. Nothing about this Mac or its usage is
/// sent: no identifiers, cookies or parameters, and no hint at which models are in use.
public struct PublicPriceDownload: PriceDownloading {
  private static let lists = [
    ("LiteLLM", "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"),
    ("models.dev", "https://models.dev/api.json"),
  ]

  public init() {}

  /// Both lists, so that each can check the other. One alone will do when the other cannot be had.
  public func download() async throws -> OnlinePrices {
    let session = Self.session()
    defer { session.finishTasksAndInvalidate() }
    @Sendable func list(_ name: String, _ address: String) async throws -> OnlinePrices {
      let data = try await Self.file(address, 40_000_000, session), now = Date()
      return OnlinePrices(fetched: now, provider: name, entries: try PriceFeed.parse(data, checked: now))
    }
    async let first = list(Self.lists[0].0, Self.lists[0].1), second = list(Self.lists[1].0, Self.lists[1].1)
    switch (try? await first, try? await second) {
    case (let a?, let b?): return a.merged(with: b)
    case (let one?, nil), (nil, let one?): return one
    case (nil, nil): throw UsageFailure.invalidPrices
    }
  }

  public func package() async throws -> Data? {
    guard let channel = PricePackage.channel else { return nil }
    let session = Self.session()
    defer { session.finishTasksAndInvalidate() }
    return try await Self.file(channel.address.absoluteString, 4_000_000, session)
  }

  private static func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = 20
    configuration.timeoutIntervalForResource = 90
    configuration.httpAdditionalHeaders = ["User-Agent": "price-list", "Accept": "application/json", "Accept-Language": "en"]
    return URLSession(configuration: configuration, delegate: SameHostOnly(), delegateQueue: nil)
  }

  private static func file(_ address: String, _ limit: Int, _ session: URLSession) async throws -> Data {
    let (file, response) = try await session.download(from: URL(string: address)!)
    defer { try? FileManager.default.removeItem(at: file) }
    guard (response as? HTTPURLResponse)?.statusCode == 200, (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) < limit
    else { throw UsageFailure.invalidPrices }
    return try Data(contentsOf: file)
  }

  private final class SameHostOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest
    ) async -> URLRequest? {
      request.url?.scheme == "https" && request.url?.host == task.originalRequest?.url?.host ? request : nil
    }
  }
}

/// Isolated runs read a sample list from their own data folder and never use the network.
struct SamplePriceDownload: PriceDownloading {
  var file: URL

  func download() async throws -> OnlinePrices {
    let now = Date()
    return OnlinePrices(fetched: now, provider: "Sample", entries: try PriceFeed.parse(Data(contentsOf: file), checked: now))
  }
}
