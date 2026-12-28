// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH17} from "../src/TimeLockMerkleDropH17.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {Bouncer, Reenterer} from "./utils/HostileRecipients.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @notice Inputs the main suite does not try: malformed calldata, other tree shapes, a full bitmap
/// word, privileged callers, recipients that act during the sweep, and the raw log layout.
contract TimeLockMerkleDropH17AdversarialTest is DropFixture {
    TimeLockMerkleDropH17 internal prod;
    TimeLockMerkleDropH17 internal drop;
    bytes32[] internal leaves;
    address internal alice = makeAddr("alice");
    address payable internal recipient = payable(makeAddr("recipient"));

    function setUp() public {
        prod = new TimeLockMerkleDropH17();
        (drop, leaves) = _deployTestTreeDrop();
    }

    // ───────────────────────────── the window ─────────────────────────────

    /// @dev Derives the brief's calendar dates instead of repeating its numbers.
    function test_window_isTheCalendarWindowOfTheBrief() public view {
        // Whole years 1970..2025 hold 14 leap days (1972..2024); 31 December is day 365 of 2026.
        uint256 newYear2026 = (56 * 365 + 14) * 1 days;
        assertEq(prod.UNLOCK_AT(), newYear2026 + 364 days + 10 hours, "2026-12-31T10:00:00Z");
        assertEq(prod.EXPIRES_AT(), newYear2026 + 365 days + 10 hours, "2027-01-01T10:00:00Z");
    }

    /// @dev Being the owner or the deployer opens nothing early and nothing late.
    function test_claim_ownerAndDeployerAreBoundByTheWindowToo() public {
        address[2] memory privileged = [OWNER, address(this)];
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, 0);
        for (uint256 i; i < privileged.length; ++i) {
            vm.warp(UNLOCK_AT - 1);
            vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
            vm.prank(privileged[i]);
            drop.claim(i, leaves[0], proof);

            vm.warp(EXPIRES_AT);
            vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
            vm.prank(privileged[i]);
            drop.claim(i, leaves[0], proof);
        }
        assertEq(drop.claimedBitmapWord(0), 0);
    }

    /// @dev Expiry is reported ahead of the duplicate, and the record outlives the window.
    function test_claim_afterExpiryAClaimedIndexReportsExpiry() public {
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, 0);
        vm.warp(EXPIRES_AT - 1);
        drop.claim(0, leaves[0], proof);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        drop.claim(0, leaves[0], proof);
        assertTrue(drop.isClaimed(0));
    }

    // ───────────────────────────── the event, byte by byte ─────────────────────────────

    function test_claim_emitsExactlyTheLogOfTheBrief() public {
        uint256 index = type(uint256).max - 7;
        vm.warp(UNLOCK_AT + 1);
        vm.recordLogs();
        vm.prank(alice);
        drop.claim(index, leaves[2], MerkleTreeLib.proof(leaves, 2));
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(drop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(uint256(logs[0].topics[1]), 17);
        assertEq(uint256(logs[0].topics[2]), index);
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(alice))));
        assertEq(logs[0].data, abi.encode(leaves[2], uint256(UNLOCK_AT + 1)));
    }

    // ───────────────────────────── proofs ─────────────────────────────

    /// @dev Every size of tree a claim can come from, balanced or not. A one-leaf tree is not among them:
    /// its only proof is empty, and the drop refuses every empty proof by design.
    function testFuzz_claim_worksForAnyTreeShape(uint256 size, uint256 seed, uint256 index) public {
        size = bound(size, 2, 70);
        uint256 position = bound(seed, 0, size - 1);
        bytes32[] memory tree = new bytes32[](size);
        for (uint256 i; i < size; ++i) {
            tree[i] = keccak256(abi.encode(seed, i));
        }
        TimeLockMerkleDropH17 other = _deployWithRoot(MerkleTreeLib.root(tree));
        bytes32[] memory proof = MerkleTreeLib.proof(tree, position);

        vm.warp(UNLOCK_AT);
        // A leaf of this tree is not a leaf of the other drop's tree.
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(index, tree[position], proof);

        vm.prank(alice);
        other.claim(index, tree[position], proof);
        (address claimant, bytes32 leaf,) = other.claimRecord(index);
        assertEq(claimant, alice);
        assertEq(leaf, tree[position]);
    }

    /// @dev A valid proof with anything appended is no longer valid.
    function testFuzz_claim_revertsWhenTheProofIsTooLong(uint256 seed, bytes32[] memory extra) public {
        if (extra.length == 0) extra = new bytes32[](1);
        uint256 position = bound(seed, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, position);
        bytes32[] memory long = new bytes32[](proof.length + extra.length);
        for (uint256 i; i < long.length; ++i) {
            long[i] = i < proof.length ? proof[i] : extra[i - proof.length];
        }
        assertFalse(drop.verifyLeaf(leaves[position], long));
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(position, leaves[position], long);
    }

    function test_claim_revertsWhenTheProofIsReversedOrTheLeafIsZero() public {
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, 1);
        bytes32[] memory reversed = new bytes32[](proof.length);
        for (uint256 i; i < proof.length; ++i) {
            reversed[i] = proof[proof.length - 1 - i];
        }
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(1, leaves[1], reversed);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(1, bytes32(0), proof);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(1, bytes32(0), new bytes32[](0));
        assertFalse(drop.isClaimed(1));
    }

    // ───────────────────────────── the bitmap ─────────────────────────────

    /// @dev All 256 bits of one word, set in a scrambled order: after each claim exactly the expected
    /// bits are set, the neighbouring words stay empty, and no index can be claimed again.
    function test_bitmap_aFullWordHas256SeparateClaims() public {
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, 0);
        vm.warp(UNLOCK_AT);
        uint256 expected;
        for (uint256 i; i < 256; ++i) {
            uint256 bit = (i * 91 + 13) % 256; // 91 is odd, so this visits every bit once
            drop.claim(256 + bit, leaves[0], proof);
            expected |= uint256(1) << bit;
            assertEq(drop.claimedBitmapWord(1), expected);
        }
        assertEq(expected, type(uint256).max);
        assertEq(drop.claimedBitmapWord(0), 0);
        assertEq(drop.claimedBitmapWord(2), 0);
        for (uint256 i = 256; i < 512; ++i) {
            vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
            drop.claim(i, leaves[0], proof);
        }
    }

    // ───────────────────────────── malformed calls ─────────────────────────────

    function test_claim_malformedCalldataRevertsAndRecordsNothing() public {
        vm.warp(UNLOCK_AT);
        bytes4 selector = drop.claim.selector;
        bytes[] memory calls = new bytes[](6);
        calls[0] = abi.encodePacked(selector);
        calls[1] = abi.encodePacked(selector, uint256(0), leaves[0]); // no proof at all
        calls[2] = abi.encodePacked(selector, uint256(0), leaves[0], uint256(0x60)); // offset to nowhere
        calls[3] = abi.encodePacked(selector, uint256(0), leaves[0], type(uint256).max); // offset overflows
        calls[4] = abi.encodePacked(selector, uint256(0), leaves[0], uint256(0x60), uint256(4)); // length lies
        calls[5] = abi.encodePacked(selector, uint256(0), leaves[0], uint256(0x60), type(uint256).max);
        for (uint256 i; i < calls.length; ++i) {
            (bool ok,) = address(drop).call(calls[i]);
            assertFalse(ok, vm.toString(i));
        }
        assertEq(drop.claimedBitmapWord(0), 0);

        // The same hand-built encoding with an honest proof does work, so it is the damage that fails.
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, 0);
        (bool good,) = address(drop)
            .call(
                abi.encodePacked(selector, uint256(0), leaves[0], uint256(0x60), proof.length, abi.encodePacked(proof))
            );
        assertTrue(good);
        assertTrue(drop.isClaimed(0));
    }

    function test_sweep_malformedCalldataMovesNothing() public {
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT);
        bytes4 selector = prod.sweepAfterExpiry.selector;

        vm.prank(OWNER);
        (bool ok,) = address(prod).call(abi.encodePacked(selector));
        assertFalse(ok);
        // An address with dirty upper bits is refused, not truncated.
        vm.prank(OWNER);
        (ok,) = address(prod).call(abi.encodePacked(selector, uint256(uint160(address(recipient))) | (1 << 160)));
        assertFalse(ok);
        assertEq(address(prod).balance, 1 ether);
    }

    /// @dev Only a plain transfer is accepted; ETH sent with any data, or to any function, comes back.
    function testFuzz_etherWithDataIsRefused(bytes memory data, uint96 amount) public {
        if (data.length == 0) data = hex"00";
        amount = uint96(bound(amount, 1, type(uint96).max));
        vm.warp(EXPIRES_AT);
        vm.deal(OWNER, amount);
        vm.prank(OWNER);
        (bool ok,) = address(prod).call{value: amount}(data);
        assertFalse(ok);
        vm.prank(OWNER);
        (ok,) = address(prod).call{value: amount}(abi.encodeCall(prod.sweepAfterExpiry, (recipient)));
        assertFalse(ok);
        assertEq(address(prod).balance, 0);
        assertEq(OWNER.balance, amount);
    }

    // ───────────────────────────── recipients that act during the sweep ─────────────────────────────

    /// @dev Code at the owner's address has the owner's authority inside the transfer: the guard refuses
    /// the nested sweep and the closed window refuses the nested claim.
    function test_sweep_recipientCanNeitherSweepAgainNorClaim() public {
        vm.etch(OWNER, type(Reenterer).runtimeCode);
        Reenterer hostile = Reenterer(payable(OWNER));
        hostile.configure(drop, leaves[0], MerkleTreeLib.proof(leaves, 0));
        vm.deal(address(drop), 2 ether);
        vm.warp(EXPIRES_AT);

        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));

        assertEq(hostile.calls(), 1);
        assertEq(hostile.reentriesThatSucceeded(), 0);
        assertEq(hostile.sweepError(), abi.encodePacked(ReentrancyGuard.ReentrancyGuardReentrantCall.selector));
        assertEq(hostile.claimError(), abi.encodePacked(TimeLockMerkleDropH17.DropExpired.selector));
        assertFalse(drop.isClaimed(uint256(keccak256("reentrant index"))));
        assertEq(OWNER.balance, 2 ether);
    }

    /// @dev ETH that comes back while the sweep is running is not lost: the next sweep takes it.
    function test_sweep_etherSentBackDuringTheSweepStaysRecoverable() public {
        Bouncer bouncer = new Bouncer();
        vm.deal(address(prod), 2 ether);
        vm.warp(EXPIRES_AT);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(address(bouncer)));
        assertEq(address(bouncer).balance, 1 ether);
        assertEq(address(prod).balance, 1 ether);

        vm.prank(OWNER);
        prod.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 1 ether);
        assertEq(address(prod).balance, 0);
    }

    /// @dev Naming the vault itself by mistake is refused and costs nothing: the next sweep takes it all.
    function test_sweep_toTheVaultItselfLosesNothing() public {
        vm.deal(address(prod), 2 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH17.SelfRecipient.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(address(prod)));
        assertEq(address(prod).balance, 2 ether);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(recipient);
        assertEq(recipient.balance, 2 ether);
    }
}
