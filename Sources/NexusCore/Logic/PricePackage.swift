import CryptoKit
import Foundation

/// A price table that the project's own price job has built from official pages and signed
/// (`Scripts/prices`). The signature covers the payload byte for byte, so it does not matter who
/// delivers the file.
struct PricePackage: Codable, Sendable {
  var format = 1
  /// A `PriceRegistry` as JSON.
  var payload: Data
  var signature: Data

  struct Channel: Sendable {
    let address: URL
    /// Ed25519 public key, 32 bytes.
    let key: Data
  }
  /// Nil until packages are published. The steps are in `Scripts/prices/README.md`.
  static let channel: Channel? = nil

  /// The table inside. Refuses a wrong signature, damaged content, a table older than the one already
  /// here, one from the future, and one that has lost much of what the last one knew.
  static func open(_ file: Data, key: Data, after earlier: PriceRegistry? = nil, now: Date = .now) throws -> PriceRegistry {
    guard file.count < 4_000_000, let package = try? JSONDecoder().decode(Self.self, from: file), package.format == 1,
      let signer = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
      signer.isValidSignature(package.signature, for: package.payload)
    else { throw UsageFailure.invalidPrices }
    let table = try PriceRegistry.decode(package.payload)
    guard let serial = table.serial, serial >= earlier?.serial ?? 0, Double(serial) < now.timeIntervalSince1970 + 2 * 86_400 else {
      throw UsageFailure.invalidPrices
    }
    if let earlier {
      let models = Set(table.entries.map(\.key)), before = earlier.entries.map(\.key)
      guard before.filter(models.contains).count * 2 >= before.count else { throw UsageFailure.invalidPrices }
    }
    return table.continuing(earlier)
  }
}
