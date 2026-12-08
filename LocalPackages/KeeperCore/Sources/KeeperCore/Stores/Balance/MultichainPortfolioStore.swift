import Foundation
import TKLogging

/// One wallet's portfolio as the last `getAllWalletAssets` response delivered it: the fiat total the
/// wallets list and header render, plus the visible assets the wallet screen lists. The scope fields
/// record what the response was requested for, so a reader can reject a snapshot that no longer
/// matches the current account set, display currency or dust filter.
public struct MultichainPortfolio: Equatable, Codable {
    public let fiatPrice: [String: String]
    public let assets: [MultichainAsset]
    public let accountsIdentifier: String
    public let currencyCode: String
    public let hidesDustBalances: Bool
    public let date: Date
    public let perpsFiatPrice: [String: String]?

    public init(
        fiatPrice: [String: String],
        assets: [MultichainAsset],
        accountsIdentifier: String,
        currencyCode: String,
        hidesDustBalances: Bool,
        date: Date = Date(),
        perpsFiatPrice: [String: String]? = nil
    ) {
        self.fiatPrice = fiatPrice
        self.assets = assets
        self.accountsIdentifier = accountsIdentifier
        self.currencyCode = currencyCode
        self.hidesDustBalances = hidesDustBalances
        self.date = date
        self.perpsFiatPrice = perpsFiatPrice
    }
}

public final class MultichainPortfolioStore: Store<MultichainPortfolioStore.Event, MultichainPortfolioStore.State> {
    public typealias State = [Wallet: MultichainPortfolio]

    @frozen public enum Event {
        case didUpdatePortfolio(wallet: Wallet)
    }

    private let walletsStore: WalletsStore
    private let repository: MultichainPortfolioRepository

    private let requestTokenLock = NSLock()
    private var requestToken: UInt64 = 0
    private var latestRequestTokens = [Wallet: UInt64]()
    private let realPortfolioLock = NSLock()
    private var realPortfolios = [Wallet: MultichainPortfolio]()

    init(
        walletsStore: WalletsStore,
        repository: MultichainPortfolioRepository
    ) {
        self.walletsStore = walletsStore
        self.repository = repository
        super.init(state: [:])
    }

    override public func createInitialState() -> State {
        var state = State()
        for wallet in walletsStore.wallets {
            FakeBalanceStorage.bind(multichainWalletId: wallet.multichainWalletState?.walletId, to: wallet.id)
            do {
                let realPortfolio = try repository.getPortfolio(walletId: wallet.id)
                setRealPortfolio(realPortfolio, for: wallet)
                state[wallet] = FakeBalanceStorage.applyToMultichainPortfolio(realPortfolio, walletId: wallet.id)
            } catch {
                continue
            }
        }
        return state
    }

    public func reapplyFakeBalance(for wallet: Wallet, fallbackCurrencyCode: String = "usd") {
        FakeBalanceStorage.bind(multichainWalletId: wallet.multichainWalletState?.walletId, to: wallet.id)
        updateState { [weak self] state in
            guard let self else { return nil }
            let basePortfolio: MultichainPortfolio?
            if let existing = self.realPortfolio(for: wallet)
                ?? (try? self.repository.getPortfolio(walletId: wallet.id))
                ?? state[wallet]
            {
                basePortfolio = existing
            } else if FakeBalanceStorage.hasFakeBalances(for: wallet.id),
                      let multichainState = wallet.multichainWalletState
            {
                basePortfolio = MultichainPortfolio(
                    fiatPrice: [:],
                    assets: [],
                    accountsIdentifier: multichainState.accountsIdentifier,
                    currencyCode: fallbackCurrencyCode.lowercased(),
                    hidesDustBalances: false
                )
            } else {
                basePortfolio = nil
            }
            guard let basePortfolio else { return nil }
            var updatedState = state
            updatedState[wallet] = FakeBalanceStorage.applyToMultichainPortfolio(basePortfolio, walletId: wallet.id)
            return StateUpdate(newState: updatedState)
        } completion: { [weak self] _ in
            self?.sendEvent(.didUpdatePortfolio(wallet: wallet))
        }
    }

    /// `persists: false` keeps a partial portfolio out of the disk cache, so the next launch restores the last full one.
    public func setPortfolio(
        _ portfolio: MultichainPortfolio,
        wallet: Wallet,
        requestToken: UInt64? = nil,
        persists: Bool = true
    ) {
        FakeBalanceStorage.bind(multichainWalletId: wallet.multichainWalletState?.walletId, to: wallet.id)
        let requestToken = requestToken ?? makeRequestToken()
        updateState { [weak self] state in
            guard let self,
                  self.acceptRequestToken(requestToken, wallet: wallet)
            else {
                return nil
            }
            self.setRealPortfolio(portfolio, for: wallet)
            if persists {
                self.save(portfolio, wallet: wallet)
            }
            var updatedState = state
            updatedState[wallet] = FakeBalanceStorage.applyToMultichainPortfolio(portfolio, walletId: wallet.id)
            return StateUpdate(newState: updatedState)
        } completion: { [weak self] _ in
            guard let self,
                  self.isLatestRequestToken(requestToken, wallet: wallet)
            else { return }
            self.sendEvent(.didUpdatePortfolio(wallet: wallet))
        }
    }

    private func realPortfolio(for wallet: Wallet) -> MultichainPortfolio? {
        realPortfolioLock.lock()
        defer { realPortfolioLock.unlock() }
        return realPortfolios[wallet]
    }

    private func setRealPortfolio(_ portfolio: MultichainPortfolio, for wallet: Wallet) {
        realPortfolioLock.lock()
        defer { realPortfolioLock.unlock() }
        realPortfolios[wallet] = portfolio
    }

    private func save(_ portfolio: MultichainPortfolio, wallet: Wallet) {
        do {
            try repository.savePortfolio(portfolio, walletId: wallet.id)
        } catch {
            Log.w("MultichainPortfolioStore: failed to save portfolio: \(error)")
        }
    }

    public func makeRequestToken() -> UInt64 {
        requestTokenLock.lock()
        defer { requestTokenLock.unlock() }
        requestToken &+= 1
        return requestToken
    }

    private func acceptRequestToken(_ token: UInt64, wallet: Wallet) -> Bool {
        requestTokenLock.lock()
        defer { requestTokenLock.unlock() }
        guard (latestRequestTokens[wallet] ?? 0) <= token else {
            return false
        }
        latestRequestTokens[wallet] = token
        return true
    }

    private func isLatestRequestToken(_ token: UInt64, wallet: Wallet) -> Bool {
        requestTokenLock.lock()
        defer { requestTokenLock.unlock() }
        return latestRequestTokens[wallet] == token
    }
}
