# TimeLockMerkleDropH17

Hour 17 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
"Hour 17 — Subfactorial Growth: D2=1, D3=2, D4=9, D5=44".

One standalone contract, `src/TimeLockMerkleDropH17.sol`, for a contracts-only launch on Sepolia
(chain id 11155111). It is a non-token, time-locked Merkle claim vault: during one fixed 24-hour
window, a caller who presents a leaf and a Merkle proof against the baked-in root records a claim for
an index. It mints nothing, pays claimants nothing and charges no fee.

It is not pausable and not upgradeable. There is no proxy, no initializer, no `delegatecall`, no
`selfdestruct`, and no constructor argument. The constructor does not read the clock, so it deploys at
any time: before the unlock, inside the window or after expiry.

## Deployment parameters

All of them are constants in the source. Nothing is passed at deployment and nothing is set afterwards.

| Constant      | Value                                                                | Meaning                                              |
| ------------- | -------------------------------------------------------------------- | ---------------------------------------------------- |
| `DROP_HOUR`   | `17`                                                                 | Which of the 24 hourly drops this is                 |
| `UNLOCK_AT`   | `1798711200`                                                         | 2026-12-31T10:00:00Z, first second claims are open   |
| `EXPIRES_AT`  | `1798797600`                                                         | 2027-01-01T10:00:00Z, first second claims are closed |
| `MERKLE_ROOT` | `0xc710bac58e013c001d51305b21b1fec19d4e6add5d94c9a8ac680b9842e567b5` | Root the proofs are checked against                  |
| `OWNER`       | `0x293a101C65A367263141E0F354f1c6fCD190CEf3`                         | The launch owner; may sweep ETH after expiry         |
| `DROP_TITLE`  | `Hour 17 — Subfactorial Growth: D2=1, D3=2, D4=9, D5=44`             | Label only                                           |
| `symbol()`    | `TLMD17`                                                             | Label only; this is not a token                      |
| `totalSupply()` | `0`                                                                | Always zero                                          |

`EXPIRES_AT - UNLOCK_AT` is exactly 86400 seconds. Constructor arguments: none (the launch manifest's
`constructorArgs` for this contract is an empty list). The Solidity contract name is
`TimeLockMerkleDropH17` (21 characters).

## Behaviour

### `claim(uint256 index, bytes32 leaf, bytes32[] proof)`

Checks, in this order:

1. `block.timestamp < UNLOCK_AT` reverts `NotYetUnlocked()`.
2. `block.timestamp >= EXPIRES_AT` reverts `DropExpired()`.
3. `index` already claimed reverts `AlreadyClaimed()`.
4. `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` false reverts `InvalidProof()`.

Then it sets the index's bit in a packed bitmap (256 indices per storage word), stores the caller, the
leaf and `uint64(block.timestamp)`, and emits
`DropClaimed(uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt)`.
It is not payable, makes no external call and moves no value.

The window is closed-open: a claim at `UNLOCK_AT` succeeds, a claim at `EXPIRES_AT - 1` succeeds, a
claim at `UNLOCK_AT - 1` or at `EXPIRES_AT` reverts.

### Views

| Function                             | Returns                                                                 |
| ------------------------------------ | ----------------------------------------------------------------------- |
| `isWindowOpen()`                     | `block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT`          |
| `isClaimed(uint256 index)`           | whether the index's bit is set                                          |
| `claimRecord(uint256 index)`         | `(address claimant, bytes32 leaf, uint64 claimedAt)`, zeros if unclaimed |
| `verifyLeaf(bytes32 leaf, bytes32[] proof)` | `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`; ignores the clock |
| `claimedBitmapWord(uint256 wordIndex)` | one raw bitmap word, bit `i` is index `wordIndex * 256 + i`           |
| `owner()`                            | `OWNER`                                                                 |
| `symbol()`, `totalSupply()`          | `"TLMD17"`, `0`                                                         |

`claimedBitmapWord`, `owner()` and `DROP_TITLE` are additions to the views the brief lists; they change
no behaviour.

### Native ETH and `sweepAfterExpiry(address payable to)`

The drop needs no ETH. The contract has a `receive()` that accepts it and emits
`EtherReceived(from, amount)`, because the brief asks for a way to recover "any optional native ETH
balance". ETH held by the contract cannot leave before `EXPIRES_AT`, by anyone.

`sweepAfterExpiry` sends the whole balance to `to` and emits `SweptAfterExpiry(to, amount)`. It reverts
with `NotOwner()` unless the caller is `OWNER`, `NotYetExpired()` while `block.timestamp < EXPIRES_AT`,
`ZeroRecipient()` for the zero address, `NothingToSweep()` when the balance is zero, and `SweepFailed()`
when the recipient refuses the transfer. It is guarded by OpenZeppelin's `ReentrancyGuard`. It can be
called again whenever ETH arrives later, so nothing sent after a sweep is stuck.

## Roles and trust

- **Owner** (`0x293a101C65A367263141E0F354f1c6fCD190CEf3`, the launch owner). Its only power is
  `sweepAfterExpiry`. It cannot pause, cannot change the root or the window, cannot touch or undo a
  claim, and cannot move ETH before expiry. The address is a constant: it cannot be transferred or
  renounced. If the owner's key is lost, ETH sent to the contract stays there; claims are unaffected.
- **Deployer / factory.** No power at all. The owner is never `msg.sender` or `tx.origin` of the
  deployment; a test deploys through a factory-like contract and checks this.
- **Everyone else.** May claim inside the window with a valid leaf and proof, and may send ETH.

## Assumptions and choices

- **Owner as a constant.** The brief asks for zero constructor arguments and an owner-only sweep. The
  launch names the owner, so it is baked in like the other parameters instead of being taken from
  `msg.sender` (which would be the factory). Changing the owner means changing the constant and
  redeploying.
- **Compiler.** The source is written to the Solidity 0.8.24 language level (`pragma solidity ^0.8.24`)
  as the brief asks, and `foundry.toml` pins the build to solc 0.8.26, the version the launch's
  verification harness is written for (its protected tests are `pragma solidity 0.8.26` and compile in
  this project). The contract also compiles with solc 0.8.24; that was checked once by hand with
  `forge build --use 0.8.24`. EVM target is `cancun`, which Sepolia runs. `bytecode_hash = "none"` so
  the deployed bytes are reproducible.
- **Timestamps** are `uint256` constants; `claimedAt` is stored as `uint64`, which cannot truncate
  because a claim only succeeds while `block.timestamp < EXPIRES_AT`.
- **Numbers chosen here.** None affect the contract. Test settings only: 512 fuzz runs, 64 invariant
  runs of depth 128, an 11-leaf test tree.

## What the contract does not check (read before relying on a claim record)

The brief fixes the claim interface as `claim(index, leaf, proof)` with the leaf checked against the
root by `MerkleProof.verify`. The contract does exactly that and nothing more, which has consequences
the operator of the drop has to handle off chain. They are properties of the requested interface, not
of this implementation, and they cannot be closed on chain without knowing how the leaves were built.
No funds depend on them: a claim moves nothing.

1. **The index is not tied to the leaf.** The contract cannot tell which index a leaf belongs to. A
   caller with one valid leaf can record it under any unclaimed index, and under several.
   `test_documented_oneLeafCanBeRecordedUnderSeveralIndices` pins this.
2. **The claimant is not tied to the leaf.** A claim is public in the mempool. Anyone can copy its leaf
   and proof and send them first, for the same or another index.
3. **The root is itself a valid "leaf" with an empty proof**, and so is every inner node of the tree
   with the matching shorter proof. This is how `MerkleProof.verify` works on raw leaves. The root is
   public, so anyone can record a claim with `claim(i, MERKLE_ROOT, [])` inside the window.
   `test_documented_rootWithEmptyProofVerifies` and `test_production_timeLockBoundaries` show it.
4. **First come, first recorded.** Each index is recorded once and never released.

What follows for whoever awards the Secret Santa result: treat `DropClaimed` as a timestamped
attestation, not as proof of entitlement. Accept an event only if its `leaf` is in the published leaf
list for Hour 17, its `index` is the index that leaf was issued for, and, where a leaf commits to an
account, `claimant` is that account. With those three checks, points 1 to 3 cannot award anything to the
wrong party; point 4 then only means someone can occupy an index number with a record that the
off-chain check discards. If index squatting must be impossible on chain, the leaf encoding has to
commit to the index and the claimant and the contract has to rebuild the leaf from them, which is a
different interface from the one requested.

## Operational responsibilities

- **Before the launch.** Confirm `MERKLE_ROOT` is the root of the final Hour 17 tree and that the tree
  was built with sorted-pair keccak256 hashing (OpenZeppelin `MerkleProof` / `merkletreejs` with
  `sortPairs: true`). A wrong root cannot be corrected after deployment; it needs a new contract.
- **Distributing proofs.** The requester holds the leaves and gives each participant their index, leaf
  and proof. `verifyLeaf` lets a participant check a proof at any time, before the unlock too.
- **The window.** It opens 2026-12-31T10:00:00Z and closes 24 hours later, by block timestamp. A block
  proposer can shift a timestamp by a few seconds, so a claim sent in the last seconds may miss.
- **After expiry.** If any ETH was sent to the contract, the owner calls `sweepAfterExpiry(to)`.
  Otherwise nothing remains to do. Claim records stay readable for good.
- **Deployment, explorer verification, broadcasting.** Done by the launch through its factory, from the
  bytecode this repository builds. `script/Deploy.s.sol` is a reviewable rehearsal for a fork or local
  node; it reads no environment variable and holds no key.

## After launch

Nothing to configure. The contract has no setter and no value left unset.

## Build and test

```sh
forge build
forge test
forge fmt --check
```

Dependencies are vendored as plain files under `lib/` (no submodules, no network needed):

- `lib/forge-std`: forge-std v1.9.7 (`src/` and licences).
- `lib/openzeppelin-contracts`: OpenZeppelin Contracts v5.4.0, only the three files the contract uses,
  unmodified: `utils/ReentrancyGuard.sol`, `utils/cryptography/MerkleProof.sol` and
  `utils/cryptography/Hashes.sol`. Every library function used is internal, so the bytecode has no
  link references.

### What the tests cover

`test/TimeLockMerkleDropH17.t.sol` (unit, fuzz and `vm.warp` tests):

- revert at `UNLOCK_AT - 1`; valid claim at `UNLOCK_AT` and at `EXPIRES_AT - 1`; revert at `EXPIRES_AT`;
  the same over fuzzed timestamps on both sides and inside the window;
- duplicate claim reverts, for the same caller, another caller, another valid leaf, later in the window;
- invalid proofs: wrong leaf, wrong proof, truncated proof, empty proof, any single flipped bit,
  arbitrary fuzzed leaves and proofs; a failed claim leaves no state;
- the order of the four revert reasons;
- the event, the stored record and the bitmap, including indices 0, 255, 256 and `2**256 - 1`, and that
  two indices in one word write one shared storage slot;
- `verifyLeaf` against an independent reference implementation;
- `sweepAfterExpiry`: not before `EXPIRES_AT - 1`, works at `EXPIRES_AT`, owner only (fuzzed callers and
  times, and the deployer), zero recipient, empty balance, refusing recipient, reentrancy through the
  guard, sweeping again after a refill, and no effect on claims;
- the constructor at any timestamp, the owner never being the deployer, the runtime size, and that
  `pause`, `mint`, `upgradeTo` and `transferOwnership` do not exist.

`test/invariant/` drives random callers through the whole life of the drop with a clock that only moves
forward, predicts every outcome from a model, and checks that ETH is conserved, that nothing is swept
before expiry, that claims only exist inside the window and never change, and that the bitmap holds
exactly one bit per claim.

**How proofs are tested.** The production root's leaves belong to the requester and are not in this
repository, so no test can build a multi-leaf proof against it. `test/utils/DropFixture.sol` therefore
takes the contract's compiled creation code, replaces the 32 bytes of the production root with the root
of an 11-leaf test tree, and deploys that: the code under test is the shipped bytecode with only the
root changed, and a test checks that nothing else differs. The unmodified contract is tested next to it
for everything that does not need a proof, and for the time lock using the root-as-leaf case above.

### Tools run and not run

`forge build`, `forge test` (with the verifier's fuzz seed) and `forge fmt --check` were run and pass.
The launch's protected deployment rehearsal (`Contracts.protected.t.sol`) was run locally against the
built bytecode and passes. Slither, Mythril and other analysers were not run.

`forge lint` prints warnings that were reviewed and left: `block-timestamp` (the time lock is the
purpose of the contract), `reentrancy-events` on `claim` (it makes no external call; the lint misreads
the internal library call) and `reentrancy-eth` on the sweep (it is `nonReentrant`, owner-only, and
sends the full balance as its last step).

## Status

Passing tests are not a security audit. This contract holds no participant funds, but it should still
get an independent review before the result of the drop is relied on, in particular of the off-chain
acceptance rules described above.
