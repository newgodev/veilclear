// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {FHE, ebool, euint64, eaddress, externalEuint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaMultiChainConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {IERC7984} from "./interfaces/IERC7984.sol";
import {IERC20Minimal, SafeERC20Minimal} from "./interfaces/IERC20Minimal.sol";

/// @title VeilClear — Confidential Sealed-Bid Vickrey & First-Price OTC Settlement Engine
/// @author newgodev
/// @notice Runs zero-reveal sealed-bid auctions on BNB Smart Chain using Zama FHEVM + ERC-7984 (cUSDC).
/// @dev Confidentiality guarantees:
///      - Reserve prices, individual bids, winning clearing price, and excess refunds NEVER appear in plaintext on-chain.
///      - Losing bids remain encrypted forever; non-reveal griefing is structurally impossible.
///      - ERC-7984 silent zero-transfer defense: every bid uses the ACTUAL `euint64` returned by
///        `confidentialTransferFrom`, making zero-balance phantom bids mathematically impossible.
///      - Branchless refund math (`paidByCaller = select(isWinner, clearingPrice, 0); refund = bid - paidByCaller`)
///        guarantees zero modular underflow and prevents losers from learning the clearing price.
///      - Only `encryptedWinner` is publicly decrypted via Zama KMS (`FHE.checkSignatures`) to deliver the escrowed
///        public ERC-20 sale lot (or return it to the seller if the reserve was not met).
contract VeilClear is ZamaMultiChainConfig {
    using SafeERC20Minimal for IERC20Minimal;

    enum ClearingMode {
        Vickrey, // Winner pays max(secondHighestBid, reserve); single bid with 0 reserve pays highestBid
        FirstPrice // Winner pays highestBid
    }

    enum AuctionState {
        Open,
        Finalized,
        Settled,
        Cancelled
    }

    struct Auction {
        address seller;
        IERC7984 paymentToken;
        IERC20Minimal saleToken;
        uint256 saleAmount;
        uint64 biddingEnd;
        ClearingMode mode;
        AuctionState state;
        uint32 bidCount;
        address auditor;
        address resolvedWinner;
        string metadataURI;
        // Encrypted FHE state (never revealed in plaintext on-chain)
        euint64 encryptedReserve;
        euint64 highestBid;
        euint64 secondHighestBid;
        euint64 clearingPrice;
        eaddress encryptedWinner;
        ebool hasQualifyingBid;
    }

    struct BidRecord {
        bool exists;
        bool refundClaimed;
        euint64 depositedBid;
        euint64 paidPrice;
        euint64 refundAmount;
    }

    uint64 public constant MIN_DURATION = 60; // 1 minute (enables fast BSC Testnet demos)
    uint64 public constant MAX_DURATION = 30 days;

    uint256 public auctionCount;
    uint256 private _locked = 1;

    mapping(uint256 => Auction) private _auctions;
    mapping(uint256 => mapping(address => BidRecord)) private _bids;

    error InvalidAddress();
    error InvalidAmount();
    error InvalidDuration();
    error FeeOnTransferNotSupported();
    error AuctionNotFound();
    error AuctionNotOpen();
    error AuctionNotFinalized();
    error BiddingClosed();
    error BiddingStillOpen();
    error SellerCannotBid();
    error OperatorNotApproved();
    error AlreadyBid();
    error NoBidFound();
    error RefundAlreadyClaimed();
    error OnlySeller();
    error BidsAlreadyPlaced();
    error Reentrancy();

    event AuctionCreated(
        uint256 indexed auctionId,
        address indexed seller,
        address indexed paymentToken,
        address saleToken,
        uint256 saleAmount,
        uint64 biddingEnd,
        ClearingMode mode
    );

    event SealedBidPlaced(uint256 indexed auctionId, address indexed bidder, uint32 bidIndex);
    event AuctionFinalized(uint256 indexed auctionId, bytes32 winnerHandle);
    event LotDelivered(uint256 indexed auctionId, address indexed recipient, bool reserveMet, uint256 saleAmount);
    event RefundClaimed(uint256 indexed auctionId, address indexed bidder);
    event AuditorGranted(uint256 indexed auctionId, address indexed auditor);
    event AuctionCancelled(uint256 indexed auctionId, address indexed seller);

    modifier nonReentrant() {
        if (_locked != 1) revert Reentrancy();
        _locked = 2;
        _;
        _locked = 1;
    }

    /// @notice Create a new confidential sealed-bid auction and escrow the ERC-20 sale lot.
    /// @param paymentToken ERC-7984 confidential stablecoin (e.g., BSC Testnet cUSDCMock).
    /// @param saleToken Public ERC-20 token lot being auctioned.
    /// @param saleAmount Exact amount of `saleToken` escrowed in this contract.
    /// @param durationSeconds Duration of the sealed-bid window (between MIN_DURATION and MAX_DURATION).
    /// @param mode ClearingMode.Vickrey (second-price) or ClearingMode.FirstPrice.
    /// @param auditor Optional compliance auditor address allowed to decrypt final clearing price (address(0) for none).
    /// @param metadataURI Off-chain title/description URI (e.g., IPFS/HTTPS/plain label).
    /// @param encReserve Encrypted reserve floor price (in paymentToken units).
    /// @param reserveProof Zama ZKPoK proof for `encReserve`.
    struct AuctionParams {
        IERC7984 paymentToken;
        IERC20Minimal saleToken;
        uint256 saleAmount;
        uint64 durationSeconds;
        ClearingMode mode;
        address auditor;
        string metadataURI;
    }

    function createAuction(AuctionParams calldata params, externalEuint64 encReserve, bytes calldata reserveProof)
        external
        nonReentrant
        returns (uint256 auctionId)
    {
        if (address(params.paymentToken) == address(0) || address(params.saleToken) == address(0)) {
            revert InvalidAddress();
        }
        if (params.saleAmount == 0) revert InvalidAmount();
        if (params.durationSeconds < MIN_DURATION || params.durationSeconds > MAX_DURATION) revert InvalidDuration();

        // Escrow saleToken and reject fee-on-transfer tokens
        uint256 balBefore = params.saleToken.balanceOf(address(this));
        params.saleToken.safeTransferFrom(msg.sender, address(this), params.saleAmount);
        if (params.saleToken.balanceOf(address(this)) - balBefore != params.saleAmount) {
            revert FeeOnTransferNotSupported();
        }

        auctionId = ++auctionCount;
        uint64 biddingEnd = uint64(block.timestamp) + params.durationSeconds;

        Auction storage a = _auctions[auctionId];
        a.seller = msg.sender;
        a.paymentToken = params.paymentToken;
        a.saleToken = params.saleToken;
        a.saleAmount = params.saleAmount;
        a.biddingEnd = biddingEnd;
        a.mode = params.mode;
        a.state = AuctionState.Open;
        a.auditor = params.auditor;
        a.metadataURI = params.metadataURI;

        _initEncryptedAuctionState(a, FHE.fromExternal(encReserve, reserveProof), msg.sender, params.auditor);

        emit AuctionCreated(
            auctionId,
            msg.sender,
            address(params.paymentToken),
            address(params.saleToken),
            params.saleAmount,
            biddingEnd,
            params.mode
        );
    }

    function _initEncryptedAuctionState(Auction storage a, euint64 reserve, address seller, address auditor) internal {
        euint64 zero = FHE.asEuint64(0);
        a.encryptedReserve = reserve;
        a.highestBid = zero;
        a.secondHighestBid = zero;
        a.clearingPrice = zero;
        a.encryptedWinner = FHE.asEaddress(address(0));
        a.hasQualifyingBid = FHE.asEbool(false);

        FHE.allowThis(a.encryptedReserve);
        FHE.allow(a.encryptedReserve, seller);
        if (auditor != address(0)) {
            FHE.allow(a.encryptedReserve, auditor);
        }
        FHE.allowThis(a.highestBid);
        FHE.allowThis(a.secondHighestBid);
        FHE.allowThis(a.clearingPrice);
        FHE.allowThis(a.encryptedWinner);
        FHE.allowThis(a.hasQualifyingBid);
    }

    /// @notice Submit a single encrypted sealed bid backed by real ERC-7984 confidential collateral.
    /// @dev Caller must first authorize this contract via `paymentToken.setOperator(address(veilClear), until)`.
    ///      Uses the ACTUAL `euint64` returned by `confidentialTransferFrom` so zero-balance phantom bids
    ///      collapse to 0 and can never win or inflate the Vickrey clearing price.
    function placeBid(uint256 auctionId, externalEuint64 encBid, bytes calldata inputProof) external nonReentrant {
        Auction storage a = _auctions[auctionId];
        if (a.seller == address(0)) revert AuctionNotFound();
        if (a.state != AuctionState.Open) revert AuctionNotOpen();
        if (block.timestamp >= a.biddingEnd) revert BiddingClosed();
        if (msg.sender == a.seller) revert SellerCannotBid();

        BidRecord storage rec = _bids[auctionId][msg.sender];
        if (rec.exists) revert AlreadyBid();
        if (!a.paymentToken.isOperator(msg.sender, address(this))) revert OperatorNotApproved();

        euint64 requestedBid = FHE.fromExternal(encBid, inputProof);
        FHE.allowThis(requestedBid);
        FHE.allowTransient(requestedBid, address(a.paymentToken));

        // CRITICAL ERC-7984 SECURITY PATTERN:
        // Pull collateral first and use the ACTUAL transferred ciphertext (`actualBid`), NOT `requestedBid`.
        euint64 actualBid = a.paymentToken.confidentialTransferFrom(msg.sender, address(this), requestedBid);

        _updateEncryptedRanking(a, actualBid, msg.sender);

        rec.exists = true;
        rec.depositedBid = actualBid;
        FHE.allowThis(actualBid);
        FHE.allow(actualBid, msg.sender);

        emit SealedBidPlaced(auctionId, msg.sender, a.bidCount);
    }

    function _updateEncryptedRanking(Auction storage a, euint64 actualBid, address bidder) internal {
        ebool meetsReserve = FHE.and(FHE.gt(actualBid, FHE.asEuint64(0)), FHE.ge(actualBid, a.encryptedReserve));
        ebool beatsHighest = FHE.and(meetsReserve, FHE.gt(actualBid, a.highestBid));
        ebool beatsSecond = FHE.and(meetsReserve, FHE.gt(actualBid, a.secondHighestBid));

        a.secondHighestBid = FHE.select(beatsHighest, a.highestBid, FHE.select(beatsSecond, actualBid, a.secondHighestBid));
        a.highestBid = FHE.select(beatsHighest, actualBid, a.highestBid);
        a.encryptedWinner = FHE.select(beatsHighest, FHE.asEaddress(bidder), a.encryptedWinner);
        a.hasQualifyingBid = FHE.or(a.hasQualifyingBid, meetsReserve);
        a.bidCount += 1;

        FHE.allowThis(a.secondHighestBid);
        FHE.allowThis(a.highestBid);
        FHE.allowThis(a.encryptedWinner);
        FHE.allowThis(a.hasQualifyingBid);
    }

    /// @notice Finalize bidding after `biddingEnd`, compute the confidential clearing price, pay the seller
    ///         confidentially in ERC-7984, and open ONLY `encryptedWinner` for KMS public decryption.
    function finalizeAuction(uint256 auctionId) external nonReentrant {
        Auction storage a = _auctions[auctionId];
        if (a.seller == address(0)) revert AuctionNotFound();
        if (a.state != AuctionState.Open) revert AuctionNotOpen();
        if (block.timestamp < a.biddingEnd) revert BiddingStillOpen();

        // Fast-path when zero bids were placed: immediately settle & return escrowed lot with zero KMS wait.
        if (a.bidCount == 0) {
            a.state = AuctionState.Settled;
            a.resolvedWinner = address(0);
            a.saleToken.safeTransfer(a.seller, a.saleAmount);
            emit LotDelivered(auctionId, a.seller, false, a.saleAmount);
            return;
        }

        euint64 zero = FHE.asEuint64(0);
        euint64 rawPrice;
        if (a.mode == ClearingMode.Vickrey) {
            // Vickrey 2nd-price with reserve floor; if reserve == 0 and only 1 bidder, fallback to highestBid.
            euint64 vickreyFloor = FHE.max(a.secondHighestBid, a.encryptedReserve);
            rawPrice = FHE.select(FHE.eq(vickreyFloor, zero), a.highestBid, vickreyFloor);
        } else {
            rawPrice = a.highestBid;
        }

        euint64 finalClearingPrice = FHE.select(a.hasQualifyingBid, rawPrice, zero);
        a.clearingPrice = finalClearingPrice;
        a.state = AuctionState.Finalized;

        FHE.allowThis(a.clearingPrice);
        FHE.allow(a.clearingPrice, a.seller);
        if (a.auditor != address(0)) {
            FHE.allow(a.clearingPrice, a.auditor);
        }

        // Pay seller immediately & confidentially — clearing price stays encrypted on-chain!
        FHE.allowTransient(a.clearingPrice, address(a.paymentToken));
        a.paymentToken.confidentialTransfer(a.seller, a.clearingPrice);

        // Reveal ONLY the winner address (never any bid or clearing price) so the public ERC-20 lot can be delivered.
        FHE.makePubliclyDecryptable(a.encryptedWinner);

        emit AuctionFinalized(auctionId, eaddress.unwrap(a.encryptedWinner));
    }

    /// @notice Deliver the escrowed ERC-20 sale lot to the KMS-verified winner (or return to seller if reserve unmet).
    /// @param auctionId Auction ID in `Finalized` state.
    /// @param clearWinner Plaintext winner address decrypted by Zama KMS (`address(0)` if no qualifying bid).
    /// @param decryptionProof Zama KMS multi-sig proof verified via `FHE.checkSignatures`.
    function resolveLotDelivery(uint256 auctionId, address clearWinner, bytes calldata decryptionProof)
        external
        nonReentrant
    {
        Auction storage a = _auctions[auctionId];
        if (a.seller == address(0)) revert AuctionNotFound();
        if (a.state != AuctionState.Finalized) revert AuctionNotFinalized();

        bytes32[] memory handles = new bytes32[](1);
        handles[0] = eaddress.unwrap(a.encryptedWinner);
        FHE.checkSignatures(handles, abi.encode(clearWinner), decryptionProof);

        a.state = AuctionState.Settled;
        a.resolvedWinner = clearWinner;

        bool reserveMet = clearWinner != address(0);
        address recipient = reserveMet ? clearWinner : a.seller;
        a.saleToken.safeTransfer(recipient, a.saleAmount);

        emit LotDelivered(auctionId, recipient, reserveMet, a.saleAmount);
    }

    /// @notice Branchless confidential refund claim available immediately once `Finalized` (or `Settled`).
    /// @dev Losers receive 100% of `depositedBid` and decrypt `paidPrice == 0` (never learning clearingPrice).
    ///      The winner receives `depositedBid - clearingPrice` and decrypts `paidPrice == clearingPrice`.
    function claimRefund(uint256 auctionId) external nonReentrant {
        Auction storage a = _auctions[auctionId];
        if (a.seller == address(0)) revert AuctionNotFound();
        if (a.state != AuctionState.Finalized && a.state != AuctionState.Settled) revert AuctionNotFinalized();

        BidRecord storage rec = _bids[auctionId][msg.sender];
        if (!rec.exists) revert NoBidFound();
        if (rec.refundClaimed) revert RefundAlreadyClaimed();
        rec.refundClaimed = true;

        ebool isWinner = FHE.eq(a.encryptedWinner, FHE.asEaddress(msg.sender));
        euint64 paidByCaller = FHE.select(isWinner, a.clearingPrice, FHE.asEuint64(0));
        euint64 refund = FHE.sub(rec.depositedBid, paidByCaller);

        rec.paidPrice = paidByCaller;
        rec.refundAmount = refund;

        FHE.allowThis(paidByCaller);
        FHE.allow(paidByCaller, msg.sender);
        FHE.allowThis(refund);
        FHE.allow(refund, msg.sender);

        FHE.allowTransient(refund, address(a.paymentToken));
        a.paymentToken.confidentialTransfer(msg.sender, refund);

        emit RefundClaimed(auctionId, msg.sender);
    }

    /// @notice Seller can grant selective compliance read access to the encrypted clearing price (never losing bids).
    function grantAuditorAccess(uint256 auctionId, address newAuditor) external {
        Auction storage a = _auctions[auctionId];
        if (a.seller == address(0)) revert AuctionNotFound();
        if (msg.sender != a.seller) revert OnlySeller();
        if (newAuditor == address(0)) revert InvalidAddress();

        a.auditor = newAuditor;
        FHE.allow(a.encryptedReserve, newAuditor);
        if (a.state == AuctionState.Finalized || a.state == AuctionState.Settled) {
            FHE.allow(a.clearingPrice, newAuditor);
        }

        emit AuditorGranted(auctionId, newAuditor);
    }

    /// @notice Seller may cancel an auction ONLY if zero bids have been placed, reclaiming the escrowed lot.
    function cancelBeforeBids(uint256 auctionId) external nonReentrant {
        Auction storage a = _auctions[auctionId];
        if (a.seller == address(0)) revert AuctionNotFound();
        if (msg.sender != a.seller) revert OnlySeller();
        if (a.state != AuctionState.Open) revert AuctionNotOpen();
        if (a.bidCount != 0) revert BidsAlreadyPlaced();

        a.state = AuctionState.Cancelled;
        a.saleToken.safeTransfer(a.seller, a.saleAmount);

        emit AuctionCancelled(auctionId, a.seller);
    }

    // -------------------------------------------------------------------------
    // Views (return plaintext metadata OR ACL-gated FHE handles)
    // -------------------------------------------------------------------------

    function getAuctionSummary(uint256 auctionId)
        external
        view
        returns (
            address seller,
            address paymentToken,
            address saleToken,
            uint256 saleAmount,
            uint64 biddingEnd,
            ClearingMode mode,
            AuctionState state,
            uint32 bidCount,
            address auditor,
            address resolvedWinner,
            string memory metadataURI
        )
    {
        Auction storage a = _auctions[auctionId];
        if (a.seller == address(0)) revert AuctionNotFound();
        return (
            a.seller,
            address(a.paymentToken),
            address(a.saleToken),
            a.saleAmount,
            a.biddingEnd,
            a.mode,
            a.state,
            a.bidCount,
            a.auditor,
            a.resolvedWinner,
            a.metadataURI
        );
    }

    function getEncryptedReserve(uint256 auctionId) external view returns (euint64) {
        return _auctions[auctionId].encryptedReserve;
    }

    function getClearingPriceHandle(uint256 auctionId) external view returns (euint64) {
        return _auctions[auctionId].clearingPrice;
    }

    function getWinnerHandle(uint256 auctionId) external view returns (eaddress) {
        return _auctions[auctionId].encryptedWinner;
    }

    function getBidHandles(uint256 auctionId, address bidder)
        external
        view
        returns (bool exists, bool refundClaimed, euint64 depositedBid, euint64 paidPrice, euint64 refundAmount)
    {
        BidRecord storage rec = _bids[auctionId][bidder];
        return (rec.exists, rec.refundClaimed, rec.depositedBid, rec.paidPrice, rec.refundAmount);
    }
}
