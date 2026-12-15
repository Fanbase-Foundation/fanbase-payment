# Fanbase Payment

Payment for the Fanbase tariffs. A wallet pays for a plan in a dollar stablecoin and gets a key; the backend reads from the contract which plan the key has, whether it is paid for, and for which domain.

## Plans

| Number | Plan | Price | Term |
|---|---|---|---|
| 0 | Free | $0 | 365 days |
| 2 | Advanced, month | $39 | 30 days |
| 3 | Enterprise, month | $59 | 30 days |
| 5 | Advanced, year | $299 | 365 days |
| 6 | Enterprise, year | $499 | 365 days |

Numbers 1 and 4 (Professional in the first contract) are not sold.

## How it works

- `subscribe(plan, token)` buys, renews or changes a plan in any accepted token. `pay()` renews the current plan and `changePlan(plan)` changes it, both in the token of the last payment; if that token is no longer accepted, use `subscribe` with another one.
- The money goes from the caller straight to `collector`. The contract holds no money.
- Days of the same tier are kept: the term is added to the expiry. This also works between the month and the year of one tier. A change of the tier costs the full price of the new plan, starts now, and the rest of the old plan is lost.
- A wallet has one key, made at the first subscription. It always shows the current plan and domain, and `verifyHashKey` returns false once the term is over. The key is not a secret: it can be computed from the wallet address, so the backend must check the domain.
- `getUserLastPayedTimestamp` is the start of the last paid term, so that adding `planToDeadline` gives the expiry. After an early renewal it is in the future. `userToExpiry` gives the expiry directly.
- The owner is the Timelock. It sets prices (whole dollars), accepted tokens and the collector, for new payments only. It cannot change or take away a subscription. The contract is not upgradeable.
- Accept only stablecoins worth one dollar and without a transfer fee. The number of decimals is read from the token when it is added.
- There is no maximum price argument: the approval is the limit. Approve exactly the price, not an unlimited amount.

## Build and test

```
git submodule update --init --recursive
forge build
forge test
```

solc 0.8.18, optimizer 10000 runs.

## License

MIT, see `LICENSE` and `NOTICE`.
