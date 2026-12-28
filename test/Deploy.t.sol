// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {TimeLockMerkleDropH17} from "../src/TimeLockMerkleDropH17.sol";

contract DeployScriptTest is Test {
    function test_deploy_producesTheShippedContract() public {
        TimeLockMerkleDropH17 drop = new Deploy().deploy();
        TimeLockMerkleDropH17 direct = new TimeLockMerkleDropH17();
        assertEq(address(drop).codehash, address(direct).codehash);
        assertEq(drop.owner(), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        assertEq(drop.symbol(), "TLMD17");
    }

    function testFuzz_deploy_worksAtAnyTimestamp(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH17 drop = new Deploy().deploy();
        assertEq(drop.totalSupply(), 0);
    }
}
