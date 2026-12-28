// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH17} from "../../src/TimeLockMerkleDropH17.sol";
import {MerkleTreeLib} from "../utils/MerkleTreeLib.sol";

/// @notice Drives the drop through its whole life with random callers: time only moves forward, from
/// before the unlock to well after expiry. Every call's outcome is predicted from a model first; a
/// mismatch is counted in `violations` instead of reverting, so no failure can be skipped.
contract DropHandler is Test {
    struct Ghost {
        bool claimed;
        address claimant;
        bytes32 leaf;
        uint64 claimedAt;
    }

    uint256 internal constant UNLOCK_AT = 1_798_711_200;
    uint256 internal constant EXPIRES_AT = 1_798_797_600;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    /// @dev Indices are drawn from a small range so that duplicates and shared bitmap words happen.
    uint256 public constant INDEX_RANGE = 768;

    /// @dev What a claim offers as its leaf.
    uint8 internal constant GENUINE = 0; // a leaf of the tree with its proof
    uint8 internal constant CORRUPT = 1; // a value that is not in the tree
    uint8 internal constant ROOT_EMPTY_PROOF = 2; // the public root with an empty proof
    uint8 internal constant INNER_NODE = 3; // an inner node of the tree with the shorter proof
    uint8 internal constant LEAF_EMPTY_PROOF = 4; // a genuine leaf with its proof left out

    TimeLockMerkleDropH17 public immutable drop;
    bytes32[] internal leaves;
    address[3] internal recipients;

    uint256 public clock;
    uint256 public violations;
    string public lastViolation;

    uint256 public ethIn;
    uint256 public ethSwept;
    uint256 public claimsMade;
    uint256 public claimsRefused;
    uint256 public rootClaimsRefused;
    uint256 public innerNodeClaimsMade;
    uint256 public selfSweepsRefused;
    uint256 public sweepsMade;

    uint256[] internal claimedIndices;
    mapping(uint256 index => Ghost ghost) internal ghosts;

    constructor(TimeLockMerkleDropH17 drop_, bytes32[] memory leaves_) {
        drop = drop_;
        leaves = leaves_;
        recipients = [makeAddr("recipient A"), makeAddr("recipient B"), makeAddr("recipient C")];
        clock = UNLOCK_AT - 3 hours;
    }

    modifier tick(uint256 elapsed) {
        clock += bound(elapsed, 0, 40 minutes);
        vm.warp(clock);
        _;
    }

    function claim(uint256 elapsed, uint256 indexSeed, uint256 leafSeed, address who, bool reuse, uint8 mode)
        external
        tick(elapsed)
    {
        mode = mode % 5;
        uint256 index = reuse && claimedIndices.length > 0
            ? claimedIndices[indexSeed % claimedIndices.length]
            : bound(indexSeed, 0, INDEX_RANGE - 1);
        uint256 position = bound(leafSeed, 0, leaves.length - 1);
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, position);
        bytes32 leaf = leaves[position];
        if (mode == CORRUPT) {
            leaf = keccak256(abi.encode(leaf));
        } else if (mode == ROOT_EMPTY_PROOF) {
            leaf = drop.MERKLE_ROOT();
            proof = new bytes32[](0);
        } else if (mode == LEAF_EMPTY_PROOF) {
            proof = new bytes32[](0);
        } else if (mode == INNER_NODE) {
            // The parent of the leaf and its sibling, proven by the rest of the path. Every leaf of the
            // test tree sits at least two levels below the root, so the shorter proof is never empty.
            leaf = MerkleTreeLib.hashPair(leaf, proof[0]);
            bytes32[] memory shorter = new bytes32[](proof.length - 1);
            for (uint256 i; i < shorter.length; ++i) {
                shorter[i] = proof[i + 1];
            }
            proof = shorter;
        }

        bytes4 expected;
        if (clock < UNLOCK_AT) expected = TimeLockMerkleDropH17.NotYetUnlocked.selector;
        else if (clock >= EXPIRES_AT) expected = TimeLockMerkleDropH17.DropExpired.selector;
        else if (ghosts[index].claimed) expected = TimeLockMerkleDropH17.AlreadyClaimed.selector;
        else if (mode == CORRUPT || proof.length == 0) expected = TimeLockMerkleDropH17.InvalidProof.selector;

        vm.prank(who);
        try drop.claim(index, leaf, proof) {
            if (expected != bytes4(0)) _violation("claim succeeded where it had to revert");
            ghosts[index] = Ghost({claimed: true, claimant: who, leaf: leaf, claimedAt: uint64(clock)});
            claimedIndices.push(index);
            ++claimsMade;
            if (mode == INNER_NODE) ++innerNodeClaimsMade;
        } catch (bytes memory reason) {
            if (expected == bytes4(0) || reason.length != 4 || bytes4(reason) != expected) {
                _violation("claim reverted for the wrong reason");
            }
            ++claimsRefused;
            if (mode == ROOT_EMPTY_PROOF && bytes4(reason) == TimeLockMerkleDropH17.InvalidProof.selector) {
                ++rootClaimsRefused;
            }
        }
    }

    function fund(uint256 elapsed, uint64 amount) external tick(elapsed) {
        vm.deal(address(this), amount);
        (bool ok,) = address(drop).call{value: amount}("");
        if (!ok) _violation("drop refused ETH");
        else ethIn += amount;
    }

    function sweep(uint256 elapsed, bool asOwner, address stranger, uint256 recipientSeed) external tick(elapsed) {
        // One draw in four names the drop itself as the recipient.
        uint256 pick = recipientSeed % (recipients.length + 1);
        address payable to = payable(pick == recipients.length ? address(drop) : recipients[pick]);
        address caller = asOwner ? OWNER : stranger;
        uint256 balance = address(drop).balance;
        uint256 before = to.balance;

        bytes4 expected;
        if (caller != OWNER) expected = TimeLockMerkleDropH17.NotOwner.selector;
        else if (clock < EXPIRES_AT) expected = TimeLockMerkleDropH17.NotYetExpired.selector;
        else if (to == address(drop)) expected = TimeLockMerkleDropH17.SelfRecipient.selector;
        else if (balance == 0) expected = TimeLockMerkleDropH17.NothingToSweep.selector;

        vm.prank(caller);
        try drop.sweepAfterExpiry(to) {
            if (expected != bytes4(0)) _violation("sweep succeeded where it had to revert");
            if (address(drop).balance != 0 || to.balance != before + balance) {
                _violation("sweep moved the wrong amount");
            }
            ethSwept += balance;
            ++sweepsMade;
        } catch (bytes memory reason) {
            if (expected == bytes4(0) || reason.length != 4 || bytes4(reason) != expected) {
                _violation("sweep reverted for the wrong reason");
            }
            if (address(drop).balance != balance || to.balance != before) _violation("a refused sweep moved ETH");
            if (expected == TimeLockMerkleDropH17.SelfRecipient.selector) ++selfSweepsRefused;
        }
    }

    function claimedCount() external view returns (uint256) {
        return claimedIndices.length;
    }

    function claimedIndexAt(uint256 i) external view returns (uint256) {
        return claimedIndices[i];
    }

    function ghost(uint256 index) external view returns (Ghost memory) {
        return ghosts[index];
    }

    function recipientsBalance() external view returns (uint256 total) {
        for (uint256 i; i < recipients.length; ++i) {
            total += recipients[i].balance;
        }
    }

    function _violation(string memory what) private {
        ++violations;
        lastViolation = what;
    }
}
