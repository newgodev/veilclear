// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {FHE, ebool, euint64, externalEuint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaMultiChainConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {IERC7984} from "../interfaces/IERC7984.sol";

/// @notice Faithful ERC-7984 test mock mirroring OpenZeppelin Confidential ERC-7984 semantics:
///         - Operator approval with expiry timestamp
///         - FHE.isSenderAllowed enforcement on passed handles
///         - Silent zero-transfer when balance < requested amount (never leaks balance via revert!)
contract MockERC7984 is ZamaMultiChainConfig, IERC7984 {
    string public override name = "Confidential USDC (Mock)";
    string public override symbol = "cUSDCMock";
    uint8 public override decimals = 6;

    mapping(address => euint64) private _balances;
    mapping(address => mapping(address => uint48)) private _operators;

    error UnauthorizedSpender(address holder, address spender);
    error UnauthorizedCiphertext(euint64 handle, address caller);

    function mint(address to, uint64 clearAmount) external {
        euint64 delta = FHE.asEuint64(clearAmount);
        euint64 nextBal = FHE.isInitialized(_balances[to]) ? FHE.add(_balances[to], delta) : delta;
        _balances[to] = nextBal;
        FHE.allowThis(nextBal);
        FHE.allow(nextBal, to);
    }

    function confidentialBalanceOf(address account) external view override returns (euint64) {
        return _balances[account];
    }

    function setOperator(address operator, uint48 until) external override {
        _operators[msg.sender][operator] = until;
    }

    function isOperator(address holder, address spender) public view override returns (bool) {
        return holder == spender || block.timestamp <= _operators[holder][spender];
    }

    function confidentialTransfer(address to, euint64 amount) external override returns (euint64 transferred) {
        if (!FHE.isSenderAllowed(amount)) revert UnauthorizedCiphertext(amount, msg.sender);
        return _transfer(msg.sender, to, amount);
    }

    function confidentialTransferFrom(address from, address to, euint64 amount)
        external
        override
        returns (euint64 transferred)
    {
        if (!isOperator(from, msg.sender)) revert UnauthorizedSpender(from, msg.sender);
        if (!FHE.isSenderAllowed(amount)) revert UnauthorizedCiphertext(amount, msg.sender);
        return _transfer(from, to, amount);
    }

    function confidentialTransferFrom(
        address from,
        address to,
        externalEuint64 encryptedAmount,
        bytes calldata inputProof
    ) external override returns (euint64 transferred) {
        if (!isOperator(from, msg.sender)) revert UnauthorizedSpender(from, msg.sender);
        euint64 amount = FHE.fromExternal(encryptedAmount, inputProof);
        return _transfer(from, to, amount);
    }

    function _transfer(address from, address to, euint64 amount) internal returns (euint64 transferred) {
        euint64 fromBal = FHE.isInitialized(_balances[from]) ? _balances[from] : FHE.asEuint64(0);
        ebool hasEnough = FHE.ge(fromBal, amount);
        transferred = FHE.select(hasEnough, amount, FHE.asEuint64(0));

        euint64 newFrom = FHE.sub(fromBal, transferred);
        _balances[from] = newFrom;
        FHE.allowThis(newFrom);
        FHE.allow(newFrom, from);

        euint64 toBal = FHE.isInitialized(_balances[to]) ? _balances[to] : FHE.asEuint64(0);
        euint64 newTo = FHE.add(toBal, transferred);
        _balances[to] = newTo;
        FHE.allowThis(newTo);
        FHE.allow(newTo, to);

        FHE.allowThis(transferred);
        FHE.allow(transferred, from);
        FHE.allow(transferred, to);
        FHE.allow(transferred, msg.sender);
    }
}
