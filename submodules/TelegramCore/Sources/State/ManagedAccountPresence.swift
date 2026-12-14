import Foundation
internal import TelegramApi
import Postbox
import SwiftSignalKit
import MtProtoKit

private typealias SignalKitTimer = SwiftSignalKit.Timer

struct AccountPresencePolicy: Equatable {
    let keepOnline: Bool
    let returnOfflineAfterSend: Bool
}

private final class AccountPresenceManagerImpl {
    private let queue: Queue
    private let network: Network
    let isPerformingUpdate = ValuePromise<Bool>(false, ignoreRepeated: true)
    
    private var shouldKeepOnlinePresenceDisposable: Disposable?
    private let currentRequestDisposable = MetaDisposable()
    private var onlineTimer: SignalKitTimer?
    private var offlineAfterSendTimer: SignalKitTimer?
    private var pendingOfflineAfterSend = false
    private var lastOfflineRequestTime: TimeInterval?
    private var updatingPresence = false
    private var policy = AccountPresencePolicy(keepOnline: false, returnOfflineAfterSend: false)

    init(queue: Queue, policy: Signal<AccountPresencePolicy, NoError>, network: Network) {
        self.queue = queue
        self.network = network
        
        self.shouldKeepOnlinePresenceDisposable = (policy
        |> distinctUntilChanged
        |> deliverOn(self.queue)).start(next: { [weak self] value in
            guard let `self` = self else {
                return
            }
            let wasOnline = self.policy.keepOnline
            self.policy = value
            if !value.returnOfflineAfterSend || value.keepOnline {
                self.pendingOfflineAfterSend = false
                self.offlineAfterSendTimer?.invalidate()
                self.offlineAfterSendTimer = nil
            }
            if wasOnline != value.keepOnline {
                self.updatePresence(value.keepOnline)
            }
        })
    }
    
    deinit {
        assert(self.queue.isCurrent())
        self.shouldKeepOnlinePresenceDisposable?.dispose()
        self.currentRequestDisposable.dispose()
        self.onlineTimer?.invalidate()
        self.offlineAfterSendTimer?.invalidate()
    }

    func acknowledgedCloudSend() {
        guard self.policy.returnOfflineAfterSend, !self.policy.keepOnline else {
            return
        }
        self.pendingOfflineAfterSend = true
        self.sendOfflineAfterAcknowledgementIfNeeded()
    }

    private func sendOfflineAfterAcknowledgementIfNeeded() {
        guard self.pendingOfflineAfterSend, !self.updatingPresence, self.offlineAfterSendTimer == nil else {
            return
        }
        if let lastOfflineRequestTime = self.lastOfflineRequestTime {
            let remaining = 1.0 - (ProcessInfo.processInfo.systemUptime - lastOfflineRequestTime)
            if remaining > 0.0 {
                // Keep a trailing request for acknowledgements that arrived after the previous offline request.
                let timer = SignalKitTimer(timeout: remaining, repeat: false, completion: { [weak self] in
                    guard let self else {
                        return
                    }
                    self.offlineAfterSendTimer = nil
                    self.sendOfflineAfterAcknowledgementIfNeeded()
                }, queue: self.queue)
                self.offlineAfterSendTimer = timer
                timer.start()
                return
            }
        }
        self.pendingOfflineAfterSend = false
        self.updatePresence(false)
    }

    private func updatePresence(_ isOnline: Bool) {
        let request: Signal<Api.Bool, MTRpcError>
        if isOnline {
            let timer = SignalKitTimer(timeout: 30.0, repeat: false, completion: { [weak self] in
                guard let strongSelf = self else {
                    return
                }
                strongSelf.updatePresence(true)
            }, queue: self.queue)
            self.onlineTimer = timer
            timer.start()
            request = self.network.request(Api.functions.account.updateStatus(offline: .boolFalse))
        } else {
            self.onlineTimer?.invalidate()
            self.onlineTimer = nil
            self.lastOfflineRequestTime = ProcessInfo.processInfo.systemUptime
            request = self.network.request(Api.functions.account.updateStatus(offline: .boolTrue))
        }
        self.updatingPresence = true
        self.isPerformingUpdate.set(true)
        self.currentRequestDisposable.set((request
        |> `catch` { _ -> Signal<Api.Bool, NoError> in
            return .single(.boolFalse)
        }
        |> deliverOn(self.queue)).start(completed: { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.updatingPresence = false
            strongSelf.isPerformingUpdate.set(false)
            strongSelf.sendOfflineAfterAcknowledgementIfNeeded()
        }))
    }
}

final class AccountPresenceManager {
    private let queue = Queue()
    private let impl: QueueLocalObject<AccountPresenceManagerImpl>
    
    init(policy: Signal<AccountPresencePolicy, NoError>, network: Network) {
        let queue = self.queue
        self.impl = QueueLocalObject(queue: self.queue, generate: {
            return AccountPresenceManagerImpl(queue: queue, policy: policy, network: network)
        })
    }

    func acknowledgedCloudSend() {
        self.impl.with { impl in
            impl.acknowledgedCloudSend()
        }
    }
    
    func isPerformingUpdate() -> Signal<Bool, NoError> {
        return Signal { subscriber in
            let disposable = MetaDisposable()
            self.impl.with { impl in
                disposable.set(impl.isPerformingUpdate.get().start(next: { value in
                    subscriber.putNext(value)
                }))
            }
            return disposable
        }
    }
}
