// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH17} from "../../src/TimeLockMerkleDropH17.sol";
import {DropFixture} from "../utils/DropFixture.sol";
import {DropHandler} from "./DropHandler.sol";

contract TimeLockMerkleDropH17InvariantTest is DropFixture {
    TimeLockMerkleDropH17 internal drop;
    DropHandler internal handler;
    bytes32 internal testRoot;

    function setUp() public {
        bytes32[] memory leaves;
        (drop, leaves) = _deployTestTreeDrop();
        testRoot = drop.MERKLE_ROOT();
        handler = new DropHandler(drop, leaves);
        targetContract(address(handler));
    }

    /// @dev Every claim and sweep did exactly what the model said: right success, right revert reason.
    function invariant_everyCallMatchedTheModel() public view {
        assertEq(handler.violations(), 0, handler.lastViolation());
    }

    /// @dev ETH is conserved: what came in is either still here or was swept by the owner.
    function invariant_ethIsConserved() public view {
        assertEq(address(drop).balance + handler.ethSwept(), handler.ethIn());
        assertEq(handler.recipientsBalance(), handler.ethSwept());
    }

    /// @dev Nothing leaves before expiry.
    function invariant_nothingIsSweptBeforeExpiry() public view {
        if (handler.clock() < EXPIRES_AT) {
            assertEq(handler.ethSwept(), 0);
            assertEq(handler.sweepsMade(), 0);
            assertEq(address(drop).balance, handler.ethIn());
        }
    }

    /// @dev No claim exists before the unlock, and a recorded claim never changes or disappears.
    function invariant_claimsAreInsideTheWindowAndPermanent() public view {
        if (handler.clock() < UNLOCK_AT) assertEq(handler.claimedCount(), 0);
        uint256 count = handler.claimedCount();
        for (uint256 i; i < count; ++i) {
            uint256 index = handler.claimedIndexAt(i);
            DropHandler.Ghost memory ghost = handler.ghost(index);
            assertTrue(drop.isClaimed(index));
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            assertEq(claimant, ghost.claimant);
            assertEq(leaf, ghost.leaf);
            assertEq(claimedAt, ghost.claimedAt);
            assertGe(claimedAt, UNLOCK_AT);
            assertLt(claimedAt, EXPIRES_AT);
        }
    }

    /// @dev The bitmap holds exactly one bit per successful claim, and none outside the range used.
    function invariant_bitmapHasOneBitPerClaim() public view {
        uint256 words = handler.INDEX_RANGE() / 256;
        uint256 bits;
        for (uint256 w; w < words; ++w) {
            uint256 word = drop.claimedBitmapWord(w);
            while (word != 0) {
                word &= word - 1;
                ++bits;
            }
        }
        assertEq(bits, handler.claimedCount());
        assertEq(drop.claimedBitmapWord(words), 0);
    }

    /// @dev Nothing a caller does changes the parameters or creates supply.
    function invariant_parametersNeverChange() public view {
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.owner(), OWNER);
        assertEq(drop.MERKLE_ROOT(), testRoot);
        assertEq(drop.UNLOCK_AT(), UNLOCK_AT);
        assertEq(drop.EXPIRES_AT(), EXPIRES_AT);
        assertEq(drop.isWindowOpen(), handler.clock() >= UNLOCK_AT && handler.clock() < EXPIRES_AT);
    }

    /// @dev A fixed walk through the handler, so that its model is shown to reach every outcome it
    /// predicts: refused and accepted claims, refused and accepted sweeps, with no mismatch.
    function test_handler_reachesEveryOutcome() public {
        address stranger = makeAddr("stranger");

        // Before the unlock: nothing is claimable, nothing can be swept.
        handler.fund(0, 1 ether);
        handler.claim(0, 5, 0, stranger, false, false);
        handler.sweep(0, true, stranger, 0);
        assertEq(handler.claimsMade(), 0);
        assertEq(handler.claimsRefused(), 1);

        // Step into the window (each step moves the clock by at most 40 minutes).
        for (uint256 i; i < 5; ++i) {
            handler.fund(40 minutes, 0);
        }
        assertTrue(drop.isWindowOpen());
        handler.claim(0, 5, 0, stranger, false, false);
        handler.claim(0, 5, 1, stranger, false, false); // same index again
        handler.claim(0, 6, 1, stranger, false, true); // corrupted leaf
        handler.claim(0, 300, 2, address(this), false, false);
        handler.sweep(0, true, stranger, 1);
        handler.sweep(0, false, stranger, 1);
        assertEq(handler.claimsMade(), 2);
        assertEq(handler.claimsRefused(), 3);
        assertEq(handler.sweepsMade(), 0);

        // Step past expiry.
        for (uint256 i; i < 37; ++i) {
            handler.fund(40 minutes, 1);
        }
        assertFalse(drop.isWindowOpen());
        handler.claim(0, 7, 3, stranger, false, false);
        handler.sweep(0, false, stranger, 2);
        handler.sweep(0, true, stranger, 2);
        handler.sweep(0, true, stranger, 2); // nothing left
        assertEq(handler.claimsMade(), 2);
        assertEq(handler.claimsRefused(), 4);
        assertEq(handler.sweepsMade(), 1);
        assertEq(handler.ethSwept(), 1 ether + 37);
        assertEq(address(drop).balance, 0);
        assertEq(handler.violations(), 0, handler.lastViolation());
    }
}
