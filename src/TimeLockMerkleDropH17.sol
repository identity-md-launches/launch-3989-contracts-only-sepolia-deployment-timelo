// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title TimeLockMerkleDropH17
/// @notice Hour 17 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf.
/// A non-token, time-locked Merkle claim vault: inside a fixed 24-hour window, a caller who presents a
/// leaf and a non-empty Merkle proof against the baked-in root records a claim for an index. Nothing is
/// minted, nothing is transferred to claimants, and no fee is charged.
/// @dev Not pausable, not upgradeable, no proxy, no constructor arguments, no constructor logic that
/// reads the clock. The only privileged action is `sweepAfterExpiry`, which lets the fixed `OWNER`
/// withdraw any native ETH the contract happens to hold once the window has closed.
contract TimeLockMerkleDropH17 is ReentrancyGuard {
    /// @notice Which hourly drop of the 24 this contract is.
    uint8 public constant DROP_HOUR = 17;

    /// @notice Human-readable title of this drop.
    string public constant DROP_TITLE = unicode"Hour 17 — Subfactorial Growth: D2=1, D3=2, D4=9, D5=44";

    /// @notice First second at which claims are accepted: 2026-12-31T10:00:00Z.
    uint256 public constant UNLOCK_AT = 1_798_711_200;

    /// @notice First second at which claims are refused again: 2027-01-01T10:00:00Z (UNLOCK_AT + 86400).
    uint256 public constant EXPIRES_AT = 1_798_797_600;

    /// @notice Root of the Merkle tree whose leaves may be claimed.
    bytes32 public constant MERKLE_ROOT = 0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5;

    /// @notice The launch owner: the only account that may call `sweepAfterExpiry`. Fixed for good.
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    /// @dev Packed claim bitmap: bit `index % 256` of word `index / 256`.
    mapping(uint256 wordIndex => uint256 word) private _claimedBitmap;

    /// @dev Who claimed an index, with which leaf and when.
    mapping(uint256 index => ClaimRecord record) private _claimRecords;

    /// @notice A claim was recorded.
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    /// @notice Native ETH arrived at the contract. It stays here until the owner sweeps it after expiry.
    event EtherReceived(address indexed from, uint256 amount);

    /// @notice The owner swept the contract's native ETH balance after expiry.
    event SweptAfterExpiry(address indexed to, uint256 amount);

    /// @notice `claim` was called before `UNLOCK_AT`.
    error NotYetUnlocked();
    /// @notice `claim` was called at or after `EXPIRES_AT`.
    error DropExpired();
    /// @notice The index has already been claimed.
    error AlreadyClaimed();
    /// @notice The proof is empty, or the leaf and proof do not verify against `MERKLE_ROOT`.
    error InvalidProof();
    /// @notice The caller is not `OWNER`.
    error NotOwner();
    /// @notice `sweepAfterExpiry` was called before `EXPIRES_AT`.
    error NotYetExpired();
    /// @notice The sweep recipient is the zero address.
    error ZeroRecipient();
    /// @notice The sweep recipient is this contract, so the sweep would move nothing.
    error SelfRecipient();
    /// @notice The contract holds no native ETH to sweep.
    error NothingToSweep();
    /// @notice The recipient refused the swept ETH.
    error SweepFailed();

    /// @notice Accepts optional native ETH. Nothing in the drop needs it; it can only leave through
    /// `sweepAfterExpiry`.
    receive() external payable {
        emit EtherReceived(msg.sender, msg.value);
    }

    /// @notice Records a claim of `index` for the caller.
    /// @param index The claim slot to mark; each index can be claimed once.
    /// @param leaf The Merkle leaf being claimed.
    /// @param proof Sibling hashes from `leaf` up to `MERKLE_ROOT` (OpenZeppelin sorted-pair hashing).
    /// Must not be empty: the only value an empty proof verifies is `MERKLE_ROOT` itself, which is public,
    /// so accepting it would let an account that knows no leaf of the tree record claims.
    /// @dev The contract does not know how the leaves were built, so it cannot tie `leaf` to `index` or to
    /// the caller. `index` is the slot the claim is recorded under, nothing more. See the README.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();

        uint256 wordIndex = index >> 8;
        uint256 mask = uint256(1) << (index & 0xff);
        uint256 word = _claimedBitmap[wordIndex];
        if (word & mask != 0) revert AlreadyClaimed();
        if (proof.length == 0 || !MerkleProof.verify(proof, MERKLE_ROOT, leaf)) revert InvalidProof();

        // casting to 'uint64' is safe because block.timestamp < EXPIRES_AT here, far below 2**64
        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 claimedAt = uint64(block.timestamp);
        _claimedBitmap[wordIndex] = word | mask;
        _claimRecords[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Sends the contract's whole native ETH balance to `to`. Owner only, and only once the
    /// claim window has closed (`block.timestamp >= EXPIRES_AT`). `to` cannot be the zero address or this
    /// contract.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert NotYetExpired();
        if (to == address(0)) revert ZeroRecipient();
        if (to == address(this)) revert SelfRecipient();

        uint256 amount = address(this).balance;
        if (amount == 0) revert NothingToSweep();

        emit SweptAfterExpiry(to, amount);
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert SweepFailed();
    }

    /// @notice Ticker-style label for explorers and indexers. This contract is not a token.
    function symbol() external pure returns (string memory) {
        return "TLMD17";
    }

    /// @notice Always zero: this contract mints and holds no token.
    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice The account allowed to call `sweepAfterExpiry`.
    function owner() external pure returns (address) {
        return OWNER;
    }

    /// @notice True from `UNLOCK_AT` (inclusive) to `EXPIRES_AT` (exclusive).
    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    /// @notice Whether `index` has been claimed.
    function isClaimed(uint256 index) public view returns (bool) {
        return _claimedBitmap[index >> 8] & (uint256(1) << (index & 0xff)) != 0;
    }

    /// @notice One 256-bit word of the claim bitmap: bit `i` is index `wordIndex * 256 + i`.
    function claimedBitmapWord(uint256 wordIndex) external view returns (uint256) {
        return _claimedBitmap[wordIndex];
    }

    /// @notice The stored claim for `index`; all zero when it has not been claimed.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _claimRecords[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Whether `leaf` with `proof` verifies against `MERKLE_ROOT`. Ignores the clock and claims.
    /// @dev Exactly `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`, so it is true for `MERKLE_ROOT` with an
    /// empty proof. `claim` refuses an empty proof, so that one input verifies here and cannot be claimed.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }
}
