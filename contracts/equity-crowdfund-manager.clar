;; title: equity-crowdfund-manager
;; version: 1.0.0
;; summary: Manages tokenized equity shares with vesting, voting, dividends, and secondary trading
;; description: Core contract for equity crowdfunding platform handling share issuance,
;;              vesting schedules, shareholder voting, dividend distributions, and compliant trading

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-insufficient-shares (err u103))
(define-constant err-vesting-locked (err u104))
(define-constant err-already-voted (err u105))
(define-constant err-proposal-closed (err u106))
(define-constant err-invalid-params (err u107))
(define-constant err-transfer-restricted (err u108))

;; data vars
(define-data-var company-nonce uint u0)
(define-data-var proposal-nonce uint u0)

;; data maps

;; Company registration
(define-map companies
  { company-id: uint }
  {
    admin: principal,
    total-shares: uint,
    issued-shares: uint,
    dividend-pool: uint,
    active: bool
  }
)

;; Shareholder equity positions
(define-map equity-positions
  { company-id: uint, holder: principal }
  {
    total-shares: uint,
    vested-shares: uint,
    vesting-start: uint,
    vesting-duration: uint,
    cliff-period: uint
  }
)

;; Voting proposals
(define-map proposals
  { proposal-id: uint }
  {
    company-id: uint,
    proposer: principal,
    description: (string-ascii 256),
    yes-votes: uint,
    no-votes: uint,
    end-block: uint,
    executed: bool
  }
)

;; Voting records
(define-map votes
  { proposal-id: uint, voter: principal }
  { vote: bool, weight: uint }
)

;; Dividend claim tracking
(define-map dividend-claims
  { company-id: uint, holder: principal, round: uint }
  { claimed: bool, amount: uint }
)

;; Transfer restrictions
(define-map transfer-restrictions
  { company-id: uint }
  { lockup-end: uint, approval-required: bool }
)

;; public functions

;; Register a new company for equity crowdfunding
(define-public (register-company (total-shares uint))
  (let
    (
      (company-id (var-get company-nonce))
    )
    (asserts! (> total-shares u0) err-invalid-params)
    (map-set companies
      { company-id: company-id }
      {
        admin: tx-sender,
        total-shares: total-shares,
        issued-shares: u0,
        dividend-pool: u0,
        active: true
      }
    )
    (var-set company-nonce (+ company-id u1))
    (ok company-id)
  )
)

;; Issue equity shares to an investor with vesting schedule
(define-public (issue-shares 
    (company-id uint) 
    (investor principal) 
    (share-amount uint)
    (vesting-duration uint)
    (cliff-period uint))
  (let
    (
      (company (unwrap! (map-get? companies { company-id: company-id }) err-not-found))
      (current-position (default-to 
        { total-shares: u0, vested-shares: u0, vesting-start: u0, vesting-duration: u0, cliff-period: u0 }
        (map-get? equity-positions { company-id: company-id, holder: investor })
      ))
    )
    (asserts! (is-eq tx-sender (get admin company)) err-unauthorized)
    (asserts! (get active company) err-invalid-params)
    (asserts! (<= (+ (get issued-shares company) share-amount) (get total-shares company)) err-invalid-params)
    
    (map-set equity-positions
      { company-id: company-id, holder: investor }
      {
        total-shares: (+ (get total-shares current-position) share-amount),
        vested-shares: (get vested-shares current-position),
        vesting-start: stacks-block-height,
        vesting-duration: vesting-duration,
        cliff-period: cliff-period
      }
    )
    
    (map-set companies
      { company-id: company-id }
      (merge company { issued-shares: (+ (get issued-shares company) share-amount) })
    )
    (ok true)
  )
)

;; Create a governance proposal
(define-public (create-proposal (company-id uint) (description (string-ascii 256)) (voting-blocks uint))
  (let
    (
      (proposal-id (var-get proposal-nonce))
      (company (unwrap! (map-get? companies { company-id: company-id }) err-not-found))
      (position (unwrap! (map-get? equity-positions { company-id: company-id, holder: tx-sender }) err-unauthorized))
    )
    (asserts! (> (get vested-shares position) u0) err-unauthorized)
    (map-set proposals
      { proposal-id: proposal-id }
      {
        company-id: company-id,
        proposer: tx-sender,
        description: description,
        yes-votes: u0,
        no-votes: u0,
        end-block: (+ stacks-block-height voting-blocks),
        executed: false
      }
    )
    (var-set proposal-nonce (+ proposal-id u1))
    (ok proposal-id)
  )
)

;; Vote on a proposal
(define-public (vote-on-proposal (proposal-id uint) (vote-yes bool))
  (let
    (
      (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) err-not-found))
      (company-id (get company-id proposal))
      (position (unwrap! (map-get? equity-positions { company-id: company-id, holder: tx-sender }) err-unauthorized))
      (voting-power (get vested-shares position))
    )
    (asserts! (< stacks-block-height (get end-block proposal)) err-proposal-closed)
    (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: tx-sender })) err-already-voted)
    (asserts! (> voting-power u0) err-unauthorized)
    
    (map-set votes
      { proposal-id: proposal-id, voter: tx-sender }
      { vote: vote-yes, weight: voting-power }
    )
    
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal {
        yes-votes: (if vote-yes (+ (get yes-votes proposal) voting-power) (get yes-votes proposal)),
        no-votes: (if vote-yes (get no-votes proposal) (+ (get no-votes proposal) voting-power))
      })
    )
    (ok true)
  )
)

;; Distribute dividends to shareholders
(define-public (distribute-dividends (company-id uint) (round uint))
  (let
    (
      (company (unwrap! (map-get? companies { company-id: company-id }) err-not-found))
      (position (unwrap! (map-get? equity-positions { company-id: company-id, holder: tx-sender }) err-not-found))
      (vested-shares (get vested-shares position))
      (total-issued (get issued-shares company))
      (dividend-amount (/ (* (get dividend-pool company) vested-shares) total-issued))
      (existing-claim (map-get? dividend-claims { company-id: company-id, holder: tx-sender, round: round }))
    )
    (asserts! (> vested-shares u0) err-insufficient-shares)
    (asserts! (is-none existing-claim) err-invalid-params)
    
    (map-set dividend-claims
      { company-id: company-id, holder: tx-sender, round: round }
      { claimed: true, amount: dividend-amount }
    )
    (ok dividend-amount)
  )
)

;; Transfer shares to another party (with restrictions)
(define-public (transfer-shares (company-id uint) (recipient principal) (amount uint))
  (let
    (
      (company (unwrap! (map-get? companies { company-id: company-id }) err-not-found))
      (sender-position (unwrap! (map-get? equity-positions { company-id: company-id, holder: tx-sender }) err-not-found))
      (recipient-position (default-to
        { total-shares: u0, vested-shares: u0, vesting-start: u0, vesting-duration: u0, cliff-period: u0 }
        (map-get? equity-positions { company-id: company-id, holder: recipient })
      ))
      (restrictions (default-to
        { lockup-end: u0, approval-required: false }
        (map-get? transfer-restrictions { company-id: company-id })
      ))
      (vested (calculate-vested-shares sender-position))
    )
    (asserts! (>= stacks-block-height (get lockup-end restrictions)) err-transfer-restricted)
    (asserts! (>= vested amount) err-insufficient-shares)
    
    (map-set equity-positions
      { company-id: company-id, holder: tx-sender }
      (merge sender-position {
        total-shares: (- (get total-shares sender-position) amount),
        vested-shares: (- (get vested-shares sender-position) amount)
      })
    )
    
    (map-set equity-positions
      { company-id: company-id, holder: recipient }
      (merge recipient-position {
        total-shares: (+ (get total-shares recipient-position) amount),
        vested-shares: (+ (get vested-shares recipient-position) amount)
      })
    )
    (ok true)
  )
)

;; Update vested shares based on vesting schedule
(define-public (update-vesting (company-id uint) (holder principal))
  (let
    (
      (position (unwrap! (map-get? equity-positions { company-id: company-id, holder: holder }) err-not-found))
      (vested (calculate-vested-shares position))
    )
    (map-set equity-positions
      { company-id: company-id, holder: holder }
      (merge position { vested-shares: vested })
    )
    (ok vested)
  )
)

;; read only functions

;; Get company information
(define-read-only (get-company (company-id uint))
  (map-get? companies { company-id: company-id })
)

;; Get equity position for a holder
(define-read-only (get-equity-position (company-id uint) (holder principal))
  (map-get? equity-positions { company-id: company-id, holder: holder })
)

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

;; Check if address has voted
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; private functions

;; Calculate currently vested shares based on schedule
(define-private (calculate-vested-shares (position { total-shares: uint, vested-shares: uint, vesting-start: uint, vesting-duration: uint, cliff-period: uint }))
  (let
    (
      (elapsed (- stacks-block-height (get vesting-start position)))
      (total (get total-shares position))
    )
    (if (< elapsed (get cliff-period position))
      u0
      (if (>= elapsed (get vesting-duration position))
        total
        (/ (* total elapsed) (get vesting-duration position))
      )
    )
  )
)

