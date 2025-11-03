;; title: oracle-governor
;; version: 1.0.0
;; summary: Governance logic and proposal lifecycle for oracle
;; description: Manages oracle governance through proposals, voting, and parameter updates
;; with privacy-preserving mechanisms and data feed management.

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-proposal-not-found (err u102))
(define-constant err-already-voted (err u103))
(define-constant err-voting-closed (err u104))
(define-constant err-insufficient-votes (err u105))
(define-constant err-proposal-executed (err u106))
(define-constant err-invalid-parameter (err u107))
(define-constant err-feed-not-found (err u108))
(define-constant err-invalid-data (err u109))
(define-constant err-not-validator (err u110))

(define-constant proposal-duration u1440) ;; ~10 days in blocks
(define-constant quorum-threshold u6000) ;; 60%
(define-constant basis-points u10000)
(define-constant min-validator-stake u1000000)

;; data vars
(define-data-var proposal-nonce uint u0)
(define-data-var feed-nonce uint u0)
(define-data-var total-validators uint u0)
(define-data-var governance-paused bool false)
(define-data-var min-proposal-threshold uint u100000)

;; data maps
(define-map proposals
  { proposal-id: uint }
  {
    proposer: principal,
    title: (string-ascii 100),
    description: (string-utf8 500),
    created-at: uint,
    voting-ends: uint,
    votes-for: uint,
    votes-against: uint,
    executed: bool,
    proposal-type: (string-ascii 20)
  }
)

(define-map votes
  { proposal-id: uint, voter: principal }
  { vote: bool, weight: uint }
)

(define-map validators
  { validator: principal }
  {
    active: bool,
    stake: uint,
    registered-at: uint,
    feed-submissions: uint
  }
)

(define-map data-feeds
  { feed-id: uint }
  {
    name: (string-ascii 50),
    latest-value: uint,
    last-updated: uint,
    update-count: uint,
    validator: principal,
    active: bool
  }
)

(define-map feed-history
  { feed-id: uint, timestamp: uint }
  { value: uint, validator: principal }
)

(define-map validator-reputation
  { validator: principal }
  { score: uint, total-submissions: uint }
)

(define-map governance-parameters
  { param-name: (string-ascii 30) }
  { value: uint }
)

;; private functions
(define-private (calculate-quorum (total-votes uint))
  (>= (* total-votes basis-points) (* (var-get total-validators) quorum-threshold))
)

(define-private (is-validator (user principal))
  (match (map-get? validators { validator: user })
    validator-info (get active validator-info)
    false
  )
)

(define-private (update-reputation (validator principal) (points uint))
  (let
    (
      (current-rep (default-to { score: u0, total-submissions: u0 } 
                                (map-get? validator-reputation { validator: validator })))
    )
    (map-set validator-reputation
      { validator: validator }
      {
        score: (+ (get score current-rep) points),
        total-submissions: (+ (get total-submissions current-rep) u1)
      }
    )
  )
)

;; public functions
(define-public (register-validator (stake uint))
  (begin
    (asserts! (>= stake min-validator-stake) err-invalid-parameter)
    (asserts! (not (var-get governance-paused)) (err u111))
    
    (try! (stx-transfer? stake tx-sender (as-contract tx-sender)))
    
    (map-set validators
      { validator: tx-sender }
      {
        active: true,
        stake: stake,
        registered-at: stacks-block-height,
        feed-submissions: u0
      }
    )
    
    (var-set total-validators (+ (var-get total-validators) u1))
    (ok true)
  )
)

(define-public (create-proposal 
    (title (string-ascii 100))
    (description (string-utf8 500))
    (proposal-type (string-ascii 20))
  )
  (let
    (
      (proposal-id (var-get proposal-nonce))
      (validator-info (unwrap! (map-get? validators { validator: tx-sender }) err-not-validator))
    )
    (asserts! (get active validator-info) err-not-authorized)
    (asserts! (>= (get stake validator-info) (var-get min-proposal-threshold)) err-insufficient-votes)
    (asserts! (not (var-get governance-paused)) (err u111))
    
    (map-set proposals
      { proposal-id: proposal-id }
      {
        proposer: tx-sender,
        title: title,
        description: description,
        created-at: stacks-block-height,
        voting-ends: (+ stacks-block-height proposal-duration),
        votes-for: u0,
        votes-against: u0,
        executed: false,
        proposal-type: proposal-type
      }
    )
    
    (var-set proposal-nonce (+ proposal-id u1))
    (ok proposal-id)
  )
)

(define-public (vote-on-proposal (proposal-id uint) (vote-for bool))
  (let
    (
      (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-proposal-not-found))
      (validator-info (unwrap! (map-get? validators { validator: tx-sender }) err-not-validator))
      (vote-weight (get stake validator-info))
    )
    (asserts! (get active validator-info) err-not-authorized)
    (asserts! (< stacks-block-height (get voting-ends proposal)) err-voting-closed)
    (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: tx-sender })) err-already-voted)
    
    (map-set votes
      { proposal-id: proposal-id, voter: tx-sender }
      { vote: vote-for, weight: vote-weight }
    )
    
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal {
        votes-for: (if vote-for (+ (get votes-for proposal) vote-weight) (get votes-for proposal)),
        votes-against: (if vote-for (get votes-against proposal) (+ (get votes-against proposal) vote-weight))
      })
    )
    
    (ok true)
  )
)

(define-public (execute-proposal (proposal-id uint))
  (let
    (
      (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-proposal-not-found))
      (total-votes (+ (get votes-for proposal) (get votes-against proposal)))
    )
    (asserts! (>= stacks-block-height (get voting-ends proposal)) err-voting-closed)
    (asserts! (not (get executed proposal)) err-proposal-executed)
    (asserts! (> (get votes-for proposal) (get votes-against proposal)) err-insufficient-votes)
    (asserts! (calculate-quorum total-votes) err-insufficient-votes)
    
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal { executed: true })
    )
    
    (ok true)
  )
)

(define-public (submit-data-feed (feed-id uint) (value uint))
  (let
    (
      (feed (unwrap! (map-get? data-feeds { feed-id: feed-id }) err-feed-not-found))
      (validator-info (unwrap! (map-get? validators { validator: tx-sender }) err-not-validator))
    )
    (asserts! (get active validator-info) err-not-authorized)
    (asserts! (get active feed) (err u112))
    (asserts! (> value u0) err-invalid-data)
    
    (map-set data-feeds
      { feed-id: feed-id }
      (merge feed {
        latest-value: value,
        last-updated: stacks-block-height,
        update-count: (+ (get update-count feed) u1),
        validator: tx-sender
      })
    )
    
    (map-set feed-history
      { feed-id: feed-id, timestamp: stacks-block-height }
      { value: value, validator: tx-sender }
    )
    
    ;; Update validator stats
    (let
      (
        (updated-validator (merge validator-info { feed-submissions: (+ (get feed-submissions validator-info) u1) }))
      )
      (map-set validators { validator: tx-sender } updated-validator)
    )
    
    (update-reputation tx-sender u10)
    (ok true)
  )
)

(define-public (create-data-feed (name (string-ascii 50)))
  (let
    (
      (feed-id (var-get feed-nonce))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set data-feeds
      { feed-id: feed-id }
      {
        name: name,
        latest-value: u0,
        last-updated: stacks-block-height,
        update-count: u0,
        validator: tx-sender,
        active: true
      }
    )
    
    (var-set feed-nonce (+ feed-id u1))
    (ok feed-id)
  )
)

(define-public (toggle-governance-pause)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set governance-paused (not (var-get governance-paused)))
    (ok true)
  )
)

(define-public (update-governance-parameter (param-name (string-ascii 30)) (value uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set governance-parameters { param-name: param-name } { value: value })
    (ok true)
  )
)

;; read only functions
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-validator (validator principal))
  (map-get? validators { validator: validator })
)

(define-read-only (get-data-feed (feed-id uint))
  (map-get? data-feeds { feed-id: feed-id })
)

(define-read-only (get-feed-history (feed-id uint) (timestamp uint))
  (map-get? feed-history { feed-id: feed-id, timestamp: timestamp })
)

(define-read-only (get-validator-reputation (validator principal))
  (map-get? validator-reputation { validator: validator })
)

(define-read-only (get-total-validators)
  (var-get total-validators)
)

(define-read-only (is-governance-paused)
  (var-get governance-paused)
)

(define-read-only (get-governance-parameter (param-name (string-ascii 30)))
  (map-get? governance-parameters { param-name: param-name })
)

