// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH17} from "../../src/TimeLockMerkleDropH17.sol";
import {MerkleTreeLib} from "./MerkleTreeLib.sol";

/// @notice Shared fixture.
/// @dev The production MERKLE_ROOT is a constant and the leaves behind it belong to the requester, so
/// no test here can build a multi-leaf proof against it. To exercise real proofs against the code that
/// ships, the fixture takes the contract's creation code exactly as compiled, replaces the 32 bytes of
/// the production root with the root of a test tree, and deploys that. Every other byte, and so every
/// other behaviour, is the production contract's. The unmodified contract is tested beside it.
abstract contract DropFixture is Test {
    bytes32 internal constant PRODUCTION_ROOT = 0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5;
    address internal constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant UNLOCK_AT = 1_798_711_200;
    uint256 internal constant EXPIRES_AT = 1_798_797_600;
    uint256 internal constant LEAF_COUNT = 11;

    function _testLeaves() internal pure returns (bytes32[] memory leaves) {
        leaves = new bytes32[](LEAF_COUNT);
        for (uint256 i; i < LEAF_COUNT; ++i) {
            leaves[i] = keccak256(abi.encode("simsanta-hour-17-test-leaf", i));
        }
    }

    function _deployWithRoot(bytes32 newRoot) internal returns (TimeLockMerkleDropH17 deployed) {
        bytes memory code = type(TimeLockMerkleDropH17).creationCode;
        uint256 replaced;
        uint256 length = code.length;
        for (uint256 i; i + 32 <= length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(add(code, 32), i))
            }
            if (word == PRODUCTION_ROOT) {
                assembly ("memory-safe") {
                    mstore(add(add(code, 32), i), newRoot)
                }
                ++replaced;
                i += 31;
            }
        }
        require(replaced > 0, "production root not found in creation code");
        assembly ("memory-safe") {
            deployed := create(0, add(code, 32), mload(code))
        }
        require(address(deployed) != address(0), "patched deployment failed");
        require(deployed.MERKLE_ROOT() == newRoot, "root not patched");
    }

    function _deployTestTreeDrop() internal returns (TimeLockMerkleDropH17 deployed, bytes32[] memory leaves) {
        leaves = _testLeaves();
        deployed = _deployWithRoot(MerkleTreeLib.root(leaves));
    }
}
