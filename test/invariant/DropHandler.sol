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

    function claim(uint256 elapsed, uint256 indexSeed, uint256 leafSeed, address who, bool reuse, bool corrupt)
        external
        tick(elapsed)
    {
        uint256 index = reuse && claimedIndices.length > 0
            ? claimedIndices[indexSeed % claimedIndices.length]
            : bound(indexSeed, 0, INDEX_RANGE - 1);
        uint256 position = bound(leafSeed, 0, leaves.length - 1);
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, position);
        bytes32 leaf = corrupt ? keccak256(abi.encode(leaves[position])) : leaves[position];

        bytes4 expected;
        if (clock < UNLOCK_AT) expected = TimeLockMerkleDropH17.NotYetUnlocked.selector;
        else if (clock >= EXPIRES_AT) expected = TimeLockMerkleDropH17.DropExpired.selector;
        else if (ghosts[index].claimed) expected = TimeLockMerkleDropH17.AlreadyClaimed.selector;
        else if (corrupt) expected = TimeLockMerkleDropH17.InvalidProof.selector;

        vm.prank(who);
        try drop.claim(index, leaf, proof) {
            if (expected != bytes4(0)) _violation("claim succeeded where it had to revert");
            ghosts[index] = Ghost({claimed: true, claimant: who, leaf: leaf, claimedAt: uint64(clock)});
            claimedIndices.push(index);
            ++claimsMade;
        } catch (bytes memory reason) {
            if (expected == bytes4(0) || reason.length != 4 || bytes4(reason) != expected) {
                _violation("claim reverted for the wrong reason");
            }
            ++claimsRefused;
        }
    }

    function fund(uint256 elapsed, uint64 amount) external tick(elapsed) {
        vm.deal(address(this), amount);
        (bool ok,) = address(drop).call{value: amount}("");
        if (!ok) _violation("drop refused ETH");
        else ethIn += amount;
    }

    function sweep(uint256 elapsed, bool asOwner, address stranger, uint256 recipientSeed) external tick(elapsed) {
        address payable to = payable(recipients[recipientSeed % recipients.length]);
        address caller = asOwner ? OWNER : stranger;
        uint256 balance = address(drop).balance;
        uint256 before = to.balance;

        bytes4 expected;
        if (caller != OWNER) expected = TimeLockMerkleDropH17.NotOwner.selector;
        else if (clock < EXPIRES_AT) expected = TimeLockMerkleDropH17.NotYetExpired.selector;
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
