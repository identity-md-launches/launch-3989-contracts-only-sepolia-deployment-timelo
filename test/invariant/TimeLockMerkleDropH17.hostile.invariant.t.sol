// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH17} from "../../src/TimeLockMerkleDropH17.sol";
import {DropFixture} from "../utils/DropFixture.sol";
import {Reenterer} from "../utils/HostileRecipients.sol";
import {HostileDropHandler} from "./HostileDropHandler.sol";

/// forge-config: default.invariant.runs = 128
contract TimeLockMerkleDropH17HostileInvariantTest is DropFixture {
    TimeLockMerkleDropH17 internal drop;
    HostileDropHandler internal handler;

    function setUp() public {
        bytes32[] memory leaves;
        (drop, leaves) = _deployTestTreeDrop();
        handler = new HostileDropHandler(drop, leaves);
        targetContract(address(handler));
    }

    function invariant_everyCallMatchedTheModel() public view {
        assertEq(handler.violations(), 0, handler.lastViolation());
    }

    /// @dev Every wei that arrived, by transfer or by force, is in the vault or with a sweep recipient.
    function invariant_everyWeiIsAccountedFor() public view {
        assertEq(address(drop).balance + handler.ethSwept(), handler.ethIn());
    }

    function invariant_noEtherLeavesBeforeExpiry() public view {
        assertEq(handler.ethOutBeforeExpiry(), 0);
        if (handler.clock() < EXPIRES_AT) assertEq(address(drop).balance, handler.ethIn());
    }

    /// @dev Records are what the first claimant made them, whatever came later, and each word of the
    /// bitmap has as many bits as it had claims, so no claim marks an index nobody claimed.
    function invariant_claimsArePermanentAndExact() public view {
        uint256 count = handler.claimedCount();
        for (uint256 i; i < count; ++i) {
            uint256 index = handler.claimedIndexAt(i);
            HostileDropHandler.Ghost memory ghost = handler.ghost(index);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            assertTrue(drop.isClaimed(index));
            assertEq(claimant, ghost.claimant);
            assertEq(leaf, ghost.leaf);
            assertEq(claimedAt, ghost.claimedAt);
            assertTrue(claimedAt >= UNLOCK_AT && claimedAt < EXPIRES_AT);

            uint256 word = drop.claimedBitmapWord(index / 256);
            uint256 bits;
            for (; word != 0; word &= word - 1) {
                ++bits;
            }
            assertEq(bits, handler.bitsInWord(index / 256));
        }
    }

    function invariant_noReentryEverSucceeds() public view {
        assertEq(Reenterer(payable(OWNER)).reentriesThatSucceeded(), 0);
    }

    /// @dev However a run ends, the owner can still take out everything after expiry: no sequence of
    /// refused or re-entered sweeps leaves the guard locked or ETH stuck.
    function afterInvariant() public {
        uint256 clock = handler.clock();
        vm.warp(clock < EXPIRES_AT ? EXPIRES_AT : clock);
        vm.deal(address(drop), address(drop).balance + 1);
        uint256 held = address(drop).balance;
        address payable last = payable(makeAddr("last recipient"));
        vm.prank(OWNER);
        drop.sweepAfterExpiry(last);
        assertEq(last.balance, held);
        assertEq(address(drop).balance, 0);
    }

    /// @dev A fixed walk that shows the handler reaches both sides of each boundary and every recipient,
    /// so the invariants above are not true for want of anything happening.
    function test_hostileHandler_reachesEveryOutcome() public {
        address stranger = makeAddr("stranger");
        handler.fund(8, false);
        handler.advance(0);
        assertEq(handler.clock(), UNLOCK_AT - 1);
        handler.claim(3, 9, 0, stranger, 7);
        assertEq(handler.claimedCount(), 0);

        handler.advance(0);
        assertEq(handler.clock(), UNLOCK_AT);
        handler.claim(3, 9, 0, stranger, 7);
        handler.claim(0, 0, 1, stranger, 7); // the same index again
        handler.claim(1, 0, 1, stranger, 7); // its neighbour in the word
        handler.claim(1, 1, 1, stranger, 7); // and in the next word
        handler.claim(2, 5, 1, stranger, 7); // the largest index
        for (uint256 damage; damage < 3; ++damage) {
            handler.claim(3, 77, 1, stranger, damage);
        }
        assertEq(handler.claimedCount(), 4);

        while (handler.clock() < EXPIRES_AT - 1) {
            handler.advance(handler.clock() < EXPIRES_AT - 4 hours ? 2 hours - 1 : 0);
        }
        assertEq(handler.clock(), EXPIRES_AT - 1);
        handler.sweep(1, stranger, 0);
        handler.claim(3, 500, 2, stranger, 7);
        assertEq(handler.claimedCount(), 5);
        assertEq(handler.sweepsMade(), 0);

        handler.advance(0);
        assertEq(handler.clock(), EXPIRES_AT);
        handler.claim(3, 501, 2, stranger, 7);
        assertEq(handler.claimedCount(), 5);
        handler.fund(100, true);
        handler.sweep(0, stranger, 0); // not the owner
        handler.sweep(1, stranger, 5); // zero address
        handler.sweep(1, stranger, 1); // refuses
        assertEq(handler.sweepsMade(), 0);
        assertEq(handler.sweepsRefused(), 4);
        handler.sweep(1, stranger, 4); // the vault itself
        handler.sweep(1, stranger, 2); // sends half back: 108 -> 54 stay
        assertEq(address(drop).balance, 54);
        handler.sweep(1, stranger, 3); // the owner, re-entering
        assertEq(Reenterer(payable(OWNER)).calls(), 1);
        handler.sweep(1, stranger, 0); // nothing left
        assertEq(handler.sweepsMade(), 3);
        assertEq(handler.sweepsRefused(), 5);
        assertEq(handler.ethSwept(), 108);
        assertEq(handler.violations(), 0, handler.lastViolation());
    }
}
