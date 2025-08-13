# AntKing Contracts

Solidity contracts for the AntKing game, including updated referral logic.

## Build

```bash
npm i
npm run build
```

## Deploy

Provide `ANT_TOKEN` (ERC20 address) and run:

```bash
ANT_TOKEN=0xYourAntTokenAddress npx hardhat run scripts/deploy.js --network <network>
```

## Referral Logic Highlights
- One-time referrer binding via `setReferrer(address)` or implicitly via `becomeKing(address)` if not already set.
- ETH withdrawals apply fees: owner, jackpot, and referral fee to referrer if set.
- Enhanced stats: `getReferralStatsV2`, `getUserReferralBindingInfo`.
- Referrer earnings withdrawal via `withdrawReferralEarnings()`.