// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH17} from "../../src/TimeLockMerkleDropH17.sol";

/// @dev Refuses every ETH transfer.
contract Refuser {
    receive() external payable {
        revert("refused");
    }
}

/// @dev Sends half of what it receives straight back, while the sweep is still running.
contract Bouncer {
    receive() external payable {
        (bool ok,) = msg.sender.call{value: msg.value / 2}("");
        require(ok, "bounce refused");
    }
}

/// @dev Does real work on receipt (four fresh storage slots), so it needs far more than a stipend.
contract Bookkeeper {
    event Booked(uint256 amount);

    mapping(uint256 entry => uint256 amount) public book;
    uint256 public entries;

    receive() external payable {
        for (uint256 i; i < 4; ++i) {
            book[++entries] = msg.value;
        }
        emit Booked(msg.value);
    }
}

/// @dev Tries, from inside the ETH transfer, both state-changing functions of the drop, and swallows
/// the failures. Etched at the owner's address its nested sweep has the owner's authority, so only the
/// reentrancy guard can refuse it.
contract Reenterer {
    TimeLockMerkleDropH17 public drop;
    bytes32 public leaf;
    bytes32[] internal proof;

    uint256 public calls;
    uint256 public reentriesThatSucceeded;
    bytes public sweepError;
    bytes public claimError;

    function configure(TimeLockMerkleDropH17 drop_, bytes32 leaf_, bytes32[] calldata proof_) external {
        drop = drop_;
        leaf = leaf_;
        proof = proof_;
    }

    receive() external payable {
        ++calls;
        try drop.sweepAfterExpiry(payable(address(this))) {
            ++reentriesThatSucceeded;
        } catch (bytes memory reason) {
            sweepError = reason;
        }
        try drop.claim(uint256(keccak256("reentrant index")), leaf, proof) {
            ++reentriesThatSucceeded;
        } catch (bytes memory reason) {
            claimError = reason;
        }
    }
}
