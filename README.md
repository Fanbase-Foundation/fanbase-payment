# Fanbase Payment

Fanbase Payment sells subscriptions to the Fanbase plans. A wallet pays in a dollar stablecoin and gets a key, which shows its current plan, expiry and domain on chain.

[`FanbasePayment`](contracts/FanbasePayment.sol) is the only contract. It is not upgradeable and holds no money: payments go straight from the buyer to the Fanbase wallet.

## Plans

| Number | Plan | Price | Term |
|---|---|---|---|
| 0 | Free | $0 | 365 days |
| 2 | Advanced, monthly | $39 | 30 days |
| 3 | Enterprise, monthly | $59 | 30 days |
| 5 | Advanced, annual | $299 | 365 days |
| 6 | Enterprise, annual | $499 | 365 days |

## How it works

- `subscribe` buys, renews or changes a plan in any accepted stablecoin. `pay` and `changePlan` do the same in the stablecoin of the last payment.
- An early renewal keeps the remaining days, also between the monthly and the annual plan of one tier.
- A change between Advanced and Enterprise starts at once at the full price, and the remaining days are lost.
- Every wallet has one key. It is public, not a password: it is tied to the domain that the wallet registers.
- The owner sets prices, accepted stablecoins and the receiving wallet for new payments. It cannot change or cancel a paid subscription.

Approve exactly the price of the plan, not an unlimited amount.

## Deployments

Ethereum (1), Arbitrum One (42161), Optimism (10), Polygon (137) and Avalanche (43114) have the same addresses:

| Contract | Address | Explorers |
|---|---|---|
| FanbasePayment | `0x04cfe034F33D236fc9e6aA17145F9A2Ba838a227` | [Ethereum](https://etherscan.io/address/0x04cfe034F33D236fc9e6aA17145F9A2Ba838a227) · [Arbitrum One](https://arbiscan.io/address/0x04cfe034F33D236fc9e6aA17145F9A2Ba838a227) · [Optimism](https://optimistic.etherscan.io/address/0x04cfe034F33D236fc9e6aA17145F9A2Ba838a227) · [Polygon](https://polygonscan.com/address/0x04cfe034F33D236fc9e6aA17145F9A2Ba838a227) · [Avalanche](https://snowscan.xyz/address/0x04cfe034F33D236fc9e6aA17145F9A2Ba838a227) |

BNB Chain (56) has its own addresses. Do not use the ones above there:

| Contract | Address |
|---|---|
| FanbasePayment | [`0xe4040b117D059d677Ba9aFAA2997873a0045b76B`](https://bscscan.com/address/0xe4040b117D059d677Ba9aFAA2997873a0045b76B) |

### Testnet

Arbitrum Sepolia (421614), for testing only:

| Contract | Address |
|---|---|
| FanbasePayment | [`0x32dF79aDAf37e76ae8300858951239A8B6729617`](https://sepolia.arbiscan.io/address/0x32dF79aDAf37e76ae8300858951239A8B6729617) |

## Build and test

Requires [Foundry](https://book.getfoundry.sh).

```
git submodule update --init --recursive
forge build
forge test
```

## License

MIT, see [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).
