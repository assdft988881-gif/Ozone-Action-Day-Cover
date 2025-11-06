;; Ozone Oracle Contract
;; Regulatory-grade 8-hour maximum O3 from monitors and models
;; This contract manages ozone concentration data from EPA-approved monitoring stations

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-measurement (err u101))
(define-constant err-unauthorized-source (err u102))
(define-constant err-measurement-not-found (err u103))
(define-constant err-invalid-timestamp (err u104))
(define-constant err-invalid-station (err u105))
(define-constant err-duplicate-measurement (err u106))

;; EPA 8-hour ozone standard in parts per billion
(define-constant ozone-threshold-ppb u70)

;; Data Variables
(define-data-var next-measurement-id uint u0)
(define-data-var total-measurements uint u0)
(define-data-var total-exceedances uint u0)

;; Data Maps

;; Map of authorized data sources
(define-map authorized-sources
  principal
  {
    source-name: (string-ascii 50),
    active: bool,
    total-submissions: uint
  }
)

;; Map of monitoring stations
(define-map monitoring-stations
  uint ;; station-id
  {
    station-name: (string-ascii 100),
    latitude: int,
    longitude: int,
    elevation: uint,
    active: bool
  }
)

;; Map of ozone measurements
(define-map ozone-measurements
  uint ;; measurement-id
  {
    station-id: uint,
    timestamp: uint,
    ozone-ppb: uint,
    data-source: principal,
    validated: bool,
    exceeds-threshold: bool
  }
)

;; Map to track station measurements by timestamp
(define-map station-timestamp-index
  { station-id: uint, timestamp: uint }
  uint ;; measurement-id
)

;; Map for daily maximum readings per station
(define-map daily-maximum
  { station-id: uint, day: uint }
  uint ;; max ozone-ppb for that day
)

;; Public Functions

;; Register a new authorized data source
(define-public (register-data-source (source principal) (source-name (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-sources
      source
      {
        source-name: source-name,
        active: true,
        total-submissions: u0
      }
    ))
  )
)

;; Deactivate a data source
(define-public (deactivate-source (source principal))
  (let ((source-data (unwrap! (map-get? authorized-sources source) err-unauthorized-source)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-sources
      source
      (merge source-data { active: false })
    ))
  )
)

;; Register a monitoring station
(define-public (register-station (station-id uint) (name (string-ascii 100)) (lat int) (lon int) (elev uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set monitoring-stations
      station-id
      {
        station-name: name,
        latitude: lat,
        longitude: lon,
        elevation: elev,
        active: true
      }
    ))
  )
)

;; Submit an ozone measurement
(define-public (submit-measurement (station-id uint) (timestamp uint) (ozone-ppb uint))
  (let
    (
      (measurement-id (var-get next-measurement-id))
      (source-data (unwrap! (map-get? authorized-sources tx-sender) err-unauthorized-source))
      (station (unwrap! (map-get? monitoring-stations station-id) err-invalid-station))
      (exceeds (>= ozone-ppb ozone-threshold-ppb))
      (day (/ timestamp u86400)) ;; Convert timestamp to day number
    )
    ;; Validate source is active
    (asserts! (get active source-data) err-unauthorized-source)
    ;; Validate station is active
    (asserts! (get active station) err-invalid-station)
    ;; Validate ozone reading is reasonable (0-500 ppb)
    (asserts! (and (> ozone-ppb u0) (<= ozone-ppb u500)) err-invalid-measurement)
    ;; Check for duplicate
    (asserts! (is-none (map-get? station-timestamp-index { station-id: station-id, timestamp: timestamp })) err-duplicate-measurement)
    
    ;; Store the measurement
    (map-set ozone-measurements
      measurement-id
      {
        station-id: station-id,
        timestamp: timestamp,
        ozone-ppb: ozone-ppb,
        data-source: tx-sender,
        validated: true,
        exceeds-threshold: exceeds
      }
    )
    
    ;; Index by station and timestamp
    (map-set station-timestamp-index
      { station-id: station-id, timestamp: timestamp }
      measurement-id
    )
    
    ;; Update daily maximum if applicable
    (match (map-get? daily-maximum { station-id: station-id, day: day })
      current-max
        (if (> ozone-ppb current-max)
          (map-set daily-maximum { station-id: station-id, day: day } ozone-ppb)
          true
        )
      (map-set daily-maximum { station-id: station-id, day: day } ozone-ppb)
    )
    
    ;; Update source submission count
    (map-set authorized-sources
      tx-sender
      (merge source-data { total-submissions: (+ (get total-submissions source-data) u1) })
    )
    
    ;; Update counters
    (var-set next-measurement-id (+ measurement-id u1))
    (var-set total-measurements (+ (var-get total-measurements) u1))
    (if exceeds
      (var-set total-exceedances (+ (var-get total-exceedances) u1))
      true
    )
    
    (ok measurement-id)
  )
)

;; Read-only Functions

;; Get measurement by ID
(define-read-only (get-measurement (measurement-id uint))
  (map-get? ozone-measurements measurement-id)
)

;; Get measurement by station and timestamp
(define-read-only (get-measurement-by-time (station-id uint) (timestamp uint))
  (match (map-get? station-timestamp-index { station-id: station-id, timestamp: timestamp })
    measurement-id (map-get? ozone-measurements measurement-id)
    none
  )
)

;; Get daily maximum for a station
(define-read-only (get-daily-max (station-id uint) (day uint))
  (map-get? daily-maximum { station-id: station-id, day: day })
)

;; Check if measurement exceeds threshold
(define-read-only (check-threshold (ozone-ppb uint))
  (>= ozone-ppb ozone-threshold-ppb)
)

;; Get station information
(define-read-only (get-station-info (station-id uint))
  (map-get? monitoring-stations station-id)
)

;; Get data source information
(define-read-only (get-source-info (source principal))
  (map-get? authorized-sources source)
)

;; Check if source is authorized
(define-read-only (is-authorized-source (source principal))
  (match (map-get? authorized-sources source)
    source-data (get active source-data)
    false
  )
)

;; Get total measurements count
(define-read-only (get-total-measurements)
  (var-get total-measurements)
)

;; Get total exceedances count
(define-read-only (get-total-exceedances)
  (var-get total-exceedances)
)

;; Get the EPA ozone threshold
(define-read-only (get-threshold)
  ozone-threshold-ppb
)

;; Get contract owner
(define-read-only (get-contract-owner)
  contract-owner
)

;; title: ozone-oracle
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

