// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH17} from "../src/TimeLockMerkleDropH17.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @dev Deploys the drop the way a factory would: from a contract, with CREATE2.
contract FactoryLike {
    function deploy(bytes32 salt) external returns (TimeLockMerkleDropH17) {
        return new TimeLockMerkleDropH17{salt: salt}();
    }
}

/// @dev Refuses every ETH transfer.
contract RejectingRecipient {
    receive() external payable {
        revert("no thanks");
    }
}

/// @dev Code placed at the owner's address to try re-entering the sweep from the ETH transfer.
contract ReentrantOwner {
    TimeLockMerkleDropH17 public drop;
    bool public swallow;
    uint256 public reentries;
    bytes public reentryRevertData;

    function configure(TimeLockMerkleDropH17 drop_, bool swallow_) external {
        drop = drop_;
        swallow = swallow_;
    }

    function sweep() external {
        drop.sweepAfterExpiry(payable(address(this)));
    }

    receive() external payable {
        ++reentries;
        if (swallow) {
            try drop.sweepAfterExpiry(payable(address(this))) {}
            catch (bytes memory data) {
                reentryRevertData = data;
            }
        } else {
            drop.sweepAfterExpiry(payable(address(this)));
        }
    }
}

contract TimeLockMerkleDropH17Test is DropFixture {
    /// @dev The contract exactly as it ships.
    TimeLockMerkleDropH17 internal prod;
    /// @dev The same bytecode with the root of the 11-leaf test tree in place of the production root.
    TimeLockMerkleDropH17 internal drop;
    bytes32[] internal leaves;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal recipient = makeAddr("recipient");

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event EtherReceived(address indexed from, uint256 amount);
    event SweptAfterExpiry(address indexed to, uint256 amount);

    function setUp() public {
        prod = new TimeLockMerkleDropH17();
        (drop, leaves) = _deployTestTreeDrop();
    }

    function _proof(uint256 position) internal view returns (bytes32[] memory) {
        return MerkleTreeLib.proof(leaves, position);
    }

    function _claimAs(address who, uint256 index, uint256 position) internal {
        vm.prank(who);
        drop.claim(index, leaves[position], _proof(position));
    }

    function _distinct(bytes32[] memory slots) internal pure returns (bytes32[] memory out) {
        bytes32[] memory seen = new bytes32[](slots.length);
        uint256 count;
        for (uint256 i; i < slots.length; ++i) {
            bool duplicate;
            for (uint256 j; j < count; ++j) {
                if (seen[j] == slots[i]) duplicate = true;
            }
            if (!duplicate) seen[count++] = slots[i];
        }
        out = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            out[i] = seen[i];
        }
    }

    // ───────────────────────────── parameters and views ─────────────────────────────

    function test_constants_matchTheBrief() public view {
        assertEq(prod.DROP_HOUR(), 17);
        assertEq(prod.UNLOCK_AT(), 1_798_711_200);
        assertEq(prod.EXPIRES_AT(), 1_798_797_600);
        assertEq(prod.EXPIRES_AT() - prod.UNLOCK_AT(), 86_400);
        assertEq(prod.EXPIRES_AT() - prod.UNLOCK_AT(), 24 hours);
        assertEq(prod.MERKLE_ROOT(), 0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5);
        assertEq(prod.OWNER(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertEq(prod.owner(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertEq(prod.symbol(), "TLMD17");
        assertEq(prod.totalSupply(), 0);
        assertEq(prod.DROP_TITLE(), unicode"Hour 17 — Subfactorial Growth: D2=1, D3=2, D4=9, D5=44");
    }

    function test_patchedFixture_differsOnlyInTheRoot() public view {
        assertEq(drop.DROP_HOUR(), prod.DROP_HOUR());
        assertEq(drop.UNLOCK_AT(), prod.UNLOCK_AT());
        assertEq(drop.EXPIRES_AT(), prod.EXPIRES_AT());
        assertEq(drop.owner(), prod.owner());
        assertEq(drop.symbol(), prod.symbol());
        assertEq(drop.MERKLE_ROOT(), MerkleTreeLib.root(leaves));
        assertTrue(drop.MERKLE_ROOT() != prod.MERKLE_ROOT());

        bytes memory a = address(prod).code;
        bytes memory b = address(drop).code;
        assertEq(a.length, b.length);
        uint256 differing;
        for (uint256 i; i < a.length; ++i) {
            if (a[i] != b[i]) ++differing;
        }
        // Only bytes of the root can differ, and the root sits in the runtime at least once.
        assertGt(differing, 0);
        assertLe(differing, 32 * 4);
    }

    function test_runtime_fitsEip170() public view {
        assertGt(address(prod).code.length, 0);
        assertLe(address(prod).code.length, 24_576);
    }

    function testFuzz_constructor_neverRevertsOnTimestamp(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH17 fresh = new TimeLockMerkleDropH17();
        assertEq(fresh.totalSupply(), 0);
        assertEq(fresh.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
        assertFalse(fresh.isClaimed(0));
    }

    function test_constructor_worksAtBoundaryTimestamps() public {
        uint256[6] memory stamps = [0, UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT - 1, EXPIRES_AT, type(uint256).max];
        for (uint256 i; i < stamps.length; ++i) {
            vm.warp(stamps[i]);
            new TimeLockMerkleDropH17();
        }
    }

    function testFuzz_owner_isNeverTheDeployer(uint160 walletSeed, bytes32 salt) public {
        // An ordinary account stands in for the launch wallet (tx.origin); the factory is msg.sender.
        address launchWallet = address(uint160(bound(walletSeed, 0x10000, type(uint160).max)));
        vm.assume(launchWallet != OWNER && launchWallet != address(vm));
        FactoryLike factory = new FactoryLike();

        vm.prank(launchWallet, launchWallet);
        TimeLockMerkleDropH17 launched = factory.deploy(salt);

        assertEq(launched.owner(), OWNER);
        assertTrue(launched.owner() != address(factory));
        assertTrue(launched.owner() != launchWallet);

        // Neither the factory nor the launch wallet can sweep, even after expiry with ETH present.
        vm.deal(address(launched), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH17.NotOwner.selector);
        vm.prank(address(factory));
        launched.sweepAfterExpiry(payable(launchWallet));
        vm.expectRevert(TimeLockMerkleDropH17.NotOwner.selector);
        vm.prank(launchWallet);
        launched.sweepAfterExpiry(payable(launchWallet));
    }

    function test_isWindowOpen_boundaries() public {
        vm.warp(UNLOCK_AT - 1);
        assertFalse(prod.isWindowOpen());
        vm.warp(UNLOCK_AT);
        assertTrue(prod.isWindowOpen());
        vm.warp(EXPIRES_AT - 1);
        assertTrue(prod.isWindowOpen());
        vm.warp(EXPIRES_AT);
        assertFalse(prod.isWindowOpen());
    }

    function testFuzz_isWindowOpen(uint256 timestamp) public {
        vm.warp(timestamp);
        assertEq(prod.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    function test_unclaimedIndex_readsEmpty() public view {
        assertFalse(drop.isClaimed(7));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(7);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
        assertEq(drop.claimedBitmapWord(0), 0);
    }

    // ───────────────────────────── verifyLeaf ─────────────────────────────

    function test_verifyLeaf_acceptsEveryLeafOfTheTree() public view {
        for (uint256 i; i < LEAF_COUNT; ++i) {
            assertTrue(drop.verifyLeaf(leaves[i], _proof(i)));
        }
    }

    function test_verifyLeaf_rejectsWrongLeafWrongProofAndTruncatedProof() public view {
        bytes32[] memory proof = _proof(3);
        assertFalse(drop.verifyLeaf(leaves[4], proof));
        assertFalse(drop.verifyLeaf(keccak256("not a leaf"), proof));
        assertFalse(drop.verifyLeaf(leaves[3], _proof(6)));
        assertFalse(drop.verifyLeaf(leaves[3], new bytes32[](0)));

        bytes32[] memory truncated = new bytes32[](proof.length - 1);
        for (uint256 i; i < truncated.length; ++i) {
            truncated[i] = proof[i];
        }
        assertFalse(drop.verifyLeaf(leaves[3], truncated));

        proof[0] = bytes32(uint256(proof[0]) ^ 1);
        assertFalse(drop.verifyLeaf(leaves[3], proof));
    }

    function test_verifyLeaf_ignoresTheClock() public {
        bytes32[] memory proof = _proof(2);
        vm.warp(1);
        assertTrue(drop.verifyLeaf(leaves[2], proof));
        vm.warp(EXPIRES_AT + 365 days);
        assertTrue(drop.verifyLeaf(leaves[2], proof));
    }

    function testFuzz_verifyLeaf_matchesReference(bytes32 leaf, bytes32[] memory proof) public view {
        assertEq(drop.verifyLeaf(leaf, proof), MerkleTreeLib.verify(proof, drop.MERKLE_ROOT(), leaf));
        assertEq(prod.verifyLeaf(leaf, proof), MerkleTreeLib.verify(proof, PRODUCTION_ROOT, leaf));
    }

    function testFuzz_verifyLeaf_productionRootRejectsTestTree(uint256 seed) public view {
        uint256 position = bound(seed, 0, LEAF_COUNT - 1);
        assertFalse(prod.verifyLeaf(leaves[position], _proof(position)));
    }

    // ───────────────────────────── claim: the time lock ─────────────────────────────

    function test_claim_revertsOneSecondBeforeUnlock() public {
        vm.warp(UNLOCK_AT - 1);
        bytes32[] memory proof = _proof(0);
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(0, leaves[0], proof);
        assertFalse(drop.isClaimed(0));
    }

    function test_claim_succeedsExactlyAtUnlock() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(17, 0, alice, leaves[0], uint64(UNLOCK_AT));
        vm.prank(alice);
        drop.claim(0, leaves[0], proof);

        assertTrue(drop.isClaimed(0));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(0);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[0]);
        assertEq(claimedAt, UNLOCK_AT);
    }

    function test_claim_succeedsOneSecondBeforeExpiry() public {
        vm.warp(EXPIRES_AT - 1);
        bytes32[] memory proof = _proof(10);

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(17, 10, bob, leaves[10], uint64(EXPIRES_AT - 1));
        vm.prank(bob);
        drop.claim(10, leaves[10], proof);

        assertTrue(drop.isClaimed(10));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(10);
        assertEq(claimant, bob);
        assertEq(leaf, leaves[10]);
        assertEq(claimedAt, EXPIRES_AT - 1);
    }

    function test_claim_revertsExactlyAtExpiry() public {
        vm.warp(EXPIRES_AT);
        bytes32[] memory proof = _proof(0);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        vm.prank(alice);
        drop.claim(0, leaves[0], proof);
        assertFalse(drop.isClaimed(0));
    }

    function testFuzz_claim_revertsBeforeUnlock(uint256 timestamp, uint256 index, uint256 seed) public {
        timestamp = bound(timestamp, 0, UNLOCK_AT - 1);
        uint256 position = bound(seed, 0, LEAF_COUNT - 1);
        vm.warp(timestamp);
        bytes32[] memory proof = _proof(position);
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        drop.claim(index, leaves[position], proof);
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_claim_revertsAtOrAfterExpiry(uint256 timestamp, uint256 index, uint256 seed) public {
        timestamp = bound(timestamp, EXPIRES_AT, type(uint256).max);
        uint256 position = bound(seed, 0, LEAF_COUNT - 1);
        vm.warp(timestamp);
        bytes32[] memory proof = _proof(position);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        drop.claim(index, leaves[position], proof);
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_claim_succeedsAnywhereInsideTheWindow(
        uint256 timestamp,
        uint256 index,
        uint256 seed,
        address claimant
    ) public {
        timestamp = bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1);
        uint256 position = bound(seed, 0, LEAF_COUNT - 1);
        vm.warp(timestamp);
        bytes32[] memory proof = _proof(position);

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(17, index, claimant, leaves[position], uint64(timestamp));
        vm.prank(claimant);
        drop.claim(index, leaves[position], proof);

        assertTrue(drop.isClaimed(index));
        (address recorded, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(recorded, claimant);
        assertEq(leaf, leaves[position]);
        assertEq(claimedAt, timestamp);
        assertEq(drop.claimedBitmapWord(index / 256), uint256(1) << (index % 256));
    }

    // ───────────────────────────── claim: duplicates and the bitmap ─────────────────────────────

    function test_claim_duplicateReverts() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 3, 3);

        bytes32[] memory proof = _proof(3);
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vm.prank(alice);
        drop.claim(3, leaves[3], proof);

        // Not by someone else, not with another valid leaf, not later in the window.
        vm.warp(EXPIRES_AT - 1);
        bytes32[] memory otherProof = _proof(4);
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(3, leaves[4], otherProof);

        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(3);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[3]);
        assertEq(claimedAt, UNLOCK_AT);
    }

    function testFuzz_claim_duplicateReverts(uint256 index, uint256 first, uint256 second, uint256 seed) public {
        first = bound(first, UNLOCK_AT, EXPIRES_AT - 1);
        second = bound(second, first, EXPIRES_AT - 1);
        uint256 position = bound(seed, 0, LEAF_COUNT - 1);
        uint256 otherPosition = bound(uint256(keccak256(abi.encode(seed))), 0, LEAF_COUNT - 1);

        vm.warp(first);
        _claimAs(alice, index, position);

        vm.warp(second);
        bytes32[] memory proof = _proof(otherPosition);
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(index, leaves[otherPosition], proof);

        (address claimant,, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, alice);
        assertEq(claimedAt, first);
    }

    function test_bitmap_packs256IndicesPerWord() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 0, 0);
        assertEq(drop.claimedBitmapWord(0), 1);
        _claimAs(alice, 1, 1);
        assertEq(drop.claimedBitmapWord(0), 3);
        _claimAs(bob, 255, 2);
        assertEq(drop.claimedBitmapWord(0), 3 | (uint256(1) << 255));
        assertEq(drop.claimedBitmapWord(1), 0);

        _claimAs(bob, 256, 3);
        assertEq(drop.claimedBitmapWord(1), 1);
        assertEq(drop.claimedBitmapWord(0), 3 | (uint256(1) << 255));

        _claimAs(alice, type(uint256).max, 4);
        assertEq(drop.claimedBitmapWord(type(uint256).max >> 8), uint256(1) << 255);

        assertTrue(drop.isClaimed(0));
        assertTrue(drop.isClaimed(1));
        assertFalse(drop.isClaimed(2));
        assertFalse(drop.isClaimed(254));
        assertTrue(drop.isClaimed(255));
        assertTrue(drop.isClaimed(256));
        assertFalse(drop.isClaimed(257));
        assertFalse(drop.isClaimed(type(uint256).max - 1));
        assertTrue(drop.isClaimed(type(uint256).max));
    }

    function test_bitmap_twoClaimsInOneWordTouchOneBitmapSlot() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proofA = _proof(0);
        bytes32[] memory proofB = _proof(1);

        vm.record();
        drop.claim(512, leaves[0], proofA);
        (, bytes32[] memory firstWrites) = vm.accesses(address(drop));

        vm.record();
        drop.claim(700, leaves[1], proofB);
        (, bytes32[] memory secondWrites) = vm.accesses(address(drop));

        // Each claim writes the bitmap word and the two slots of its record: three distinct slots.
        firstWrites = _distinct(firstWrites);
        secondWrites = _distinct(secondWrites);
        assertEq(firstWrites.length, 3);
        assertEq(secondWrites.length, 3);
        // Indices 512 and 700 are both in word 2, so they share exactly one written slot: the word.
        uint256 shared;
        bytes32 sharedSlot;
        for (uint256 i; i < firstWrites.length; ++i) {
            for (uint256 j; j < secondWrites.length; ++j) {
                if (firstWrites[i] == secondWrites[j]) {
                    ++shared;
                    sharedSlot = firstWrites[i];
                }
            }
        }
        assertEq(shared, 1);
        assertEq(uint256(vm.load(address(drop), sharedSlot)), (uint256(1) << (512 % 256)) | (uint256(1) << (700 % 256)));
        assertEq(drop.claimedBitmapWord(2), uint256(vm.load(address(drop), sharedSlot)));
    }

    function testFuzz_bitmap_claimsAreIndependent(uint256 indexA, uint256 indexB) public {
        vm.assume(indexA != indexB);
        vm.warp(UNLOCK_AT + 1 hours);
        _claimAs(alice, indexA, 5);
        assertTrue(drop.isClaimed(indexA));
        assertFalse(drop.isClaimed(indexB));

        _claimAs(bob, indexB, 6);
        assertTrue(drop.isClaimed(indexA));
        assertTrue(drop.isClaimed(indexB));
        (address claimantA, bytes32 leafA,) = drop.claimRecord(indexA);
        (address claimantB, bytes32 leafB,) = drop.claimRecord(indexB);
        assertEq(claimantA, alice);
        assertEq(claimantB, bob);
        assertEq(leafA, leaves[5]);
        assertEq(leafB, leaves[6]);
    }

    // ───────────────────────────── claim: proofs ─────────────────────────────

    function test_claim_revertsOnInvalidProof() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(3);

        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(3, leaves[4], proof);

        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(3, leaves[3], new bytes32[](0));

        bytes32[] memory wrong = _proof(7);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(3, leaves[3], wrong);

        // A failed claim leaves nothing behind, and the index is still claimable.
        assertFalse(drop.isClaimed(3));
        assertEq(drop.claimedBitmapWord(0), 0);
        (address claimant,,) = drop.claimRecord(3);
        assertEq(claimant, address(0));
        _claimAs(alice, 3, 3);
        assertTrue(drop.isClaimed(3));
    }

    function testFuzz_claim_revertsOnInvalidProof(
        uint256 index,
        bytes32 leaf,
        bytes32[] memory proof,
        uint256 timestamp
    ) public {
        vm.assume(proof.length == 0 || !MerkleTreeLib.verify(proof, drop.MERKLE_ROOT(), leaf));
        vm.warp(bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1));
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(index, leaf, proof);
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_claim_revertsWhenOneProofBitIsFlipped(uint256 seed, uint256 element, uint8 bit) public {
        uint256 position = bound(seed, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = _proof(position);
        element = bound(element, 0, proof.length - 1);
        proof[element] = bytes32(uint256(proof[element]) ^ (uint256(1) << bit));

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(position, leaves[position], proof);
    }

    function test_claim_errorPrecedence() public {
        bytes32[] memory good = _proof(1);
        bytes32[] memory bad = new bytes32[](1);

        // The clock is checked before anything else.
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        drop.claim(1, leaves[1], bad);

        vm.warp(UNLOCK_AT);
        drop.claim(1, leaves[1], good);

        // A claimed index reports AlreadyClaimed even with a bad proof.
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        drop.claim(1, leaves[1], bad);

        // After expiry everything reports DropExpired.
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        drop.claim(1, leaves[1], good);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        drop.claim(2, leaves[2], bad);
    }

    function test_claim_isNotPayable() public {
        vm.warp(UNLOCK_AT);
        vm.deal(alice, 1 ether);
        bytes memory call = abi.encodeCall(TimeLockMerkleDropH17.claim, (0, leaves[0], _proof(0)));
        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 1}(call);
        assertFalse(ok);
        assertFalse(drop.isClaimed(0));
    }

    function test_claim_movesNoValueAndMintsNothing() public {
        vm.deal(address(drop), 3 ether);
        vm.warp(UNLOCK_AT);
        uint256 before = alice.balance;
        _claimAs(alice, 0, 0);
        assertEq(address(drop).balance, 3 ether);
        assertEq(alice.balance, before);
        assertEq(drop.totalSupply(), 0);
    }

    // ───────────────────────────── claim: the empty proof ─────────────────────────────

    /// @dev `verifyLeaf` is MerkleProof.verify as the brief states, so the root verifies with an empty
    /// proof. `claim` must refuse that input: the root is public, so it proves nothing about the caller.
    function test_claim_rootWithEmptyProofVerifiesAsAViewButCannotBeClaimed() public {
        bytes32[] memory empty = new bytes32[](0);
        assertTrue(prod.verifyLeaf(PRODUCTION_ROOT, empty));
        assertTrue(drop.verifyLeaf(drop.MERKLE_ROOT(), empty));
        assertFalse(prod.verifyLeaf(bytes32(0), empty));
        assertFalse(prod.verifyLeaf(keccak256("anything else"), empty));

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vm.prank(alice);
        prod.claim(0, PRODUCTION_ROOT, empty);

        bytes32 testRoot = drop.MERKLE_ROOT();
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vm.prank(alice);
        drop.claim(0, testRoot, empty);

        assertFalse(prod.isClaimed(0));
        assertFalse(drop.isClaimed(0));
        assertEq(prod.claimedBitmapWord(0), 0);
        assertEq(drop.claimedBitmapWord(0), 0);
    }

    /// @dev An account that holds no leaf cannot occupy indices with public constants, so the holders
    /// of real leaves still claim them afterwards.
    function test_claim_outsiderCannotSquatIndicesWithTheRoot() public {
        bytes32[] memory empty = new bytes32[](0);
        bytes32 testRoot = drop.MERKLE_ROOT();
        address outsider = makeAddr("outsider");
        vm.warp(UNLOCK_AT);

        for (uint256 i; i < LEAF_COUNT; ++i) {
            vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
            vm.prank(outsider);
            drop.claim(i, testRoot, empty);
            vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
            vm.prank(outsider);
            prod.claim(i, PRODUCTION_ROOT, empty);
        }
        for (uint256 i; i < LEAF_COUNT; ++i) {
            _claimAs(alice, i, i);
            (address claimant, bytes32 leaf,) = drop.claimRecord(i);
            assertEq(claimant, alice);
            assertEq(leaf, leaves[i]);
        }
    }

    function testFuzz_claim_emptyProofAlwaysReverts(uint256 index, bytes32 leaf, uint256 timestamp, bool useRoot)
        public
    {
        bytes32[] memory empty = new bytes32[](0);
        vm.warp(bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1));

        // Read the root first: expectRevert applies to the very next call.
        bytes32 offeredToTestDrop = useRoot ? drop.MERKLE_ROOT() : leaf;
        bytes32 offeredToProduction = useRoot ? PRODUCTION_ROOT : leaf;

        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(index, offeredToTestDrop, empty);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        prod.claim(index, offeredToProduction, empty);

        assertFalse(drop.isClaimed(index));
        assertFalse(prod.isClaimed(index));
    }

    /// @dev The empty-proof refusal is an InvalidProof, so it keeps the documented order: the clock and
    /// an already claimed index are reported first.
    function test_claim_emptyProofErrorPrecedence() public {
        bytes32[] memory empty = new bytes32[](0);
        bytes32 testRoot = drop.MERKLE_ROOT();

        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        drop.claim(4, testRoot, empty);

        vm.warp(UNLOCK_AT);
        _claimAs(alice, 4, 4);
        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        drop.claim(4, testRoot, empty);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        drop.claim(5, testRoot, empty);

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        drop.claim(5, testRoot, empty);
    }

    // ───────── claim: what the brief's interface leaves open (README, "What the contract does not check") ─────────
    // These tests do not assert that the behaviour is wanted. They pin, on the shipped bytecode, exactly
    // what the README tells the operator to handle off chain, so that the text cannot drift from the code.

    /// @dev `index` is a slot number: the contract cannot tell which index a leaf was issued for.
    function test_documented_indexIsOnlyASlotNumber() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 100, 0);
        _claimAs(bob, 101, 0);
        _claimAs(bob, type(uint256).max, 0);
        (address first, bytes32 leafA,) = drop.claimRecord(100);
        (address second, bytes32 leafB,) = drop.claimRecord(101);
        assertEq(first, alice);
        assertEq(second, bob);
        assertEq(leafA, leaves[0]);
        assertEq(leafB, leaves[0]);
    }

    /// @dev A proof discloses the neighbour's leaf: proof[0] of leaf 0 is leaf 1, and leaf 1's proof is
    /// leaf 0 followed by the rest. Whoever is given one proof can present the neighbour's leaf.
    function test_documented_aProofDisclosesTheSiblingLeaf() public {
        bytes32[] memory aliceProof = _proof(0);
        assertEq(aliceProof[0], leaves[1]);

        bytes32[] memory forged = new bytes32[](aliceProof.length);
        forged[0] = leaves[0];
        for (uint256 i = 1; i < aliceProof.length; ++i) {
            forged[i] = aliceProof[i];
        }
        assertTrue(drop.verifyLeaf(leaves[1], forged));

        vm.warp(UNLOCK_AT);
        vm.prank(alice);
        drop.claim(1, leaves[1], forged);
        (address claimant,,) = drop.claimRecord(1);
        assertEq(claimant, alice);
    }

    /// @dev Leaves are raw 32-byte values, so an inner node of the tree verifies as a "leaf" with the
    /// shorter proof. Only the root, which needs the empty proof, is refused on chain.
    function test_documented_anInnerNodeVerifiesAsALeaf() public {
        bytes32[] memory proof = _proof(0);
        bytes32 inner = MerkleTreeLib.hashPair(leaves[0], proof[0]);
        bytes32[] memory shorter = new bytes32[](proof.length - 1);
        for (uint256 i; i < shorter.length; ++i) {
            shorter[i] = proof[i + 1];
        }
        assertGt(shorter.length, 0);

        vm.warp(UNLOCK_AT);
        vm.prank(bob);
        drop.claim(50, inner, shorter);
        (address claimant, bytes32 leaf,) = drop.claimRecord(50);
        assertEq(claimant, bob);
        assertEq(leaf, inner);
    }

    /// @dev A pending claim can be copied and sent first: the copier is recorded at that index for good.
    /// What the rightful holder keeps is the ability to record the same leaf under any free index, as
    /// themselves. That is why the README's acceptance rule goes by leaf and claimant, never by index,
    /// and why the contract does not burn a leaf on first use.
    function test_documented_aSquattedIndexDoesNotLockTheLeafOut() public {
        address copier = makeAddr("copier");
        bytes32[] memory proof = _proof(2);
        vm.warp(UNLOCK_AT);

        vm.prank(copier);
        drop.claim(2, leaves[2], proof);

        vm.expectRevert(TimeLockMerkleDropH17.AlreadyClaimed.selector);
        vm.prank(alice);
        drop.claim(2, leaves[2], proof);

        uint256 freeIndex = uint256(keccak256("any free slot"));
        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(17, freeIndex, alice, leaves[2], uint64(UNLOCK_AT));
        vm.prank(alice);
        drop.claim(freeIndex, leaves[2], proof);

        (address squatter,,) = drop.claimRecord(2);
        (address holder, bytes32 leaf,) = drop.claimRecord(freeIndex);
        assertEq(squatter, copier);
        assertEq(holder, alice);
        assertEq(leaf, leaves[2]);
    }

    // ───────────────────────────── the contract as shipped ─────────────────────────────

    /// @dev The leaves behind the production root are the requester's, so no test can make a claim
    /// succeed on the unmodified contract. Its time lock is shown by which gate answers: the clock
    /// outside the window, the proof check inside it. Successful claims at both ends of the window are
    /// shown on the same bytecode with the test root (`test_claim_succeedsExactlyAtUnlock` and
    /// `test_claim_succeedsOneSecondBeforeExpiry`).
    function test_production_timeLockBoundaries() public {
        bytes32[] memory empty = new bytes32[](0);
        bytes32[] memory proof = _proof(0);

        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        prod.claim(0, PRODUCTION_ROOT, empty);
        vm.expectRevert(TimeLockMerkleDropH17.NotYetUnlocked.selector);
        prod.claim(0, leaves[0], proof);

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vm.prank(alice);
        prod.claim(0, PRODUCTION_ROOT, empty);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vm.prank(alice);
        prod.claim(0, leaves[0], proof);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vm.prank(bob);
        prod.claim(1, PRODUCTION_ROOT, empty);
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        vm.prank(bob);
        prod.claim(1, leaves[0], proof);

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        prod.claim(2, PRODUCTION_ROOT, empty);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        prod.claim(2, leaves[0], proof);

        assertFalse(prod.isClaimed(0));
        assertFalse(prod.isClaimed(1));
        assertFalse(prod.isClaimed(2));
        assertEq(prod.claimedBitmapWord(0), 0);
    }

    function testFuzz_production_rejectsLeavesItsRootDoesNotCover(
        uint256 index,
        bytes32 leaf,
        bytes32[] memory proof,
        uint256 timestamp
    ) public {
        vm.assume(proof.length == 0 || !MerkleTreeLib.verify(proof, PRODUCTION_ROOT, leaf));
        vm.warp(bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1));
        vm.expectRevert(TimeLockMerkleDropH17.InvalidProof.selector);
        prod.claim(index, leaf, proof);
    }

    // ───────────────────────────── ETH in ─────────────────────────────

    function test_receive_acceptsEthAndLogsIt() public {
        vm.deal(alice, 2 ether);
        vm.expectEmit(true, true, true, true, address(prod));
        emit EtherReceived(alice, 1.5 ether);
        vm.prank(alice);
        (bool ok,) = address(prod).call{value: 1.5 ether}("");
        assertTrue(ok);
        assertEq(address(prod).balance, 1.5 ether);
    }

    function test_unknownSelector_reverts() public {
        (bool ok,) = address(prod).call(abi.encodeWithSignature("pause()"));
        assertFalse(ok);
        (ok,) = address(prod).call(abi.encodeWithSignature("transferOwnership(address)", alice));
        assertFalse(ok);
        (ok,) = address(prod).call(abi.encodeWithSignature("mint(address,uint256)", alice, 1));
        assertFalse(ok);
        (ok,) = address(prod).call(abi.encodeWithSignature("upgradeTo(address)", alice));
        assertFalse(ok);
    }

    // ───────────────────────────── sweepAfterExpiry ─────────────────────────────

    function test_sweep_revertsOneSecondBeforeExpiry() public {
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH17.NotYetExpired.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));
        assertEq(address(prod).balance, 1 ether);
    }

    function test_sweep_succeedsExactlyAtExpiry() public {
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectEmit(true, true, true, true, address(prod));
        emit SweptAfterExpiry(recipient, 1 ether);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));
        assertEq(address(prod).balance, 0);
        assertEq(recipient.balance, 1 ether);
    }

    function testFuzz_sweep_revertsBeforeExpiry(uint256 timestamp, uint96 amount) public {
        timestamp = bound(timestamp, 0, EXPIRES_AT - 1);
        vm.deal(address(prod), amount);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH17.NotYetExpired.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));
        assertEq(address(prod).balance, amount);
    }

    function testFuzz_sweep_revertsForNonOwner(address caller, uint256 timestamp) public {
        vm.assume(caller != OWNER);
        vm.deal(address(prod), 1 ether);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH17.NotOwner.selector);
        vm.prank(caller);
        prod.sweepAfterExpiry(payable(caller));
        assertEq(address(prod).balance, 1 ether);
    }

    function test_sweep_deployerHasNoPower() public {
        // This test contract deployed `prod`; it is not the owner.
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH17.NotOwner.selector);
        prod.sweepAfterExpiry(payable(address(this)));
    }

    function testFuzz_sweep_sendsTheWholeBalance(uint256 timestamp, uint96 amount) public {
        vm.assume(amount > 0);
        timestamp = bound(timestamp, EXPIRES_AT, type(uint256).max);
        vm.deal(address(prod), amount);
        vm.warp(timestamp);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));
        assertEq(address(prod).balance, 0);
        assertEq(recipient.balance, amount);
    }

    function test_sweep_revertsOnZeroRecipient() public {
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH17.ZeroRecipient.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(address(0)));
        assertEq(address(prod).balance, 1 ether);
    }

    /// @dev Sweeping to the drop itself would land in its own receive(), report a sweep and move nothing.
    function test_sweep_revertsWhenRecipientIsTheDropItself() public {
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT);

        vm.recordLogs();
        vm.expectRevert(TimeLockMerkleDropH17.SelfRecipient.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(address(prod)));
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(address(prod).balance, 1 ether);

        // Also refused with nothing to sweep: the recipient is checked before the balance.
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));
        vm.expectRevert(TimeLockMerkleDropH17.SelfRecipient.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(address(prod)));
        assertEq(recipient.balance, 1 ether);
        assertEq(address(prod).balance, 0);
    }

    function testFuzz_sweep_neverReportsASweepThatMovedNothing(uint96 amount, uint256 timestamp) public {
        timestamp = bound(timestamp, EXPIRES_AT, type(uint256).max);
        vm.deal(address(prod), amount);
        vm.warp(timestamp);
        vm.expectRevert(TimeLockMerkleDropH17.SelfRecipient.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(address(prod)));
        assertEq(address(prod).balance, amount);
    }

    function test_sweep_revertsWhenEmptyAndWorksAgainAfterRefill() public {
        vm.warp(EXPIRES_AT + 1);
        vm.expectRevert(TimeLockMerkleDropH17.NothingToSweep.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));

        vm.deal(address(prod), 1 ether);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));

        vm.expectRevert(TimeLockMerkleDropH17.NothingToSweep.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));

        // ETH that arrives after a sweep is not stuck.
        vm.deal(alice, 2 ether);
        vm.prank(alice);
        (bool ok,) = address(prod).call{value: 2 ether}("");
        assertTrue(ok);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));
        assertEq(recipient.balance, 3 ether);
        assertEq(address(prod).balance, 0);
    }

    function test_sweep_revertsWhenRecipientRefuses() public {
        RejectingRecipient rejecting = new RejectingRecipient();
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH17.SweepFailed.selector);
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(address(rejecting)));
        assertEq(address(prod).balance, 1 ether);

        // The owner is not stuck: another recipient works.
        vm.prank(OWNER);
        prod.sweepAfterExpiry(payable(recipient));
        assertEq(recipient.balance, 1 ether);
    }

    function test_sweep_reentrancyIsBlocked() public {
        vm.etch(OWNER, type(ReentrantOwner).runtimeCode);
        ReentrantOwner attacker = ReentrantOwner(payable(OWNER));
        attacker.configure(prod, true);
        vm.deal(address(prod), 5 ether);
        vm.warp(EXPIRES_AT);

        attacker.sweep();

        assertEq(attacker.reentries(), 1);
        assertEq(
            attacker.reentryRevertData(), abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector)
        );
        assertEq(address(prod).balance, 0);
        assertEq(OWNER.balance, 5 ether);
    }

    function test_sweep_reentrantRecipientThatBubblesFailsTheWholeSweep() public {
        vm.etch(OWNER, type(ReentrantOwner).runtimeCode);
        ReentrantOwner attacker = ReentrantOwner(payable(OWNER));
        attacker.configure(prod, false);
        vm.deal(address(prod), 5 ether);
        vm.warp(EXPIRES_AT);

        vm.expectRevert(TimeLockMerkleDropH17.SweepFailed.selector);
        attacker.sweep();
        assertEq(address(prod).balance, 5 ether);
        assertEq(OWNER.balance, 0);
    }

    function test_sweep_doesNotTouchClaimsAndClaimsStayClosed() public {
        vm.warp(UNLOCK_AT);
        _claimAs(alice, 9, 9);
        vm.deal(address(drop), 1 ether);

        vm.warp(EXPIRES_AT);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(recipient));

        assertTrue(drop.isClaimed(9));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(9);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[9]);
        assertEq(claimedAt, UNLOCK_AT);

        bytes32[] memory proof = _proof(8);
        vm.expectRevert(TimeLockMerkleDropH17.DropExpired.selector);
        drop.claim(8, leaves[8], proof);
    }
}
