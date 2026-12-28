// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH17} from "../src/TimeLockMerkleDropH17.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {Bookkeeper} from "./utils/HostileRecipients.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @notice `sweepAfterExpiry` forwards gas to the recipient and catches a failed call, so it must never
/// succeed with the transfer skipped at the gas limit `eth_estimateGas` gives a wallet.
contract TimeLockMerkleDropH17WalletGasTest is DropFixture, WalletGas {
    TimeLockMerkleDropH17 internal prod;
    TimeLockMerkleDropH17 internal drop;
    bytes32[] internal leaves;
    address internal alice = makeAddr("alice");

    function setUp() public {
        prod = new TimeLockMerkleDropH17();
        (drop, leaves) = _deployTestTreeDrop();
    }

    function test_walletGas_sweepToAnEmptyAccount() public {
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT);
        assertSameAtWalletGas(
            OWNER, address(prod), abi.encodeCall(prod.sweepAfterExpiry, (payable(makeAddr("never used"))))
        );
    }

    /// @dev The recipient's own work is part of what must happen: its events are compared too.
    function test_walletGas_sweepToAContractThatWorksOnReceipt() public {
        Bookkeeper keeper = new Bookkeeper();
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT);
        assertSameAtWalletGas(OWNER, address(prod), abi.encodeCall(prod.sweepAfterExpiry, (payable(address(keeper)))));
    }

    function test_walletGas_claim() public {
        vm.warp(UNLOCK_AT);
        assertSameAtWalletGas(
            alice, address(drop), abi.encodeCall(drop.claim, (0, leaves[0], MerkleTreeLib.proof(leaves, 0)))
        );
    }

    function test_walletGas_sendingEther() public {
        vm.deal(alice, 1 ether);
        assertSameAtWalletGas(alice, address(prod), 1 ether, "");
    }

    /// @dev Whatever the gas limit, a sweep either moves everything and the recipient did its work, or
    /// it reverts and nothing moved.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_sweep_isAllOrNothingAtAnyGas(uint256 gasLimit) public {
        Bookkeeper keeper = new Bookkeeper();
        vm.deal(address(prod), 1 ether);
        vm.warp(EXPIRES_AT);

        gasLimit = bound(gasLimit, 1, 300_000);
        vm.prank(OWNER);
        (bool ok,) =
            address(prod).call{gas: gasLimit}(abi.encodeCall(prod.sweepAfterExpiry, (payable(address(keeper)))));

        assertEq(address(prod).balance, ok ? 0 : 1 ether);
        assertEq(address(keeper).balance, ok ? 1 ether : 0);
        assertEq(keeper.entries(), ok ? 4 : 0);

        // Running short leaves no lock behind: the owner can retry.
        if (!ok) {
            vm.prank(OWNER);
            prod.sweepAfterExpiry(payable(address(keeper)));
            assertEq(address(keeper).balance, 1 ether);
        }
    }

    /// @dev A claim that succeeds wrote the bit, the record and the event; one that fails wrote nothing.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_claim_isAllOrNothingAtAnyGas(uint256 gasLimit) public {
        bytes memory call = abi.encodeCall(drop.claim, (5, leaves[5], MerkleTreeLib.proof(leaves, 5)));
        vm.warp(UNLOCK_AT);

        gasLimit = bound(gasLimit, 1, 200_000);
        vm.recordLogs();
        vm.prank(alice);
        (bool ok,) = address(drop).call{gas: gasLimit}(call);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(5);
        assertEq(drop.isClaimed(5), ok);
        assertEq(claimant, ok ? alice : address(0));
        assertEq(leaf, ok ? leaves[5] : bytes32(0));
        assertEq(claimedAt, ok ? UNLOCK_AT : 0);
        // Forge also records logs of a frame that reverts afterwards; on chain those do not exist.
        if (ok) assertEq(logs.length, 1);
    }
}
