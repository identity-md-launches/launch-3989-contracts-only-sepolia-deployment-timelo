// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH17} from "../../src/TimeLockMerkleDropH17.sol";
import {Bouncer, Reenterer, Refuser} from "../utils/HostileRecipients.sol";
import {MerkleTreeLib} from "../utils/MerkleTreeLib.sol";

/// @notice Drives the drop where `DropHandler` does not go: indices over the whole uint256 range, the
/// clock landing exactly on each boundary, ETH that arrives without `receive` running, and sweeps to
/// recipients that refuse, re-enter, send ETH back, or are the vault itself.
/// @dev Outcomes are predicted before each call; a mismatch is counted, so it cannot hide in a revert.
contract HostileDropHandler is Test {
    struct Ghost {
        bool claimed;
        address claimant;
        bytes32 leaf;
        uint256 claimedAt;
    }

    uint256 internal constant UNLOCK_AT = 1_798_711_200;
    uint256 internal constant EXPIRES_AT = 1_798_797_600;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    TimeLockMerkleDropH17 public immutable drop;
    bytes32[] internal leaves;
    /// @dev Everything ETH can be swept to: a plain account, the refuser, the bouncer, the re-entering
    /// owner, the vault itself and the zero address.
    address[6] public recipients;

    uint256 public clock = UNLOCK_AT - 2 hours;
    uint256 public violations;
    string public lastViolation;

    uint256 public ethIn;
    /// @dev How much ETH had left the vault when the clock was last before `EXPIRES_AT`.
    uint256 public ethOutBeforeExpiry;
    uint256 public sweepsMade;
    uint256 public sweepsRefused;

    uint256[] internal claimedIndices;
    mapping(uint256 index => Ghost) internal ghosts;
    mapping(uint256 wordIndex => uint256) public bitsInWord;

    constructor(TimeLockMerkleDropH17 drop_, bytes32[] memory leaves_) {
        drop = drop_;
        leaves = leaves_;
        vm.etch(OWNER, type(Reenterer).runtimeCode);
        Reenterer(payable(OWNER)).configure(drop_, leaves_[0], MerkleTreeLib.proof(leaves_, 0));
        recipients = [
            makeAddr("plain account"), address(new Refuser()), address(new Bouncer()), OWNER, address(drop_), address(0)
        ];
        vm.warp(clock);
    }

    function advance(uint256 seed) external {
        vm.warp(clock); // the invariant runner may not carry the last warp over
        uint256 next = clock + bound(seed, 0, 2 hours);
        // One time in four, land exactly on the next second that matters.
        if (seed % 4 == 0) {
            if (clock < UNLOCK_AT - 1) next = UNLOCK_AT - 1;
            else if (clock < UNLOCK_AT) next = UNLOCK_AT;
            else if (clock >= EXPIRES_AT - 4 hours && clock < EXPIRES_AT - 1) next = EXPIRES_AT - 1;
            else if (clock == EXPIRES_AT - 1) next = EXPIRES_AT;
        }
        clock = next;
        vm.warp(clock);
    }

    /// @param kind which index to try; `damage` whether and how the proof is spoiled.
    function claim(uint256 kind, uint256 seed, uint256 leafSeed, address who, uint256 damage) external {
        vm.warp(clock);
        uint256 index = _pickIndex(kind, seed);
        uint256 position = bound(leafSeed, 0, leaves.length - 1);
        bytes32 leaf = leaves[position];
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, position);
        damage = bound(damage, 0, 7);
        if (damage == 0) leaf = ~leaf;
        if (damage == 1) proof[0] = ~proof[0];
        if (damage == 2) proof = new bytes32[](0);

        bytes4 expected;
        if (clock < UNLOCK_AT) expected = TimeLockMerkleDropH17.NotYetUnlocked.selector;
        else if (clock >= EXPIRES_AT) expected = TimeLockMerkleDropH17.DropExpired.selector;
        else if (ghosts[index].claimed) expected = TimeLockMerkleDropH17.AlreadyClaimed.selector;
        else if (damage <= 2) expected = TimeLockMerkleDropH17.InvalidProof.selector;

        vm.prank(who);
        try drop.claim(index, leaf, proof) {
            if (expected != bytes4(0)) _violation("claim succeeded where it had to revert");
            // A second success on one index is a violation already counted; keep the first record.
            if (!ghosts[index].claimed) {
                ghosts[index] = Ghost(true, who, leaf, clock);
                claimedIndices.push(index);
                ++bitsInWord[index / 256];
            }
        } catch (bytes memory reason) {
            _expectReason(expected, reason, "claim reverted for the wrong reason");
        }
    }

    /// @param forced ETH credited without a call, as a block reward or a selfdestruct does.
    function fund(uint64 amount, bool forced) external {
        vm.warp(clock);
        if (forced) {
            vm.deal(address(drop), address(drop).balance + amount);
        } else {
            vm.deal(address(this), amount);
            (bool ok,) = address(drop).call{value: amount}("");
            if (!ok) _violation("the vault refused a plain transfer");
        }
        ethIn += amount;
    }

    function sweep(uint256 callerSeed, address stranger, uint256 recipientSeed) external {
        vm.warp(clock);
        uint256 which = bound(recipientSeed, 0, recipients.length - 1);
        address to = recipients[which];
        address caller = callerSeed % 4 == 0 ? stranger : OWNER;
        uint256 held = address(drop).balance;
        uint256 recipientHad = to.balance;

        bytes4 expected;
        if (caller != OWNER) expected = TimeLockMerkleDropH17.NotOwner.selector;
        else if (clock < EXPIRES_AT) expected = TimeLockMerkleDropH17.NotYetExpired.selector;
        else if (to == address(0)) expected = TimeLockMerkleDropH17.ZeroRecipient.selector;
        else if (to == address(drop)) expected = TimeLockMerkleDropH17.SelfRecipient.selector;
        else if (held == 0) expected = TimeLockMerkleDropH17.NothingToSweep.selector;
        else if (which == 1) expected = TimeLockMerkleDropH17.SweepFailed.selector;

        vm.prank(caller);
        try drop.sweepAfterExpiry(payable(to)) {
            if (expected != bytes4(0)) _violation("sweep succeeded where it had to revert");
            uint256 stays = which == 2 ? held / 2 : 0;
            if (address(drop).balance != stays) _violation("sweep left the wrong amount");
            if (to.balance != recipientHad + held - stays) _violation("recipient got the wrong amount");
            ++sweepsMade;
        } catch (bytes memory reason) {
            _expectReason(expected, reason, "sweep reverted for the wrong reason");
            if (address(drop).balance != held) _violation("a refused sweep moved ETH");
            ++sweepsRefused;
        }
        if (clock < EXPIRES_AT) ethOutBeforeExpiry = ethSwept();
    }

    /// @dev Measured at the recipients, not taken from what the vault says it sent.
    function ethSwept() public view returns (uint256 total) {
        for (uint256 i; i < 4; ++i) {
            total += recipients[i].balance;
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

    function _pickIndex(uint256 kind, uint256 seed) private view returns (uint256) {
        kind = bound(kind, 0, 3);
        if (kind == 0 && claimedIndices.length != 0) return claimedIndices[seed % claimedIndices.length];
        // A neighbour of a claimed index: next bit in its word, or the same bit of the next word.
        if (kind == 1 && claimedIndices.length != 0) {
            return claimedIndices[seed % claimedIndices.length] ^ (seed & 1 == 0 ? 1 : 256);
        }
        if (kind == 2) {
            uint256[6] memory edges = [0, 255, 256, uint256(1) << 255, type(uint256).max - 255, type(uint256).max];
            return edges[seed % 6];
        }
        return seed;
    }

    function _expectReason(bytes4 expected, bytes memory reason, string memory what) private {
        if (expected == bytes4(0) || reason.length != 4 || bytes4(reason) != expected) _violation(what);
    }

    function _violation(string memory what) private {
        ++violations;
        lastViolation = what;
    }
}
