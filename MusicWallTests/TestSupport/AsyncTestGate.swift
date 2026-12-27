import Foundation

actor AsyncTestGate {
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false
    private var holds = 0

    func waitUntilStarted() async {
        if started {
            return
        }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func hold() async {
        holds += 1
        started = true
        let pendingStarts = startWaiters
        startWaiters.removeAll()
        for continuation in pendingStarts {
            continuation.resume()
        }
        if isReleased {
            return
        }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        isReleased = true
        let pendingReleases = releaseWaiters
        releaseWaiters.removeAll()
        for continuation in pendingReleases {
            continuation.resume()
        }
    }

    func heldCount() -> Int {
        holds
    }
}
