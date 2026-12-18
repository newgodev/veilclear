# VeilClear ??Confidential Sealed-Bid Vickrey & OTC Settlement Engine

> **Built for the BNB Chain Privacy Hackathon ??Zama Confidential Onchain Finance Track**
> Zero-reveal sealed-bid auctions and private institutional OTC settlement on **BNB Smart Chain Testnet** using **Zama Protocol FHEVM (`v0.14`)** and **OpenZeppelin ERC-7984 (`cUSDCMock`)**.

---

## Why FHE Is Essential Here

Public blockchains break sealed-bid price discovery in two fundamental ways:
1. **Plaintext auctions** leak every bid, reserve price, and bidder balance in real time ??enabling front-running, sniping, and capital-exhaustion attacks.
2. **Commit-reveal auctions** force **every losing bidder to reveal their private valuation** in order to reclaim collateral, and fail completely when a winning bidder refuses to reveal (non-reveal griefing).

**VeilClear** eliminates both flaws structurally using **Fully Homomorphic Encryption (FHE)**:
- **Zero reveal phase:** Bidders submit a single encrypted bid (`externalEuint64` + ZKPoK proof) backed by live ERC-7984 `cUSDCMock` collateral.
- **Homomorphic Vickrey (2nd-Price) & First-Price clearing:** Reserve checks, winner selection, and second-highest bid tracking run strictly on ciphertexts (`FHE.ge`, `FHE.gt`, `FHE.select`, `FHE.max`).
- **Losing bids stay encrypted forever:** Even after settlement, losing valuations, refund amounts, and reserve prices never touch plaintext on-chain.
- **Confidential atomic settlement:** The seller receives the encrypted clearing price in `cUSDCMock` immediately on finalization, while every bidder claims a **branchless confidential refund** without waiting for KMS decryption.
- **Selective compliance disclosure:** An optional `auditor` address can be granted read-only ACL permission on the clearing price and reserve ??without ever exposing any losing bids.

---

## Confidentiality & Access Control Matrix (What Stays Encrypted & Who Can Decrypt)

| State Variable / Value | Type | On-Chain Visibility | Who Can Decrypt (ACL / KMS) |
| :--- | :--- | :--- | :--- |
| `encryptedReserve` | `euint64` | Ciphertext handle only | Contract (`allowThis`), Seller, optional Compliance Auditor |
| `bids[id][bidder].depositedBid` | `euint64` | Ciphertext handle only | Contract, respective Bidder only (**never Seller, Auditor, or other Bidders**) |
| `highestBid` & `secondHighestBid` | `euint64` | Ciphertext handles only | Contract internal only (**never decrypted by any EOA**) |
| `clearingPrice` | `euint64` | Ciphertext handle only | Contract, Seller, optional Compliance Auditor |
| `bids[id][bidder].paidPrice` | `euint64` | Ciphertext handle only | Respective Bidder only (`== clearingPrice` if Winner; **`0` if Loser ??zero price leak!**) |
| `bids[id][bidder].refundAmount` | `euint64` | Ciphertext handle only | Respective Bidder only (`bid - clearingPrice` if Winner; `100% of bid` if Loser) |
| `encryptedWinner` | `eaddress` | Ciphertext during bidding; KMS public decrypt on finalize | Revealed **only after `biddingEnd`** via `FHE.makePubliclyDecryptable` + `FHE.checkSignatures` strictly to deliver the public ERC-20 sale lot |

### Honest Residual Leakage & Threat Model
- **Public metadata:** Auction parameters (`saleToken`, `saleAmount`, `biddingEnd`, `mode`), participant wallet addresses, bid count, and post-finalization lot recipient address are public on BSC.
- **Mitigated attacks:**
  - **ERC-7984 Phantom-Bid Attack (CRITICAL):** OpenZeppelin `ERC7984.confidentialTransferFrom` silently transfers `0` instead of reverting when a caller lacks balance (to avoid balance leakage via revert). A naive auction that records the caller's input ciphertext allows a zero-balance attacker to outbid everyone and drain refunds. **VeilClear exclusively uses the returned `euint64 actualBid = paymentToken.confidentialTransferFrom(...)`** for ranking, reserve qualification (`FHE.gt(actualBid, 0)`), and refund accounting ??mathematically neutralizing phantom bids.
  - **Branchless Underflow / Clearing-Price Leak:** Refunds compute `paidByCaller = FHE.select(isWinner, clearingPrice, 0); refund = FHE.sub(depositedBid, paidByCaller);`. Losers never trigger modular wraparound and decrypt `paidByCaller == 0`, learning nothing about the clearing price.
  - **Seller Shill-Bidding & Rug-Pull:** `SellerCannotBid()` blocks the seller from inflating Vickrey second-price; `cancelBeforeBids()` reverts once `bidCount > 0`.
  - **Forged Winner Delivery:** `resolveLotDelivery()` requires a valid Zama KMS signature verified by `FHE.checkSignatures(handles, abi.encode(clearWinner), decryptionProof)`.
  - **Fee-on-Transfer Escrow Shortfall:** `createAuction()` measures exact `balanceOf` delta and reverts with `FeeOnTransferNotSupported()` if received `< saleAmount`.

---

## Official BNB Smart Chain Testnet Integration (Chain ID `97`)

| Component | BSC Testnet Address / Endpoint |
| :--- | :--- |
| **Network / Chain ID** | BNB Smart Chain Testnet (`97`) |
| **Zama Relayer** | `https://relayer.testnet.zama.org` |
| **Zama ACL** | `0x9Adac873Ae2f737AF011f0778305Cff0B220ac36` |
| **Zama FHEVMExecutor** | `0x24f6bBCd97E2FE90E43cb9C32B89A9828d8Ece08` |
| **Zama InputVerifier** | `0xDd378841F0125656b97818d9d371e1027Df4c424` |
| **Zama KMSVerifier** | `0x1F7CAD0c05fDED5F988683AdfDB4F242b310cdcB` |
| **Official `cUSDCMock` (ERC-7984)** | `0xbD875FBC6048461f703691793049Da082CeF9e78` |
| **Official `USDCMock` (ERC-20)** | `0xf468c93b4f9c5fc72698d0674b7c5c61ced124dc` |
| **Confidential Token Registry** | `0x84c5B9669b1BA109D31096c64AFEF1473Ac4Db43` |

`VeilClear` inherits `ZamaMultiChainConfig` from `@fhevm/solidity@0.14.9`, automatically resolving Zama's coprocessor addresses on local Anvil (`31337`), BSC Testnet (`97`), and BSC Mainnet (`56`).

---

## Quick Start & Verification

### 1. Run Full Foundry FHEVM + Security + Fuzz Test Suite
```bash
forge soldeer install
forge test -vv --fuzz-runs 128
```
Verified **`13/13` passing tests** (0 compiler warnings, `11,756`-byte runtime bytecode), including:
- `test_vickreyThreeBidders_exactSecondPriceAndFullConservation`
- `test_vickreyReverseOrderAndExactTieBreak`
- `test_vickreySingleBidderPaysReserve_andZeroReserveFallbackPaysBid`
- `test_firstPriceMode_winnerPaysFullHighestBid`
- `test_reserveNotMet_returnsLotToSellerAndRefundsAllBidders`
- `test_security_phantomBidWithZeroBalanceCannotWinOrDrainVault`
- `test_security_aclIsolation_losersAndOutsidersCannotDecryptClearingPriceOrOtherBids`
- `test_security_forgedKmsWinnerProofReverts`
- `test_security_feeOnTransferTokenRejected`
- `test_concurrentTwoAuctions_isolatedEncryptedAccounting`
- `test_zeroBids_finalizeImmediatelyReturnsSaleLotToSeller`
- `test_guards_shillBidDoubleBidDoubleClaimAndCancel`
- `testFuzz_vickreyConservationOfFunds` (128 randomized FHE fuzz runs)

### 2. Deploy to BNB Smart Chain Testnet (`97`)
```bash
export PRIVATE_KEY=0x...
forge script script/DeployVeilClear.s.sol \
  --rpc-url https://data-seed-prebsc-1-s1.bnbchain.org:8545 \
  --broadcast
```

### 3. Run the Interactive Web Demo
```bash
cd web
npm install
npm run dev
```

---

## Mainnet Readiness Roadmap
1. **Contract size & HCU discipline:** Deployed bytecode is `11.7 KB` (`< 48%` of EIP-170 limit). Each `placeBid` executes a bounded, `O(1)` homomorphic circuit (zero loops over bidders), keeping Homomorphic Complexity Units (HCU) constant regardless of auction size.
2. **BSC Mainnet switchover:** `ZamaMultiChainConfig` natively supports `chainid == 56` (BSC Mainnet `acl = 0xf54F3959...`, `fhevmExecutor = 0x2bD8708A...`) with zero contract code changes; swap `cUSDCMock` for production ERC-7984 `cUSDT`/`cUSDC`.
3. **Production indexing:** Pair `AuctionCreated`, `SealedBidPlaced`, and `AuctionFinalized` events with Goldsky's Zama decrypted-transfer pipeline for institutional settlement dashboards.

## Live BSC Testnet Deployment (Chain ID 97)
- **VeilClear Contract:** `0xd782C2Da3c6153Ba4c55Fa001ef191C823dEDf82` ([BscScan](https://testnet.bscscan.com/address/0xd782C2Da3c6153Ba4c55Fa001ef191C823dEDf82))
- **Deploy Transaction:** `0x5c7de932a6e8a427fd52cd0885515f775f60410381b75b6577bb87ce64a23a0f` ([BscScan TX](https://testnet.bscscan.com/tx/0x5c7de932a6e8a427fd52cd0885515f775f60410381b75b6577bb87ce64a23a0f))
- **Official Zama cUSDCMock:** `0xbD875FBC6048461f703691793049Da082CeF9e78`
- **Video Pitch (1080p):** https://github.com/newgodev/veilclear/releases/download/v1.0.0/veilclear_pitch_1080p.mp4
