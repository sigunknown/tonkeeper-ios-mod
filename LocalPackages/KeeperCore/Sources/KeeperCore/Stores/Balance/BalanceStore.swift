import Foundation
import TonSwift

public final class BalanceStore: Store<BalanceStore.Event, BalanceStore.State> {
    public typealias State = [Wallet: WalletBalanceState]

    @frozen public enum Event {
        case didUpdateBalanceState(wallet: Wallet)
    }

    private let walletsStore: WalletsStore
    private let repository: WalletBalanceRepositoryV2
    private let realBalanceLock = NSLock()
    private var realBalanceStates = [Wallet: WalletBalanceState]()

    init(
        walletsStore: WalletsStore,
        repository: WalletBalanceRepositoryV2
    ) {
        self.walletsStore = walletsStore
        self.repository = repository
        super.init(state: [:])
        setObservations()
    }

    override public func createInitialState() -> State {
        let wallets = walletsStore.wallets
        var state = State()
        for wallet in wallets {
            FakeBalanceStorage.bind(multichainWalletId: wallet.multichainWalletState?.walletId, to: wallet.id)
            do {
                let balance = try repository.getBalance(address: wallet.friendlyAddress)
                let realState = WalletBalanceState.previous(balance)
                setRealBalanceState(realState, for: wallet)
                state[wallet] = applyingFakeBalanceIfNeeded(realState, for: wallet)
            } catch {
                if let fakeNanotons = FakeBalanceStorage.nanotons(for: wallet.id) {
                    state[wallet] = .current(makePlaceholderWalletBalance(tonNanotons: fakeNanotons))
                } else {
                    state[wallet] = nil
                }
            }
        }
        return state
    }

    public func fakeTonBalanceNanotons(for wallet: Wallet) -> Int64? {
        FakeBalanceStorage.nanotons(for: wallet.id)
    }

    public func reapplyFakeBalance(
        for wallet: Wallet,
        completion: (() -> Void)? = nil
    ) {
        FakeBalanceStorage.bind(multichainWalletId: wallet.multichainWalletState?.walletId, to: wallet.id)
        updateState { [weak self] state in
            guard let self else { return nil }
            var updatedState = state
            let baseState = self.realBalanceState(for: wallet)
                ?? (try? self.repository.getBalance(address: wallet.friendlyAddress)).map { .previous($0) }
                ?? state[wallet]
            if let baseState {
                updatedState[wallet] = self.applyingFakeBalanceIfNeeded(baseState, for: wallet)
            } else if let fakeNanotons = FakeBalanceStorage.nanotons(for: wallet.id) {
                updatedState[wallet] = .current(self.makePlaceholderWalletBalance(tonNanotons: fakeNanotons))
            } else {
                updatedState.removeValue(forKey: wallet)
            }
            return StateUpdate(newState: updatedState)
        } completion: { _ in
            self.sendEvent(.didUpdateBalanceState(wallet: wallet))
            completion?()
        }
    }

    public func setFakeTonBalance(
        nanotons: Int64?,
        for wallet: Wallet,
        completion: (() -> Void)? = nil
    ) {
        FakeBalanceStorage.setNanotons(nanotons, for: wallet.id)
        reapplyFakeBalance(for: wallet, completion: completion)
    }

    public func setBalanceState(
        _ balanceState: WalletBalanceState,
        wallet: Wallet
    ) async {
        return await withCheckedContinuation { continuation in
            setBalanceState(balanceState, wallet: wallet) {
                continuation.resume()
            }
        }
    }

    public func setBalanceState(
        _ balanceState: WalletBalanceState,
        wallet: Wallet,
        completion: (() -> Void)?
    ) {
        setRealBalanceState(balanceState, for: wallet)
        let effectiveState = applyingFakeBalanceIfNeeded(balanceState, for: wallet)
        updateState { state in
            var updatedState = state
            updatedState[wallet] = effectiveState
            return StateUpdate(newState: updatedState)
        } completion: { _ in
            self.sendEvent(.didUpdateBalanceState(wallet: wallet))
            completion?()
        }
    }

    private func setObservations() {
        walletsStore.addObserver(self) { observer, event in
            switch event {
            case let .didAddWallets(wallets):
                observer.updateState(wallets: wallets) { [weak observer] in
                    wallets.forEach { observer?.sendEvent(.didUpdateBalanceState(wallet: $0)) }
                }
            default: break
            }
        }
    }

    private func updateState(wallets: [Wallet], completion: @escaping () -> Void) {
        updateState { [weak self] state in
            guard let self else { return nil }
            var updatedState = state
            for wallet in wallets {
                guard state[wallet] == nil else { continue }
                if let balance = try? self.repository.getBalance(address: wallet.friendlyAddress) {
                    let realState = WalletBalanceState.previous(balance)
                    self.setRealBalanceState(realState, for: wallet)
                    updatedState[wallet] = self.applyingFakeBalanceIfNeeded(realState, for: wallet)
                } else if let fakeNanotons = FakeBalanceStorage.nanotons(for: wallet.id) {
                    updatedState[wallet] = .current(self.makePlaceholderWalletBalance(tonNanotons: fakeNanotons))
                }
            }
            return StateUpdate(newState: updatedState)
        } completion: { _ in
            completion()
        }
    }

    private func realBalanceState(for wallet: Wallet) -> WalletBalanceState? {
        realBalanceLock.lock()
        defer { realBalanceLock.unlock() }
        return realBalanceStates[wallet]
    }

    private func setRealBalanceState(_ balanceState: WalletBalanceState, for wallet: Wallet) {
        realBalanceLock.lock()
        defer { realBalanceLock.unlock() }
        realBalanceStates[wallet] = balanceState
    }

    private func applyingFakeBalanceIfNeeded(
        _ balanceState: WalletBalanceState,
        for wallet: Wallet
    ) -> WalletBalanceState {
        let fakeNanotons = FakeBalanceStorage.nanotons(for: wallet.id)
        let original = balanceState.walletBalance
        var didChange = false

        let tonBalance: TonBalance
        if let fakeNanotons {
            tonBalance = TonBalance(amount: fakeNanotons)
            didChange = true
        } else {
            tonBalance = original.balance.tonBalance
        }

        let updatedJettons = original.balance.jettonsBalance.map { jetton -> JettonBalance in
            let assetId = Token.ton(.jetton(jetton.item)).assetId(network: wallet.network)
            guard let fakeQty = FakeBalanceStorage.balance(assetId: assetId, for: wallet.id) else {
                return jetton
            }
            didChange = true
            return JettonBalance(
                item: jetton.item,
                quantity: fakeQty,
                rates: jetton.rates
            )
        }

        guard didChange else { return balanceState }

        let updatedWalletBalance = WalletBalance(
            date: original.date,
            balance: Balance(tonBalance: tonBalance, jettonsBalance: updatedJettons),
            stacking: original.stacking,
            batteryBalance: original.batteryBalance,
            tronBalance: original.tronBalance
        )
        switch balanceState {
        case .current:
            return .current(updatedWalletBalance)
        case .previous:
            return .previous(updatedWalletBalance)
        }
    }

    private func makePlaceholderWalletBalance(tonNanotons: Int64) -> WalletBalance {
        WalletBalance(
            date: Date(),
            balance: Balance(
                tonBalance: TonBalance(amount: tonNanotons),
                jettonsBalance: []
            ),
            stacking: [],
            batteryBalance: nil,
            tronBalance: nil
        )
    }
}
