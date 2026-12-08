import BigInt
import Foundation

public struct FakeBalanceAssetPreset: Sendable, Equatable {
    public let assetId: String
    public let chain: MultichainChain
    public let name: String
    public let symbol: String
    public let decimals: Int

    public init(
        assetId: String,
        chain: MultichainChain,
        name: String,
        symbol: String,
        decimals: Int
    ) {
        self.assetId = assetId
        self.chain = chain
        self.name = name
        self.symbol = symbol
        self.decimals = decimals
    }

    public static let ton = FakeBalanceAssetPreset(
        assetId: "ton/mainnet/coin",
        chain: .ton,
        name: "Toncoin",
        symbol: "TON",
        decimals: 9
    )

    public static let btc = FakeBalanceAssetPreset(
        assetId: "btc/mainnet/coin",
        chain: .btc,
        name: "Bitcoin",
        symbol: "BTC",
        decimals: 8
    )

    public static let tonUSDT = FakeBalanceAssetPreset(
        assetId: "ton/mainnet/jetton/0:b113a994b5024a16719f69139328eb759596c38a25f59028b146fecdc3621dfe",
        chain: .ton,
        name: "Tether USD",
        symbol: "USD₮",
        decimals: 6
    )

    public static let eth = FakeBalanceAssetPreset(
        assetId: "eth/mainnet/coin",
        chain: .eth,
        name: "Ethereum",
        symbol: "ETH",
        decimals: 18
    )

    public static let sol = FakeBalanceAssetPreset(
        assetId: "sol/mainnet/coin",
        chain: .sol,
        name: "Solana",
        symbol: "SOL",
        decimals: 9
    )

    public static let allPresets: [FakeBalanceAssetPreset] = [
        .ton,
        .btc,
        .tonUSDT,
        .eth,
        .sol,
    ]
}

public enum FakeBalanceStorage {
    private static let legacyTonKeyPrefix = "tk_fake_ton_balance_nanotons_"
    private static let balancesKeyPrefix = "tk_fake_balances_v2_"
    private static let snapshotsKeyPrefix = "tk_fake_asset_snapshots_v2_"
    private static let multichainWalletMapKey = "tk_fake_multichain_wallet_map_v2"
    private static let lock = NSLock()

    // MARK: - Multichain wallet ID binding

    public static func bind(multichainWalletId: String?, to walletId: String) {
        guard let multichainWalletId, !multichainWalletId.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var map = (UserDefaults.standard.dictionary(forKey: multichainWalletMapKey) as? [String: String]) ?? [:]
        if map[multichainWalletId] != walletId {
            map[multichainWalletId] = walletId
            UserDefaults.standard.set(map, forKey: multichainWalletMapKey)
        }
    }

    public static func resolveWalletId(fromMultichainWalletId multichainWalletId: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let map = (UserDefaults.standard.dictionary(forKey: multichainWalletMapKey) as? [String: String]) ?? [:]
        return map[multichainWalletId] ?? multichainWalletId
    }

    // MARK: - General multi-asset balances

    public static func hasFakeBalances(for walletId: String) -> Bool {
        !allBalances(for: walletId).isEmpty
    }

    public static func allBalances(for walletId: String) -> [String: BigUInt] {
        lock.lock()
        defer { lock.unlock() }
        return loadBalancesUnlocked(for: walletId)
    }

    public static func balance(assetId: String, for walletId: String) -> BigUInt? {
        lock.lock()
        defer { lock.unlock() }
        let balances = loadBalancesUnlocked(for: walletId)
        let normalized = normalize(assetId)
        if let direct = balances[normalized] {
            return direct
        }
        return balances.first(where: { AssetIdComponents.isSameAsset($0.key, assetId) })?.value
    }

    public static func setBalance(
        _ amount: BigUInt?,
        assetId: String,
        for walletId: String,
        snapshot: MultichainAsset? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        var balances = loadBalancesUnlocked(for: walletId)
        let normalized = normalize(assetId)
        // Remove any alias key representing the same asset
        for existingKey in Array(balances.keys) where AssetIdComponents.isSameAsset(existingKey, assetId) {
            balances.removeValue(forKey: existingKey)
        }
        if let amount {
            balances[normalized] = amount
        }
        saveBalancesUnlocked(balances, for: walletId)

        if let snapshot {
            var snapshots = loadSnapshotsUnlocked(for: walletId)
            snapshots[normalized] = snapshot
            saveSnapshotsUnlocked(snapshots, for: walletId)
        }
    }

    public static func saveSnapshot(
        _ snapshot: MultichainAsset,
        assetId: String,
        for walletId: String
    ) {
        lock.lock()
        defer { lock.unlock() }
        var snapshots = loadSnapshotsUnlocked(for: walletId)
        snapshots[normalize(assetId)] = snapshot
        saveSnapshotsUnlocked(snapshots, for: walletId)
    }

    public static func clearAll(for walletId: String) {
        lock.lock()
        defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: balancesKeyPrefix + walletId)
        UserDefaults.standard.removeObject(forKey: snapshotsKeyPrefix + walletId)
        UserDefaults.standard.removeObject(forKey: legacyTonKeyPrefix + walletId)
    }

    public static func summaryText(for walletId: String) -> String {
        let balances = allBalances(for: walletId)
        guard !balances.isEmpty else { return "Off" }
        if balances.count == 1, let (assetId, amount) = balances.first {
            if let preset = FakeBalanceAssetPreset.allPresets.first(where: { AssetIdComponents.isSameAsset($0.assetId, assetId) }) {
                return "\(formatAmount(amount, decimals: preset.decimals)) \(preset.symbol)"
            }
            if let snapshot = cachedSnapshot(assetId: assetId, for: walletId) {
                return "\(formatAmount(amount, decimals: snapshot.asset.decimals)) \(snapshot.asset.symbol)"
            }
        }
        return "\(balances.count) assets"
    }

    // MARK: - Legacy TON convenience (used by BalanceStore)

    public static func nanotons(for walletId: String) -> Int64? {
        guard let tonAmount = balance(assetId: FakeBalanceAssetPreset.ton.assetId, for: walletId),
              tonAmount <= BigUInt(Int64.max)
        else {
            return nil
        }
        return Int64(tonAmount)
    }

    public static func setNanotons(_ nanotons: Int64?, for walletId: String) {
        if let nanotons, nanotons >= 0 {
            setBalance(BigUInt(nanotons), assetId: FakeBalanceAssetPreset.ton.assetId, for: walletId)
        } else {
            setBalance(nil, assetId: FakeBalanceAssetPreset.ton.assetId, for: walletId)
        }
    }

    // MARK: - Simulated Swap (real Swap screen -> fake balances)

    public static func applySimulatedSwap(
        walletId: String,
        fromAsset: MultichainAsset,
        sendAmount: BigUInt,
        toAsset: MultichainAsset,
        receiveAmount: BigUInt
    ) {
        let currentFrom = balance(assetId: fromAsset.asset.assetId, for: walletId) ?? fromAsset.balance
        let newFrom = currentFrom > sendAmount ? (currentFrom - sendAmount) : 0

        let currentTo = balance(assetId: toAsset.asset.assetId, for: walletId) ?? toAsset.balance
        let newTo = currentTo + receiveAmount

        setBalance(newFrom, assetId: fromAsset.asset.assetId, for: walletId, snapshot: fromAsset)
        setBalance(newTo, assetId: toAsset.asset.assetId, for: walletId, snapshot: toAsset)
    }

    // MARK: - Multichain application

    public static func applyToMultichainAssets(
        _ assets: [MultichainAsset],
        multichainWalletId: String,
        appendMissing: Bool = true
    ) -> [MultichainAsset] {
        let walletId = resolveWalletId(fromMultichainWalletId: multichainWalletId)
        return applyToMultichainAssets(assets, walletId: walletId, appendMissing: appendMissing)
    }

    public static func applyToMultichainAssets(
        _ assets: [MultichainAsset],
        walletId: String,
        appendMissing: Bool = true
    ) -> [MultichainAsset] {
        let balances = allBalances(for: walletId)
        guard !balances.isEmpty else { return assets }

        var matchedKeys = Set<String>()
        var updatedSnapshots = [String: MultichainAsset]()

        var updated = assets.map { item -> MultichainAsset in
            guard let match = balances.first(where: { AssetIdComponents.isSameAsset($0.key, item.asset.assetId) }) else {
                return item
            }
            matchedKeys.insert(match.key)
            updatedSnapshots[match.key] = item
            return MultichainAsset(
                asset: item.asset,
                price: item.price,
                isHidden: false,
                balance: match.value,
                marketCap: item.marketCap
            )
        }

        if !updatedSnapshots.isEmpty {
            lock.lock()
            var snapshots = loadSnapshotsUnlocked(for: walletId)
            for (key, asset) in updatedSnapshots {
                snapshots[key] = asset
            }
            saveSnapshotsUnlocked(snapshots, for: walletId)
            lock.unlock()
        }

        guard appendMissing else { return updated }

        // Append any fake-balance assets that the backend didn't return (e.g. BTC or newly swapped coin)
        for (key, fakeAmount) in balances where !matchedKeys.contains(key) && fakeAmount > 0 {
            if let snapshot = cachedSnapshot(assetId: key, for: walletId) {
                updated.append(
                    MultichainAsset(
                        asset: snapshot.asset,
                        price: snapshot.price,
                        isHidden: false,
                        balance: fakeAmount,
                        marketCap: snapshot.marketCap
                    )
                )
            } else if let preset = FakeBalanceAssetPreset.allPresets.first(where: { AssetIdComponents.isSameAsset($0.assetId, key) }) {
                updated.append(makeSyntheticAsset(preset: preset, balance: fakeAmount))
            }
        }

        return updated
    }

    public static func applyToMultichainPortfolio(
        _ portfolio: MultichainPortfolio,
        walletId: String
    ) -> MultichainPortfolio {
        let balances = allBalances(for: walletId)
        guard !balances.isEmpty else { return portfolio }

        let updatedAssets = applyToMultichainAssets(portfolio.assets, walletId: walletId)

        var updatedFiatPrice = portfolio.fiatPrice
        var seenLower = Set<String>()
        var targetCurrencies = [String]()
        for code in updatedFiatPrice.keys {
            let lower = code.lowercased()
            if seenLower.insert(lower).inserted {
                targetCurrencies.append(code)
            }
        }
        for asset in updatedAssets {
            for code in asset.price.prices.keys {
                let lower = code.lowercased()
                if seenLower.insert(lower).inserted {
                    targetCurrencies.append(code)
                }
            }
        }

        for currencyCode in targetCurrencies {
            var deltaFiat = Decimal(0)

            for updatedAsset in updatedAssets {
                let originalBalance = portfolio.assets.first(where: {
                    AssetIdComponents.isSameAsset($0.asset.assetId, updatedAsset.asset.assetId)
                })?.balance ?? 0
                guard originalBalance != updatedAsset.balance,
                      let unitPrice = updatedAsset.price.value(for: currencyCode)
                else {
                    continue
                }
                let oldDec = decimalAmount(originalBalance, decimals: updatedAsset.asset.decimals)
                let newDec = decimalAmount(updatedAsset.balance, decimals: updatedAsset.asset.decimals)
                deltaFiat += (newDec - oldDec) * Decimal(unitPrice)
            }

            let oldRaw = updatedFiatPrice[currencyCode]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            let oldTotal = Decimal(string: oldRaw, locale: Locale(identifier: "en_US_POSIX")) ?? 0
            let newTotal = max(Decimal(0), oldTotal + deltaFiat)
            updatedFiatPrice[currencyCode] = NSDecimalNumber(decimal: newTotal).stringValue
        }

        return MultichainPortfolio(
            fiatPrice: updatedFiatPrice,
            assets: updatedAssets,
            accountsIdentifier: portfolio.accountsIdentifier,
            currencyCode: portfolio.currencyCode,
            hidesDustBalances: portfolio.hidesDustBalances,
            date: portfolio.date,
            perpsFiatPrice: portfolio.perpsFiatPrice
        )
    }

    // MARK: - Formatting helpers

    public static func decimalAmount(_ value: BigUInt, decimals: Int) -> Decimal {
        guard let raw = Decimal(string: value.description, locale: Locale(identifier: "en_US_POSIX")) else {
            return 0
        }
        guard decimals > 0 else { return raw }
        return Decimal(sign: .plus, exponent: -decimals, significand: raw)
    }

    public static func formatAmount(_ value: BigUInt, decimals: Int) -> String {
        let digits = value.description
        guard decimals > 0 else { return digits }
        if digits.count <= decimals {
            let padded = String(repeating: "0", count: decimals - digits.count) + digits
            let trimmed = padded.reversed().drop(while: { $0 == "0" }).reversed()
            return trimmed.isEmpty ? "0" : "0." + String(trimmed)
        }
        let splitIndex = digits.index(digits.endIndex, offsetBy: -decimals)
        let whole = String(digits[..<splitIndex])
        let frac = String(digits[splitIndex...])
        let trimmedFrac = frac.reversed().drop(while: { $0 == "0" }).reversed()
        return trimmedFrac.isEmpty ? whole : "\(whole).\(String(trimmedFrac))"
    }

    public static func parseBaseUnits(from input: String, decimals: Int) -> BigUInt? {
        let cleaned = input
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: " ", with: "")
        guard !cleaned.isEmpty else { return nil }

        let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }

        let wholePart = parts[0].isEmpty ? "0" : String(parts[0])
        let fracPart = parts.count == 2 ? String(parts[1]) : ""

        guard !wholePart.isEmpty,
              wholePart.allSatisfy(\.isASCII),
              wholePart.allSatisfy(\.isNumber),
              fracPart.allSatisfy(\.isASCII),
              fracPart.allSatisfy(\.isNumber)
        else {
            return nil
        }

        let safeDecimals = max(0, decimals)
        let normalizedFrac: String
        if safeDecimals == 0 {
            normalizedFrac = ""
        } else if fracPart.count >= safeDecimals {
            normalizedFrac = String(fracPart.prefix(safeDecimals))
        } else {
            normalizedFrac = fracPart + String(repeating: "0", count: safeDecimals - fracPart.count)
        }

        let combined = wholePart + normalizedFrac
        return BigUInt(combined)
    }

    // MARK: - Private storage helpers

    private static func normalize(_ assetId: String) -> String {
        assetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func loadBalancesUnlocked(for walletId: String) -> [String: BigUInt] {
        var result = [String: BigUInt]()
        if let rawDict = UserDefaults.standard.dictionary(forKey: balancesKeyPrefix + walletId) as? [String: String] {
            for (key, valueStr) in rawDict {
                if let value = BigUInt(valueStr) {
                    result[normalize(key)] = value
                }
            }
        }
        // Migrate legacy v1 TON key if present
        if result[FakeBalanceAssetPreset.ton.assetId] == nil,
           let legacyRaw = UserDefaults.standard.string(forKey: legacyTonKeyPrefix + walletId),
           let legacyVal = Int64(legacyRaw),
           legacyVal >= 0
        {
            result[FakeBalanceAssetPreset.ton.assetId] = BigUInt(legacyVal)
        }
        return result
    }

    private static func saveBalancesUnlocked(_ balances: [String: BigUInt], for walletId: String) {
        if balances.isEmpty {
            UserDefaults.standard.removeObject(forKey: balancesKeyPrefix + walletId)
            UserDefaults.standard.removeObject(forKey: legacyTonKeyPrefix + walletId)
            return
        }
        var rawDict = [String: String]()
        for (key, value) in balances {
            rawDict[normalize(key)] = value.description
        }
        UserDefaults.standard.set(rawDict, forKey: balancesKeyPrefix + walletId)
        UserDefaults.standard.removeObject(forKey: legacyTonKeyPrefix + walletId)
    }

    private static func loadSnapshotsUnlocked(for walletId: String) -> [String: MultichainAsset] {
        guard let data = UserDefaults.standard.data(forKey: snapshotsKeyPrefix + walletId),
              let decoded = try? JSONDecoder().decode([String: MultichainAsset].self, from: data)
        else {
            return [:]
        }
        return decoded
    }

    private static func saveSnapshotsUnlocked(_ snapshots: [String: MultichainAsset], for walletId: String) {
        guard let data = try? JSONEncoder().encode(snapshots) else { return }
        UserDefaults.standard.set(data, forKey: snapshotsKeyPrefix + walletId)
    }

    private static func cachedSnapshot(assetId: String, for walletId: String) -> MultichainAsset? {
        lock.lock()
        defer { lock.unlock() }
        let snapshots = loadSnapshotsUnlocked(for: walletId)
        let normalized = normalize(assetId)
        if let direct = snapshots[normalized] {
            return direct
        }
        return snapshots.first(where: { AssetIdComponents.isSameAsset($0.key, assetId) })?.value
    }

    private static func makeSyntheticAsset(preset: FakeBalanceAssetPreset, balance: BigUInt) -> MultichainAsset {
        MultichainAsset(
            asset: MultichainAssetDetails(
                assetId: preset.assetId,
                chain: preset.chain,
                name: preset.name,
                symbol: preset.symbol,
                decimals: preset.decimals,
                image: "",
                verification: .whitelist,
                capabilities: [.swap]
            ),
            price: MultichainAssetPrice(prices: [:], diff24h: [:], diff7d: [:]),
            isHidden: false,
            balance: balance,
            marketCap: [:]
        )
    }
}
