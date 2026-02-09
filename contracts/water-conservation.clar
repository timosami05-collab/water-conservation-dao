;; title: water-conservation
;; version: 1.0.0
;; summary: Water Conservation DAO - Rewards members for water-saving reports
;; description: A decentralized autonomous organization that distributes tokens to community members who submit validated water conservation reports

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ALREADY-REGISTERED (err u101))
(define-constant ERR-NOT-REGISTERED (err u102))
(define-constant ERR-INVALID-AMOUNT (err u103))
(define-constant ERR-REPORT-NOT-FOUND (err u104))
(define-constant ERR-ALREADY-VALIDATED (err u105))
(define-constant ERR-NOT-VALIDATOR (err u106))
(define-constant ERR-INSUFFICIENT-BALANCE (err u107))
(define-constant ERR-INVALID-STATUS (err u108))
(define-constant ERR-CANNOT-VALIDATE-OWN (err u109))
(define-constant ERR-CONTRACT-PAUSED (err u110))

;; Reward tier constants (in micro-tokens)
(define-constant REWARD-TIER-SMALL u1000000) ;; 1 token for < 100 liters
(define-constant REWARD-TIER-MEDIUM u2500000) ;; 2.5 tokens for 100-500 liters
(define-constant REWARD-TIER-LARGE u5000000) ;; 5 tokens for 500-1000 liters
(define-constant REWARD-TIER-MASSIVE u10000000) ;; 10 tokens for > 1000 liters

(define-constant VALIDATOR-FEE u50000) ;; 0.05 tokens per validation

;; Data Variables
(define-data-var report-nonce uint u0)
(define-data-var total-water-saved uint u0)
(define-data-var total-reports-submitted uint u0)
(define-data-var total-reports-validated uint u0)
(define-data-var total-tokens-distributed uint u0)
(define-data-var contract-paused bool false)

;; Data Maps

;; Member registry with profile information
(define-map members
  principal
  {
    registered-at: uint,
    total-reports: uint,
    water-saved: uint,
    tokens-earned: uint,
    reputation-score: uint
  }
)

;; Token balances for members
(define-map token-balances principal uint)

;; Validator authorization map
(define-map validators principal bool)

;; Conservation reports
(define-map reports
  uint
  {
    reporter: principal,
    water-saved-liters: uint,
    description: (string-ascii 256),
    submitted-at: uint,
    status: (string-ascii 20),
    validator: (optional principal),
    validated-at: (optional uint),
    reward-amount: uint
  }
)

;; Report status tracking by user
(define-map user-reports principal (list 100 uint))

;; Validator statistics
(define-map validator-stats
  principal
  {
    reports-validated: uint,
    total-fees-earned: uint
  }
)

;; Private Functions

;; Calculate reward based on water saved
(define-private (calculate-reward (liters uint))
  (if (< liters u100)
    REWARD-TIER-SMALL
    (if (< liters u500)
      REWARD-TIER-MEDIUM
      (if (< liters u1000)
        REWARD-TIER-LARGE
        REWARD-TIER-MASSIVE
      )
    )
  )
)

;; Update member statistics
(define-private (update-member-stats (member principal) (water-saved uint) (tokens uint))
  (let
    (
      (current-data (default-to
        { registered-at: burn-block-height, total-reports: u0, water-saved: u0, tokens-earned: u0, reputation-score: u0 }
        (map-get? members member)
      ))
    )
    (map-set members member
      (merge current-data {
        total-reports: (+ (get total-reports current-data) u1),
        water-saved: (+ (get water-saved current-data) water-saved),
        tokens-earned: (+ (get tokens-earned current-data) tokens),
        reputation-score: (+ (get reputation-score current-data) u10)
      })
    )
    true
  )
)

;; Add report ID to user's report list
(define-private (add-report-to-user (user principal) (report-id uint))
  (begin
    (map-set user-reports user 
      (unwrap-panic 
        (as-max-len? 
          (append 
            (default-to (list) (map-get? user-reports user)) 
            report-id
          ) 
          u100
        )
      )
    )
    true
  )
)

;; Mint tokens to recipient
(define-private (mint-tokens (recipient principal) (amount uint))
  (begin
    (map-set token-balances recipient 
      (+ (default-to u0 (map-get? token-balances recipient)) amount)
    )
    (var-set total-tokens-distributed (+ (var-get total-tokens-distributed) amount))
    true
  )
)

;; Public Functions

;; Register as a DAO member
(define-public (register-member)
  (let
    (
      (caller tx-sender)
    )
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-none (map-get? members caller)) ERR-ALREADY-REGISTERED)
    (map-set members caller {
      registered-at: burn-block-height,
      total-reports: u0,
      water-saved: u0,
      tokens-earned: u0,
      reputation-score: u100
    })
    (map-set token-balances caller u0)
    (ok true)
  )
)

;; Submit a water conservation report
(define-public (submit-report (water-saved-liters uint) (description (string-ascii 256)))
  (let
    (
      (caller tx-sender)
      (report-id (var-get report-nonce))
      (reward (calculate-reward water-saved-liters))
    )
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-some (map-get? members caller)) ERR-NOT-REGISTERED)
    (asserts! (> water-saved-liters u0) ERR-INVALID-AMOUNT)
    
    ;; Create report
    (map-set reports report-id {
      reporter: caller,
      water-saved-liters: water-saved-liters,
      description: description,
      submitted-at: burn-block-height,
      status: "pending",
      validator: none,
      validated-at: none,
      reward-amount: reward
    })
    
    ;; Update tracking
    (add-report-to-user caller report-id)
    (var-set report-nonce (+ report-id u1))
    (var-set total-reports-submitted (+ (var-get total-reports-submitted) u1))
    
    (ok report-id)
  )
)

;; Validate a report (approve or reject)
(define-public (validate-report (report-id uint) (approved bool))
  (let
    (
      (caller tx-sender)
      (report (unwrap! (map-get? reports report-id) ERR-REPORT-NOT-FOUND))
      (reporter (get reporter report))
      (water-saved (get water-saved-liters report))
      (reward (get reward-amount report))
    )
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (default-to false (map-get? validators caller)) ERR-NOT-VALIDATOR)
    (asserts! (is-eq (get status report) "pending") ERR-ALREADY-VALIDATED)
    (asserts! (not (is-eq caller reporter)) ERR-CANNOT-VALIDATE-OWN)
    
    ;; Update report status
    (map-set reports report-id
      (merge report {
        status: (if approved "approved" "rejected"),
        validator: (some caller),
        validated-at: (some burn-block-height)
      })
    )
    
    ;; If approved, distribute rewards
    (if approved
      (begin
        (mint-tokens reporter reward)
        (mint-tokens caller VALIDATOR-FEE)
        (update-member-stats reporter water-saved reward)
        (var-set total-water-saved (+ (var-get total-water-saved) water-saved))
        (var-set total-reports-validated (+ (var-get total-reports-validated) u1))
        
        ;; Update validator stats
        (map-set validator-stats caller 
          (merge 
            (default-to
              { reports-validated: u0, total-fees-earned: u0 }
              (map-get? validator-stats caller)
            )
            {
              reports-validated: (+ 
                (get reports-validated 
                  (default-to { reports-validated: u0, total-fees-earned: u0 }
                    (map-get? validator-stats caller)
                  )
                ) 
                u1
              ),
              total-fees-earned: (+ 
                (get total-fees-earned 
                  (default-to { reports-validated: u0, total-fees-earned: u0 }
                    (map-get? validator-stats caller)
                  )
                ) 
                VALIDATOR-FEE
              )
            }
          )
        )
      )
      true
    )
    
    (ok approved)
  )
)

;; Authorize a new validator (owner only)
(define-public (authorize-validator (validator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set validators validator true)
    (ok true)
  )
)

;; Revoke validator status (owner only)
(define-public (revoke-validator (validator principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set validators validator false)
    (ok true)
  )
)

;; Emergency pause toggle (owner only)
(define-public (toggle-pause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set contract-paused (not (var-get contract-paused)))
    (ok (var-get contract-paused))
  )
)

;; Read-Only Functions

;; Get member information
(define-read-only (get-member-info (member principal))
  (ok (map-get? members member))
)

;; Get token balance
(define-read-only (get-token-balance (account principal))
  (ok (default-to u0 (map-get? token-balances account)))
)

;; Check if address is validator
(define-read-only (is-validator (account principal))
  (ok (default-to false (map-get? validators account)))
)

;; Get report details
(define-read-only (get-report-details (report-id uint))
  (ok (map-get? reports report-id))
)

;; Get user's report IDs
(define-read-only (get-user-reports (user principal))
  (ok (default-to (list) (map-get? user-reports user)))
)

;; Get total water saved globally
(define-read-only (get-total-water-saved)
  (ok (var-get total-water-saved))
)

;; Get total reports submitted
(define-read-only (get-total-reports-submitted)
  (ok (var-get total-reports-submitted))
)

;; Get total reports validated
(define-read-only (get-total-reports-validated)
  (ok (var-get total-reports-validated))
)

;; Get total tokens distributed
(define-read-only (get-total-tokens-distributed)
  (ok (var-get total-tokens-distributed))
)

;; Get contract pause status
(define-read-only (get-contract-status)
  (ok (var-get contract-paused))
)

;; Get validator statistics
(define-read-only (get-validator-stats (validator principal))
  (ok (map-get? validator-stats validator))
)

;; Get current report nonce (next report ID)
(define-read-only (get-next-report-id)
  (ok (var-get report-nonce))
)

;; Get contract owner
(define-read-only (get-contract-owner)
  (ok CONTRACT-OWNER)
)

