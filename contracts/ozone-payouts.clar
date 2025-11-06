;; Ozone Payouts Contract
;; Payouts for count of action days within coverage period
;; This contract manages parametric insurance policies and automated payouts

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u400))
(define-constant err-invalid-policy (err u401))
(define-constant err-policy-not-found (err u402))
(define-constant err-policy-expired (err u403))
(define-constant err-insufficient-premium (err u404))
(define-constant err-already-claimed (err u405))
(define-constant err-policy-active (err u406))
(define-constant err-unauthorized (err u407))
(define-constant err-invalid-payout (err u408))

;; Payout tiers based on action day count
(define-constant tier-1-threshold u3)
(define-constant tier-2-threshold u7)
(define-constant tier-3-threshold u12)
(define-constant tier-4-threshold u20)

;; Data Variables
(define-data-var next-policy-id uint u0)
(define-data-var total-policies uint u0)
(define-data-var total-premiums-collected uint u0)
(define-data-var total-payouts-made uint u0)
(define-data-var contract-balance uint u0)

;; Data Maps

;; Map of insurance policies
(define-map policies
  uint ;; policy-id
  {
    policy-holder: principal,
    region-id: uint,
    start-block: uint,
    end-block: uint,
    premium-paid: uint,
    coverage-amount: uint,
    active: bool
  }
)

;; Map of payout structures per policy
(define-map payout-structure
  uint ;; policy-id
  {
    tier-1-payout: uint, ;; 3-6 action days
    tier-2-payout: uint, ;; 7-11 action days
    tier-3-payout: uint, ;; 12-19 action days
    tier-4-payout: uint  ;; 20+ action days
  }
)

;; Map of action day counts per policy
(define-map action-day-tracking
  uint ;; policy-id
  {
    action-day-count: uint,
    last-updated: uint,
    triggered: bool
  }
)

;; Map of claims and payouts
(define-map claims
  uint ;; policy-id
  {
    claimed: bool,
    claim-block: uint,
    final-action-days: uint,
    payout-amount: uint,
    payout-tier: uint
  }
)

;; Map to track policy holders
(define-map holder-policies
  principal
  {
    policy-count: uint,
    total-premiums-paid: uint,
    total-payouts-received: uint
  }
)

;; Public Functions

;; Create a new insurance policy
(define-public (create-policy (region-id uint) (duration-blocks uint) (coverage-amount uint) (premium uint))
  (let
    (
      (policy-id (var-get next-policy-id))
      (start-block stacks-block-height)
      (end-block (+ stacks-block-height duration-blocks))
    )
    (asserts! (> coverage-amount u0) err-invalid-policy)
    (asserts! (> premium u0) err-insufficient-premium)
    (asserts! (>= duration-blocks u144) err-invalid-policy) ;; Minimum 1 day (144 blocks)
    (asserts! (>= premium (/ coverage-amount u10)) err-insufficient-premium) ;; Min 10% premium
    
    ;; Create policy
    (map-set policies
      policy-id
      {
        policy-holder: tx-sender,
        region-id: region-id,
        start-block: start-block,
        end-block: end-block,
        premium-paid: premium,
        coverage-amount: coverage-amount,
        active: true
      }
    )
    
    ;; Set default payout structure
    (map-set payout-structure
      policy-id
      {
        tier-1-payout: (/ coverage-amount u8),
        tier-2-payout: (/ coverage-amount u4),
        tier-3-payout: (/ coverage-amount u2),
        tier-4-payout: coverage-amount
      }
    )
    
    ;; Initialize action day tracking
    (map-set action-day-tracking
      policy-id
      {
        action-day-count: u0,
        last-updated: stacks-block-height,
        triggered: false
      }
    )
    
    ;; Update holder tracking
    (match (map-get? holder-policies tx-sender)
      holder-data
        (map-set holder-policies
          tx-sender
          {
            policy-count: (+ (get policy-count holder-data) u1),
            total-premiums-paid: (+ (get total-premiums-paid holder-data) premium),
            total-payouts-received: (get total-payouts-received holder-data)
          }
        )
      (map-set holder-policies
        tx-sender
        {
          policy-count: u1,
          total-premiums-paid: premium,
          total-payouts-received: u0
        }
      )
    )
    
    ;; Update contract state
    (var-set next-policy-id (+ policy-id u1))
    (var-set total-policies (+ (var-get total-policies) u1))
    (var-set total-premiums-collected (+ (var-get total-premiums-collected) premium))
    (var-set contract-balance (+ (var-get contract-balance) premium))
    
    (ok policy-id)
  )
)

;; Record an action day for a policy
(define-public (record-action-day (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies policy-id) err-policy-not-found))
      (tracking (unwrap! (map-get? action-day-tracking policy-id) err-policy-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get active policy) err-policy-not-found)
    (asserts! (>= stacks-block-height (get start-block policy)) err-invalid-policy)
    (asserts! (<= stacks-block-height (get end-block policy)) err-policy-expired)
    
    (let ((new-count (+ (get action-day-count tracking) u1)))
      (map-set action-day-tracking
        policy-id
        {
          action-day-count: new-count,
          last-updated: stacks-block-height,
          triggered: (>= new-count tier-1-threshold)
        }
      )
      (ok new-count)
    )
  )
)

;; Process claim and payout
(define-public (process-claim (policy-id uint))
  (let
    (
      (policy (unwrap! (map-get? policies policy-id) err-policy-not-found))
      (tracking (unwrap! (map-get? action-day-tracking policy-id) err-policy-not-found))
      (payouts (unwrap! (map-get? payout-structure policy-id) err-policy-not-found))
      (action-days (get action-day-count tracking))
    )
    (asserts! (is-eq tx-sender (get policy-holder policy)) err-unauthorized)
    (asserts! (> stacks-block-height (get end-block policy)) err-policy-active)
    (asserts! (is-none (map-get? claims policy-id)) err-already-claimed)
    (asserts! (>= action-days tier-1-threshold) err-invalid-payout)
    
    (let
      (
        (payout-amount (calculate-payout action-days payouts))
        (payout-tier (determine-payout-tier action-days))
      )
      ;; Record claim
      (map-set claims
        policy-id
        {
          claimed: true,
          claim-block: stacks-block-height,
          final-action-days: action-days,
          payout-amount: payout-amount,
          payout-tier: payout-tier
        }
      )
      
      ;; Deactivate policy
      (map-set policies
        policy-id
        (merge policy { active: false })
      )
      
      ;; Update holder data
      (match (map-get? holder-policies tx-sender)
        holder-data
          (map-set holder-policies
            tx-sender
            (merge holder-data { total-payouts-received: (+ (get total-payouts-received holder-data) payout-amount) })
          )
        false
      )
      
      ;; Update contract state
      (var-set total-payouts-made (+ (var-get total-payouts-made) payout-amount))
      (var-set contract-balance (- (var-get contract-balance) payout-amount))
      
      (ok payout-amount)
    )
  )
)

;; Private Functions

;; Calculate payout based on action days
(define-private (calculate-payout (action-days uint) (payouts (tuple (tier-1-payout uint) (tier-2-payout uint) (tier-3-payout uint) (tier-4-payout uint))))
  (if (>= action-days tier-4-threshold)
    (get tier-4-payout payouts)
    (if (>= action-days tier-3-threshold)
      (get tier-3-payout payouts)
      (if (>= action-days tier-2-threshold)
        (get tier-2-payout payouts)
        (if (>= action-days tier-1-threshold)
          (get tier-1-payout payouts)
          u0
        )
      )
    )
  )
)

;; Determine payout tier
(define-private (determine-payout-tier (action-days uint))
  (if (>= action-days tier-4-threshold)
    u4
    (if (>= action-days tier-3-threshold)
      u3
      (if (>= action-days tier-2-threshold)
        u2
        (if (>= action-days tier-1-threshold)
          u1
          u0
        )
      )
    )
  )
)

;; Read-only Functions

;; Get policy information
(define-read-only (get-policy (policy-id uint))
  (map-get? policies policy-id)
)

;; Get action day tracking
(define-read-only (get-action-days (policy-id uint))
  (map-get? action-day-tracking policy-id)
)

;; Get payout structure
(define-read-only (get-payout-structure (policy-id uint))
  (map-get? payout-structure policy-id)
)

;; Get claim information
(define-read-only (get-claim (policy-id uint))
  (map-get? claims policy-id)
)

;; Get holder information
(define-read-only (get-holder-info (holder principal))
  (map-get? holder-policies holder)
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  {
    total-policies: (var-get total-policies),
    total-premiums: (var-get total-premiums-collected),
    total-payouts: (var-get total-payouts-made),
    contract-balance: (var-get contract-balance)
  }
)

;; Check if policy is claimable
(define-read-only (is-claimable (policy-id uint))
  (match (map-get? policies policy-id)
    policy
      (match (map-get? action-day-tracking policy-id)
        tracking
          (and
            (> stacks-block-height (get end-block policy))
            (>= (get action-day-count tracking) tier-1-threshold)
            (is-none (map-get? claims policy-id))
          )
        false
      )
    false
  )
)

;; Get contract owner
(define-read-only (get-contract-owner)
  contract-owner
)

;; title: ozone-payouts
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

