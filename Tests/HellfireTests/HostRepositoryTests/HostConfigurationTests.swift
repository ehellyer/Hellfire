//
//  HostConfigurationTests.swift
//  Hellfire
//
//  Created by Ed Hellyer on 6/16/25.
//

import Foundation
import Testing
@testable import Hellfire

/// The inputs for a `Host`, used as test arguments because `Host.init` throws and cannot be called in an
/// `arguments:` list.
fileprivate struct HostSpec: Sendable, CustomTestStringConvertible {
    var `protocol`: IAPType = .https
    var host: String = "host.com"
    var port: Int? = nil
    var path: String? = nil

    func make() throws -> Hellfire.Host {
        try Hellfire.Host(protocol: `protocol`, host: host, hostPort: port, hostPath: path)
    }

    var testDescription: String {
        "\(`protocol`)://\(host) port: \(port.map(String.init) ?? "nil") path: \(path.map { "\"\($0)\"" } ?? "nil")"
    }
}

@Suite("Host")
struct HostTests {

    @Test("fullHostPath includes port and path with a trailing slash")
    func fullHostPathWithPortAndPath() throws {
        let host = try Hellfire.Host(protocol: .https, host: "api.example.com", hostPort: 8080, hostPath: "v1")
        #expect(host.fullHostPath == "https://api.example.com:8080/v1/")
        #expect(host.baseURL == URL(string: "https://api.example.com:8080/v1/"))
    }

    @Test("fullHostPath without port or path")
    func fullHostPathMinimal() throws {
        #expect(try Hellfire.Host(protocol: .https, host: "prod.example.com").fullHostPath == "https://prod.example.com/")
    }

    @Test("Multi-segment paths keep their inner slashes")
    func multiSegmentPath() throws {
        let host = try Hellfire.Host(protocol: .https, host: "x.example.com", hostPath: "api/v1.0.0")
        #expect(host.hostPath == "api/v1.0.0")
        #expect(host.fullHostPath == "https://x.example.com/api/v1.0.0/")
    }

    @Test("Leading, trailing and repeated slashes are normalized", arguments: [
        "api/v1.0.0", "/api/v1.0.0", "api/v1.0.0/", "/api//v1.0.0/", "//api///v1.0.0//",
    ])
    func pathNormalization(path: String) throws {
        let host = try Hellfire.Host(protocol: .http, host: "localhost", hostPath: path)
        #expect(host.hostPath == "api/v1.0.0")
        #expect(host.fullHostPath == "http://localhost/api/v1.0.0/")
    }

    @Test("Empty and all-slash paths mean no path", arguments: ["", "/", "///"])
    func emptyPath(path: String) throws {
        let host = try Hellfire.Host(protocol: .https, host: "host.com", hostPath: path)
        #expect(host.hostPath == nil)
        #expect(host.fullHostPath == "https://host.com/")
        #expect(host == (try Hellfire.Host(protocol: .https, host: "host.com")))
    }

    @Test("Valid hosts are accepted", arguments: [
        "localhost", "api.example.com", "dev-k7q2.example.com", "10.0.0.1", "[::1]", "[2001:db8::8a2e:370:7334]",
        "api_service.local", "_internal.example.com",
    ])
    func validHosts(host: String) throws {
        let value = try Hellfire.Host(protocol: .https, host: host, hostPort: 8443)
        #expect(value.fullHostPath == "https://\(host):8443/")
    }

    @Test("Invalid hosts are rejected", arguments: [
        "", "https://api.example.com", "api.example.com:8080", "api.example.com/v1", "api example.com",
        "-api.example.com", "api-.example.com", "api..example.com", ".example.com", "example.com.",
        "bücher.example", "[]", "[not-ipv6]", "api.example.com?x=1",
        String(repeating: "a", count: 64) + ".com",
    ])
    func invalidHosts(host: String) {
        #expect(throws: HostError.invalidHost(host)) {
            try Hellfire.Host(protocol: .https, host: host)
        }
    }

    @Test("Ports outside 1...65535 are rejected", arguments: [0, -1, -666, 65536])
    func invalidPorts(port: Int) {
        #expect(throws: HostError.invalidPort(port)) {
            try Hellfire.Host(protocol: .https, host: "host.com", hostPort: port)
        }
    }

    @Test("Boundary ports are accepted", arguments: [1, 65535])
    func boundaryPorts(port: Int) throws {
        #expect(try Hellfire.Host(protocol: .https, host: "host.com", hostPort: port).hostPort == port)
    }

    @Test("Invalid path segments are rejected", arguments: [
        ("api/../admin", ".."), ("./v1", "."), ("v1?debug=true", "v1?debug=true"), ("v1#top", "v1#top"),
        ("my path", "my path"), ("v1/caf\u{E9}", "caf\u{E9}"), ("v1%20", "v1%20"),
    ])
    func invalidPathSegments(path: String, badSegment: String) {
        #expect(throws: HostError.invalidPathSegment(badSegment)) {
            try Hellfire.Host(protocol: .https, host: "host.com", hostPath: path)
        }
    }

    @Test("Equal hosts are equal and hash equally")
    func equality() throws {
        let a = try Hellfire.Host(protocol: .http, host: "test", hostPort: 80, hostPath: "api")
        let b = try Hellfire.Host(protocol: .http, host: "test", hostPort: 80, hostPath: "/api/")
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(Set([a, b]).count == 1)
    }

    @Test("Defect 8: hosts differing in any component are not equal", arguments: [
        (HostSpec(protocol: .http), HostSpec(protocol: .https)),
        (HostSpec(host: "host1.com"), HostSpec(host: "host2.com")),
        (HostSpec(port: 8080), HostSpec(port: 443)),
        (HostSpec(path: "v1"), HostSpec(path: "v2")),
        (HostSpec(path: "api/v1"), HostSpec(path: "apiv1")),
        // 4.x hashed a nil port as -666, so this pair compared equal.
        (HostSpec(), HostSpec(port: 443)),
    ])
    fileprivate func inequality(lhs: HostSpec, rhs: HostSpec) throws {
        let a = try lhs.make()
        let b = try rhs.make()
        #expect(a != b)
        #expect(Set([a, b]).count == 2)
    }

    @Test("Hosts round-trip through JSON")
    func codable() throws {
        let host = try Hellfire.Host(protocol: .wss, host: "socket.example.com", hostPort: 9000, hostPath: "live/v2")
        let decoded = try Hellfire.Host.initialize(jsonData: try host.toJSONData())
        #expect(decoded == host)
        #expect(decoded.fullHostPath == "wss://socket.example.com:9000/live/v2/")
    }

    @Test("Decoding JSON with an invalid component throws", arguments: [
        #"{"protocol":"https","host":"https://api.example.com"}"#,
        #"{"protocol":"https","host":"api.example.com","hostPort":-666}"#,
        #"{"protocol":"https","host":"api.example.com","hostPath":"v1/../admin"}"#,
    ])
    func decodeInvalidThrows(json: String) {
        #expect(throws: (any Error).self) {
            try Hellfire.Host.initialize(jsonData: Data(json.utf8))
        }
    }

    @Test("Decoding JSON normalizes the host path")
    func decodeNormalizesPath() throws {
        let json = #"{"protocol":"https","host":"api.example.com","hostPath":"/api//v1.0.0/"}"#
        let host = try Hellfire.Host.initialize(jsonData: Data(json.utf8))
        #expect(host.hostPath == "api/v1.0.0")
        #expect(host.fullHostPath == "https://api.example.com/api/v1.0.0/")
    }
}

@Suite("HostGroup")
struct HostGroupTests {

    private let dev = Environment(id: "dev")
    private let test = Environment(id: "test")
    private let prod = Environment(id: "prod")
    private let devHost: Hellfire.Host

    init() throws {
        devHost = try Hellfire.Host(protocol: .https, host: "dev.api.com")
    }

    @Test("missingConfigurations lists environments without hosts")
    func missingConfigurations() throws {
        var group = try HostGroup(id: "DataService", environments: [dev, test])
        try group.add(devHost, for: dev)
        #expect(group.id == "DataService")
        #expect(group.missingConfigurations() == [test])
    }

    @Test("Hosts can be added, read and removed for valid environments")
    func addReadRemove() throws {
        var group = try HostGroup(id: "DataService", environments: [dev])
        #expect(try group.host(for: dev) == nil)
        try group.add(devHost, for: dev)
        #expect(try group.host(for: dev) == devHost)
        try group.removeHost(for: dev)
        #expect(try group.host(for: dev) == nil)
    }

    @Test("Invalid environments throw invalidEnvironment")
    func invalidEnvironment() throws {
        var group = try HostGroup(id: "DataService", environments: [test])
        #expect(throws: HostRepositoryError.invalidEnvironment(dev)) { try group.add(devHost, for: dev) }
        #expect(throws: HostRepositoryError.invalidEnvironment(prod)) { try group.host(for: prod) }
        #expect(throws: HostRepositoryError.invalidEnvironment(dev)) { try group.removeHost(for: dev) }
    }

    @Test("debugDescription includes the id and host paths")
    func debugDescription() throws {
        var group = try HostGroup(id: "DataService", environments: [dev])
        try group.add(devHost, for: dev)
        #expect(group.debugDescription.contains("HostGroup ID: DataService"))
        #expect(group.debugDescription.contains(devHost.fullHostPath))
    }

    @Test("debugDescription lists hosts in declared environment order")
    func debugDescriptionOrder() throws {
        var group = try HostGroup(id: "DataService", environments: [prod, test, dev])
        try group.add(devHost, for: dev)
        try group.add(Hellfire.Host(protocol: .https, host: "test.api.com"), for: test)
        try group.add(Hellfire.Host(protocol: .https, host: "api.com"), for: prod)
        #expect(group.debugDescription == """
        HostGroup ID: DataService
        HostConfigurations:
        - [prod]: https://api.com/
        - [test]: https://test.api.com/
        - [dev]: https://dev.api.com/
        """)
    }

    @Test("A group with duplicate environment ids cannot be created")
    func duplicateEnvironmentsRejected() {
        #expect(throws: HostRepositoryError.duplicateEnvironment(dev)) {
            try HostGroup(id: "DataService", environments: [dev, test, Environment(id: "dev", description: "Again")])
        }
    }

    @Test("Decoding a group with duplicate environment ids throws")
    func decodeDuplicateEnvironmentsThrows() {
        let json = #"{"id":"DataService","environments":[{"id":"dev"},{"id":"dev"}],"hostConfigurations":[]}"#
        #expect(throws: JSONSerializableError.decodingError.self) { try HostGroup.initialize(jsonData: Data(json.utf8)) }
    }

    @Test("Decoding a group with a host for an undeclared environment throws")
    func decodeStrayHostThrows() throws {
        // Encode a valid group, then remove "dev" from its declared environments while its host remains.
        var group = try HostGroup(id: "DataService", environments: [dev, test])
        try group.add(devHost, for: dev)
        var json = try #require(try JSONSerialization.jsonObject(with: try group.toJSONData()) as? [String: Any])
        let environments = try #require(json["environments"] as? [[String: Any]])
        json["environments"] = environments.filter { $0["id"] as? String != "dev" }
        let edited = try JSONSerialization.data(withJSONObject: json)

        #expect(throws: JSONSerializableError.decodingError.self) { try HostGroup.initialize(jsonData: edited) }
    }

    @Test("A valid group round-trips through JSON")
    func groupRoundTrip() throws {
        var group = try HostGroup(id: "DataService", environments: [dev, test])
        try group.add(devHost, for: dev)
        let decoded = try HostGroup.initialize(jsonData: try group.toJSONData())
        #expect(decoded == group)
        #expect(try decoded.host(for: dev) == devHost)
    }

    @Test("Decoding an environment with an empty or whitespace-only id throws", arguments: [
        #"{"id":""}"#, #"{"id":"   ","description":"Blank"}"#,
    ])
    func decodeEmptyEnvironmentIdThrows(json: String) {
        #expect(throws: JSONSerializableError.decodingError.self) { try Environment.initialize(jsonData: Data(json.utf8)) }
    }

#if os(macOS)
    // Exit tests run the closure in a child process, which is only supported on macOS (and Linux/Windows), not on iOS
    // or other device/simulator destinations.  Run with `swift test` to exercise them.

    @Test("Creating an environment with an empty or whitespace-only id stops execution")
    func emptyEnvironmentIdTraps() async {
        await #expect(processExitsWith: .failure) {
            _ = Environment(id: " ")
        }
    }

    @Test("A HostGroupId literal that is empty stops execution")
    func emptyHostGroupIdLiteralTraps() async {
        await #expect(processExitsWith: .failure) {
            let _: HostGroupId = ""
        }
    }
#endif

    @Test("HostGroupId encodes as a plain JSON string and round-trips")
    func hostGroupIdCoding() throws {
        let id: HostGroupId = "DataService"
        let data = try JSONEncoder().encode(id)
        #expect(String(decoding: data, as: UTF8.self) == "\"DataService\"")
        #expect(try JSONDecoder().decode(HostGroupId.self, from: data) == id)
    }

    @Test("Environment displayName falls back to id")
    func environmentDisplayName() {
        #expect(Environment(id: "dev").displayName == "dev")
        #expect(Environment(id: "dev", description: "  ").displayName == "dev")
        #expect(Environment(id: "dev", description: "Development").displayName == "Development")
    }
}

@Suite("HostRepository")
struct HostRepositoryTests {

    private let dev = Environment(id: "dev", description: "Dev")
    private let prd = Environment(id: "prd", description: "Prd")

    private func makeRepository() throws -> HostRepository {
        var repository = try HostRepository(environments: [dev, prd])
        var group = try HostGroup(id: "ServiceA", environments: repository.environments)
        try group.add(Hellfire.Host(protocol: .https, host: "dev.example.com"), for: dev)
        try group.add(Hellfire.Host(protocol: .https, host: "prod.example.com"), for: prd)
        try repository.add(hostGroup: group)
        return repository
    }

    @Test("resolveHost returns the environment's host")
    func resolve() throws {
        let repository = try makeRepository()
        #expect(try repository.resolveHost(in: "ServiceA", for: prd).host == "prod.example.com")
        #expect(try repository.resolveHost(in: "ServiceA", for: dev).host == "dev.example.com")
        #expect(repository.listHostGroupIds() == ["ServiceA"])
    }

    @Test("Adding a duplicate group throws hostGroupAlreadyExists")
    func duplicateGroup() throws {
        var repository = try makeRepository()
        var group = try HostGroup(id: "ServiceA", environments: [dev, prd])
        try group.add(Hellfire.Host(protocol: .https, host: "dev.example.com"), for: dev)
        try group.add(Hellfire.Host(protocol: .https, host: "prod.example.com"), for: prd)
        #expect(throws: HostRepositoryError.hostGroupAlreadyExists(group)) { try repository.add(hostGroup: group) }
    }

    @Test("Unknown groups and environments throw")
    func resolveErrors() throws {
        let repository = try makeRepository()
        #expect(throws: HostRepositoryError.groupNotFound("FakeGroup")) {
            try repository.resolveHost(in: "FakeGroup", for: dev)
        }
        #expect(throws: HostRepositoryError.invalidEnvironment(Environment(id: "qa"))) {
            try repository.resolveHost(in: "ServiceA", for: Environment(id: "qa"))
        }
    }

    @Test("A declared environment with no host throws hostNotConfigured")
    func hostNotConfigured() throws {
        var repository = try HostRepository(environments: [dev, prd])
        var group = try HostGroup(id: "ServiceB", environments: [dev, prd])
        try group.add(Hellfire.Host(protocol: .https, host: "dev.example.com"), for: dev)
        try repository.add(hostGroup: group)

        #expect(throws: HostRepositoryError.hostNotConfigured("ServiceB", prd)) {
            try repository.resolveHost(in: "ServiceB", for: prd)
        }
    }

    @Test("A repository with duplicate environment ids cannot be created")
    func duplicateRepositoryEnvironments() {
        #expect(throws: HostRepositoryError.duplicateEnvironment(dev)) {
            try HostRepository(environments: [dev, prd, Environment(id: "dev")])
        }
    }

    @Test("Decoding a repository with duplicate environment ids throws")
    func decodeDuplicateRepositoryEnvironments() {
        let json = #"{"environments":[{"id":"dev"},{"id":"prd"},{"id":"dev"}],"hostGroups":[]}"#
        #expect(throws: JSONSerializableError.decodingError.self) { try HostRepository.initialize(jsonData: Data(json.utf8)) }
    }
}

// MARK: - HostGroupId resolution

/// Declares the test group the way a package consumer would: the raw identifier string lives only here.
fileprivate extension HostGroupId {
    static let exampleAPI: HostGroupId = "example.api.com"
}

@Suite("HostGroupId resolution")
struct HostGroupIdResolutionTests {

    static let dev = Environment(id: "dev", description: "Development")
    static let test = Environment(id: "test", description: "Test")
    static let prod = Environment(id: "prod", description: "Production")

    static let hostPath = "v1.0.0"

    /// Builds a repository holding the `.exampleAPI` group with a host for each of dev, test and prod.
    private func makeRepository() throws -> HostRepository {
        var repository = try HostRepository(environments: [Self.dev, Self.test, Self.prod])
        var group = try HostGroup(id: .exampleAPI, environments: repository.environments)
        try group.add(Hellfire.Host(protocol: .https, host: "dev-k7q2.example.com", hostPath: Self.hostPath), for: Self.dev)
        try group.add(Hellfire.Host(protocol: .https, host: "qa-r4m9.example.net", hostPath: Self.hostPath), for: Self.test)
        try group.add(Hellfire.Host(protocol: .https, host: "api-z3x8.example.org", hostPath: Self.hostPath), for: Self.prod)
        try repository.add(hostGroup: group)
        return repository
    }

    @Test("The group is registered under its HostGroupId")
    func registeredId() throws {
        let repository = try makeRepository()
        #expect(repository.listHostGroupIds() == [.exampleAPI])
        #expect(HostGroupId.exampleAPI.rawValue == "example.api.com")
    }

    @Test("Each environment resolves to its full host path", arguments: [
        ("dev", "https://dev-k7q2.example.com/v1.0.0/"),
        ("test", "https://qa-r4m9.example.net/v1.0.0/"),
        ("prod", "https://api-z3x8.example.org/v1.0.0/"),
    ])
    func fullHostPath(environmentId: String, expected: String) throws {
        let repository = try makeRepository()
        let environment = try #require(repository.environments.first { $0.id == environmentId })
        let host = try repository.resolveHost(in: .exampleAPI, for: environment)
        #expect(host.hostPath == "v1.0.0")
        #expect(host.fullHostPath == expected)
    }

    @Test("A resolved host path is a valid base URL for endpoint paths")
    func endpointURL() throws {
        let repository = try makeRepository()
        let host = try repository.resolveHost(in: .exampleAPI, for: Self.prod)
        let baseURL = try #require(URL(string: host.fullHostPath))
        let endpoint = try #require(URL(string: "users/42", relativeTo: baseURL))
        #expect(endpoint.absoluteString == "https://api-z3x8.example.org/v1.0.0/users/42")
    }

    @Test("Resolution still works after the repository round-trips through JSON")
    func resolveAfterJSONRoundTrip() throws {
        let repository = try makeRepository()
        let decoded = try HostRepository.initialize(jsonData: try repository.toJSONData())
        #expect(decoded.listHostGroupIds() == [.exampleAPI])
        #expect(try decoded.resolveHost(in: .exampleAPI, for: Self.test).fullHostPath == "https://qa-r4m9.example.net/v1.0.0/")
    }

    @Test("A second group with the same HostGroupId is rejected even when its hosts differ")
    func duplicateIdWithDifferentHosts() throws {
        var repository = try makeRepository()
        var impostor = try HostGroup(id: .exampleAPI, environments: repository.environments)
        try impostor.add(Hellfire.Host(protocol: .https, host: "other.example.com", hostPath: Self.hostPath), for: Self.prod)

        do {
            try repository.add(hostGroup: impostor)
            Issue.record("Expected hostGroupAlreadyExists")
        } catch HostRepositoryError.hostGroupAlreadyExists(let group) {
            #expect(group.id == .exampleAPI)
        }
        #expect(repository.listHostGroupIds() == [.exampleAPI])
        #expect(try repository.resolveHost(in: .exampleAPI, for: Self.prod).host == "api-z3x8.example.org")
    }

    @Test("Decoding JSON that contains a duplicate HostGroupId throws")
    func decodeDuplicateIdThrows() throws {
        // Build otherwise-valid repository JSON, then duplicate its only group to simulate a hand-edited file.
        let data = try makeRepository().toJSONData()
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let groups = try #require(json["hostGroups"] as? [Any])
        json["hostGroups"] = groups + groups
        let duplicated = try JSONSerialization.data(withJSONObject: json)

        #expect(throws: (any Error).self) { try HostRepository.initialize(jsonData: duplicated) }
    }

    @Test("An unregistered HostGroupId throws groupNotFound with that id")
    func unknownId() throws {
        let repository = try makeRepository()
        let unknown = try #require(HostGroupId(rawValue: "api.example.com"))
        do {
            _ = try repository.resolveHost(in: unknown, for: Self.dev)
            Issue.record("Expected groupNotFound")
        } catch HostRepositoryError.groupNotFound(let id) {
            #expect(id == unknown)
        }
    }

    // MARK: Environment identity

    @Test("Environments are equal and hash equally when only their descriptions differ")
    func environmentEqualityIgnoresDescription() {
        let described = Environment(id: "dev", description: "Development")
        let bare = Environment(id: "dev")
        #expect(described == bare)
        #expect(described.hashValue == bare.hashValue)
        #expect(Set([described, bare]).count == 1)
        #expect(Environment(id: "dev") != Environment(id: "prod"))
    }

    @Test("A host resolves for an environment with the same id but a different description")
    func resolveWithDifferentDescription() throws {
        let repository = try makeRepository()
        let host = try repository.resolveHost(in: .exampleAPI, for: Environment(id: "prod"))
        #expect(host.fullHostPath == "https://api-z3x8.example.org/v1.0.0/")
    }

    // MARK: Group environments must belong to the repository

    @Test("Adding a group with an environment the repository doesn't have throws")
    func addGroupWithForeignEnvironment() throws {
        var repository = try makeRepository()
        let staging = Environment(id: "staging")
        let group = try HostGroup(id: "other.api.com", environments: [Self.dev, staging])

        do {
            try repository.add(hostGroup: group)
            Issue.record("Expected environmentNotInRepository")
        } catch HostRepositoryError.environmentNotInRepository(let environment, let hostGroupId) {
            #expect(environment == staging)
            #expect(hostGroupId == "other.api.com")
        }
        #expect(repository.listHostGroupIds() == [.exampleAPI])
    }

    @Test("A group may use a subset of the repository's environments")
    func addGroupWithSubsetOfEnvironments() throws {
        var repository = try makeRepository()
        try repository.add(hostGroup: HostGroup(id: "prod.only.com", environments: [Self.prod]))
        #expect(repository.listHostGroupIds() == [.exampleAPI, "prod.only.com"])
    }

    @Test("Decoding JSON with a group whose environment the repository doesn't have throws")
    func decodeGroupWithForeignEnvironmentThrows() throws {
        // Remove "test" from the repository's environments while the group still declares it.
        let data = try makeRepository().toJSONData()
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let environments = try #require(json["environments"] as? [[String: Any]])
        json["environments"] = environments.filter { $0["id"] as? String != "test" }
        let edited = try JSONSerialization.data(withJSONObject: json)

        #expect(throws: (any Error).self) { try HostRepository.initialize(jsonData: edited) }
    }

    // MARK: HostGroupId cannot be empty

    @Test("HostGroupId(rawValue:) rejects empty and whitespace-only strings", arguments: ["", " ", "   ", "\t", "\n", " \t\n "])
    func emptyHostGroupIdRejected(raw: String) {
        #expect(HostGroupId(rawValue: raw) == nil)
    }

    @Test("HostGroupId(rawValue:) accepts strings with any non-whitespace character", arguments: ["a", " a ", "example.api.com"])
    func nonEmptyHostGroupIdAccepted(raw: String) throws {
        #expect(try #require(HostGroupId(rawValue: raw)).rawValue == raw)
    }

    @Test("Decoding an empty or whitespace-only HostGroupId from JSON throws", arguments: [#""""#, #""   ""#])
    func decodeEmptyHostGroupIdThrows(json: String) {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(HostGroupId.self, from: Data(json.utf8))
        }
    }
}
