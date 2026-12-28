# TimeLockMerkleDropH17

Hour 17 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
"Hour 17 — Subfactorial Growth: D2=1, D3=2, D4=9, D5=44".

One standalone contract, `src/TimeLockMerkleDropH17.sol`, for a contracts-only launch on Sepolia
(chain id 11155111). It is a non-token, time-locked Merkle claim vault: during one fixed 24-hour
window, a caller who presents a leaf and a non-empty Merkle proof against the baked-in root records a
claim for an index. It mints nothing, pays claimants nothing and charges no fee.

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
4. An empty `proof`, or `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` false, reverts `InvalidProof()`.

The empty proof is refused because the only value it verifies is `MERKLE_ROOT` itself, and the root is a
public constant: accepting it would let an account that knows no leaf of the tree record claims, and
occupy every index at the unlock. `verifyLeaf` stays exactly the `MerkleProof.verify` call the brief
states, so `verifyLeaf(MERKLE_ROOT, [])` is `true` while `claim(i, MERKLE_ROOT, [])` reverts.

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
`ZeroRecipient()` for the zero address, `SelfRecipient()` when `to` is the contract itself (that
transfer would land in its own `receive()` and report a sweep that moved nothing), `NothingToSweep()`
when the balance is zero, and `SweepFailed()` when the recipient refuses the transfer. It is guarded by OpenZeppelin's `ReentrancyGuard`. It can be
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

The brief fixes the claim interface as `claim(index, leaf, proof)`, with the caller supplying the leaf
and the contract checking it against the root by `MerkleProof.verify`. The brief does not say how a
Hour 17 leaf is computed, so the contract cannot rebuild a leaf from an index or an account, and it
does not guess: with a wrong guess every genuine claim would revert `InvalidProof()` for good, on a
contract that cannot be changed. What it can refuse without knowing the leaves, it refuses: the public
root with an empty proof (check 4 above). The rest is listed here, and each point is pinned by a
`test_documented_*` test on the shipped bytecode. No funds depend on any of it: a claim moves nothing.

1. **`index` is a slot number, not an identity.** The contract cannot tell which index a leaf was
   issued for. A valid leaf can be recorded under any free index, and under several
   (`test_documented_indexIsOnlyASlotNumber`). Someone who holds one valid leaf, or has seen one in a
   transaction, can therefore occupy index numbers that were issued to other participants.
2. **The claimant is not tied to the leaf.** A leaf and its proof work for whoever sends them. A pending
   claim is public, and anyone can copy it and send it first; the copier is then the claimant of record
   at that index, for good (`test_documented_aSquattedIndexDoesNotLockTheLeafOut`).
3. **A proof discloses the neighbour's leaf.** In a sorted-pair tree `proof[0]` of one leaf is the leaf
   next to it, and the neighbour's proof is the first leaf followed by the rest of the same path. Every
   participant can present their neighbour's leaf from the moment proofs are handed out, and
   `verifyLeaf` confirms it before the unlock (`test_documented_aProofDisclosesTheSiblingLeaf`).
4. **An inner node verifies as a "leaf".** Leaves are raw 32-byte values, so any inner node on a known
   path verifies with the shorter proof (`test_documented_anInnerNodeVerifiesAsALeaf`). Only the root
   is refused on chain.
5. **First come, first recorded, per index.** Each index is recorded once and never released.

### How to read the records

Because of points 1 to 5, `isClaimed(i)` and `claimRecord(i)` say that someone recorded a valid node
under slot `i`. They do not say that the participant who was issued index `i` claimed. Whoever awards
the Secret Santa result should go by leaf and claimant, never by index:

- Take the published Hour 17 leaf list. Discard every `DropClaimed` whose `leaf` is not in it (this
  removes inner nodes).
- **If a leaf commits to an account**, accept for that leaf the event whose `claimant` is that account,
  under whatever index it was recorded, and discard the others. Under this rule nobody can be locked
  out: a participant whose issued index was taken by someone else claims the same leaf under any free
  index (there are 2**256 of them) and that record counts. This is also why the contract does not burn a
  leaf on first use. Doing so would stop one leaf from being recorded under several indices, and would
  let a neighbour or a front-runner use up a participant's leaf once, with no way back.
- **If a leaf does not commit to an account**, it is a bearer credential: the chain can only say who
  presented it first (the earliest event for that leaf). Point 3 then means each participant can take
  their neighbour's claim, and point 2 that a public transaction can be copied. Nothing on chain or off
  chain repairs that for this root; it needs leaves that commit to an account, which is a new root and
  a new contract.
- Do not require the event's `index` to equal the index a leaf was issued for. That rule would turn
  every occupied index into a permanent lockout.

### Open question for the requester

How is each Hour 17 leaf computed: does it commit to the claim index and to the claimant's account, and
in which encoding (for example OpenZeppelin `StandardMerkleTree`,
`keccak256(bytes.concat(keccak256(abi.encode(index, account))))`)? If it commits to both, a later
version could rebuild the leaf from `index` and `msg.sender` inside `claim` and close points 1 to 4 on
chain. That changes who may send a claim (only the account in the leaf), which the brief does not ask
for, so it is left as a decision for the requester and not built on a guess.

## Operational responsibilities

- **Before the launch.** Confirm `MERKLE_ROOT` is the root of the final Hour 17 tree and that the tree
  was built with sorted-pair keccak256 hashing (OpenZeppelin `MerkleProof` / `merkletreejs` with
  `sortPairs: true`). A wrong root cannot be corrected after deployment; it needs a new contract.
- **Before the launch: the tree must have at least two leaves.** In a tree with exactly one leaf the
  root is that leaf and its proof is empty, and `claim` refuses every empty proof. Such a drop could
  never be claimed on this contract. (Its one "credential" would be the public root, so a claim on it
  would prove nothing either way.) Confirm the Hour 17 tree has two leaves or more.
- **Distributing proofs.** The requester holds the leaves and gives each participant their index, leaf
  and proof. `verifyLeaf` lets a participant check a proof at any time, before the unlock too. A proof
  is not private to its holder: it contains the neighbour's leaf (see point 3 above).
- **Telling participants what to do when their index is taken.** A `claim` that reverts
  `AlreadyClaimed()` means the slot is occupied, not that the participant's leaf is used up. They read
  `claimRecord(index)`; if the record is not theirs, they claim again under any free index. Sending the
  claim through a private transaction route, where one is available, avoids being copied in the mempool.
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
- `lib/openzeppelin-contracts`: OpenZeppelin Contracts v5.1.0, only the three files the contract uses,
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
- the empty proof: `claim(i, MERKLE_ROOT, [])` reverts `InvalidProof()` on the unmodified contract and
  on the test-tree deployment, for fuzzed indices, leaves and times; an account with no leaf cannot
  occupy indices and the real leaves are still claimable afterwards; `verifyLeaf(MERKLE_ROOT, [])`
  stays `true`;
- the order of the four revert reasons, with the empty proof in the fourth place;
- the open properties of the interface listed above (`test_documented_*`), including that a
  participant whose index was taken can still record their leaf;
- the event, the stored record and the bitmap, including indices 0, 255, 256 and `2**256 - 1`, and that
  two indices in one word write one shared storage slot;
- `verifyLeaf` against an independent reference implementation;
- `sweepAfterExpiry`: not before `EXPIRES_AT - 1`, works at `EXPIRES_AT`, owner only (fuzzed callers and
  times, and the deployer), zero recipient, the contract itself as recipient (no event, no movement),
  empty balance, refusing recipient, reentrancy through the guard, sweeping again after a refill, and no effect on claims;
- the constructor at any timestamp, the owner never being the deployer, the runtime size, and that
  `pause`, `mint`, `upgradeTo` and `transferOwnership` do not exist.

`test/invariant/` drives random callers through the whole life of the drop with a clock that only moves
forward, predicts every outcome from a model, and checks that ETH is conserved, that nothing is swept
before expiry, that claims only exist inside the window and never change, that the bitmap holds exactly
one bit per claim, and that the root is never recorded as a claimed leaf. The handler offers genuine
leaves, corrupted leaves, the root with an empty proof, genuine leaves with an empty proof and inner
nodes with the shorter proof, and sweeps to three recipients and to the drop itself.

**How proofs are tested.** The production root's leaves belong to the requester and are not in this
repository, so no test can build a multi-leaf proof against it. `test/utils/DropFixture.sol` therefore
takes the contract's compiled creation code, replaces the 32 bytes of the production root with the root
of an 11-leaf test tree, and deploys that: the code under test is the shipped bytecode with only the
root changed, and a test checks that nothing else differs. The unmodified contract is tested next to it
for everything that does not need a proof. No claim can succeed on it in a test, so its time lock is
shown by which check answers: the clock outside the window, `InvalidProof()` inside it
(`test_production_timeLockBoundaries`).

### Tools run and not run

`forge build`, `forge test` (with the verifier's fuzz seed) and `forge fmt --check` were run and pass.
The reviewer's proof test for the root-as-leaf finding was run against this tree and passes. The
launch's protected deployment rehearsal (`Contracts.protected.t.sol`) was run locally against the first
accepted build; it was not run again for this revision, which adds two comparisons and one error and no
new opcode kinds (the runtime was checked to hold no `DELEGATECALL`, `CALLCODE` or `SELFDESTRUCT`).
Slither, Mythril and other analysers were not run.

`forge lint` prints warnings that were reviewed and left: `block-timestamp` (the time lock is the
purpose of the contract), `reentrancy-events` on `claim` (it makes no external call; the lint misreads
the internal library call) and `reentrancy-eth` on the sweep (it is `nonReentrant`, owner-only, and
sends the full balance as its last step).

## Status

Passing tests are not a security audit. This contract holds no participant funds, but it should still
get an independent review before the result of the drop is relied on, in particular of the off-chain
acceptance rules described above.

### Changes after the first independent review

- `claim` refuses an empty proof, so the public root can no longer be recorded as a leaf.
- `sweepAfterExpiry` refuses the contract itself as recipient (`SelfRecipient()`).
- The off-chain acceptance rule above now goes by leaf and claimant and no longer by index, and the
  disclosure of the neighbour's leaf by a proof is documented.
- The vendored OpenZeppelin version is stated correctly (v5.1.0).
- Not changed: `claim` still does not bind the leaf to the index or the caller. That needs the leaf
  encoding, which the brief does not give; see "Open question for the requester".
