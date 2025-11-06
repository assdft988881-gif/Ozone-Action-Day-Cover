;; Labor Exposure Scaling Contract
;; Weighting by outdoor worker hours and protective policy levels
;; This contract calculates exposure-weighted risk factors for different regions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-invalid-data (err u301))
(define-constant err-region-not-found (err u302))
(define-constant err-unauthorized (err u303))
(define-constant err-invalid-scaling (err u304))

;; Policy protection levels (0-100 scale)
(define-constant no-protection u0)
(define-constant minimal-protection u25)
(define-constant moderate-protection u50)
(define-constant strong-protection u75)
(define-constant maximum-protection u100)

;; Data Variables
(define-data-var next-region-id uint u0)
(define-data-var total-regions uint u0)
(define-data-var total-worker-hours uint u0)

;; Data Maps

;; Map of registered regions
(define-map regions
  uint ;; region-id
  {
    region-name: (string-ascii 100),
    country: (string-ascii 50),
    population: uint,
    active: bool
  }
)

;; Map of labor data per region
(define-map labor-data
  uint ;; region-id
  {
    outdoor-worker-count: uint,
    avg-daily-hours: uint, ;; hours * 10 for decimal precision
    seasonal-variation: uint, ;; percentage 0-100
    high-risk-industries: uint ;; count of industries with high exposure
  }
)

;; Map of protective policy levels per region
(define-map policy-levels
  uint ;; region-id
  {
    ozone-alert-system: bool,
    work-restriction-policy: bool,
    protection-level: uint, ;; 0-100 scale
    enforcement-score: uint, ;; 0-100 scale
    last-updated: uint ;; timestamp
  }
)

;; Map of calculated exposure scaling factors
(define-map exposure-scaling
  uint ;; region-id
  {
    base-exposure-hours: uint,
    policy-adjustment: uint, ;; reduction factor 0-100
    final-scaling-factor: uint, ;; 0-1000 (represents 0.000-1.000)
    risk-category: (string-ascii 20),
    last-calculated: uint
  }
)

;; Industry exposure data
(define-map industry-exposure
  { region-id: uint, industry-code: uint }
  {
    industry-name: (string-ascii 50),
    worker-count: uint,
    exposure-hours: uint,
    risk-level: uint ;; 0-100
  }
)

;; Public Functions

;; Register a new region
(define-public (register-region (name (string-ascii 100)) (country (string-ascii 50)) (population uint))
  (let ((region-id (var-get next-region-id)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> population u0) err-invalid-data)
    
    (map-set regions
      region-id
      {
        region-name: name,
        country: country,
        population: population,
        active: true
      }
    )
    
    (var-set next-region-id (+ region-id u1))
    (var-set total-regions (+ (var-get total-regions) u1))
    (ok region-id)
  )
)

;; Update labor data for a region
(define-public (update-labor-data (region-id uint) (worker-count uint) (daily-hours uint) (seasonal-var uint) (high-risk-ind uint))
  (let ((region (unwrap! (map-get? regions region-id) err-region-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get active region) err-region-not-found)
    (asserts! (<= seasonal-var u100) err-invalid-data)
    (asserts! (<= daily-hours u240) err-invalid-data) ;; Max 24 hours * 10
    
    (map-set labor-data
      region-id
      {
        outdoor-worker-count: worker-count,
        avg-daily-hours: daily-hours,
        seasonal-variation: seasonal-var,
        high-risk-industries: high-risk-ind
      }
    )
    
    (var-set total-worker-hours (+ (var-get total-worker-hours) (* worker-count daily-hours)))
    (ok true)
  )
)

;; Update protective policy levels
(define-public (update-policy-level (region-id uint) (has-alert bool) (has-restriction bool) (protection uint) (enforcement uint))
  (let ((region (unwrap! (map-get? regions region-id) err-region-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get active region) err-region-not-found)
    (asserts! (<= protection u100) err-invalid-data)
    (asserts! (<= enforcement u100) err-invalid-data)
    
    (map-set policy-levels
      region-id
      {
        ozone-alert-system: has-alert,
        work-restriction-policy: has-restriction,
        protection-level: protection,
        enforcement-score: enforcement,
        last-updated: stacks-block-height
      }
    )
    (ok true)
  )
)

;; Register industry exposure data
(define-public (register-industry (region-id uint) (industry-code uint) (name (string-ascii 50)) (workers uint) (hours uint) (risk uint))
  (let ((region (unwrap! (map-get? regions region-id) err-region-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get active region) err-region-not-found)
    (asserts! (<= risk u100) err-invalid-data)
    
    (map-set industry-exposure
      { region-id: region-id, industry-code: industry-code }
      {
        industry-name: name,
        worker-count: workers,
        exposure-hours: hours,
        risk-level: risk
      }
    )
    (ok true)
  )
)

;; Calculate exposure scaling factor for a region
(define-public (calculate-scaling-factor (region-id uint))
  (let
    (
      (region (unwrap! (map-get? regions region-id) err-region-not-found))
      (labor (unwrap! (map-get? labor-data region-id) err-region-not-found))
      (policy (unwrap! (map-get? policy-levels region-id) err-region-not-found))
      (base-hours (* (get outdoor-worker-count labor) (get avg-daily-hours labor)))
      (policy-reduction (calculate-policy-reduction policy))
      (adjusted-hours (- base-hours (/ (* base-hours policy-reduction) u100)))
      (scaling-factor (calculate-final-scaling adjusted-hours (get population region)))
      (risk-cat (determine-risk-category scaling-factor))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get active region) err-region-not-found)
    
    (map-set exposure-scaling
      region-id
      {
        base-exposure-hours: base-hours,
        policy-adjustment: policy-reduction,
        final-scaling-factor: scaling-factor,
        risk-category: risk-cat,
        last-calculated: stacks-block-height
      }
    )
    (ok scaling-factor)
  )
)

;; Private Functions

;; Calculate policy reduction percentage
(define-private (calculate-policy-reduction (policy (tuple (ozone-alert-system bool) (work-restriction-policy bool) (protection-level uint) (enforcement-score uint) (last-updated uint))))
  (let
    (
      (base-reduction (get protection-level policy))
      (alert-bonus (if (get ozone-alert-system policy) u10 u0))
      (restriction-bonus (if (get work-restriction-policy policy) u15 u0))
      (enforcement-factor (/ (get enforcement-score policy) u10))
    )
    (/ (* (+ base-reduction alert-bonus restriction-bonus) enforcement-factor) u10)
  )
)

;; Calculate final scaling factor (0-1000)
(define-private (calculate-final-scaling (adjusted-hours uint) (population uint))
  (if (is-eq population u0)
    u0
    (let ((ratio (/ (* adjusted-hours u1000) population)))
      (if (> ratio u1000) u1000 ratio)
    )
  )
)

;; Determine risk category based on scaling factor
(define-private (determine-risk-category (scaling-factor uint))
  (if (>= scaling-factor u800)
    "very-high"
    (if (>= scaling-factor u600)
      "high"
      (if (>= scaling-factor u400)
        "moderate"
        (if (>= scaling-factor u200)
          "low"
          "very-low"
        )
      )
    )
  )
)

;; Read-only Functions

;; Get region information
(define-read-only (get-region-info (region-id uint))
  (map-get? regions region-id)
)

;; Get labor data
(define-read-only (get-labor-data (region-id uint))
  (map-get? labor-data region-id)
)

;; Get policy levels
(define-read-only (get-policy-levels (region-id uint))
  (map-get? policy-levels region-id)
)

;; Get exposure scaling
(define-read-only (get-exposure-scaling (region-id uint))
  (map-get? exposure-scaling region-id)
)

;; Get industry exposure
(define-read-only (get-industry-exposure (region-id uint) (industry-code uint))
  (map-get? industry-exposure { region-id: region-id, industry-code: industry-code })
)

;; Get total regions
(define-read-only (get-total-regions)
  (var-get total-regions)
)

;; Get total worker hours
(define-read-only (get-total-worker-hours)
  (var-get total-worker-hours)
)

;; Get contract owner
(define-read-only (get-contract-owner)
  contract-owner
)

;; title: labor-exposure-scaling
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

