// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Test-only Merkle tree builder using the same sorted-pair keccak256 hashing as OpenZeppelin's
/// MerkleProof. An unpaired node at the end of a level is promoted unchanged.
library MerkleTreeLib {
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function root(bytes32[] memory leaves) internal pure returns (bytes32) {
        bytes32[] memory level = leaves;
        uint256 n = leaves.length;
        while (n > 1) {
            (level, n) = _next(level, n);
        }
        return level[0];
    }

    function proof(bytes32[] memory leaves, uint256 position) internal pure returns (bytes32[] memory out) {
        bytes32[] memory path = new bytes32[](256);
        uint256 count;
        bytes32[] memory level = leaves;
        uint256 n = leaves.length;
        while (n > 1) {
            uint256 sibling = position ^ 1;
            if (sibling < n) path[count++] = level[sibling];
            (level, n) = _next(level, n);
            position >>= 1;
        }
        out = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            out[i] = path[i];
        }
    }

    /// @notice Reference verification, written independently of the library the contract uses.
    function verify(bytes32[] memory proof_, bytes32 root_, bytes32 leaf) internal pure returns (bool) {
        bytes32 computed = leaf;
        for (uint256 i; i < proof_.length; ++i) {
            computed = hashPair(computed, proof_[i]);
        }
        return computed == root_;
    }

    function _next(bytes32[] memory level, uint256 n) private pure returns (bytes32[] memory next, uint256 m) {
        m = (n + 1) / 2;
        next = new bytes32[](m);
        for (uint256 i; i < m; ++i) {
            next[i] = 2 * i + 1 < n ? hashPair(level[2 * i], level[2 * i + 1]) : level[2 * i];
        }
    }
}
