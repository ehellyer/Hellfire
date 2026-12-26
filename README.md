# Hellfire

**Hellfire** is a modular Swift package for network operations, background transfers, response caching, JSON handling and environment-based host configuration on iOS, iPadOS, tvOS, visionOS and macOS.

Hellfire 5 is written for the Swift 6 language mode: sessions, transfer managers, requests, responses and errors are `Sendable`, and the API is `async`/`await` with typed errors instead of delegates and completion callbacks.  Your models don't have to be `Sendable`, so SwiftData `@Model` classes work too.

**Requirements:** iOS / tvOS / visionOS / macOS 26 or later, Swift 6.2.

## Contents

- [Features](#-features)
- [Installation](#-installation)
- [Usage](#-usage)
  - [Configuring a session](#configuring-a-session)
  - [Authentication: injecting headers and refreshing tokens](#authentication-injecting-headers-and-refreshing-tokens)
  - [RESTful requests and responses](#restful-requests-and-responses)
  - [Raw data: images and PDFs](#raw-data-images-and-pdfs)
  - [Handling errors](#handling-errors)
  - [Disk caching](#disk-caching)
  - [Multipart form uploads](#multipart-form-uploads)
  - [Background uploads and downloads](#background-uploads-and-downloads)
  - [Network reachability](#network-reachability)
  - [JSON models and dates](#json-models-and-dates)
  - [Environments and hosts](#environments-and-hosts)
- [Storage locations](#-storage-locations)
- [Migrating from 4.x](#-migrating-from-4x)
- [Testing](#-testing)

## ✨ Features

### 📡 Network Layer
- **HellfireSession**: `Sendable` session with `data(for:)`, `decode(_:as:)` and `upload(multipart:to:)`.  Every non-2xx response throws `ServiceError` (status code, headers and body included).  Cancelling the calling `Task` cancels the request.
- **Hooks**: `RequestInterceptor` (auth, headers), `ResponseObserver` (logging, metrics) and `AuthenticationChallengeHandler` replace the old delegate.
- **NetworkMonitor**: `NWPathMonitor`-based `AsyncStream` of reachability updates.

### 📦 Background Transfers
- **BackgroundTransferManager**: uploads (file, `Data`, multipart) and downloads that continue while the app is suspended or terminated.
- **TransferTask**: `events` stream (progress, paused, resumed, completed) and `result()`.
- Resumable downloads (`pause()` / `resume()`), relaunch support (`reconnect()`, `setBackgroundEventsCompletionHandler`).
- Transfer bookkeeping is persisted in SQLite (WAL, schema-versioned, migrates Hellfire 4.x data).

### 💾 Disk Caching
- **DiskCacheStore**: TTL buckets (`CachePolicyType`) with size limits.  Keys cover method, URL, all headers, body and locale, so responses fetched with different credentials never share an entry.
- Supply your own `CacheStore` or pass `nil` to disable caching.

### 🧬 JSON Serialization
- **JSONSerializable**: `toJSONData()`, `toJSONString()`, `toJSONObject()`, `initialize(jsonData:)`.  Conforming types don't need to be `Sendable`, so structs and SwiftData `@Model` classes both work.
- **Per-model configuration**: override `static var coderConfiguration` to change the date strategy, key strategy (snake case) and output formatting.
- **Per-property dates**: `@DateCoding<YMD>`, `@OptionalDateCoding<ISO8601Fractional>`, `@LenientOptionalDateCoding<...>` with a built-in catalog.  All string formats use the POSIX locale, so parsing does not depend on device settings.

### 🌐 Environment Configuration
- **Host / HostGroup / HostRepository**: define environment-specific hosts (dev, staging, prod) and resolve them at runtime.

## 📦 Installation

```swift
.package(url: "https://github.com/ehellyer/Hellfire.git", from: "5.0.0")
```

## 🚀 Usage

All examples below compile against Hellfire 5 in the Swift 6 language mode.

### Configuring a session

Create one `HellfireSession` per backend and keep it for the life of the app.  The configuration is immutable, so the session can be shared freely across tasks and actors.

```swift
import Hellfire

enum Services {
    static let tokens = TokenStore()

    static let session = HellfireSession(configuration: .init(
        interceptors: [AuthInterceptor(tokens: tokens)],          // adds the Authorization header
        observers: [PrintingErrorObserver()],                     // logs every failure
        cacheStore: DiskCacheStore.makeDefault(configuration: DiskCacheConfiguration(policyMaxByteSize: [
            .hour: 20 * 1024 * 1024,
            .day: 100 * 1024 * 1024,
        ]))
    ))
}
```

`HellfireSession.shared` is available for simple apps; it uses the default configuration (default `User-Agent` and `Accept-Language` headers, and a disk cache in the platform caches directory).

### Authentication: injecting headers and refreshing tokens

A `RequestInterceptor` adapts every request before it is sent *and before the cache is consulted*.  Keep the token in an actor so reads and refreshes are safe from any task:

```swift
/// Holds the current access token and makes sure only one refresh runs at a time.
actor TokenStore {
    private var accessToken: String?
    private var refreshTask: Task<String, any Error>?

    init(accessToken: String? = nil) {
        self.accessToken = accessToken
    }

    func currentToken() -> String? {
        accessToken
    }

    /// Refreshes the token.  Concurrent callers share a single refresh request.
    func refresh() async throws -> String {
        if let refreshTask {
            return try await refreshTask.value
        }
        let task = Task { try await AuthAPI.refreshAccessToken() }
        refreshTask = task
        defer { refreshTask = nil }

        let token = try await task.value
        accessToken = token
        return token
    }
}

/// Adds `Authorization: Bearer <token>` to every request.
struct AuthInterceptor: RequestInterceptor {
    let tokens: TokenStore

    func adapt(_ urlRequest: URLRequest, for request: NetworkRequest) async throws -> URLRequest {
        var urlRequest = urlRequest
        if let token = await tokens.currentToken() {
            urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return urlRequest
    }
}
```

Throwing from `adapt` aborts the request with a `ServiceError` without touching the network.  For a fixed header (e.g. an API key) you can instead use `HellfireSession.Configuration(defaultHeaders:)`, or put it in `NetworkRequest(headers:)` for a single request.

**Refreshing on 401.** Hellfire does not retry automatically.  Wrap calls that need it with a small helper that refreshes once and retries; the interceptor picks up the new token on the retry:

```swift
/// Runs `operation`; on a 401 it refreshes the token once and retries.
func withTokenRefresh<T>(_ tokens: TokenStore,
                         _ operation: () async throws(ServiceError) -> T) async throws(ServiceError) -> T {
    do {
        return try await operation()
    } catch where error.statusCode == 401 {
        do {
            _ = try await tokens.refresh()
        } catch let refreshError {
            // Refresh failed: surface the original 401 with the refresh error attached.
            throw ServiceError(requestURL: error.requestURL,
                               error: refreshError,
                               statusCode: 401,
                               responseHeaders: error.responseHeaders,
                               responseBody: error.responseBody)
        }
        return try await operation()   // The interceptor now sends the new token.
    }
}
```

> Because the `Authorization` header is part of the cache key, responses cached for an old token are not served after a refresh or to a different user; they simply expire with their policy's TTL.

### RESTful requests and responses

Models conform to `JSONSerializable`.  `decode(_:as:)` returns a `JSONResponse<T>` (`value`, `statusCode`, `headers`, `isCached`); `data(for:)` returns a `DataResponse` with the raw `body`.

```swift
struct User: JSONSerializable, Identifiable {
    let id: Int
    var name: String
    var email: String
    @DateCoding<ISO8601> var createdAt: Date
}

struct NewUser: JSONSerializable {
    let name: String
    let email: String
}

struct UserPatch: JSONSerializable {
    var name: String?
    var email: String?
}

struct UserService: Sendable {
    let session: HellfireSession
    let tokens: TokenStore
    let baseURL: URL

    /// GET /users  (cached for an hour)
    func users() async throws(ServiceError) -> [User] {
        let request = NetworkRequest(url: baseURL.appending(path: "users"),
                                     method: .get,
                                     cachePolicyType: .hour)
        return try await withTokenRefresh(tokens) { () async throws(ServiceError) in
            try await session.decode(request, as: [User].self).value
        }
    }

    /// GET /users/{id}
    func user(id: Int) async throws(ServiceError) -> User {
        let request = NetworkRequest(url: baseURL.appending(path: "users/\(id)"), method: .get)
        return try await session.decode(request, as: User.self).value
    }

    /// POST /users  with a JSON body
    func create(_ newUser: NewUser) async throws -> User {
        let request = NetworkRequest(url: baseURL.appending(path: "users"),
                                     method: .post,
                                     body: try newUser.toJSONData(),
                                     headers: [.contentType.applicationJSON])
        return try await session.decode(request, as: User.self).value
    }

    /// PATCH /users/{id}  (nil properties are omitted from the JSON)
    func update(id: Int, _ patch: UserPatch) async throws -> User {
        let request = NetworkRequest(url: baseURL.appending(path: "users/\(id)"),
                                     method: .patch,
                                     body: try patch.toJSONData(),
                                     headers: [.contentType.applicationJSON])
        return try await session.decode(request, as: User.self).value
    }

    /// DELETE /users/{id}  (expects 204 No Content)
    func delete(id: Int) async throws(ServiceError) {
        let request = NetworkRequest(url: baseURL.appending(path: "users/\(id)"), method: .delete)
        _ = try await session.data(for: request)
    }
}
```

`NetworkRequest` also takes `timeoutInterval` (default 30 seconds).  Request headers override the session's default headers with the same name.  Use `codingUserInfo:` on `decode` to pass context to custom `init(from:)` implementations.

### Raw data: images and PDFs

For non-JSON payloads use `data(for:)`, which returns the body bytes untouched.  Everything else still applies: interceptors add auth, non-2xx responses throw `ServiceError`, and `cachePolicyType` caches the bytes on disk.

```swift
struct MediaService: Sendable {
    let session: HellfireSession
    let baseURL: URL

    /// GET an image.  Cached for a week, so scrolling back through a list doesn't refetch it.
    func imageData(path: String) async throws(ServiceError) -> Data {
        let request = NetworkRequest(url: baseURL.appending(path: path),
                                     method: .get,
                                     cachePolicyType: .week,
                                     headers: [HTTPHeader(name: "Accept", value: "image/*")])
        return try await session.data(for: request).body
    }

    /// GET a PDF, rejecting anything that isn't one (e.g. an HTML error page served with 200).
    func invoicePDF(id: Int) async throws(ServiceError) -> Data {
        let request = NetworkRequest(url: baseURL.appending(path: "invoices/\(id).pdf"),
                                     method: .get,
                                     timeoutInterval: 60,
                                     headers: [HTTPHeader(name: "Accept", value: "application/pdf")])
        let response = try await session.data(for: request)

        let contentType = response.headers
            .first { $0.name.caseInsensitiveCompare("Content-Type") == .orderedSame }?
            .value
        guard contentType?.hasPrefix("application/pdf") == true else {
            throw ServiceError(requestURL: request.url,
                               error: HellfireError.invalidResponse,
                               statusCode: response.statusCode,
                               responseHeaders: response.headers,
                               responseBody: response.body)
        }
        return response.body
    }
}
```

> Cached responses (`isCached == true`) carry no response headers, so only validate `Content-Type` on requests that aren't cached, or skip the check when `response.isCached` is `true`.

Turning the bytes into something useful:

```swift
import PDFKit

func showInvoice(service: MediaService, id: Int) async throws {
    let data = try await service.invoicePDF(id: id)

    // Render with PDFKit…
    let document = PDFDocument(data: data)
    print(document?.pageCount ?? 0)

    // …or save it for sharing / Quick Look.
    let fileURL = URL.temporaryDirectory.appending(component: "Invoice-\(id).pdf")
    try data.write(to: fileURL, options: .atomic)
}
```

A minimal remote image view backed by Hellfire's disk cache (iOS / visionOS):

```swift
struct RemoteImage: View {
    let path: String
    let service: MediaService
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                Image(systemName: "photo").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: path) {
            do throws(ServiceError) {
                let data = try await service.imageData(path: path)
                image = UIImage(data: data)
                failed = image == nil
            } catch {
                failed = !error.isRequestCancelled   // Scrolling away cancels the task; that isn't a failure.
            }
        }
    }
}
```

> Inside closures, write `do throws(ServiceError)` so the `catch` block's `error` is typed as `ServiceError`; a plain `do` infers `any Error` there.

`data(for:)` holds the whole body in memory.  For large files (videos, archives, big PDFs), or anything that should keep going if the app is suspended, use `BackgroundTransferManager.download(_:to:)`, which streams straight to disk and can be paused and resumed — see [Background uploads and downloads](#background-uploads-and-downloads).

### Handling errors

Every failure is a `ServiceError`: transport errors, cancellation, interceptor failures, non-2xx responses and decoding failures.  Because the methods use typed throws, `error` in a `catch` block is already a `ServiceError`:

```swift
func loadUsers(service: UserService) async -> String {
    do {
        let users = try await service.users()
        return "Loaded \(users.count) users"
    } catch {
        // `error` is `ServiceError`.
        if error.isRequestCancelled {
            return "Cancelled"
        }
        switch error.statusCode {
            case 404?:
                return "Not found"
            case .some(500...599):
                return "Server error: \(String(decoding: error.responseBody ?? Data(), as: UTF8.self))"
            case .some:
                return "HTTP error \(error.statusCode ?? 0)"
            case nil:
                break
        }
        if let decodingError = error.error as? JSONSerializableError.decodingError {
            return "Unexpected JSON: \(decodingError)"   // Includes the failing key path.
        }
        if let urlError = error.error as? URLError {
            return "Network error: \(urlError.code)"
        }
        return error.debugDescription
    }
}
```

| `ServiceError` property | Meaning |
|---|---|
| `statusCode` | HTTP status, or `nil` if no response was received |
| `responseBody` / `responseHeaders` | What the server sent back (e.g. a JSON error payload) |
| `error` | The underlying error: `URLError`, `HellfireError.httpStatus`, `JSONSerializableError.decodingError`, `HellfireError.multipartEncodingFailed`, or an interceptor's error |
| `isRequestCancelled` | `true` for task cancellation or `URLError.cancelled` |
| `debugDescription` | A multi-line summary for logs |

To report failures centrally (analytics, logging), add a `ResponseObserver`:

```swift
struct AnalyticsObserver: ResponseObserver {
    func didFail(_ error: ServiceError, for request: NetworkRequest) async {
        await Analytics.record(path: request.url.path(), status: error.statusCode)
    }
}
```

### Disk caching

Caching is opt-in per request through `cachePolicyType`.  Only successful (2xx) responses are stored, and `decode` only stores bodies that decode.

| Policy | TTL | Default max size |
|---|---|---|
| `.hour` | 1 hour | 50 MB |
| `.fourHours` | 4 hours | 100 MB |
| `.day` | 1 day | 250 MB |
| `.week` | 1 week | 500 MB |
| `.month` | ~1 month | 1 GB |
| `.untilSpaceNeeded` | ~1 year | 1 GB |
| `.doNotCache` (default) | — | — |

```swift
func cacheExamples(session: HellfireSession, url: URL) async throws {
    let request = NetworkRequest(url: url, method: .get, cachePolicyType: .day)

    let first = try await session.data(for: request)     // network, then stored
    let second = try await session.data(for: request)    // served from disk
    print(first.isCached, second.isCached)               // false true

    session.clearCache(policyType: .day)                 // one bucket
    session.clearCache()                                 // everything
}
```

- **Cache key**: method + URL + *all* request headers (after interceptors) + body bytes + locale.  Different credentials, `Accept` headers or bodies never share an entry.
- **Size limits**: when a bucket exceeds its maximum, the oldest entries are removed until it is at 75%.  Override sizes with `DiskCacheConfiguration(policyMaxByteSize:)`.
- **Turning caching off**: pass `cacheStore: nil` in the session configuration.
- **Custom stores**: conform to `CacheStore` (it must be thread-safe), e.g. an in-memory cache for previews and tests:

```swift
import Synchronization

final class MemoryCache: CacheStore {
    private let storage = Mutex<[String: Data]>([:])
    func store(_ data: Data, forKey key: String, policy: CachePolicyType) { storage.withLock { $0[key] = data } }
    func load(forKey key: String, policy: CachePolicyType) -> Data? { storage.withLock { $0[key] } }
    func clear(policy: CachePolicyType) { storage.withLock { $0.removeAll() } }
    func clearAll() { storage.withLock { $0.removeAll() } }
}
```

### Multipart form uploads

Build a `MultipartFormData` from fields, `Data` and files, then choose how to send it:

| | `HellfireSession.upload(multipart:to:)` | `BackgroundTransferManager.upload(multipart:to:)` |
|---|---|---|
| Use for | Small forms that need an immediate, typed response | Large files; uploads that must survive suspension |
| Runs while app is suspended | No | Yes |
| Result | `DataResponse` / `JSONResponse<T>` (`throws(ServiceError)`) | `TransferTask` with progress `events` and `result()` |

**Foreground upload with a decoded response:**

```swift
struct PhotoReceipt: JSONSerializable {
    let id: String
    let url: URL
}

func uploadAvatar(session: HellfireSession, imageData: Data, userID: Int, baseURL: URL) async throws(ServiceError) -> PhotoReceipt {
    let form = MultipartFormData()
    form.append(Data("\(userID)".utf8), withName: "userId")
    form.append(imageData, withName: "avatar", fileName: "avatar.jpg", mimeType: "image/jpeg")

    let request = NetworkRequest(url: baseURL.appending(path: "users/\(userID)/avatar"), method: .post)
    return try await session.upload(multipart: form, to: request, as: PhotoReceipt.self).value
}
```

**Background upload with progress:**

```swift
func uploadVideo(transfers: BackgroundTransferManager, videoURL: URL, baseURL: URL) async throws -> PhotoReceipt {
    let form = MultipartFormData()
    form.append(Data("Holiday".utf8), withName: "title")
    form.append(videoURL, withName: "video")   // File name and MIME type come from the URL.

    let task = try await transfers.upload(multipart: form,
                                          to: NetworkRequest(url: baseURL.appending(path: "videos"), method: .post))

    for await event in task.events {
        switch event {
            case .progress(let progress):
                print("Uploaded \(Int((progress.fractionCompleted ?? 0) * 100))%")
            case .completed(.failure(let error)):
                print("Upload failed: \(error.statusCode ?? 0)")
            case .completed(.success), .paused, .resumed:
                break
        }
    }

    let response = try await task.result().get()
    return try PhotoReceipt.initialize(jsonData: response.body)
}
```

Notes:
- Both paths stream the encoded form to a temporary file, so memory use stays small, and set `Content-Type: multipart/form-data; boundary=…` (replacing any `Content-Type` on the request).
- File parts are validated when appended; problems (missing file, directory, no extension) surface as `HellfireError.multipartEncodingFailed` when the upload starts.
- A form is **single use**: its parts are read from streams.  The `upload` methods take the form as `sending`, so the compiler stops you from reusing it after handing it off.

### Background uploads and downloads

Create one `BackgroundTransferManager` per background session identifier at launch, and keep it alive:

```swift
enum Transfers {
    static let identifier = "com.example.app.transfers"
    /// Create the manager at launch so it exists when the system relaunches the app for background events.
    static let manager = try! BackgroundTransferManager(configuration: .init(identifier: identifier))
}
```

Raw file uploads (e.g. to a presigned S3 URL) and resumable downloads:

```swift
func otherTransfers(transfers: BackgroundTransferManager, fileURL: URL, presignedURL: URL, downloadURL: URL, destination: URL) async throws {
    // Raw file upload, e.g. to a presigned S3 URL.
    let upload = try await transfers.upload(fileURL: fileURL, to: NetworkRequest(url: presignedURL, method: .put))
    _ = try await upload.result().get()

    // Resumable download.
    let download = try await transfers.download(NetworkRequest(url: downloadURL, method: .get), to: destination)
    try await download.pause()
    try await download.resume()
    let file = try await download.result().get().fileURL
    print(file as Any)
}
```

`upload(data:to:)` uploads in-memory `Data`.  The configuration also takes `interceptors` (e.g. the `AuthInterceptor` above), `defaultHeaders`, `isDiscretionary` and `allowsCellularAccess`.

**Relaunch and background events.**  Call `reconnect()` after launch to rebuild handles for transfers that were in flight (paused downloads become resumable; transfers the system no longer knows about finish with `TransferError.interrupted`).  Then forward the system's background events.

SwiftUI:

```swift
struct ExampleApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .task { _ = try? await Transfers.manager.reconnect() }
        }
        .backgroundTask(.urlSession(Transfers.identifier)) {
            // Keep the app awake until Hellfire has processed every delivered event.
            await withCheckedContinuation { continuation in
                Task { @MainActor in
                    Transfers.manager.setBackgroundEventsCompletionHandler {
                        continuation.resume()
                    }
                }
            }
        }
    }
}
```

UIKit:

```swift
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == Transfers.manager.identifier else { return }
        Transfers.manager.setBackgroundEventsCompletionHandler(completionHandler)
    }
}
```

### Network reachability

`NetworkMonitor.pathUpdates()` returns an `AsyncStream<NetworkPathStatus>`.  The first element is the current status; iteration continues with every change, and monitoring stops when the consuming task is cancelled.

| `NetworkPathStatus` property | Meaning |
|---|---|
| `isReachable` | The path can reach the network |
| `interface` | `.wifi`, `.cellular`, `.wiredEthernet`, `.other` or `.none` |
| `isExpensive` | Cellular or personal hotspot |
| `isConstrained` | Low Data Mode is on |

**Listening for changes:**

```swift
func logReachability() async {
    for await status in NetworkMonitor.pathUpdates() {
        print("Reachable: \(status.isReachable), interface: \(status.interface), expensive: \(status.isExpensive)")
    }
}
```

**Driving SwiftUI** with an `@Observable` model.  The `.task` modifier cancels monitoring when the view goes away:

```swift
@MainActor
@Observable
final class ConnectivityModel {
    private(set) var status: NetworkPathStatus?

    var isOffline: Bool { status?.isReachable == false }

    /// Call from `.task { await model.monitor() }`; monitoring stops when the view's task is cancelled.
    func monitor() async {
        for await status in NetworkMonitor.pathUpdates() {
            self.status = status
        }
    }
}

struct ContentView: View {
    @State private var connectivity = ConnectivityModel()

    var body: some View {
        VStack {
            if connectivity.isOffline {
                Label("You're offline", systemImage: "wifi.slash")
                    .padding()
                    .background(.yellow, in: .capsule)
            }
            Text("Content")
        }
        .task { await connectivity.monitor() }
    }
}
```

**Retrying when connectivity returns.**  Reachability explains *why* a request failed and *when* to retry; don't use it to block requests up front, because the request itself may be what brings a connection up.

```swift
/// Suspends until the network is reachable.
func waitForConnectivity() async {
    for await status in NetworkMonitor.pathUpdates() where status.isReachable {
        return
    }
}

/// Runs `operation`; if it fails because the device is offline, waits for connectivity and tries once more.
func retryingWhenOnline<T>(_ operation: () async throws(ServiceError) -> T) async throws(ServiceError) -> T {
    let offlineCodes: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed]
    do {
        return try await operation()
    } catch where (error.error as? URLError).map({ offlineCodes.contains($0.code) }) ?? false {
        await waitForConnectivity()
        return try await operation()
    }
}

func retryExample(service: UserService) async throws(ServiceError) -> [User] {
    try await retryingWhenOnline { () async throws(ServiceError) in
        try await service.users()
    }
}
```

Wrap the call site in a `Task` you keep a handle to (or use SwiftUI's `.task`) so a user leaving the screen cancels the wait.  Background transfers don't need this: the system already waits for connectivity before running them.

### JSON models and dates

```swift
struct Event: JSONSerializable {
    let title: String
    @DateCoding<YMD> var day: Date                               // "2024-05-01"
    @OptionalDateCoding<ISO8601Fractional> var updatedAt: Date?  // missing or null -> nil; malformed -> throws
    @LenientOptionalDateCoding<RFC1123> var expires: Date?       // malformed -> nil
}

// A custom format in one line
enum DayMonthYear: DateFormat { static let strategy = DateCodingStrategy.format("dd/MM/yyyy") }

// Per-model defaults for un-wrapped Date properties and keys
struct Ticket: JSONSerializable {
    static var coderConfiguration: JSONCoderConfiguration {
        JSONCoderConfiguration(dateStrategy: .millisecondsSince1970, keyStrategy: .snakeCase)
    }
    let issuedAt: Date      // "issued_at": 1714571100000
    let seatNumber: Int     // "seat_number": 12
}
```

Built-in formats: `ISO8601`, `ISO8601Fractional`, `ISO8601Milliseconds`, `ISO8601NoTimeZone`, `YMD`, `RFC1123`, `EpochSeconds`, `EpochMilliseconds`, `HellfireDefaultDate`.  `DateCodingStrategy.firstMatching([...])` decodes with the first strategy that matches.

**SwiftData models.**  `JSONSerializable` does not require `Sendable`, so `@Model` classes can conform and be decoded straight from a response.  `decode(_:as:)` returns its result as `sending`, which hands the freshly decoded objects to your actor (e.g. the main actor) without a `Sendable` requirement.  `@Model` doesn't synthesize `Codable`, so implement it yourself:

```swift
@Model
final class Article: JSONSerializable {
    var id: Int
    var title: String
    var publishedAt: Date

    enum CodingKeys: String, CodingKey { case id, title, publishedAt }

    required init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.publishedAt = try container.decode(Date.self, forKey: .publishedAt)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(publishedAt, forKey: .publishedAt)
    }
}

@MainActor
func syncArticles(session: HellfireSession, context: ModelContext, url: URL) async throws {
    let articles = try await session.decode(NetworkRequest(url: url, method: .get), as: [Article].self).value
    articles.forEach(context.insert)
    try context.save()
}
```

### Environments and hosts

> **Name clashes:** in files that import SwiftUI, `Environment` is ambiguous with SwiftUI's property wrapper, and on macOS `Host` is ambiguous with Foundation's `Host`.  Qualify them as `Hellfire.Environment` and `Hellfire.Host`.

Host groups are identified by `HostGroupId`, a strongly typed identifier.  Declare your groups once in an extension so each identifier's string lives in a single place:

```swift
extension HostGroupId {
    static let userService: HostGroupId = "UserService"
}

enum API {
    static let development = Hellfire.Environment(id: "dev", description: "Development")
    static let production = Hellfire.Environment(id: "prod", description: "Production")

    static func makeHosts() throws -> HostRepository {
        var hosts = try HostRepository(environments: [development, production])
        var users = try HostGroup(id: .userService, environments: hosts.environments)
        try users.add(Hellfire.Host(protocol: .https, host: "dev-api.example.com", hostPath: "v1"), for: development)
        try users.add(Hellfire.Host(protocol: .https, host: "api.example.com", hostPath: "v1"), for: production)
        try hosts.add(hostGroup: users)
        return hosts
    }

    static var current: Hellfire.Environment {
#if DEBUG
        development
#else
        production
#endif
    }

    // Usage: try API.baseURL(for: .userService)
    static func baseURL(for group: HostGroupId) throws -> URL {
        try makeHosts().resolveHost(in: group, for: current).baseURL
    }
}
```

`Host` is validated when it is created and when it is decoded, so an existing `Host` always has a well-formed `baseURL`.  The initializer throws `HostError` if the host isn't a valid host name, IPv4 address or bracketed IPv6 address (no scheme, port or path), if the port is outside `1...65535`, or if a path segment is `.`/`..` or contains characters not allowed in a URL path (whitespace, `?`, `#`, `%`, non-ASCII).  Host paths are normalized, so `"/api//v1/"` and `"api/v1"` are equivalent.

The repository enforces the same rules whether you build it in code or decode it from JSON:

- `Environment` and `HostGroupId` identifiers can't be empty or whitespace-only.  Environments are compared by `id` only, so `Environment(id: "prod")` matches `Environment(id: "prod", description: "Production")`.
- Environment lists can't contain the same `id` twice (`HostRepositoryError.duplicateEnvironment`).
- Host group ids are unique within a repository (`.hostGroupAlreadyExists`), and a group may only use the repository's environments (`.environmentNotInRepository`).
- `resolveHost(in:for:)` throws `.groupNotFound`, `.invalidEnvironment` (the group doesn't declare that environment), or `.hostNotConfigured` (it does, but no host has been added for it).

## 🗂 Storage locations

| Data | iOS / visionOS / macOS | tvOS |
|---|---|---|
| Transfer database | `Application Support/Hellfire/<bundle id>/Transfers/` (excluded from backup) | `Caches/Hellfire/<bundle id>/Transfers/` |
| Upload bodies, staged downloads, resume data | `Caches/Hellfire/<bundle id>/TransferFiles/` | same |
| Response cache | `Caches/Hellfire/<bundle id>/DiskCache/` | same |

tvOS has no persistent local storage, so everything lives in `Caches`.  If the system purges the transfer database, Hellfire recreates it and `reconnect()` rebuilds transfers from the tasks the system still knows about.

## 🔁 Migrating from 4.x

| 4.x | 5.0 |
|---|---|
| `SessionInterface.sharedInstance` | `HellfireSession.shared` or your own `HellfireSession` |
| `execute(_:completion:)` / `execute(_:) async` | `data(for:)` / `decode(_:as:)` (non-2xx now always throws) |
| `HellfireSessionDelegate.headerCollection(forRequest:)` | `RequestInterceptor` |
| `HellfireSessionDelegate.responseHeaders(...)`, `serviceErrorHandler` | `ResponseObserver` (`PrintingErrorObserver` replaces the default handler) |
| `executeUpload(_ MultipartRequest)` + delegate callbacks | `HellfireSession.upload(multipart:to:)` (foreground) or `BackgroundTransferManager.upload(multipart:to:)` + `TransferTask.events` |
| `JSONSerializableResponse.jsonObject` | `JSONResponse.value` |
| `RequestResult` / `JSONSerializableResult` | `throws(ServiceError)` |
| `@CodingUses<YearMonthDayFormatter>` | `@DateCoding<YMD>` |
| `@OptionalCoding<CodingUses<ISO8601DateStaticCodable>>` | `@OptionalDateCoding<ISO8601>` |
| `@OptionalCoding<CodingUses<ISO8601NoTZCodable>>` | `@OptionalDateCoding<ISO8601NoTimeZone>` |
| `NetworkReachabilityManager` | `NetworkMonitor.pathUpdates()` |

Behavior changes to be aware of:
- A malformed value in an `@OptionalDateCoding` property now throws.  Use `@LenientOptionalDateCoding` for the old behavior.
- Default `Date` encoding is still `yyyy-MM-dd'T'HH:mm:ssZ` but always in UTC; decoding also accepts any ISO 8601 variant.
- Pending 4.x uploads tracked in `Documents/<app>/HellfireMetaData.sqlite` are migrated by a manager using the 4.x identifier `Hellfire.BackgroundUrlSession`.

## 🧪 Testing

The test suite uses Swift Testing and runs without network access (requests are served by a stub `URLProtocol`):

```sh
swift test
```
