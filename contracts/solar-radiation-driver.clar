;; Solar Radiation Driver Contract
;; Photochemical production potential from insolation and temps
;; This contract tracks environmental conditions that drive ozone formation

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-invalid-data (err u201))
(define-constant err-unauthorized-source (err u202))
(define-constant err-invalid-station (err u203))
(define-constant err-duplicate-reading (err u204))
(define-constant err-reading-not-found (err u205))

;; Thresholds for high photochemical production potential
(define-constant high-radiation-threshold u800) ;; W/m^2 
(define-constant high-temp-threshold u30) ;; degrees Celsius
(define-constant critical-temp-threshold u35) ;; degrees Celsius

;; Data Variables
(define-data-var next-reading-id uint u0)
(define-data-var total-readings uint u0)
(define-data-var high-risk-days uint u0)

;; Data Maps

;; Map of authorized weather data sources
(define-map authorized-weather-sources
  principal
  {
    source-name: (string-ascii 50),
    active: bool,
    readings-submitted: uint
  }
)

;; Map of weather monitoring stations
(define-map weather-stations
  uint ;; station-id
  {
    station-name: (string-ascii 100),
    latitude: int,
    longitude: int,
    active: bool
  }
)

;; Map of radiation and temperature readings
(define-map environmental-readings
  uint ;; reading-id
  {
    station-id: uint,
    timestamp: uint,
    solar-radiation: uint, ;; W/m^2
    temperature: uint, ;; Celsius * 10 for decimal precision
    data-source: principal,
    photochemical-potential: uint ;; Calculated risk score 0-100
  }
)

;; Index readings by station and timestamp
(define-map station-time-index
  { station-id: uint, timestamp: uint }
  uint ;; reading-id
)

;; Daily aggregated data per station
(define-map daily-conditions
  { station-id: uint, day: uint }
  {
    max-radiation: uint,
    max-temperature: uint,
    avg-radiation: uint,
    avg-temperature: uint,
    reading-count: uint,
    high-risk: bool
  }
)

;; Public Functions

;; Register a weather data source
(define-public (register-weather-source (source principal) (source-name (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-weather-sources
      source
      {
        source-name: source-name,
        active: true,
        readings-submitted: u0
      }
    ))
  )
)

;; Deactivate a weather source
(define-public (deactivate-weather-source (source principal))
  (let ((source-data (unwrap! (map-get? authorized-weather-sources source) err-unauthorized-source)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-weather-sources
      source
      (merge source-data { active: false })
    ))
  )
)

;; Register a weather station
(define-public (register-weather-station (station-id uint) (name (string-ascii 100)) (lat int) (lon int))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set weather-stations
      station-id
      {
        station-name: name,
        latitude: lat,
        longitude: lon,
        active: true
      }
    ))
  )
)

;; Submit environmental reading
(define-public (submit-reading (station-id uint) (timestamp uint) (solar-rad uint) (temp uint))
  (let
    (
      (reading-id (var-get next-reading-id))
      (source-data (unwrap! (map-get? authorized-weather-sources tx-sender) err-unauthorized-source))
      (station (unwrap! (map-get? weather-stations station-id) err-invalid-station))
      (potential (calculate-photochemical-potential solar-rad temp))
      (day (/ timestamp u86400))
      (is-high-risk (>= potential u70))
    )
    ;; Validate source and station
    (asserts! (get active source-data) err-unauthorized-source)
    (asserts! (get active station) err-invalid-station)
    ;; Validate data ranges
    (asserts! (<= solar-rad u1500) err-invalid-data) ;; Max realistic solar radiation
    (asserts! (<= temp u60) err-invalid-data) ;; Max realistic temperature (60C)
    ;; Check for duplicate
    (asserts! (is-none (map-get? station-time-index { station-id: station-id, timestamp: timestamp })) err-duplicate-reading)
    
    ;; Store the reading
    (map-set environmental-readings
      reading-id
      {
        station-id: station-id,
        timestamp: timestamp,
        solar-radiation: solar-rad,
        temperature: temp,
        data-source: tx-sender,
        photochemical-potential: potential
      }
    )
    
    ;; Index by station and timestamp
    (map-set station-time-index
      { station-id: station-id, timestamp: timestamp }
      reading-id
    )
    
    ;; Update daily conditions
    (update-daily-conditions station-id day solar-rad temp is-high-risk)
    
    ;; Update source submission count
    (map-set authorized-weather-sources
      tx-sender
      (merge source-data { readings-submitted: (+ (get readings-submitted source-data) u1) })
    )
    
    ;; Update counters
    (var-set next-reading-id (+ reading-id u1))
    (var-set total-readings (+ (var-get total-readings) u1))
    
    (ok reading-id)
  )
)

;; Private Functions

;; Calculate photochemical production potential (0-100 scale)
(define-private (calculate-photochemical-potential (solar-rad uint) (temp uint))
  (let
    (
      (rad-score (if (>= solar-rad high-radiation-threshold) u50 (/ (* solar-rad u50) high-radiation-threshold)))
      (temp-score (if (>= temp critical-temp-threshold)
                    u50
                    (if (>= temp high-temp-threshold)
                      (/ (* (- temp high-temp-threshold) u50) (- critical-temp-threshold high-temp-threshold))
                      u0
                    )
                  )
      )
    )
    (+ rad-score temp-score)
  )
)

;; Update daily aggregated conditions
(define-private (update-daily-conditions (station-id uint) (day uint) (solar-rad uint) (temp uint) (is-high-risk bool))
  (match (map-get? daily-conditions { station-id: station-id, day: day })
    existing
      (let
        (
          (count (get reading-count existing))
          (new-count (+ count u1))
          (new-avg-rad (/ (+ (* (get avg-radiation existing) count) solar-rad) new-count))
          (new-avg-temp (/ (+ (* (get avg-temperature existing) count) temp) new-count))
        )
        (map-set daily-conditions
          { station-id: station-id, day: day }
          {
            max-radiation: (if (> solar-rad (get max-radiation existing)) solar-rad (get max-radiation existing)),
            max-temperature: (if (> temp (get max-temperature existing)) temp (get max-temperature existing)),
            avg-radiation: new-avg-rad,
            avg-temperature: new-avg-temp,
            reading-count: new-count,
            high-risk: (or (get high-risk existing) is-high-risk)
          }
        )
      )
    ;; First reading for this day
    (begin
      (map-set daily-conditions
        { station-id: station-id, day: day }
        {
          max-radiation: solar-rad,
          max-temperature: temp,
          avg-radiation: solar-rad,
          avg-temperature: temp,
          reading-count: u1,
          high-risk: is-high-risk
        }
      )
      (if is-high-risk
        (var-set high-risk-days (+ (var-get high-risk-days) u1))
        true
      )
    )
  )
)

;; Read-only Functions

;; Get reading by ID
(define-read-only (get-reading (reading-id uint))
  (map-get? environmental-readings reading-id)
)

;; Get reading by station and timestamp
(define-read-only (get-reading-by-time (station-id uint) (timestamp uint))
  (match (map-get? station-time-index { station-id: station-id, timestamp: timestamp })
    reading-id (map-get? environmental-readings reading-id)
    none
  )
)

;; Get daily conditions
(define-read-only (get-daily-conditions (station-id uint) (day uint))
  (map-get? daily-conditions { station-id: station-id, day: day })
)

;; Get weather station info
(define-read-only (get-weather-station-info (station-id uint))
  (map-get? weather-stations station-id)
)

;; Get weather source info
(define-read-only (get-weather-source-info (source principal))
  (map-get? authorized-weather-sources source)
)

;; Check if source is authorized
(define-read-only (is-authorized-weather-source (source principal))
  (match (map-get? authorized-weather-sources source)
    source-data (get active source-data)
    false
  )
)

;; Get total readings count
(define-read-only (get-total-readings)
  (var-get total-readings)
)

;; Get high risk days count
(define-read-only (get-high-risk-days)
  (var-get high-risk-days)
)

;; Get radiation threshold
(define-read-only (get-radiation-threshold)
  high-radiation-threshold
)

;; Get temperature threshold
(define-read-only (get-temp-threshold)
  high-temp-threshold
)

;; Get contract owner
(define-read-only (get-contract-owner)
  contract-owner
)

