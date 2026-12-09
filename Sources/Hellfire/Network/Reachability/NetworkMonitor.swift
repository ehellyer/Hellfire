//
//  NetworkMonitor.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Network

/// A snapshot of the device's network path.
public struct NetworkPathStatus: Sendable, Equatable {

    /// The interface the path primarily uses.
    public enum Interface: Sendable, Equatable {
        case wifi
        case cellular
        case wiredEthernet
        case other
        case none
    }

    /// `true` when the path can reach the network.
    public let isReachable: Bool

    /// `true` when the path uses an interface considered expensive, such as cellular or a personal hotspot.
    public let isExpensive: Bool

    /// `true` when the path is in Low Data Mode.
    public let isConstrained: Bool

    /// The interface the path primarily uses.
    public let interface: Interface

    init(_ path: NWPath) {
        self.isReachable = path.status == .satisfied
        self.isExpensive = path.isExpensive
        self.isConstrained = path.isConstrained
        if path.usesInterfaceType(.wifi) {
            self.interface = .wifi
        } else if path.usesInterfaceType(.cellular) {
            self.interface = .cellular
        } else if path.usesInterfaceType(.wiredEthernet) {
            self.interface = .wiredEthernet
        } else if path.status == .satisfied {
            self.interface = .other
        } else {
            self.interface = .none
        }
    }
}

/// Observes network reachability.
///
/// Reachability explains why a request failed or when to retry; it should not be used to prevent a request, because the
/// request itself may be what establishes connectivity.
public enum NetworkMonitor {

    /// A stream of network path updates.  The first element is the current status.  Cancelling iteration stops monitoring.
    public static func pathUpdates() -> AsyncStream<NetworkPathStatus> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                continuation.yield(NetworkPathStatus(path))
            }
            continuation.onTermination = { _ in
                monitor.cancel()
            }
            monitor.start(queue: DispatchQueue(label: "Hellfire.NetworkMonitor"))
        }
    }
}
