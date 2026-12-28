import Foundation

// MARK: - Capacities API 2.0 Errors & DTOs

public enum CapacitiesAPIError: Error, LocalizedError, Equatable {
  case missingToken
  case keychainError(OSStatus)
  case invalidURL
  case unauthorized
  case forbidden(String)
  case rateLimited(retryAfterSeconds: Int)
  case notFound
  case httpError(statusCode: Int, detail: String)
  case decodingError(String)
  case networkError(String)

  public var errorDescription: String? {
    switch self {
    case .missingToken:
      return "Add your Capacities API token in Settings to sync."
    case .keychainError(let status):
      return "macOS Keychain error (\(status))."
    case .invalidURL:
      return "Could not construct Capacities API request URL."
    case .unauthorized:
      return "Capacities rejected the API token (401). Generate a fresh token in Capacities → Settings → Capacities API."
    case .forbidden(let detail):
      return detail.isEmpty
        ? "Capacities denied access (403). Verify your API token has the required permissions."
        : "Capacities denied access (403): \(detail)"
    case .rateLimited(let seconds):
      return "Capacities rate limit reached (429). Wait \(seconds)s and retry."
    case .notFound:
      return "That object no longer exists in Capacities (404)."
    case .httpError(let code, let detail):
      return "Capacities API error (\(code)): \(detail)"
    case .decodingError(let detail):
      return "Unexpected Capacities API response: \(detail)"
    case .networkError(let detail):
      return "Offline or network unreachable: \(detail)"
    }
  }
}

public struct CapacitiesSpace: Equatable, Hashable, Codable, Sendable {
  public let id: String
  public let title: String
  public var lastFullSyncISO: String?
  public var lastDeltaSyncISO: String?

  public init(id: String, title: String, lastFullSyncISO: String? = nil, lastDeltaSyncISO: String? = nil) {
    self.id = id
    self.title = title
    self.lastFullSyncISO = lastFullSyncISO
    self.lastDeltaSyncISO = lastDeltaSyncISO
  }
}

public struct CapacitiesCollectionRef: Equatable, Hashable, Codable, Sendable {
  public let id: String
  public let title: String

  public init(id: String, title: String) {
    self.id = id
    self.title = title
  }
}

public struct CapacitiesStructure: Identifiable, Equatable, Hashable, Codable, Sendable {
  public let id: String
  public let title: String
  public let pluralName: String
  public let collections: [CapacitiesCollectionRef]

  public init(
    id: String,
    title: String,
    pluralName: String,
    collections: [CapacitiesCollectionRef] = []
  ) {
    self.id = id
    self.title = title
    self.pluralName = pluralName
    self.collections = collections
  }

  /// Internal system structures that aren't user knowledge notes.
  public var isSystemMetaStructure: Bool {
    let skip: Set<String> = [
      "RootSpace", "User", "UserPersonal", "RootDatabase",
      "RootStructure", "RootEntity", "RootBlocksTemplate",
      "RootTag", "UtilDate",
    ]
    return skip.contains(id)
  }
}

public struct CapacitiesObjectSummary: Equatable, Hashable, Codable, Sendable {
  public let id: String
  public let structureId: String
  public let title: String

  public init(id: String, structureId: String, title: String) {
    self.id = id
    self.structureId = structureId
    self.title = title
  }
}

public struct CapacitiesPagedObjects: Decodable, Sendable {
  public let results: [CapacitiesObjectSummary]
  public let nextCursor: String?
  public let hasMore: Bool
}

public struct CapacitiesMarkdownResponse: Decodable, Sendable {
  public let id: String
  public let structureId: String
  public let markdown: String
}

public struct CapacitiesCreatedObject: Decodable, Sendable {
  public let id: String
  public let structureId: String
}

// MARK: - Zero-Dependency Native URLSession Client (OpenAPI 1.0.0)

public final class CapacitiesAPIClient: Sendable {
  public let baseURL: URL
  private let token: String
  private let session: URLSession

  public init(
    token: String,
    baseURL: URL = URL(string: "https://api.capacities.io")!,
    session: URLSession = .shared
  ) {
    self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
    self.baseURL = baseURL
    self.session = session
  }

  // MARK: - Read Endpoints

  public func fetchSpace() async throws -> CapacitiesSpace {
    struct SpaceResp: Decodable {
      let id: String
      let title: String
    }
    let resp: SpaceResp = try await request(method: "GET", path: "/space")
    return CapacitiesSpace(id: resp.id, title: resp.title)
  }

  public func fetchStructures() async throws -> [CapacitiesStructure] {
    struct ColDTO: Decodable {
      let id: String
      let title: String
    }
    struct StructDTO: Decodable {
      let id: String
      let title: String
      let pluralName: String?
      let collections: [ColDTO]?
    }
    struct Resp: Decodable {
      let structures: [StructDTO]
    }
    let resp: Resp = try await request(method: "GET", path: "/space/structures")
    return resp.structures.map { s in
      CapacitiesStructure(
        id: s.id,
        title: s.title,
        pluralName: s.pluralName ?? s.title,
        collections: (s.collections ?? []).map { CapacitiesCollectionRef(id: $0.id, title: $0.title) }
      )
    }
  }

  public func listObjects(
    structureId: String,
    cursor: String? = nil,
    pageSize: Int = 100
  ) async throws -> CapacitiesPagedObjects {
    var items = [
      URLQueryItem(name: "id", value: structureId),
      URLQueryItem(name: "pageSize", value: String(min(100, max(1, pageSize)))),
    ]
    if let cursor, !cursor.isEmpty {
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }
    return try await request(method: "GET", path: "/objects/structure", query: items)
  }

  public func listObjectsInCollection(
    collectionId: String,
    cursor: String? = nil,
    pageSize: Int = 100
  ) async throws -> CapacitiesPagedObjects {
    var items = [
      URLQueryItem(name: "id", value: collectionId),
      URLQueryItem(name: "pageSize", value: String(min(100, max(1, pageSize)))),
    ]
    if let cursor, !cursor.isEmpty {
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }
    return try await request(method: "GET", path: "/objects/collection", query: items)
  }

  public func listObjectsModifiedSince(
    fromISO: String,
    mode: String = "lastUpdated",
    cursor: String? = nil,
    pageSize: Int = 100
  ) async throws -> CapacitiesPagedObjects {
    var items = [
      URLQueryItem(name: "mode", value: mode),
      URLQueryItem(name: "range[from]", value: fromISO),
      URLQueryItem(name: "pageSize", value: String(min(100, max(1, pageSize)))),
    ]
    if let cursor, !cursor.isEmpty {
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }
    return try await request(method: "GET", path: "/objects/time", query: items)
  }

  public func fetchObjectMarkdown(id: String) async throws -> CapacitiesMarkdownResponse {
    try await request(
      method: "GET",
      path: "/object/markdown",
      query: [URLQueryItem(name: "id", value: id)]
    )
  }

  public func fetchBacklinks(
    id: String,
    cursor: String? = nil,
    pageSize: Int = 100
  ) async throws -> CapacitiesPagedObjects {
    var items = [
      URLQueryItem(name: "id", value: id),
      URLQueryItem(name: "pageSize", value: String(min(100, max(1, pageSize)))),
    ]
    if let cursor, !cursor.isEmpty {
      items.append(URLQueryItem(name: "cursor", value: cursor))
    }
    return try await request(method: "GET", path: "/objects/backlinks", query: items)
  }

  // MARK: - Write Endpoints (Idempotent & Exact-UUID)

  public func createObjectMarkdown(
    structureId: String,
    markdown: String,
    idempotencyKey: String
  ) async throws -> CapacitiesCreatedObject {
    struct Body: Encodable {
      let structureId: String
      let markdown: String
    }
    return try await request(
      method: "POST",
      path: "/object/markdown",
      body: Body(structureId: structureId, markdown: markdown),
      idempotencyKey: idempotencyKey
    )
  }

  public func appendBlocksMarkdown(
    objectId: String,
    markdown: String,
    idempotencyKey: String
  ) async throws {
    struct Body: Encodable {
      let id: String
      let markdown: String
    }
    try await requestNoDecode(
      method: "POST",
      path: "/blocks/append",
      body: Body(id: objectId, markdown: markdown),
      idempotencyKey: idempotencyKey
    )
  }

  public func appendToDailyNote(
    dateISO: String?,
    markdown: String,
    noTimeStamp: Bool = false,
    idempotencyKey: String
  ) async throws {
    struct Body: Encodable {
      let date: String?
      let noTimeStamp: Bool
      let markdown: String
    }
    try await requestNoDecode(
      method: "POST",
      path: "/blocks/daily-note/append",
      body: Body(date: dateISO, noTimeStamp: noTimeStamp, markdown: markdown),
      idempotencyKey: idempotencyKey
    )
  }

  public func markDailyNoteReviewed(objectId: String) async throws {
    struct BoolVal: Encodable { let value: Bool }
    struct BoolProp: Encodable {
      let type = "boolean"
      let boolean: BoolVal
    }
    struct Body: Encodable {
      let id: String
      let properties: [String: BoolProp]
    }
    try await requestNoDecode(
      method: "PATCH",
      path: "/object",
      body: Body(id: objectId, properties: ["reviewed": BoolProp(boolean: BoolVal(value: true))])
    )
  }

  public func deleteObject(id: String, hardDelete: Bool = false) async throws {
    let query = [
      URLQueryItem(name: "id", value: id),
      URLQueryItem(name: "hardDelete", value: hardDelete ? "true" : "false"),
    ]
    try await requestNoDecode(method: "DELETE", path: "/object", query: query)
  }

  // MARK: - Core HTTP Engine with Polite Rate-Limit Handling

  private func request<T: Decodable>(
    method: String,
    path: String,
    query: [URLQueryItem] = [],
    bodyData: Data? = nil,
    idempotencyKey: String? = nil
  ) async throws -> T {
    let data = try await performRaw(
      method: method,
      path: path,
      query: query,
      bodyData: bodyData,
      idempotencyKey: idempotencyKey
    )
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch {
      throw CapacitiesAPIError.decodingError(error.localizedDescription)
    }
  }

  private func request<T: Decodable, B: Encodable>(
    method: String,
    path: String,
    query: [URLQueryItem] = [],
    body: B,
    idempotencyKey: String? = nil
  ) async throws -> T {
    let encoded = try JSONEncoder().encode(body)
    return try await request(
      method: method,
      path: path,
      query: query,
      bodyData: encoded,
      idempotencyKey: idempotencyKey
    )
  }

  private func requestNoDecode<B: Encodable>(
    method: String,
    path: String,
    query: [URLQueryItem] = [],
    body: B,
    idempotencyKey: String? = nil
  ) async throws {
    let encoded = try JSONEncoder().encode(body)
    _ = try await performRaw(
      method: method,
      path: path,
      query: query,
      bodyData: encoded,
      idempotencyKey: idempotencyKey
    )
  }

  private func requestNoDecode(
    method: String,
    path: String,
    query: [URLQueryItem] = [],
    idempotencyKey: String? = nil
  ) async throws {
    _ = try await performRaw(
      method: method,
      path: path,
      query: query,
      bodyData: nil,
      idempotencyKey: idempotencyKey
    )
  }

  private func performRaw(
    method: String,
    path: String,
    query: [URLQueryItem],
    bodyData: Data?,
    idempotencyKey: String?
  ) async throws -> Data {
    guard !token.isEmpty else { throw CapacitiesAPIError.missingToken }

    guard var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
      throw CapacitiesAPIError.invalidURL
    }
    if !query.isEmpty {
      comps.queryItems = query
    }
    guard let url = comps.url else { throw CapacitiesAPIError.invalidURL }

    var req = URLRequest(url: url)
    req.httpMethod = method
    req.timeoutInterval = 30
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    if let idempotencyKey {
      req.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
    }
    if let bodyData {
      req.httpBody = bodyData
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }

    var attempt = 0
    while true {
      try Task.checkCancellation()
      let data: Data
      let response: URLResponse
      do {
        (data, response) = try await session.data(for: req)
      } catch is CancellationError {
        throw CancellationError()
      } catch let urlError as URLError where urlError.code == .cancelled {
        throw CancellationError()
      } catch {
        throw CapacitiesAPIError.networkError(error.localizedDescription)
      }

      guard let http = response as? HTTPURLResponse else {
        throw CapacitiesAPIError.networkError("Non-HTTP response")
      }

      switch http.statusCode {
      case 200..<300:
        return data
      case 401:
        throw CapacitiesAPIError.unauthorized
      case 403:
        let detail = extractErrorDetail(from: data) ?? ""
        throw CapacitiesAPIError.forbidden(detail)
      case 404:
        throw CapacitiesAPIError.notFound
      case 429:
        let retrySeconds = Self.parseRetryAfterSeconds(from: http.value(forHTTPHeaderField: "Retry-After"))
        let waitSec = max(2, retrySeconds ?? (attempt == 0 ? 5 : 15))
        if attempt < 2 && waitSec <= 65 {
          attempt += 1
          try await Task.sleep(for: .seconds(waitSec))
          continue
        }
        throw CapacitiesAPIError.rateLimited(retryAfterSeconds: waitSec)
      case 503 where attempt < 1:
        attempt += 1
        try await Task.sleep(for: .seconds(2))
        continue
      default:
        let detail = extractErrorDetail(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        throw CapacitiesAPIError.httpError(statusCode: http.statusCode, detail: detail)
      }
    }
  }

  private static func parseRetryAfterSeconds(from header: String?) -> Int? {
    guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    if let intVal = Int(raw) {
      return max(0, intVal)
    }
    if let doubleVal = Double(raw) {
      return max(0, Int(ceil(doubleVal)))
    }
    let formats = [
      "EEE, dd MMM yyyy HH:mm:ss zzz",
      "EEEE, dd-MMM-yy HH:mm:ss zzz",
      "EEE MMM d HH:mm:ss yyyy",
    ]
    let locale = Locale(identifier: "en_US_POSIX")
    let gmt = TimeZone(secondsFromGMT: 0)
    for format in formats {
      let df = DateFormatter()
      df.locale = locale
      df.timeZone = gmt
      df.dateFormat = format
      if let date = df.date(from: raw) {
        return max(0, Int(ceil(date.timeIntervalSinceNow)))
      }
    }
    return nil
  }

  private func extractErrorDetail(from data: Data) -> String? {
    guard !data.isEmpty else { return nil }
    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      if let msg = obj["message"] as? String { return msg }
      if let err = obj["error"] as? String { return err }
      if let errObj = obj["error"] as? [String: Any], let msg = errObj["message"] as? String { return msg }
    }
    return String(data: data, encoding: .utf8).map { String($0.prefix(160)) }
  }
}
