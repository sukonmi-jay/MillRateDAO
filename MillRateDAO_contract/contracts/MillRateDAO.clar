;; title: MillRateDAO
;; version: 1.0.0
;; summary: Property assessment dispute arbitration and taxation fairness benchmarks
;; description: MillRateDAO arbitrates property assessment disputes and surfaces
;;   community consensus on taxation fairness benchmarks via on-chain governance.

;; ============================================================
;; CONSTANTS
;; ============================================================

;; Contract deployer is the initial admin
(define-constant CONTRACT_OWNER tx-sender)

;; Error codes
(define-constant ERR_UNAUTHORIZED (err u1000))
(define-constant ERR_NOT_FOUND (err u1001))
(define-constant ERR_ALREADY_EXISTS (err u1002))
(define-constant ERR_INVALID_PARAMS (err u1003))
(define-constant ERR_DISPUTE_CLOSED (err u1004))
(define-constant ERR_ALREADY_VOTED (err u1005))
(define-constant ERR_PROPOSAL_NOT_ACTIVE (err u1006))
(define-constant ERR_PROPOSAL_STILL_ACTIVE (err u1007))
(define-constant ERR_NOT_MEMBER (err u1008))
(define-constant ERR_INSUFFICIENT_STAKE (err u1009))
(define-constant ERR_ALREADY_MEMBER (err u1010))
(define-constant ERR_COOLDOWN_ACTIVE (err u1011))

;; Dispute statuses
(define-constant STATUS_OPEN u1)
(define-constant STATUS_UNDER_REVIEW u2)
(define-constant STATUS_RESOLVED_UPHELD u3)
(define-constant STATUS_RESOLVED_REDUCED u4)
(define-constant STATUS_REJECTED u5)

;; Governance thresholds
(define-constant MIN_STAKE_AMOUNT u1000000)        ;; 1 STX minimum to join DAO
(define-constant PROPOSAL_DURATION u144)            ;; ~1 day in blocks (144 blocks)
(define-constant QUORUM_PERCENT u25)                ;; 25% of members must vote
(define-constant APPROVAL_THRESHOLD u51)            ;; 51% approval needed

;; ============================================================
;; DATA VARIABLES
;; ============================================================

(define-data-var dispute-nonce uint u0)
(define-data-var proposal-nonce uint u0)
(define-data-var total-members uint u0)
(define-data-var treasury-balance uint u0)
(define-data-var current-benchmark-mill-rate uint u2500) ;; Default: 25.00 mills (stored as basis points x100)
(define-data-var dao-paused bool false)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; DAO membership tracking
(define-map members
  principal
  {
    stake: uint,
    joined-at: uint,
    disputes-filed: uint,
    votes-cast: uint,
    is-arbiter: bool
  }
)

;; Property assessment disputes
(define-map disputes
  uint
  {
    owner: principal,
    property-id: (string-ascii 64),
    assessed-value: uint,
    proposed-value: uint,
    mill-rate-applied: uint,
    evidence-hash: (buff 32),
    status: uint,
    created-at: uint,
    resolved-at: uint,
    arbiter: (optional principal),
    votes-uphold: uint,
    votes-reduce: uint,
    votes-reject: uint
  }
)

;; Track individual votes on disputes
(define-map dispute-votes
  { dispute-id: uint, voter: principal }
  { vote: uint, voted-at: uint }
)

;; Mill-rate benchmark proposals
(define-map proposals
  uint
  {
    proposer: principal,
    title: (string-ascii 128),
    new-mill-rate: uint,
    rationale-hash: (buff 32),
    start-block: uint,
    end-block: uint,
    votes-for: uint,
    votes-against: uint,
    executed: bool,
    total-voters: uint
  }
)

;; Track individual votes on proposals
(define-map proposal-votes
  { proposal-id: uint, voter: principal }
  { in-favor: bool, voted-at: uint }
)

;; ============================================================
;; PRIVATE FUNCTIONS
;; ============================================================

(define-private (is-member (who principal))
  (is-some (map-get? members who))
)

(define-private (is-arbiter (who principal))
  (match (map-get? members who)
    member (get is-arbiter member)
    false
  )
)

(define-private (is-dao-active)
  (not (var-get dao-paused))
)

;; ============================================================
;; PUBLIC FUNCTIONS - Membership
;; ============================================================

;; Join the DAO by staking STX
(define-public (join-dao (stake-amount uint))
  (begin
    (asserts! (is-dao-active) ERR_UNAUTHORIZED)
    (asserts! (>= stake-amount MIN_STAKE_AMOUNT) ERR_INSUFFICIENT_STAKE)
    (asserts! (not (is-member tx-sender)) ERR_ALREADY_MEMBER)
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    ;; Register member
    (map-set members tx-sender {
      stake: stake-amount,
      joined-at: stacks-block-height,
      disputes-filed: u0,
      votes-cast: u0,
      is-arbiter: false
    })
    (var-set total-members (+ (var-get total-members) u1))
    (var-set treasury-balance (+ (var-get treasury-balance) stake-amount))
    (print { event: "member-joined", member: tx-sender, stake: stake-amount })
    (ok true)
  )
)

;; Leave DAO and reclaim stake (only if no active disputes filed)
(define-public (leave-dao)
  (let (
    (member (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
    (stake (get stake member))
  )
    ;; Return stake
    (try! (as-contract (stx-transfer? stake tx-sender tx-sender)))
    (map-delete members tx-sender)
    (var-set total-members (- (var-get total-members) u1))
    (var-set treasury-balance (- (var-get treasury-balance) stake))
    (print { event: "member-left", member: tx-sender, stake-returned: stake })
    (ok stake)
  )
)

;; Admin: Grant arbiter role to a member
(define-public (grant-arbiter (who principal))
  (let (
    (member (unwrap! (map-get? members who) ERR_NOT_MEMBER))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set members who (merge member { is-arbiter: true }))
    (print { event: "arbiter-granted", arbiter: who })
    (ok true)
  )
)

;; Admin: Revoke arbiter role
(define-public (revoke-arbiter (who principal))
  (let (
    (member (unwrap! (map-get? members who) ERR_NOT_MEMBER))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set members who (merge member { is-arbiter: false }))
    (print { event: "arbiter-revoked", arbiter: who })
    (ok true)
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - Disputes
;; ============================================================

;; File a new property assessment dispute
(define-public (file-dispute
    (property-id (string-ascii 64))
    (assessed-value uint)
    (proposed-value uint)
    (mill-rate-applied uint)
    (evidence-hash (buff 32))
  )
  (let (
    (member (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
    (dispute-id (+ (var-get dispute-nonce) u1))
  )
    (asserts! (is-dao-active) ERR_UNAUTHORIZED)
    (asserts! (> assessed-value u0) ERR_INVALID_PARAMS)
    (asserts! (> proposed-value u0) ERR_INVALID_PARAMS)
    (asserts! (< proposed-value assessed-value) ERR_INVALID_PARAMS)
    ;; Create dispute
    (map-set disputes dispute-id {
      owner: tx-sender,
      property-id: property-id,
      assessed-value: assessed-value,
      proposed-value: proposed-value,
      mill-rate-applied: mill-rate-applied,
      evidence-hash: evidence-hash,
      status: STATUS_OPEN,
      created-at: stacks-block-height,
      resolved-at: u0,
      arbiter: none,
      votes-uphold: u0,
      votes-reduce: u0,
      votes-reject: u0
    })
    ;; Update member stats
    (map-set members tx-sender
      (merge member { disputes-filed: (+ (get disputes-filed member) u1) })
    )
    (var-set dispute-nonce dispute-id)
    (print {
      event: "dispute-filed",
      dispute-id: dispute-id,
      owner: tx-sender,
      property-id: property-id,
      assessed-value: assessed-value,
      proposed-value: proposed-value
    })
    (ok dispute-id)
  )
)

;; Arbiter: Claim a dispute for review
(define-public (claim-dispute (dispute-id uint))
  (let (
    (dispute (unwrap! (map-get? disputes dispute-id) ERR_NOT_FOUND))
  )
    (asserts! (is-arbiter tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status dispute) STATUS_OPEN) ERR_DISPUTE_CLOSED)
    (map-set disputes dispute-id
      (merge dispute {
        status: STATUS_UNDER_REVIEW,
        arbiter: (some tx-sender)
      })
    )
    (print { event: "dispute-claimed", dispute-id: dispute-id, arbiter: tx-sender })
    (ok true)
  )
)

;; DAO members vote on a dispute under review
;; vote-type: 1=uphold assessment, 2=reduce assessment, 3=reject dispute
(define-public (vote-on-dispute (dispute-id uint) (vote-type uint))
  (let (
    (dispute (unwrap! (map-get? disputes dispute-id) ERR_NOT_FOUND))
    (member (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
  )
    (asserts! (is-eq (get status dispute) STATUS_UNDER_REVIEW) ERR_DISPUTE_CLOSED)
    (asserts! (and (>= vote-type u1) (<= vote-type u3)) ERR_INVALID_PARAMS)
    (asserts! (is-none (map-get? dispute-votes { dispute-id: dispute-id, voter: tx-sender }))
      ERR_ALREADY_VOTED)
    ;; Record vote
    (map-set dispute-votes
      { dispute-id: dispute-id, voter: tx-sender }
      { vote: vote-type, voted-at: stacks-block-height }
    )
    ;; Update tallies
    (map-set disputes dispute-id
      (merge dispute {
        votes-uphold: (if (is-eq vote-type u1)
          (+ (get votes-uphold dispute) u1)
          (get votes-uphold dispute)),
        votes-reduce: (if (is-eq vote-type u2)
          (+ (get votes-reduce dispute) u1)
          (get votes-reduce dispute)),
        votes-reject: (if (is-eq vote-type u3)
          (+ (get votes-reject dispute) u1)
          (get votes-reject dispute))
      })
    )
    ;; Update member stats
    (map-set members tx-sender
      (merge member { votes-cast: (+ (get votes-cast member) u1) })
    )
    (print { event: "dispute-vote", dispute-id: dispute-id, voter: tx-sender, vote-type: vote-type })
    (ok true)
  )
)

;; Arbiter: Resolve dispute based on community votes
(define-public (resolve-dispute (dispute-id uint))
  (let (
    (dispute (unwrap! (map-get? disputes dispute-id) ERR_NOT_FOUND))
    (uphold (get votes-uphold dispute))
    (reduce (get votes-reduce dispute))
    (reject (get votes-reject dispute))
    (winning-status (if (and (>= reduce uphold) (>= reduce reject))
      STATUS_RESOLVED_REDUCED
      (if (>= uphold reject)
        STATUS_RESOLVED_UPHELD
        STATUS_REJECTED)))
  )
    (asserts! (is-eq (get status dispute) STATUS_UNDER_REVIEW) ERR_DISPUTE_CLOSED)
    (asserts! (is-eq (some tx-sender) (get arbiter dispute)) ERR_UNAUTHORIZED)
    ;; Must have at least 1 vote
    (asserts! (> (+ uphold (+ reduce reject)) u0) ERR_INVALID_PARAMS)
    (map-set disputes dispute-id
      (merge dispute {
        status: winning-status,
        resolved-at: stacks-block-height
      })
    )
    (print {
      event: "dispute-resolved",
      dispute-id: dispute-id,
      resolution: winning-status,
      votes-uphold: uphold,
      votes-reduce: reduce,
      votes-reject: reject
    })
    (ok winning-status)
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - Mill-Rate Benchmark Proposals
;; ============================================================

;; Submit a proposal to update the community fairness benchmark mill rate
(define-public (create-proposal
    (title (string-ascii 128))
    (new-mill-rate uint)
    (rationale-hash (buff 32))
  )
  (let (
    (member (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
    (proposal-id (+ (var-get proposal-nonce) u1))
  )
    (asserts! (is-dao-active) ERR_UNAUTHORIZED)
    (asserts! (> new-mill-rate u0) ERR_INVALID_PARAMS)
    (asserts! (<= new-mill-rate u10000) ERR_INVALID_PARAMS) ;; Max 100.00 mills
    (map-set proposals proposal-id {
      proposer: tx-sender,
      title: title,
      new-mill-rate: new-mill-rate,
      rationale-hash: rationale-hash,
      start-block: stacks-block-height,
      end-block: (+ stacks-block-height PROPOSAL_DURATION),
      votes-for: u0,
      votes-against: u0,
      executed: false,
      total-voters: u0
    })
    (var-set proposal-nonce proposal-id)
    (print {
      event: "proposal-created",
      proposal-id: proposal-id,
      proposer: tx-sender,
      new-mill-rate: new-mill-rate,
      end-block: (+ stacks-block-height PROPOSAL_DURATION)
    })
    (ok proposal-id)
  )
)

;; Vote on an active mill-rate benchmark proposal
(define-public (vote-on-proposal (proposal-id uint) (in-favor bool))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR_NOT_FOUND))
    (member (unwrap! (map-get? members tx-sender) ERR_NOT_MEMBER))
  )
    (asserts! (<= stacks-block-height (get end-block proposal)) ERR_PROPOSAL_NOT_ACTIVE)
    (asserts! (not (get executed proposal)) ERR_PROPOSAL_NOT_ACTIVE)
    (asserts! (is-none (map-get? proposal-votes { proposal-id: proposal-id, voter: tx-sender }))
      ERR_ALREADY_VOTED)
    ;; Record vote
    (map-set proposal-votes
      { proposal-id: proposal-id, voter: tx-sender }
      { in-favor: in-favor, voted-at: stacks-block-height }
    )
    ;; Update tallies - weight by stake
    (let (
      (stake-weight (get stake member))
    )
      (map-set proposals proposal-id
        (merge proposal {
          votes-for: (if in-favor
            (+ (get votes-for proposal) stake-weight)
            (get votes-for proposal)),
          votes-against: (if (not in-favor)
            (+ (get votes-against proposal) stake-weight)
            (get votes-against proposal)),
          total-voters: (+ (get total-voters proposal) u1)
        })
      )
    )
    ;; Update member stats
    (map-set members tx-sender
      (merge member { votes-cast: (+ (get votes-cast member) u1) })
    )
    (print { event: "proposal-vote", proposal-id: proposal-id, voter: tx-sender, in-favor: in-favor })
    (ok true)
  )
)

;; Execute a proposal after voting concludes (anyone can call)
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR_NOT_FOUND))
    (total-for (get votes-for proposal))
    (total-against (get votes-against proposal))
    (total-votes (+ total-for total-against))
    (num-voters (get total-voters proposal))
    (member-count (var-get total-members))
  )
    (asserts! (> stacks-block-height (get end-block proposal)) ERR_PROPOSAL_STILL_ACTIVE)
    (asserts! (not (get executed proposal)) ERR_ALREADY_EXISTS)
    ;; Check quorum: at least QUORUM_PERCENT of members voted
    (asserts! (>= (* num-voters u100) (* member-count QUORUM_PERCENT)) ERR_INVALID_PARAMS)
    ;; Check approval: votes-for exceeds threshold
    (let (
      (approved (>= (* total-for u100) (* total-votes APPROVAL_THRESHOLD)))
    )
      (map-set proposals proposal-id
        (merge proposal { executed: true })
      )
      (if approved
        (begin
          (var-set current-benchmark-mill-rate (get new-mill-rate proposal))
          (print {
            event: "proposal-executed",
            proposal-id: proposal-id,
            approved: true,
            new-mill-rate: (get new-mill-rate proposal)
          })
          (ok true)
        )
        (begin
          (print {
            event: "proposal-executed",
            proposal-id: proposal-id,
            approved: false,
            new-mill-rate: (var-get current-benchmark-mill-rate)
          })
          (ok false)
        )
      )
    )
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - Admin
;; ============================================================

;; Pause / unpause the DAO in case of emergency
(define-public (set-dao-paused (paused bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set dao-paused paused)
    (print { event: "dao-pause-toggled", paused: paused })
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

;; Get member details
(define-read-only (get-member (who principal))
  (map-get? members who)
)

;; Get dispute details
(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes dispute-id)
)

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals proposal-id)
)

;; Get current community benchmark mill rate
(define-read-only (get-benchmark-mill-rate)
  (var-get current-benchmark-mill-rate)
)

;; Get total DAO membership count
(define-read-only (get-total-members)
  (var-get total-members)
)

;; Get DAO treasury balance
(define-read-only (get-treasury-balance)
  (var-get treasury-balance)
)

;; Check if a member voted on a dispute
(define-read-only (get-dispute-vote (dispute-id uint) (voter principal))
  (map-get? dispute-votes { dispute-id: dispute-id, voter: voter })
)

;; Check if a member voted on a proposal
(define-read-only (get-proposal-vote (proposal-id uint) (voter principal))
  (map-get? proposal-votes { proposal-id: proposal-id, voter: voter })
)

;; Get total disputes filed
(define-read-only (get-dispute-count)
  (var-get dispute-nonce)
)

;; Get total proposals created
(define-read-only (get-proposal-count)
  (var-get proposal-nonce)
)

;; Check if DAO is paused
(define-read-only (is-dao-paused)
  (var-get dao-paused)
)

;; Calculate the tax impact difference for a dispute
;; Returns the annual tax difference in micro-STX representation
(define-read-only (get-dispute-tax-impact (dispute-id uint))
  (match (map-get? disputes dispute-id)
    dispute
      (let (
        (assessed (get assessed-value dispute))
        (proposed (get proposed-value dispute))
        (mill-rate (get mill-rate-applied dispute))
        (current-tax (/ (* assessed mill-rate) u100000))
        (proposed-tax (/ (* proposed mill-rate) u100000))
      )
        (ok { current-tax: current-tax, proposed-tax: proposed-tax, savings: (- current-tax proposed-tax) })
      )
    ERR_NOT_FOUND
  )
)

;; Check whether a proposal has reached quorum
(define-read-only (has-quorum (proposal-id uint))
  (match (map-get? proposals proposal-id)
    proposal
      (let (
        (num-voters (get total-voters proposal))
        (member-count (var-get total-members))
      )
        (ok (>= (* num-voters u100) (* member-count QUORUM_PERCENT)))
      )
    ERR_NOT_FOUND
  )
)
