// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {TimeLockMerkleDropH17} from "../src/TimeLockMerkleDropH17.sol";

/// @notice Reviewable deployment of TimeLockMerkleDropH17. There is nothing to configure: the contract
/// takes no constructor arguments and every parameter is a constant in its source.
/// @dev The IMD launch deploys the contract through its factory from the built bytecode; this script is
/// for rehearsal on a fork or a local node. It reads no environment variable and does not depend on
/// which address runs it.
contract Deploy is Script {
    function run() external returns (TimeLockMerkleDropH17 drop) {
        vm.startBroadcast();
        drop = deploy();
        vm.stopBroadcast();
    }

    /// @notice Deploys the drop and checks the parameters it was built with.
    function deploy() public returns (TimeLockMerkleDropH17 drop) {
        drop = new TimeLockMerkleDropH17();
        require(drop.DROP_HOUR() == 17, "drop hour");
        require(drop.UNLOCK_AT() == 1_798_711_200, "unlock");
        require(drop.EXPIRES_AT() == drop.UNLOCK_AT() + 24 hours, "window");
        require(drop.MERKLE_ROOT() == 0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5, "merkle root");
        require(drop.owner() == 0x293a101C65A367263141E0F354f1c6fCD190CEf3, "owner");
    }
}
