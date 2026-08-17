import Foundation
import Network

final class ConnectivityMonitor: @unchecked Sendable {
    let updates: AsyncStream<Bool>

    private let monitor: NWPathMonitor
    private let continuation: AsyncStream<Bool>.Continuation
    private let queue = DispatchQueue(label: "com.zacellis.cupboard.connectivity")

    init() {
        monitor = NWPathMonitor()
        var streamContinuation: AsyncStream<Bool>.Continuation?
        updates = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            streamContinuation = continuation
        }
        continuation = streamContinuation!
        monitor.pathUpdateHandler = { [continuation] path in
            continuation.yield(path.status == .satisfied)
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
        continuation.finish()
    }
}

