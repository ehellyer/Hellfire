# Hellfire

**Hellfire** is a modular Swift package for network operations, background transfers, response caching, JSON handling and environment-based host configuration on iOS, iPadOS, tvOS, visionOS and macOS.

Hellfire 5 is written for the Swift 6 language mode: every public type is `Sendable`, the API is `async`/`await` with typed errors, and there are no delegates or completion handlers.

**Requirements:** iOS / tvOS / visionOS / macOS 26 or later, Swift 6.2.

## ✨ Features

### 📡 Network Layer
- **HellfireSession**: `Sendable` session with `data(for:)` and `decode(_:as:)`.  Every non-2xx response throws `ServiceError` (status code, headers and body included).  Cancelling the calling `Task` cancels the request.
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
- **JSONSerializable**: `toJSONData()`, `toJSONString()`, `toJSONObject()`, `initialize(jsonData:)`.
- **Per-model configuration**: override `static var coderConfiguration` to change the date strategy, key strategy (snake case) and output formatting.
- **Per-property dates**: `@DateCoding<YMD>`, `@OptionalDateCoding<ISO8601Fractional>`, `@LenientOptionalDateCoding<...>` with a built-in catalog (`ISO8601`, `ISO8601Fractional`, `ISO8601Milliseconds`, `ISO8601NoTimeZone`, `YMD`, `RFC1123`, `EpochSeconds`, `EpochMilliseconds`).  All string formats use the POSIX locale, so parsing does not depend on device settings.

### 🌐 Environment Configuration
- **Host / HostGroup / HostRepository**: define environment-specific hosts (dev, staging, prod) and resolve them at runtime.

## 🚀 Usage

```swift
import Hellfire

// Requests
let session = HellfireSession(configuration: .init(interceptors: [AuthInterceptor()]))
let request = NetworkRequest(url: url, method: .get, cachePolicyType: .hour)
do {
    let users = try await session.decode(request, as: [User].self).value
} catch {
    print(error.statusCode as Any, error.debugDescription)   // error is ServiceError
}

// Models
struct User: JSONSerializable {
    let name: String
    @DateCoding<YMD> var birthday: Date
    @OptionalDateCoding<ISO8601Fractional> var lastSeen: Date?
}

// A custom date format in one line
enum DayMonthYear: DateFormat { static let strategy = DateCodingStrategy.format("dd/MM/yyyy") }

// Background transfers
let transfers = try BackgroundTransferManager(configuration: .init(identifier: "com.example.app.transfers"))
try await transfers.reconnect()                       // after launch
let task = try await transfers.download(request, to: destinationURL)
for await event in task.events {
    if case .progress(let progress) = event { print(progress.fractionCompleted ?? 0) }
}
```

Forward background session events from your app delegate:

```swift
func application(_ application: UIApplication,
                 handleEventsForBackgroundURLSession identifier: String,
                 completionHandler: @escaping () -> Void) {
    guard identifier == transfers.identifier else { return }
    transfers.setBackgroundEventsCompletionHandler(completionHandler)
}
```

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
| `executeUpload(_ MultipartRequest)` + delegate callbacks | `BackgroundTransferManager.upload(multipart:to:)` + `TransferTask.events` |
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

## 📦 Installation

```swift
.package(url: "https://github.com/ehellyer/HellfireSwiftPackage.git", from: "5.0.0")
```
