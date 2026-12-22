import Foundation

/// Gets the current public prices. Asked only after the user has turned on price updates.
public protocol PriceDownloading: Sendable {
  func download() async throws -> OnlinePrices
}

/// Plain downloads of two public files. Nothing about this Mac or its usage is sent: no identifiers,
/// cookies or parameters. The second list is asked only when the first fails.
public struct PublicPriceDownload: PriceDownloading {
  private static let lists = [
    ("LiteLLM", "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"),
    ("models.dev", "https://models.dev/api.json"),
  ]

  public init() {}

  public func download() async throws -> OnlinePrices {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = 20
    configuration.timeoutIntervalForResource = 90
    configuration.httpAdditionalHeaders = ["User-Agent": "price-list", "Accept": "application/json", "Accept-Language": "en"]
    let session = URLSession(configuration: configuration, delegate: SameHostOnly(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var failure: any Error = UsageFailure.invalidPrices
    for (name, address) in Self.lists {
      do {
        let (file, response) = try await session.download(from: URL(string: address)!)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
          (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) < 40_000_000
        else { throw UsageFailure.invalidPrices }
        let now = Date()
        return OnlinePrices(fetched: now, provider: name, entries: try PriceFeed.parse(Data(contentsOf: file), checked: now))
      } catch {
        try Task.checkCancellation()
        failure = error
      }
    }
    throw failure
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
