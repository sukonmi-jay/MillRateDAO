# MillRateDAO

**Version:** 1.0.0
**Language:** Clarity (Stacks blockchain)

MillRateDAO is a decentralized autonomous organization that arbitrates property assessment disputes and surfaces community consensus on taxation fairness benchmarks via on-chain governance. Property owners who believe their assessments are unfair can file disputes, which are reviewed by community-elected arbiters and voted on by staked DAO members. The DAO also maintains a community benchmark mill rate that members can update through stake-weighted governance proposals.

---

## Table of Contents

- [Features](#features)
- [Architecture Overview](#architecture-overview)
- [Constants and Configuration](#constants-and-configuration)
- [Contract Functions](#contract-functions)
  - [Membership](#membership)
  - [Disputes](#disputes)
  - [Mill-Rate Benchmark Proposals](#mill-rate-benchmark-proposals)
  - [Admin](#admin)
  - [Read-Only](#read-only)
- [Error Codes](#error-codes)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)
- [License](#license)

---

## Features

- **Stake-based DAO membership** -- Members join by staking STX, aligning incentives with governance participation.
- **Property assessment dispute filing** -- Members submit disputes referencing a property ID, assessed value, proposed (lower) value, the applied mill rate, and an evidence hash.
- **Arbiter-managed dispute workflow** -- Admin-appointed arbiters claim open disputes for review and resolve them based on community vote outcomes.
- **Community dispute voting** -- Members vote to uphold, reduce, or reject disputed assessments.
- **Stake-weighted governance proposals** -- Members propose new community benchmark mill rates; votes are weighted by each member's staked STX.
- **Quorum and approval thresholds** -- Proposals require 25% member participation and 51% stake-weighted approval.
- **On-chain tax impact calculations** -- Read-only helper computes the annual tax difference for any filed dispute.
- **Emergency pause mechanism** -- The contract owner can pause all state-changing operations.

---

## Architecture Overview

The contract is organized around three core subsystems:

1. **Membership** -- Manages stake deposits, withdrawals, and arbiter role assignments.
2. **Disputes** -- Handles the full lifecycle of property assessment disputes: filing, claiming, voting, and resolution.
3. **Proposals** -- Governs the community benchmark mill rate through time-boxed, stake-weighted voting periods.

Data is stored across five maps (`members`, `disputes`, `dispute-votes`, `proposals`, `proposal-votes`) and six data variables that track global counters and configuration.

---

## Constants and Configuration

| Constant | Value | Description |
|---|---|---|
| `MIN_STAKE_AMOUNT` | `u1000000` (1 STX) | Minimum stake required to join the DAO |
| `PROPOSAL_DURATION` | `u144` (~1 day) | Voting window in Stacks blocks |
| `QUORUM_PERCENT` | `u25` | Percentage of members required to vote for a valid proposal |
| `APPROVAL_THRESHOLD` | `u51` | Percentage of stake-weighted votes needed to approve a proposal |
| Default benchmark mill rate | `u2500` | 25.00 mills, stored as basis points x100 |
| Max mill rate | `u10000` | 100.00 mills, the upper bound for proposals |

### Dispute Statuses

| Status | Code | Meaning |
|---|---|---|
| `STATUS_OPEN` | `u1` | Newly filed, awaiting arbiter claim |
| `STATUS_UNDER_REVIEW` | `u2` | Claimed by an arbiter, accepting votes |
| `STATUS_RESOLVED_UPHELD` | `u3` | Resolved -- original assessment upheld |
| `STATUS_RESOLVED_REDUCED` | `u4` | Resolved -- assessment reduced |
| `STATUS_REJECTED` | `u5` | Dispute rejected |

---

## Contract Functions

### Membership

#### `join-dao`

```
(define-public (join-dao (stake-amount uint)) -> (response bool uint))
```

Join the DAO by staking STX. The caller must not already be a member, the stake must meet the minimum (`1 STX`), and the DAO must not be paused. Transfers the stake from the caller to the contract and registers the caller as a member.

| Parameter | Type | Description |
|---|---|---|
| `stake-amount` | `uint` | Amount of micro-STX to stake (minimum `u1000000`) |

#### `leave-dao`

```
(define-public (leave-dao) -> (response uint uint))
```

Leave the DAO and reclaim your full staked amount. The caller must be a current member. Returns the stake amount on success.

#### `grant-arbiter`

```
(define-public (grant-arbiter (who principal)) -> (response bool uint))
```

**Admin only.** Grants the arbiter role to an existing DAO member, enabling them to claim and resolve disputes.

| Parameter | Type | Description |
|---|---|---|
| `who` | `principal` | Address of the member to promote |

#### `revoke-arbiter`

```
(define-public (revoke-arbiter (who principal)) -> (response bool uint))
```

**Admin only.** Revokes the arbiter role from a member.

| Parameter | Type | Description |
|---|---|---|
| `who` | `principal` | Address of the arbiter to demote |

---

### Disputes

#### `file-dispute`

```
(define-public (file-dispute
    (property-id (string-ascii 64))
    (assessed-value uint)
    (proposed-value uint)
    (mill-rate-applied uint)
    (evidence-hash (buff 32))
) -> (response uint uint))
```

File a new property assessment dispute. The proposed value must be greater than zero and strictly less than the assessed value. Returns the new dispute ID.

| Parameter | Type | Description |
|---|---|---|
| `property-id` | `string-ascii 64` | External identifier for the property |
| `assessed-value` | `uint` | Current assessed value (micro-STX representation) |
| `proposed-value` | `uint` | Value the owner believes is fair |
| `mill-rate-applied` | `uint` | Mill rate currently applied to the property |
| `evidence-hash` | `buff 32` | SHA-256 hash of off-chain supporting evidence |

#### `claim-dispute`

```
(define-public (claim-dispute (dispute-id uint)) -> (response bool uint))
```

**Arbiter only.** Claims an open dispute for review, transitioning it to `STATUS_UNDER_REVIEW` and assigning the caller as the arbiter.

| Parameter | Type | Description |
|---|---|---|
| `dispute-id` | `uint` | ID of the dispute to claim |

#### `vote-on-dispute`

```
(define-public (vote-on-dispute (dispute-id uint) (vote-type uint)) -> (response bool uint))
```

Cast a vote on a dispute that is under review. Each member may vote once per dispute.

| Parameter | Type | Description |
|---|---|---|
| `dispute-id` | `uint` | ID of the dispute |
| `vote-type` | `uint` | `u1` = uphold assessment, `u2` = reduce assessment, `u3` = reject dispute |

#### `resolve-dispute`

```
(define-public (resolve-dispute (dispute-id uint)) -> (response uint uint))
```

**Assigned arbiter only.** Resolves a dispute based on the accumulated votes. At least one vote must have been cast. The resolution status is determined by plurality: reduce wins ties over uphold; uphold wins ties over reject. Returns the resulting status code.

| Parameter | Type | Description |
|---|---|---|
| `dispute-id` | `uint` | ID of the dispute to resolve |

---

### Mill-Rate Benchmark Proposals

#### `create-proposal`

```
(define-public (create-proposal
    (title (string-ascii 128))
    (new-mill-rate uint)
    (rationale-hash (buff 32))
) -> (response uint uint))
```

Submit a proposal to update the community fairness benchmark mill rate. The proposed rate must be between `u1` and `u10000` (0.01 to 100.00 mills). The voting window is `PROPOSAL_DURATION` blocks from the current block. Returns the new proposal ID.

| Parameter | Type | Description |
|---|---|---|
| `title` | `string-ascii 128` | Short title for the proposal |
| `new-mill-rate` | `uint` | Proposed benchmark mill rate (basis points x100) |
| `rationale-hash` | `buff 32` | SHA-256 hash of off-chain rationale document |

#### `vote-on-proposal`

```
(define-public (vote-on-proposal (proposal-id uint) (in-favor bool)) -> (response bool uint))
```

Vote on an active mill-rate proposal. Votes are weighted by the caller's staked STX. Each member may vote once per proposal.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal |
| `in-favor` | `bool` | `true` to vote for, `false` to vote against |

#### `execute-proposal`

```
(define-public (execute-proposal (proposal-id uint)) -> (response bool uint))
```

Execute a proposal after its voting window has closed. Anyone may call this function. The proposal must meet quorum (25% of members voted) and approval (51% of stake-weighted votes in favor) to update the benchmark mill rate. Returns `true` if approved, `false` if rejected. Either way, the proposal is marked as executed and cannot be executed again.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to execute |

---

### Admin

#### `set-dao-paused`

```
(define-public (set-dao-paused (paused bool)) -> (response bool uint))
```

**Admin only.** Pause or unpause the DAO. When paused, `join-dao`, `file-dispute`, and `create-proposal` are blocked.

| Parameter | Type | Description |
|---|---|---|
| `paused` | `bool` | `true` to pause, `false` to unpause |

---

### Read-Only

| Function | Parameters | Returns | Description |
|---|---|---|---|
| `get-member` | `(who principal)` | `(optional {...})` | Returns membership details including stake, join date, dispute/vote counts, and arbiter status |
| `get-dispute` | `(dispute-id uint)` | `(optional {...})` | Returns full dispute record |
| `get-proposal` | `(proposal-id uint)` | `(optional {...})` | Returns full proposal record |
| `get-benchmark-mill-rate` | -- | `uint` | Returns the current community benchmark mill rate |
| `get-total-members` | -- | `uint` | Returns the total number of DAO members |
| `get-treasury-balance` | -- | `uint` | Returns the total staked STX held by the contract |
| `get-dispute-vote` | `(dispute-id uint, voter principal)` | `(optional {...})` | Returns a specific member's vote on a dispute |
| `get-proposal-vote` | `(proposal-id uint, voter principal)` | `(optional {...})` | Returns a specific member's vote on a proposal |
| `get-dispute-count` | -- | `uint` | Returns the total number of disputes filed |
| `get-proposal-count` | -- | `uint` | Returns the total number of proposals created |
| `is-dao-paused` | -- | `bool` | Returns whether the DAO is currently paused |
| `get-dispute-tax-impact` | `(dispute-id uint)` | `(response {...} uint)` | Calculates the annual tax under both the assessed and proposed values, plus the savings |
| `has-quorum` | `(proposal-id uint)` | `(response bool uint)` | Returns whether a proposal has reached the quorum threshold |

---

## Error Codes

| Code | Constant | Meaning |
|---|---|---|
| `u1000` | `ERR_UNAUTHORIZED` | Caller lacks permission for this action |
| `u1001` | `ERR_NOT_FOUND` | Requested resource does not exist |
| `u1002` | `ERR_ALREADY_EXISTS` | Resource already exists or action already taken |
| `u1003` | `ERR_INVALID_PARAMS` | One or more parameters are invalid |
| `u1004` | `ERR_DISPUTE_CLOSED` | Dispute is not in the required status for this action |
| `u1005` | `ERR_ALREADY_VOTED` | Caller has already voted on this item |
| `u1006` | `ERR_PROPOSAL_NOT_ACTIVE` | Proposal voting period has ended or proposal was executed |
| `u1007` | `ERR_PROPOSAL_STILL_ACTIVE` | Proposal voting period has not ended yet |
| `u1008` | `ERR_NOT_MEMBER` | Caller is not a DAO member |
| `u1009` | `ERR_INSUFFICIENT_STAKE` | Stake amount is below the minimum |
| `u1010` | `ERR_ALREADY_MEMBER` | Caller is already a DAO member |
| `u1011` | `ERR_COOLDOWN_ACTIVE` | A cooldown period is still in effect |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Stacks CLI](https://docs.stacks.co/references/stacks-cli) (for mainnet/testnet deployment)
- Node.js 18+ (optional, for integration testing)

### Setup

1. Install Clarinet:

```bash
brew install hirosystems/tap/clarinet
```

Or via cargo:

```bash
cargo install clarinet-cli
```

2. Create a new Clarinet project and add the contract:

```bash
clarinet new mill-rate-dao
cd mill-rate-dao
```

3. Place the contract source in `contracts/mill-rate-dao.clar`.

4. Register the contract in `Clarinet.toml`:

```toml
[contracts.mill-rate-dao]
path = "contracts/mill-rate-dao.clar"
clarity_version = 2
epoch = 2.5
```

5. Validate the contract syntax:

```bash
clarinet check
```

---

## Testing

### Console Testing

Launch the Clarinet console to interact with the contract in a local simulated environment:

```bash
clarinet console
```

Example session:

```clarity
;; Join the DAO with 5 STX
(contract-call? .mill-rate-dao join-dao u5000000)

;; File a dispute
(contract-call? .mill-rate-dao file-dispute
  "PARCEL-2024-00142"
  u500000000000
  u420000000000
  u2500
  0x0000000000000000000000000000000000000000000000000000000000000001)

;; Check dispute details
(contract-call? .mill-rate-dao get-dispute u1)

;; Calculate tax impact
(contract-call? .mill-rate-dao get-dispute-tax-impact u1)
```

### Unit Tests

Write unit tests in `tests/mill-rate-dao.test.ts` using the Clarinet SDK:

```bash
clarinet test
```

---

## Deployment

### Testnet

1. Configure your testnet deployment plan:

```bash
clarinet deployments generate --testnet
```

2. Review and edit the generated plan at `deployments/default.testnet-plan.yaml`.

3. Apply the deployment:

```bash
clarinet deployments apply --testnet
```

4. Verify the deployment on the [Stacks Explorer (testnet)](https://explorer.stacks.co/?chain=testnet).

### Mainnet

1. Generate a mainnet deployment plan:

```bash
clarinet deployments generate --mainnet
```

2. Review the plan at `deployments/default.mainnet-plan.yaml`. Confirm the deployer address and fee estimates.

3. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

4. After deployment, the `CONTRACT_OWNER` is permanently set to the deploying address. This address controls arbiter assignments and the emergency pause mechanism.

---

## Usage Examples

### Joining and Staking

A property owner stakes 10 STX to join the DAO:

```clarity
(contract-call? 'SP_CONTRACT_ADDRESS.mill-rate-dao join-dao u10000000)
```

### Filing a Dispute

A member disputes an assessment of 500,000 (micro-STX units) down to 420,000:

```clarity
(contract-call? 'SP_CONTRACT_ADDRESS.mill-rate-dao file-dispute
  "LOT-4521-B"
  u500000
  u420000
  u2500
  0xabcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890)
```

### Proposing a New Benchmark Mill Rate

A member proposes lowering the community benchmark from 25.00 mills to 22.50 mills:

```clarity
(contract-call? 'SP_CONTRACT_ADDRESS.mill-rate-dao create-proposal
  "Lower benchmark to 22.50 mills based on Q4 data"
  u2250
  0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef)
```

### Full Dispute Lifecycle

1. Member files dispute via `file-dispute`.
2. Admin grants arbiter role to a qualified member via `grant-arbiter`.
3. Arbiter claims the dispute via `claim-dispute`.
4. DAO members vote via `vote-on-dispute` (uphold, reduce, or reject).
5. Arbiter resolves the dispute via `resolve-dispute`.
6. Anyone queries the outcome via `get-dispute`.

### Full Proposal Lifecycle

1. Member creates a proposal via `create-proposal`.
2. Members vote during the 144-block window via `vote-on-proposal`.
3. After the window closes, anyone calls `execute-proposal`.
4. If quorum and approval thresholds are met, the benchmark mill rate updates.

---

## License

This project is provided as-is for educational and governance experimentation purposes. Specify your license terms before production deployment.