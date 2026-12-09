//
//  DiskCacheStoreTests.swift
//  Hellfire
//
//  Created by Ed Hellyer on 6/16/25.
//

import Foundation
import Testing
@testable import Hellfire

@Suite("DiskCacheStore")
struct DiskCacheStoreTests {

    private func makeStore(_ configuration: DiskCacheConfiguration = DiskCacheConfiguration()) throws -> (DiskCacheStore, URL) {
        let root = try makeTemporaryDirectory()
        return (DiskCacheStore(rootPath: root, configuration: configuration), root)
    }

    @Test("Stored data loads back")
    func storeAndLoad() throws {
        let (store, _) = try makeStore()
        store.store(Data("Test Data".utf8), forKey: "k", policy: .day)
        #expect(store.load(forKey: "k", policy: .day) == Data("Test Data".utf8))
    }

    @Test("Overwriting a key replaces the data and does not double count bytes")
    func overwrite() throws {
        let (store, _) = try makeStore()
        store.store(Data(repeating: 1, count: 100), forKey: "k", policy: .day)
        store.store(Data(repeating: 2, count: 40), forKey: "k", policy: .day)
        #expect(store.load(forKey: "k", policy: .day) == Data(repeating: 2, count: 40))
        #expect(store.bytesUsed(for: .day) == 40)
    }

    @Test("Expired items are removed on load")
    func expiry() throws {
        let (store, root) = try makeStore()
        store.store(Data("old".utf8), forKey: "k", policy: .hour)

        let file = root.appending(component: "HourCache").appending(component: "k.dkc")
        let old = Date(timeIntervalSinceNow: -Double(CachePolicyType.hour.ttlInSeconds) - 10)
        try FileManager.default.setAttributes([.creationDate: old], ofItemAtPath: file.path(percentEncoded: false))

        #expect(store.load(forKey: "k", policy: .hour) == nil)
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) == false)
        #expect(store.bytesUsed(for: .hour) == 0)
    }

    @Test("Clearing one policy leaves other policies intact")
    func clearPolicy() throws {
        let (store, _) = try makeStore()
        store.store(Data("d".utf8), forKey: "k", policy: .day)
        store.store(Data("w".utf8), forKey: "k", policy: .week)

        store.clear(policy: .day)

        #expect(store.load(forKey: "k", policy: .day) == nil)
        #expect(store.load(forKey: "k", policy: .week) == Data("w".utf8))
    }

    @Test("clearAll removes everything")
    func clearAll() throws {
        let (store, _) = try makeStore()
        store.store(Data("a".utf8), forKey: "k", policy: .hour)
        store.store(Data("b".utf8), forKey: "k", policy: .month)

        store.clearAll()

        #expect(store.load(forKey: "k", policy: .hour) == nil)
        #expect(store.load(forKey: "k", policy: .month) == nil)
    }

    @Test(".doNotCache and empty data are never stored")
    func doNotCache() throws {
        let (store, _) = try makeStore()
        store.store(Data("x".utf8), forKey: "k", policy: .doNotCache)
        store.store(Data(), forKey: "empty", policy: .day)
        #expect(store.load(forKey: "k", policy: .doNotCache) == nil)
        #expect(store.load(forKey: "empty", policy: .day) == nil)
    }

    @Test("Exceeding the policy size trims the oldest files to 75%")
    func trimming() throws {
        let (store, _) = try makeStore(DiskCacheConfiguration(policyMaxByteSize: [.hour: 1_000]))
        for index in 0..<15 {
            store.store(Data(repeating: UInt8(index), count: 100), forKey: "k\(index)", policy: .hour)
        }
        #expect(store.bytesUsed(for: .hour) <= 1_000)
        #expect(store.load(forKey: "k14", policy: .hour) != nil, "The newest item must survive trimming")
    }

    @Test("Byte usage is restored from disk when a store is reopened")
    func reopen() throws {
        let (store, root) = try makeStore()
        store.store(Data(repeating: 7, count: 123), forKey: "k", policy: .week)

        let reopened = DiskCacheStore(rootPath: root)
        #expect(reopened.bytesUsed(for: .week) == 123)
        #expect(reopened.load(forKey: "k", policy: .week) != nil)
    }

    @Test("Concurrent stores and loads are safe")
    func concurrency() async throws {
        let (store, _) = try makeStore()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<200 {
                group.addTask {
                    store.store(Data("\(index)".utf8), forKey: "k\(index % 20)", policy: .day)
                    _ = store.load(forKey: "k\((index + 7) % 20)", policy: .day)
                }
            }
        }
        #expect(store.load(forKey: "k0", policy: .day) != nil)
    }

    @Test("The default store lives under the platform caches directory")
    func defaultLocation() throws {
        let store = try #require(DiskCacheStore.makeDefault())
        store.store(Data("x".utf8), forKey: "hellfire-default-location-test", policy: .hour)
        let folder = URL.cachesDirectory.appending(components: "Hellfire", HellfireStorage.appIdentifier, "DiskCache", "HourCache")
        #expect(FileManager.default.fileExists(atPath: folder.appending(component: "hellfire-default-location-test.dkc").path(percentEncoded: false)))
        store.clear(policy: .hour)
    }
}

@Suite("CacheKey")
struct CacheKeyTests {

    private func request(_ url: String = "https://example.com/items",
                         method: String = "GET",
                         headers: [String: String] = [:],
                         body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    @Test("Identical requests produce identical keys")
    func stable() {
        #expect(CacheKey.make(for: request()) == CacheKey.make(for: request()))
    }

    @Test("Header order and name case do not change the key")
    func headerNormalization() {
        let a = CacheKey.make(for: request(headers: ["Accept": "json", "X-A": "1"]))
        let b = CacheKey.make(for: request(headers: ["x-a": "1", "accept": "json"]))
        #expect(a == b)
    }

    @Test("Defect 4: different Authorization headers produce different keys")
    func authorizationChangesKey() {
        let alice = CacheKey.make(for: request(headers: ["Authorization": "Bearer alice"]))
        let bob = CacheKey.make(for: request(headers: ["Authorization": "Bearer bob"]))
        #expect(alice != bob)
    }

    @Test("Defect 4: non-UTF8 bodies produce distinct keys")
    func binaryBodies() {
        let a = CacheKey.make(for: request(method: "POST", body: Data([0xFF, 0xFE, 0x00])))
        let b = CacheKey.make(for: request(method: "POST", body: Data([0xFF, 0xFE, 0x01])))
        #expect(a != b)
    }

    @Test("Method, URL and locale are part of the key")
    func otherComponents() {
        #expect(CacheKey.make(for: request(method: "GET")) != CacheKey.make(for: request(method: "POST")))
        #expect(CacheKey.make(for: request("https://example.com/a")) != CacheKey.make(for: request("https://example.com/b")))
        #expect(CacheKey.make(for: request(), localeIdentifier: "en_US") != CacheKey.make(for: request(), localeIdentifier: "fr_FR"))
    }
}
