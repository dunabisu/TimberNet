;; TimberNet Forestry Lease Management Contract
;; A comprehensive smart contract for managing blockchain-based forestry leases
;; Enables forest owners to lease harvesting rights to loggers and companies

;; Error codes
(define-constant ERR-UNAUTHORIZED (err u1001))
(define-constant ERR-INVALID-PARCEL (err u1002))
(define-constant ERR-LEASE-NOT-FOUND (err u1003))
(define-constant ERR-LEASE-EXPIRED (err u1004))
(define-constant ERR-LEASE-ACTIVE (err u1005))
(define-constant ERR-INSUFFICIENT-PAYMENT (err u1006))
(define-constant ERR-QUOTA-EXCEEDED (err u1007))
(define-constant ERR-INVALID-DURATION (err u1008))
(define-constant ERR-PARCEL-NOT-AVAILABLE (err u1009))
(define-constant ERR-INVALID-QUOTA (err u1010))

;; Contract constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-LEASE-DURATION u144) ;; Minimum 1 day (144 blocks)
(define-constant MAX-LEASE-DURATION u52560) ;; Maximum 1 year (365 days)
(define-constant PLATFORM-FEE-RATE u250) ;; 2.5% platform fee (basis points)

;; Data variables
(define-data-var next-parcel-id uint u1)
(define-data-var next-lease-id uint u1)
(define-data-var platform-fees-collected uint u0)

;; Forest Parcel data structure
(define-map forest-parcels
  { parcel-id: uint }
  {
    owner: principal,
    location: (string-ascii 100),
    size-acres: uint,
    tree-types: (string-ascii 200),
    max-quota-per-period: uint,
    sustainability-rating: uint, ;; 1-100 scale
    lease-price-per-acre: uint, ;; in microSTX
    is-available: bool,
    created-at: uint,
    total-leases: uint
  }
)

;; Lease Agreement data structure
(define-map lease-agreements
  { lease-id: uint }
  {
    parcel-id: uint,
    lessee: principal,
    lessor: principal,
    start-height: uint,
    duration-blocks: uint,
    payment-amount: uint,
    quota-allocated: uint,
    quota-used: uint,
    deposit-amount: uint,
    status: (string-ascii 20), ;; "active", "expired", "terminated", "completed"
    created-at: uint,
    environmental-score: uint
  }
)

;; Harvesting records for compliance tracking
(define-map harvesting-records
  { lease-id: uint, record-id: uint }
  {
    harvest-date: uint,
    quantity-harvested: uint,
    tree-species: (string-ascii 100),
    environmental-impact: uint,
    compliance-notes: (string-ascii 500)
  }
)

;; Lease record counters per lease
(define-map lease-record-counts
  { lease-id: uint }
  { count: uint }
)

;; Access permissions for active leases
(define-map access-permissions
  { lessee: principal, parcel-id: uint }
  { 
    lease-id: uint,
    expires-at: uint,
    quota-remaining: uint
  }
)

;; === READ-ONLY FUNCTIONS ===

;; Get forest parcel information
(define-read-only (get-forest-parcel (parcel-id uint))
  (map-get? forest-parcels { parcel-id: parcel-id })
)

;; Get lease agreement details
(define-read-only (get-lease-agreement (lease-id uint))
  (map-get? lease-agreements { lease-id: lease-id })
)

;; Check if a lease is currently active
(define-read-only (is-lease-active (lease-id uint))
  (match (map-get? lease-agreements { lease-id: lease-id })
    lease-data 
    (and 
      (is-eq (get status lease-data) "active")
      (> (+ (get start-height lease-data) (get duration-blocks lease-data)) stacks-block-height)
    )
    false
  )
)

;; Get access permissions for a lessee
(define-read-only (get-access-permissions (lessee principal) (parcel-id uint))
  (map-get? access-permissions { lessee: lessee, parcel-id: parcel-id })
)

;; Calculate lease payment amount
(define-read-only (calculate-lease-payment (parcel-id uint) (duration-blocks uint))
  (match (map-get? forest-parcels { parcel-id: parcel-id })
    parcel-data
    (let (
      (base-price (* (get size-acres parcel-data) (get lease-price-per-acre parcel-data)))
      (duration-factor (/ duration-blocks MIN-LEASE-DURATION))
      (total-payment (* base-price duration-factor))
      (platform-fee (/ (* total-payment PLATFORM-FEE-RATE) u10000))
    )
      (ok { 
        base-payment: total-payment,
        platform-fee: platform-fee,
        total-payment: (+ total-payment platform-fee),
        deposit-required: (/ total-payment u4) ;; 25% deposit
      })
    )
    ERR-INVALID-PARCEL
  )
)

;; Get harvesting records for a lease
(define-read-only (get-harvesting-record (lease-id uint) (record-id uint))
  (map-get? harvesting-records { lease-id: lease-id, record-id: record-id })
)

;; Get total platform fees collected
(define-read-only (get-platform-fees)
  (var-get platform-fees-collected)
)

;; === PUBLIC FUNCTIONS ===

;; Register a new forest parcel
(define-public (register-forest-parcel 
  (location (string-ascii 100))
  (size-acres uint)
  (tree-types (string-ascii 200))
  (max-quota uint)
  (sustainability-rating uint)
  (lease-price-per-acre uint)
)
  (let (
    (parcel-id (var-get next-parcel-id))
  )
    (asserts! (> size-acres u0) ERR-INVALID-PARCEL)
    (asserts! (and (> sustainability-rating u0) (<= sustainability-rating u100)) ERR-INVALID-PARCEL)
    (asserts! (> max-quota u0) ERR-INVALID-QUOTA)
    (asserts! (> lease-price-per-acre u0) ERR-INVALID-PARCEL)
    
    (map-set forest-parcels
      { parcel-id: parcel-id }
      {
        owner: tx-sender,
        location: location,
        size-acres: size-acres,
        tree-types: tree-types,
        max-quota-per-period: max-quota,
        sustainability-rating: sustainability-rating,
        lease-price-per-acre: lease-price-per-acre,
        is-available: true,
        created-at: stacks-block-height,
        total-leases: u0
      }
    )
    
    (var-set next-parcel-id (+ parcel-id u1))
    (ok parcel-id)
  )
)

;; Create a new lease agreement
(define-public (create-lease 
  (parcel-id uint)
  (duration-blocks uint)
  (requested-quota uint)
)
  (let (
    (lease-id (var-get next-lease-id))
    (payment-info (try! (calculate-lease-payment parcel-id duration-blocks)))
    (parcel-data (unwrap! (map-get? forest-parcels { parcel-id: parcel-id }) ERR-INVALID-PARCEL))
  )
    ;; Validation checks
    (asserts! (get is-available parcel-data) ERR-PARCEL-NOT-AVAILABLE)
    (asserts! (and (>= duration-blocks MIN-LEASE-DURATION) (<= duration-blocks MAX-LEASE-DURATION)) ERR-INVALID-DURATION)
    (asserts! (<= requested-quota (get max-quota-per-period parcel-data)) ERR-QUOTA-EXCEEDED)
    
    ;; Transfer deposit to contract
    (try! (stx-transfer? (get deposit-required payment-info) tx-sender (as-contract tx-sender)))
    
    ;; Create lease agreement
    (map-set lease-agreements
      { lease-id: lease-id }
      {
        parcel-id: parcel-id,
        lessee: tx-sender,
        lessor: (get owner parcel-data),
        start-height: stacks-block-height,
        duration-blocks: duration-blocks,
        payment-amount: (get total-payment payment-info),
        quota-allocated: requested-quota,
        quota-used: u0,
        deposit-amount: (get deposit-required payment-info),
        status: "active",
        created-at: stacks-block-height,
        environmental-score: u0
      }
    )
    
    ;; Set access permissions
    (map-set access-permissions
      { lessee: tx-sender, parcel-id: parcel-id }
      {
        lease-id: lease-id,
        expires-at: (+ stacks-block-height duration-blocks),
        quota-remaining: requested-quota
      }
    )
    
    ;; Initialize record count
    (map-set lease-record-counts { lease-id: lease-id } { count: u0 })
    
    ;; Update parcel lease count
    (map-set forest-parcels
      { parcel-id: parcel-id }
      (merge parcel-data { total-leases: (+ (get total-leases parcel-data) u1) })
    )
    
    (var-set next-lease-id (+ lease-id u1))
    (ok lease-id)
  )
)

;; Complete lease payment (pay remaining balance)
(define-public (complete-lease-payment (lease-id uint))
  (let (
    (lease-data (unwrap! (map-get? lease-agreements { lease-id: lease-id }) ERR-LEASE-NOT-FOUND))
    (remaining-payment (- (get payment-amount lease-data) (get deposit-amount lease-data)))
    (platform-fee (/ (* (get payment-amount lease-data) PLATFORM-FEE-RATE) u10000))
    (lessor-payment (- remaining-payment platform-fee))
  )
    (asserts! (is-eq tx-sender (get lessee lease-data)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status lease-data) "active") ERR-LEASE-EXPIRED)
    
    ;; Transfer payment to lessor
    (try! (stx-transfer? lessor-payment tx-sender (get lessor lease-data)))
    
    ;; Transfer platform fee
    (try! (stx-transfer? platform-fee tx-sender CONTRACT-OWNER))
    (var-set platform-fees-collected (+ (var-get platform-fees-collected) platform-fee))
    
    (ok true)
  )
)

;; Record harvesting activity
(define-public (record-harvest 
  (lease-id uint)
  (quantity uint)
  (tree-species (string-ascii 100))
  (environmental-impact uint)
  (compliance-notes (string-ascii 500))
)
  (let (
    (lease-data (unwrap! (map-get? lease-agreements { lease-id: lease-id }) ERR-LEASE-NOT-FOUND))
    (record-count-data (unwrap! (map-get? lease-record-counts { lease-id: lease-id }) ERR-LEASE-NOT-FOUND))
    (record-id (get count record-count-data))
    (new-quota-used (+ (get quota-used lease-data) quantity))
  )
    (asserts! (is-eq tx-sender (get lessee lease-data)) ERR-UNAUTHORIZED)
    (asserts! (is-lease-active lease-id) ERR-LEASE-EXPIRED)
    (asserts! (<= new-quota-used (get quota-allocated lease-data)) ERR-QUOTA-EXCEEDED)
    
    ;; Record the harvest
    (map-set harvesting-records
      { lease-id: lease-id, record-id: record-id }
      {
        harvest-date: stacks-block-height,
        quantity-harvested: quantity,
        tree-species: tree-species,
        environmental-impact: environmental-impact,
        compliance-notes: compliance-notes
      }
    )
    
    ;; Update lease data
    (map-set lease-agreements
      { lease-id: lease-id }
      (merge lease-data { 
        quota-used: new-quota-used,
        environmental-score: (+ (get environmental-score lease-data) environmental-impact)
      })
    )
    
    ;; Update record count
    (map-set lease-record-counts { lease-id: lease-id } { count: (+ record-id u1) })
    
    ;; Update access permissions
    (match (map-get? access-permissions { lessee: tx-sender, parcel-id: (get parcel-id lease-data) })
      access-data
      (map-set access-permissions
        { lessee: tx-sender, parcel-id: (get parcel-id lease-data) }
        (merge access-data { quota-remaining: (- (get quota-remaining access-data) quantity) })
      )
      false
    )
    
    (ok record-id)
  )
)

;; Terminate lease early (by lessor or lessee)
(define-public (terminate-lease (lease-id uint))
  (let (
    (lease-data (unwrap! (map-get? lease-agreements { lease-id: lease-id }) ERR-LEASE-NOT-FOUND))
  )
    (asserts! (or 
      (is-eq tx-sender (get lessee lease-data))
      (is-eq tx-sender (get lessor lease-data))
    ) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status lease-data) "active") ERR-LEASE-EXPIRED)
    
    ;; Update lease status
    (map-set lease-agreements
      { lease-id: lease-id }
      (merge lease-data { status: "terminated" })
    )
    
    ;; Remove access permissions
    (map-delete access-permissions { lessee: (get lessee lease-data), parcel-id: (get parcel-id lease-data) })
    
    ;; Return unused deposit (simplified logic)
    (let (
      (usage-ratio (/ (get quota-used lease-data) (get quota-allocated lease-data)))
      (refund-amount (- (get deposit-amount lease-data) (* (get deposit-amount lease-data) usage-ratio)))
    )
      (and (> refund-amount u0)
        (try! (as-contract (stx-transfer? refund-amount tx-sender (get lessee lease-data))))
      )
    )
    
    (ok true)
  )
)

;; Update parcel availability status (lessor only)
(define-public (update-parcel-availability (parcel-id uint) (is-available bool))
  (let (
    (parcel-data (unwrap! (map-get? forest-parcels { parcel-id: parcel-id }) ERR-INVALID-PARCEL))
  )
    (asserts! (is-eq tx-sender (get owner parcel-data)) ERR-UNAUTHORIZED)
    
    (map-set forest-parcels
      { parcel-id: parcel-id }
      (merge parcel-data { is-available: is-available })
    )
    
    (ok true)
  )
)

;; Withdraw platform fees (contract owner only)
(define-public (withdraw-platform-fees (amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (<= amount (var-get platform-fees-collected)) ERR-INSUFFICIENT-PAYMENT)
    
    (try! (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER)))
    (var-set platform-fees-collected (- (var-get platform-fees-collected) amount))
    
    (ok amount)
  )
)

