// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {TestFhevm} from "@fhevm/forge/TestFhevm.sol";
import {euint64, externalEuint64, eaddress} from "@fhevm/solidity/lib/FHE.sol";
import {VeilClear} from "../src/VeilClear.sol";
import {MockERC7984} from "../src/mocks/MockERC7984.sol";
import {MockSaleToken} from "../src/mocks/MockSaleToken.sol";

contract VeilClearTest is TestFhevm {
    VeilClear veil;
    MockERC7984 cUsdc;
    MockSaleToken rwaToken;

    Account seller;
    Account alice;
    Account bob;
    Account carol;
    Account auditor;
    Account attacker;

    uint256 constant LOT_AMOUNT = 10_000e18;
    uint64 constant DURATION = 1 hours;

    function setUp() public override {
        super.setUp();
        veil = new VeilClear();
        cUsdc = new MockERC7984();
        rwaToken = new MockSaleToken("Treasury Bill Lot", "TBILL", 18);

        seller = makeAccount("seller");
        alice = makeAccount("alice");
        bob = makeAccount("bob");
        carol = makeAccount("carol");
        auditor = makeAccount("auditor");
        attacker = makeAccount("attacker");

        rwaToken.mint(seller.addr, LOT_AMOUNT * 10);
        cUsdc.mint(alice.addr, 10_000_000_000); // 10,000 cUSDC (6 decimals)
        cUsdc.mint(bob.addr, 10_000_000_000);
        cUsdc.mint(carol.addr, 10_000_000_000);
        // attacker intentionally has 0 cUSDC balance!

        vm.prank(seller.addr);
        rwaToken.approve(address(veil), type(uint256).max);

        uint48 opExpiry = uint48(block.timestamp + 7 days);
        vm.prank(alice.addr);
        cUsdc.setOperator(address(veil), opExpiry);
        vm.prank(bob.addr);
        cUsdc.setOperator(address(veil), opExpiry);
        vm.prank(carol.addr);
        cUsdc.setOperator(address(veil), opExpiry);
        vm.prank(attacker.addr);
        cUsdc.setOperator(address(veil), opExpiry);
    }

    function _createAuction(uint64 clearReserve, VeilClear.ClearingMode mode, address aud)
        internal
        returns (uint256 auctionId)
    {
        (externalEuint64 encReserve, bytes memory proof) = encryptUint64(clearReserve, address(veil), seller.addr);
        vm.prank(seller.addr);
        auctionId = veil.createAuction(
            VeilClear.AuctionParams({
                paymentToken: cUsdc,
                saleToken: rwaToken,
                saleAmount: LOT_AMOUNT,
                durationSeconds: DURATION,
                mode: mode,
                auditor: aud,
                metadataURI: "ipfs://veilclear-lot-1"
            }),
            encReserve,
            proof
        );
    }

    function _bid(uint256 auctionId, Account memory bidder, uint64 clearBid) internal {
        (externalEuint64 encBid, bytes memory proof) = encryptUint64(clearBid, address(veil), bidder.addr);
        vm.prank(bidder.addr);
        veil.placeBid(auctionId, encBid, proof);
    }

    function _cBal(Account memory acc) internal returns (uint64) {
        return decrypt(cUsdc.confidentialBalanceOf(acc.addr), address(cUsdc), acc.key);
    }

    // =========================================================================
    // 1. Core Vickrey (2nd-price) Clearing + Conservation of Funds + KMS Proof
    // =========================================================================

    function test_vickreyThreeBidders_exactSecondPriceAndFullConservation() public {
        uint64 reserve = 200_000_000; // 200 cUSDC
        uint256 id = _createAuction(reserve, VeilClear.ClearingMode.Vickrey, auditor.addr);

        // Alice bids 100 (below reserve), Bob bids 500, Carol bids 350
        _bid(id, alice, 100_000_000);
        _bid(id, bob, 500_000_000);
        _bid(id, carol, 350_000_000);

        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);

        // Seller & Auditor can decrypt exact Vickrey clearing price = 350 cUSDC
        euint64 cpHandle = veil.getClearingPriceHandle(id);
        assertEq(decrypt(cpHandle, address(veil), seller.key), 350_000_000);
        assertEq(decrypt(cpHandle, address(veil), auditor.key), 350_000_000);
        assertEq(_cBal(seller), 350_000_000);

        // Refunds are claimable IMMEDIATELY before KMS lot delivery
        vm.prank(alice.addr);
        veil.claimRefund(id);
        vm.prank(bob.addr);
        veil.claimRefund(id);
        vm.prank(carol.addr);
        veil.claimRefund(id);

        // Alice (below reserve) & Carol (2nd place) get 100% back; Bob pays 350 and gets 150 back
        assertEq(_cBal(alice), 10_000_000_000);
        assertEq(_cBal(carol), 10_000_000_000);
        assertEq(_cBal(bob), 10_000_000_000 - 350_000_000);

        // Check per-bidder encrypted receipts: losers see paidPrice == 0, winner sees paidPrice == 350
        (, , , euint64 alicePaid, euint64 aliceRef) = veil.getBidHandles(id, alice.addr);
        (, , , euint64 bobPaid, euint64 bobRef) = veil.getBidHandles(id, bob.addr);
        (, , , euint64 carolPaid, euint64 carolRef) = veil.getBidHandles(id, carol.addr);
        assertEq(decrypt(alicePaid, address(veil), alice.key), 0);
        assertEq(decrypt(aliceRef, address(veil), alice.key), 100_000_000);
        assertEq(decrypt(carolPaid, address(veil), carol.key), 0);
        assertEq(decrypt(carolRef, address(veil), carol.key), 350_000_000);
        assertEq(decrypt(bobPaid, address(veil), bob.key), 350_000_000);
        assertEq(decrypt(bobRef, address(veil), bob.key), 150_000_000);

        // KMS public decryption reveals ONLY winner address (Bob), delivering escrowed TBILL lot
        eaddress winHandle = veil.getWinnerHandle(id);
        (address clearWinner, bytes memory kmsProof) = decryptPublicWithSignatures(winHandle);
        assertEq(clearWinner, bob.addr);

        veil.resolveLotDelivery(id, clearWinner, kmsProof);
        assertEq(rwaToken.balanceOf(bob.addr), LOT_AMOUNT);
        assertEq(rwaToken.balanceOf(address(veil)), 0);
    }

    function test_vickreyReverseOrderAndExactTieBreak() public {
        uint256 id = _createAuction(100_000_000, VeilClear.ClearingMode.Vickrey, address(0));

        // Alice bids 500 first, Bob ALSO bids 500 -> first-mover (Alice) wins and pays competing 500 tie bid!
        _bid(id, alice, 500_000_000);
        _bid(id, bob, 500_000_000);

        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);

        assertEq(decrypt(veil.getClearingPriceHandle(id), address(veil), seller.key), 500_000_000);

        vm.prank(alice.addr);
        veil.claimRefund(id);
        vm.prank(bob.addr);
        veil.claimRefund(id);

        assertEq(_cBal(alice), 10_000_000_000 - 500_000_000);
        assertEq(_cBal(bob), 10_000_000_000);

        (address clearWinner, bytes memory kmsProof) = decryptPublicWithSignatures(veil.getWinnerHandle(id));
        assertEq(clearWinner, alice.addr);
        veil.resolveLotDelivery(id, clearWinner, kmsProof);
        assertEq(rwaToken.balanceOf(alice.addr), LOT_AMOUNT);
    }

    function test_vickreySingleBidderPaysReserve_andZeroReserveFallbackPaysBid() public {
        // Case 1: Reserve = 250, single bid = 600 -> pays 250, refunded 350
        uint256 id1 = _createAuction(250_000_000, VeilClear.ClearingMode.Vickrey, address(0));
        _bid(id1, alice, 600_000_000);
        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id1);
        assertEq(decrypt(veil.getClearingPriceHandle(id1), address(veil), seller.key), 250_000_000);
        vm.prank(alice.addr);
        veil.claimRefund(id1);
        assertEq(_cBal(alice), 10_000_000_000 - 250_000_000);

        // Case 2: Reserve = 0, single bid = 400 -> anti-free-lunch fallback pays 400 (NOT 0!)
        uint256 id2 = _createAuction(0, VeilClear.ClearingMode.Vickrey, address(0));
        _bid(id2, bob, 400_000_000);
        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id2);
        assertEq(decrypt(veil.getClearingPriceHandle(id2), address(veil), seller.key), 400_000_000);
        vm.prank(bob.addr);
        veil.claimRefund(id2);
        assertEq(_cBal(bob), 10_000_000_000 - 400_000_000);
    }

    function test_firstPriceMode_winnerPaysFullHighestBid() public {
        uint256 id = _createAuction(100_000_000, VeilClear.ClearingMode.FirstPrice, address(0));
        _bid(id, alice, 300_000_000);
        _bid(id, bob, 750_000_000);

        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);

        assertEq(decrypt(veil.getClearingPriceHandle(id), address(veil), seller.key), 750_000_000);
        vm.prank(alice.addr);
        veil.claimRefund(id);
        vm.prank(bob.addr);
        veil.claimRefund(id);

        assertEq(_cBal(alice), 10_000_000_000);
        assertEq(_cBal(bob), 10_000_000_000 - 750_000_000);
    }

    function test_reserveNotMet_returnsLotToSellerAndRefundsAllBidders() public {
        uint256 sellerBalBefore = rwaToken.balanceOf(seller.addr);
        uint256 id = _createAuction(900_000_000, VeilClear.ClearingMode.Vickrey, address(0));
        _bid(id, alice, 400_000_000);
        _bid(id, bob, 899_999_999);

        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);

        assertEq(decrypt(veil.getClearingPriceHandle(id), address(veil), seller.key), 0);
        assertEq(_cBal(seller), 0);

        vm.prank(alice.addr);
        veil.claimRefund(id);
        vm.prank(bob.addr);
        veil.claimRefund(id);
        assertEq(_cBal(alice), 10_000_000_000);
        assertEq(_cBal(bob), 10_000_000_000);

        (address clearWinner, bytes memory kmsProof) = decryptPublicWithSignatures(veil.getWinnerHandle(id));
        assertEq(clearWinner, address(0));
        veil.resolveLotDelivery(id, clearWinner, kmsProof);
        assertEq(rwaToken.balanceOf(seller.addr), sellerBalBefore);
    }

    // =========================================================================
    // 2. CRITICAL SECURITY TESTS (ERC-7984 Phantom Bid, ACL Isolation, KMS Proof)
    // =========================================================================

    function test_security_phantomBidWithZeroBalanceCannotWinOrDrainVault() public {
        uint256 id = _createAuction(100_000_000, VeilClear.ClearingMode.Vickrey, address(0));

        // Attacker holds 0 cUSDC but submits an encrypted 999,999,999,999 bid!
        _bid(id, attacker, 999_999_999_999);
        // Honest Alice bids 300 cUSDC
        _bid(id, alice, 300_000_000);

        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);

        // Attacker's ERC-7984 transfer silently collapsed to 0 -> Alice wins at reserve 100 (NOT inflated by attacker!)
        assertEq(decrypt(veil.getClearingPriceHandle(id), address(veil), seller.key), 100_000_000);

        vm.prank(attacker.addr);
        veil.claimRefund(id);
        vm.prank(alice.addr);
        veil.claimRefund(id);

        // Attacker steals 0 wei!
        assertEq(_cBal(attacker), 0);
        assertEq(_cBal(alice), 10_000_000_000 - 100_000_000);
        assertEq(_cBal(seller), 100_000_000);

        (address clearWinner,) = decryptPublicWithSignatures(veil.getWinnerHandle(id));
        assertEq(clearWinner, alice.addr);
    }

    function test_security_aclIsolation_losersAndOutsidersCannotDecryptClearingPriceOrOtherBids() public {
        uint256 id = _createAuction(200_000_000, VeilClear.ClearingMode.Vickrey, address(0));
        _bid(id, alice, 300_000_000);
        _bid(id, bob, 500_000_000);

        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);

        // Loser (Alice) and Attacker are NOT authorized on `clearingPrice` or `encryptedReserve` or Bob's bid
        euint64 cpHandle = veil.getClearingPriceHandle(id);
        euint64 resHandle = veil.getEncryptedReserve(id);
        (, , euint64 bobBidHandle, , ) = veil.getBidHandles(id, bob.addr);

        vm.expectRevert();
        this._externalDecrypt(cpHandle, address(veil), alice.key);

        vm.expectRevert();
        this._externalDecrypt(resHandle, address(veil), attacker.key);

        vm.expectRevert();
        this._externalDecrypt(bobBidHandle, address(veil), alice.key);

        // Seller grants selective auditor access post-finalization -> Auditor CAN decrypt clearingPrice, STILL cannot decrypt Bob's bid!
        vm.prank(seller.addr);
        veil.grantAuditorAccess(id, auditor.addr);
        assertEq(decrypt(cpHandle, address(veil), auditor.key), 300_000_000);

        vm.expectRevert();
        this._externalDecrypt(bobBidHandle, address(veil), auditor.key);
    }

    function _externalDecrypt(euint64 h, address target, uint256 key) external returns (uint64) {
        return decrypt(h, target, key);
    }

    function test_security_forgedKmsWinnerProofReverts() public {
        uint256 id = _createAuction(100_000_000, VeilClear.ClearingMode.Vickrey, address(0));
        _bid(id, alice, 400_000_000);

        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);

        (, bytes memory kmsProof) = decryptPublicWithSignatures(veil.getWinnerHandle(id));

        // Attacker attempts to spoof clearWinner = attacker.addr with Alice's real KMS signature!
        vm.expectRevert();
        veil.resolveLotDelivery(id, attacker.addr, kmsProof);
    }

    function test_guards_shillBidDoubleBidDoubleClaimAndCancel() public {
        uint256 id = _createAuction(100_000_000, VeilClear.ClearingMode.Vickrey, address(0));

        // Seller cannot shill-bid
        (externalEuint64 sBid, bytes memory sProof) = encryptUint64(500_000_000, address(veil), seller.addr);
        vm.prank(seller.addr);
        vm.expectRevert(VeilClear.SellerCannotBid.selector);
        veil.placeBid(id, sBid, sProof);

        // Cancel works before bids
        uint256 idCancel = _createAuction(100_000_000, VeilClear.ClearingMode.Vickrey, address(0));
        vm.prank(seller.addr);
        veil.cancelBeforeBids(idCancel);

        // Once 1 bid is placed, seller CANNOT cancel or rug
        _bid(id, alice, 300_000_000);
        vm.prank(seller.addr);
        vm.expectRevert(VeilClear.BidsAlreadyPlaced.selector);
        veil.cancelBeforeBids(id);

        // Double bid reverts
        (externalEuint64 aBid2, bytes memory aProof2) = encryptUint64(400_000_000, address(veil), alice.addr);
        vm.prank(alice.addr);
        vm.expectRevert(VeilClear.AlreadyBid.selector);
        veil.placeBid(id, aBid2, aProof2);

        // Finalize before end reverts
        vm.expectRevert(VeilClear.BiddingStillOpen.selector);
        veil.finalizeAuction(id);

        // Finalize after end + double claim reverts
        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);
        vm.prank(alice.addr);
        veil.claimRefund(id);
        vm.prank(alice.addr);
        vm.expectRevert(VeilClear.RefundAlreadyClaimed.selector);
        veil.claimRefund(id);
    }

    // =========================================================================
    // 3. Fuzz Test: Vickrey Price & Exact Fund Conservation
    // =========================================================================

    function testFuzz_vickreyConservationOfFunds(uint32 rRaw, uint32 b1Raw, uint32 b2Raw, uint32 b3Raw) public {
        uint64 reserve = uint64(bound(rRaw, 1, 500_000_000));
        uint64 b1 = uint64(bound(b1Raw, 1, 1_000_000_000));
        uint64 b2 = uint64(bound(b2Raw, 1, 1_000_000_000));
        uint64 b3 = uint64(bound(b3Raw, 1, 1_000_000_000));

        uint256 id = _createAuction(reserve, VeilClear.ClearingMode.Vickrey, address(0));
        _bid(id, alice, b1);
        _bid(id, bob, b2);
        _bid(id, carol, b3);

        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);

        vm.prank(alice.addr);
        veil.claimRefund(id);
        vm.prank(bob.addr);
        veil.claimRefund(id);
        vm.prank(carol.addr);
        veil.claimRefund(id);

        // Total cUSDC across seller + alice + bob + carol MUST equal exact starting total (30,000 cUSDC)
        uint256 totalAfter =
            uint256(_cBal(seller)) + uint256(_cBal(alice)) + uint256(_cBal(bob)) + uint256(_cBal(carol));
        assertEq(totalAfter, 30_000_000_000);

        // Verify exact expected Vickrey clearing price
        uint64 hi = 0;
        uint64 sec = 0;
        uint64[3] memory arr = [b1, b2, b3];
        for (uint256 i = 0; i < 3; i++) {
            if (arr[i] >= reserve) {
                if (arr[i] > hi) {
                    sec = hi;
                    hi = arr[i];
                } else if (arr[i] > sec) {
                    sec = arr[i];
                }
            }
        }
        uint64 expectedClearing = hi == 0 ? 0 : (sec > reserve ? sec : reserve);
        assertEq(decrypt(veil.getClearingPriceHandle(id), address(veil), seller.key), expectedClearing);
        assertEq(_cBal(seller), expectedClearing);
    }

    function test_zeroBids_finalizeImmediatelyReturnsSaleLotToSeller() public {
        uint256 sellerBefore = rwaToken.balanceOf(seller.addr);
        uint256 id = _createAuction(200_000_000, VeilClear.ClearingMode.Vickrey, address(0));
        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id);

        (, , , , , , VeilClear.AuctionState st, uint32 cnt, , address rw, ) = veil.getAuctionSummary(id);
        assertEq(uint8(st), uint8(VeilClear.AuctionState.Settled));
        assertEq(cnt, 0);
        assertEq(rw, address(0));
        assertEq(rwaToken.balanceOf(seller.addr), sellerBefore);
    }

    function test_security_feeOnTransferTokenRejected() public {
        MockFeeToken feeTok = new MockFeeToken();
        feeTok.mint(seller.addr, LOT_AMOUNT);
        vm.prank(seller.addr);
        feeTok.approve(address(veil), LOT_AMOUNT);

        (externalEuint64 encReserve, bytes memory proof) = encryptUint64(100_000_000, address(veil), seller.addr);
        vm.prank(seller.addr);
        vm.expectRevert(VeilClear.FeeOnTransferNotSupported.selector);
        veil.createAuction(
            VeilClear.AuctionParams({
                paymentToken: cUsdc,
                saleToken: feeTok,
                saleAmount: LOT_AMOUNT,
                durationSeconds: DURATION,
                mode: VeilClear.ClearingMode.Vickrey,
                auditor: address(0),
                metadataURI: "ipfs://fee-lot"
            }),
            encReserve,
            proof
        );
    }

    function test_concurrentTwoAuctions_isolatedEncryptedAccounting() public {
        uint256 id1 = _createAuction(100_000_000, VeilClear.ClearingMode.Vickrey, address(0));
        uint256 id2 = _createAuction(500_000_000, VeilClear.ClearingMode.FirstPrice, address(0));

        // Auction 1: Alice 400, Bob 250 -> Alice wins at 250
        _bid(id1, alice, 400_000_000);
        _bid(id1, bob, 250_000_000);

        // Auction 2: Carol 800, Alice 600 -> Carol wins at 800 (FirstPrice)
        _bid(id2, carol, 800_000_000);
        _bid(id2, alice, 600_000_000);

        vm.warp(block.timestamp + DURATION);
        veil.finalizeAuction(id1);
        veil.finalizeAuction(id2);

        vm.prank(alice.addr); veil.claimRefund(id1);
        vm.prank(bob.addr);   veil.claimRefund(id1);
        vm.prank(carol.addr); veil.claimRefund(id2);
        vm.prank(alice.addr); veil.claimRefund(id2);

        assertEq(_cBal(seller), 250_000_000 + 800_000_000);
        assertEq(_cBal(alice), 10_000_000_000 - 250_000_000);
        assertEq(_cBal(bob), 10_000_000_000);
        assertEq(_cBal(carol), 10_000_000_000 - 800_000_000);
    }
}

contract MockFeeToken is MockSaleToken {
    constructor() MockSaleToken("Fee Token", "FEE", 18) {}
    function transferFrom(address from, address to, uint256 amount) external override returns (bool) {
        uint256 fee = amount / 100;
        balanceOf[from] -= amount;
        balanceOf[to] += (amount - fee);
        return true;
    }
}
