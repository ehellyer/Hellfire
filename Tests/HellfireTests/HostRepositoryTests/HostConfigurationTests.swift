//
//  HostConfigurationTests.swift
//  Hellfire
//
//  Created by Ed Hellyer on 6/16/25.
//

import Foundation
import Testing
@testable import Hellfire

@Suite("Host")
struct HostTests {

    @Test("fullHostPath includes port and path with a trailing slash")
    func fullHostPathWithPortAndPath() {
        let host = Hellfire.Host(protocol: .https, host: "api.example.com", hostPort: 8080, hostPath: "v1")
        #expect(host.fullHostPath == "https://api.example.com:8080/v1/")
    }

    @Test("fullHostPath without port or path")
    func fullHostPathMinimal() {
        #expect(Hellfire.Host(protocol: .https, host: "prod.example.com").fullHostPath == "https://prod.example.com/")
    }

    @Test("Host paths are normalized to a single trailing slash")
    func trailingSlash() {
        #expect(Hellfire.Host(protocol: .http, host: "localhost", hostPath: "/api/").fullHostPath == "http://localhost/api/")
    }

    @Test("Equal hosts are equal and hash equally")
    func equality() {
        let a = Hellfire.Host(protocol: .http, host: "test", hostPort: 80, hostPath: "api")
        let b = Hellfire.Host(protocol: .http, host: "test", hostPort: 80, hostPath: "api")
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(Set([a, b]).count == 1)
    }

    @Test("Defect 8: hosts differing in any component are not equal", arguments: [
        (Hellfire.Host(protocol: .http, host: "host.com"), Hellfire.Host(protocol: .https, host: "host.com")),
        (Hellfire.Host(protocol: .https, host: "host1.com"), Hellfire.Host(protocol: .https, host: "host2.com")),
        (Hellfire.Host(protocol: .https, host: "host.com", hostPort: 8080), Hellfire.Host(protocol: .https, host: "host.com", hostPort: 443)),
        (Hellfire.Host(protocol: .https, host: "host.com", hostPath: "v1"), Hellfire.Host(protocol: .https, host: "host.com", hostPath: "v2")),
        // 4.x hashed a nil port as -666, so this pair compared equal.
        (Hellfire.Host(protocol: .https, host: "host.com"), Hellfire.Host(protocol: .https, host: "host.com", hostPort: -666)),
        // 4.x hashed a nil path as "", so this pair compared equal.
        (Hellfire.Host(protocol: .https, host: "host.com"), Hellfire.Host(protocol: .https, host: "host.com", hostPath: "")),
    ])
    func inequality(lhs: Hellfire.Host, rhs: Hellfire.Host) {
        #expect(lhs != rhs)
        #expect(Set([lhs, rhs]).count == 2)
    }

    @Test("Hosts round-trip through JSON")
    func codable() throws {
        let host = Hellfire.Host(protocol: .wss, host: "socket.example.com", hostPort: 9000, hostPath: "live")
        #expect(try Hellfire.Host.initialize(jsonData: try host.toJSONData()) == host)
    }
}

@Suite("HostGroup")
struct HostGroupTests {

    private let dev = Environment(id: "dev")
    private let test = Environment(id: "test")
    private let prod = Environment(id: "prod")
    private let devHost = Hellfire.Host(protocol: .https, host: "dev.api.com")

    @Test("missingConfigurations lists environments without hosts")
    func missingConfigurations() throws {
        var group = HostGroup(id: "DataService", environments: [dev, test])
        try group.add(devHost, for: dev)
        #expect(group.id == "DataService")
        #expect(group.missingConfigurations() == [test])
    }

    @Test("Hosts can be added, read and removed for valid environments")
    func addReadRemove() throws {
        var group = HostGroup(id: "DataService", environments: [dev])
        #expect(try group.host(for: dev) == nil)
        try group.add(devHost, for: dev)
        #expect(try group.host(for: dev) == devHost)
        try group.removeHost(for: dev)
        #expect(try group.host(for: dev) == nil)
    }

    @Test("Invalid environments throw invalidEnvironment")
    func invalidEnvironment() {
        var group = HostGroup(id: "DataService", environments: [test])
        #expect(throws: HostRepositoryError.self) { try group.add(devHost, for: dev) }
        #expect(throws: HostRepositoryError.self) { try group.host(for: prod) }
        #expect(throws: HostRepositoryError.self) { try group.removeHost(for: dev) }
    }

    @Test("debugDescription includes the id and host paths")
    func debugDescription() throws {
        var group = HostGroup(id: "DataService", environments: [dev])
        try group.add(devHost, for: dev)
        #expect(group.debugDescription.contains("HostGroup ID: DataService"))
        #expect(group.debugDescription.contains(devHost.fullHostPath))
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
        var repository = HostRepository(environments: [dev, prd])
        var group = HostGroup(id: "ServiceA", environments: repository.environments)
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
        var group = HostGroup(id: "ServiceA", environments: [dev, prd])
        try group.add(Hellfire.Host(protocol: .https, host: "dev.example.com"), for: dev)
        try group.add(Hellfire.Host(protocol: .https, host: "prod.example.com"), for: prd)
        #expect(throws: HostRepositoryError.self) { try repository.add(hostGroup: group) }
    }

    @Test("Unknown groups and environments throw")
    func resolveErrors() throws {
        let repository = try makeRepository()
        do {
            _ = try repository.resolveHost(in: "FakeGroup", for: dev)
            Issue.record("Expected groupNotFound")
        } catch HostRepositoryError.groupNotFound(let name) {
            #expect(name == "FakeGroup")
        }
        do {
            _ = try repository.resolveHost(in: "ServiceA", for: Environment(id: "qa"))
            Issue.record("Expected invalidEnvironment")
        } catch HostRepositoryError.invalidEnvironment(let environment) {
            #expect(environment.id == "qa")
        }
    }
}
