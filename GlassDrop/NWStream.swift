import Foundation
import Network

/// TCP 연결 하나를 async/await로 쓰기 쉽게 감싼 것. 영상과 클립보드가 같이 써요.
final class NWStream {
    private let conn: NWConnection
    private let queue = DispatchQueue(label: "glassdrop.nwstream")
    private let host: String
    private var lastWaiting: NWError?

    init(host: String, port: UInt16) {
        self.host = host
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
        }
        conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
    }

    func open(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var done = false
            conn.stateUpdateHandler = { [weak self] state in
                guard !done else { return }
                switch state {
                case .ready:
                    done = true
                    cont.resume()
                case .failed(let e):
                    done = true
                    self?.lastWaiting = e
                    cont.resume(throwing: AppError(self?.unreachableText() ?? "노트북에 닿지 않아요."))
                case .cancelled:
                    done = true
                    cont.resume(throwing: AppError("연결이 취소됐어요."))
                case .waiting(let e):
                    // 네트워크가 막혀 있으면 waiting에 머물러요. 제한시간까지 기다리고, 이유는 시간이 다 되면 알려 줘요.
                    self?.lastWaiting = e
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard !done else { return }
                done = true
                self?.conn.cancel()
                cont.resume(throwing: AppError(self?.unreachableText() ?? "노트북에 닿지 않아요."))
            }
        }
        conn.stateUpdateHandler = nil
    }

    /// 시간 안에 못 열렸을 때, 이유를 알 수 있으면 그 이유를 말해요. (-65570 = iOS가 '로컬 네트워크' 허용을 막은 경우)
    private func unreachableText() -> String {
        if case .dns(let code)? = lastWaiting, code == -65570 {
            return "이 기기의 '로컬 네트워크' 허용이 꺼져 있어요. 설정 > Glass Drop > 로컬 네트워크를 켜고 다시 연결해 주세요."
        }
        return "노트북(\(host))에 닿지 않아요. 이 기기가 노트북과 같은 와이파이인지, 노트북 앱이 켜져 있는지, 공유기의 '기기 간 격리'가 꺼져 있는지 확인해 주세요."
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error = error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    /// 1바이트 이상 오면 돌려줘요. 상대가 닫으면 nil.
    func receiveSome(max: Int = 262_144) async throws -> Data? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            conn.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, isComplete, error in
                if let error = error {
                    cont.resume(throwing: error)
                } else if let data = data, !data.isEmpty {
                    cont.resume(returning: data)
                } else if isComplete {
                    cont.resume(returning: nil)
                } else {
                    cont.resume(returning: Data())
                }
            }
        }
    }

    func receiveExactly(_ n: Int) async throws -> Data {
        if n == 0 { return Data() }
        var out = Data()
        while out.count < n {
            guard let chunk = try await receiveSome(max: n - out.count) else {
                throw AppError("노트북이 연결을 닫았어요.")
            }
            out.append(chunk)
        }
        return out
    }

    func close() {
        conn.cancel()
    }
}
