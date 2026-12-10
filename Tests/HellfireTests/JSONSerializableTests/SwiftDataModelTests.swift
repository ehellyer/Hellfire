//
//  SwiftDataModelTests.swift
//  HellfireTests
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import SwiftData
import Testing
@testable import Hellfire

/// A SwiftData model is a non-`Sendable` reference type.  `JSONSerializable` must not require `Sendable`, so models like this
/// can be decoded directly from responses.
@Model
final class Article: JSONSerializable {
    var id: Int
    var title: String
    var publishedAt: Date

    init(id: Int, title: String, publishedAt: Date) {
        self.id = id
        self.title = title
        self.publishedAt = publishedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, title, publishedAt
    }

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

@Suite("SwiftData models")
struct SwiftDataModelTests {

    private let articlesJSON = Data(#"""
        [{"id":2,"title":"Second","publishedAt":"2024-05-02T09:00:00Z"},
         {"id":1,"title":"First","publishedAt":"2024-05-01T13:45:00Z"}]
        """#.utf8)

    @Test("@Model classes decode through HellfireSession on the main actor and insert into a ModelContext")
    @MainActor
    func decodeIntoModelContext() async throws {
        let body = articlesJSON
        let base = StubURLProtocol.register { _ in .init(body: body) }
        let session = makeStubSession(cacheStore: SpyCacheStore())
        let request = NetworkRequest(url: base, method: .get, cachePolicyType: .hour)

        let response = try await session.decode(request, as: [Article].self)
        let cached = try await session.decode(request, as: [Article].self)
        #expect(cached.isCached)

        let container = try ModelContainer(for: Article.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        for article in response.value {
            container.mainContext.insert(article)
        }
        try container.mainContext.save()

        let stored = try container.mainContext.fetch(FetchDescriptor<Article>(sortBy: [SortDescriptor(\.id)]))
        #expect(stored.map(\.title) == ["First", "Second"])
        #expect(stored.first?.publishedAt == Date(timeIntervalSince1970: 1_714_571_100))
    }

    @Test("@Model classes round-trip through JSONSerializable encoding")
    @MainActor
    func roundTrip() throws {
        let article = Article(id: 7, title: "Round trip", publishedAt: Date(timeIntervalSince1970: 1_714_571_100))
        let decoded = try Article.initialize(jsonData: try article.toJSONData())
        #expect(decoded.id == 7)
        #expect(decoded.title == "Round trip")
        #expect(decoded.publishedAt == article.publishedAt)
    }
}
