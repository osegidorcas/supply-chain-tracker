;; Product Registry Smart Contract
;; Register and track products from manufacturing to delivery with comprehensive audit trails

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-parameters (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-invalid-status (err u105))
(define-constant err-product-recalled (err u106))
(define-constant max-batch-size u10000)
(define-constant max-supply-chain-steps u50)

;; data structures
(define-map products (string-ascii 64) {
    manufacturer: principal,
    product-name: (string-ascii 100),
    product-category: (string-ascii 50),
    manufacturing-date: uint,
    expiry-date: (optional uint),
    batch-number: (string-ascii 32),
    sku: (string-ascii 32),
    description: (string-ascii 500),
    weight: uint,
    dimensions: (string-ascii 50),
    current-owner: principal,
    current-location: (string-ascii 100),
    status: (string-ascii 20), ;; "manufactured", "in-transit", "delivered", "recalled", "disposed"
    quality-grade: (string-ascii 10), ;; "A", "B", "C", "REJECTED"
    created-at: uint,
    last-updated: uint
})

(define-map supply-chain-events uint {
    product-id: (string-ascii 64),
    event-type: (string-ascii 30), ;; "manufactured", "quality-check", "shipped", "received", "delivered"
    timestamp: uint,
    location: (string-ascii 100),
    handler: principal,
    previous-owner: (optional principal),
    new-owner: principal,
    notes: (optional (string-ascii 200)),
    quality-score: (optional uint), ;; 0-100 quality rating
    temperature: (optional int),
    humidity: (optional uint)
})

(define-map batch-registry (string-ascii 32) {
    manufacturer: principal,
    product-category: (string-ascii 50),
    batch-size: uint,
    manufacturing-date: uint,
    quality-certification: (string-ascii 100),
    products-in-batch: (list 100 (string-ascii 64)),
    batch-status: (string-ascii 20),
    created-at: uint
})

(define-map manufacturer-profiles principal {
    company-name: (string-ascii 100),
    registration-number: (string-ascii 50),
    country: (string-ascii 30),
    certifications: (list 10 (string-ascii 50)),
    reputation-score: uint, ;; 0-1000 reputation points
    total-products: uint,
    verified-products: uint,
    recalled-products: uint,
    is-verified: bool,
    created-at: uint
})

(define-map product-certifications (string-ascii 64) {
    iso-certified: bool,
    organic-certified: bool,
    fair-trade: bool,
    certifying-body: (optional (string-ascii 100)),
    certification-date: (optional uint),
    certification-expiry: (optional uint),
    certificate-hash: (optional (string-ascii 64))
})

;; data vars
(define-data-var next-event-id uint u1)
(define-data-var total-products uint u0)
(define-data-var total-manufacturers uint u0)
(define-data-var contract-paused bool false)

;; private functions
(define-private (is-valid-status (status (string-ascii 20)))
    (or (is-eq status "manufactured")
        (is-eq status "in-transit")
        (is-eq status "delivered")
        (is-eq status "recalled")
        (is-eq status "disposed")))

(define-private (is-valid-quality-grade (grade (string-ascii 10)))
    (or (is-eq grade "A") (is-eq grade "B") (is-eq grade "C") (is-eq grade "REJECTED")))

(define-private (can-update-product (product-id (string-ascii 64)) (caller principal))
    (let ((product-data (unwrap! (map-get? products product-id) false)))
        (or (is-eq caller (get manufacturer product-data))
            (is-eq caller (get current-owner product-data))
            (is-eq caller contract-owner))))

(define-private (update-manufacturer-stats (manufacturer principal) (verified bool))
    (let ((profile (default-to 
                    {company-name: "", registration-number: "", country: "", 
                     certifications: (list), reputation-score: u500, total-products: u0, 
                     verified-products: u0, recalled-products: u0, is-verified: false, created-at: u0} 
                    (map-get? manufacturer-profiles manufacturer))))
        (map-set manufacturer-profiles manufacturer (merge profile {
            total-products: (+ (get total-products profile) u1),
            verified-products: (if verified (+ (get verified-products profile) u1) (get verified-products profile))
        }))))

(define-private (add-supply-chain-event (product-id (string-ascii 64)) (event-type (string-ascii 30)) 
                                       (location (string-ascii 100)) (new-owner principal) 
                                       (notes (optional (string-ascii 200))))
    (let ((event-id (var-get next-event-id))
          (product-data (unwrap! (map-get? products product-id) (err u404))))
        (map-set supply-chain-events event-id {
            product-id: product-id,
            event-type: event-type,
            timestamp: stacks-block-height,
            location: location,
            handler: tx-sender,
            previous-owner: (some (get current-owner product-data)),
            new-owner: new-owner,
            notes: notes,
            quality-score: none,
            temperature: none,
            humidity: none
        })
        (var-set next-event-id (+ event-id u1))
        (ok event-id)))

;; public functions
(define-public (register-manufacturer (company-name (string-ascii 100)) (registration-number (string-ascii 50)) 
                                    (country (string-ascii 30)) (certifications (list 10 (string-ascii 50))))
    (begin
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (is-none (map-get? manufacturer-profiles tx-sender)) err-already-exists)
        
        (map-set manufacturer-profiles tx-sender {
            company-name: company-name,
            registration-number: registration-number,
            country: country,
            certifications: certifications,
            reputation-score: u500, ;; Start with neutral reputation
            total-products: u0,
            verified-products: u0,
            recalled-products: u0,
            is-verified: false,
            created-at: stacks-block-height
        })
        
        (var-set total-manufacturers (+ (var-get total-manufacturers) u1))
        (ok true)))

(define-public (register-product (product-id (string-ascii 64)) (product-name (string-ascii 100)) 
                                (product-category (string-ascii 50)) (expiry-date (optional uint))
                                (batch-number (string-ascii 32)) (sku (string-ascii 32)) 
                                (description (string-ascii 500)) (weight uint) (dimensions (string-ascii 50)))
    (begin
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (is-none (map-get? products product-id)) err-already-exists)
        (asserts! (is-some (map-get? manufacturer-profiles tx-sender)) err-unauthorized)
        (asserts! (> (len product-id) u0) err-invalid-parameters)
        (asserts! (> weight u0) err-invalid-parameters)
        
        ;; Register the product
        (map-set products product-id {
            manufacturer: tx-sender,
            product-name: product-name,
            product-category: product-category,
            manufacturing-date: stacks-block-height,
            expiry-date: expiry-date,
            batch-number: batch-number,
            sku: sku,
            description: description,
            weight: weight,
            dimensions: dimensions,
            current-owner: tx-sender,
            current-location: "Manufacturing Facility",
            status: "manufactured",
            quality-grade: "A", ;; Default to highest quality
            created-at: stacks-block-height,
            last-updated: stacks-block-height
        })
        
        ;; Add initial supply chain event
        (try! (add-supply-chain-event product-id "manufactured" "Manufacturing Facility" tx-sender 
                                     (some "Product manufactured and registered")))
        
        ;; Update manufacturer statistics
        (try! (update-manufacturer-stats tx-sender true))
        
        (var-set total-products (+ (var-get total-products) u1))
        (ok true)))

(define-public (update-product-location (product-id (string-ascii 64)) (new-location (string-ascii 100)) 
                                       (event-type (string-ascii 30)) (notes (optional (string-ascii 200))))
    (let ((product-data (unwrap! (map-get? products product-id) err-not-found)))
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (can-update-product product-id tx-sender) err-unauthorized)
        (asserts! (not (is-eq (get status product-data) "recalled")) err-product-recalled)
        
        ;; Update product location
        (map-set products product-id (merge product-data {
            current-location: new-location,
            last-updated: stacks-block-height
        }))
        
        ;; Add supply chain event
        (try! (add-supply-chain-event product-id event-type new-location (get current-owner product-data) notes))
        
        (ok true)))

(define-public (transfer-ownership (product-id (string-ascii 64)) (new-owner principal) 
                                  (new-location (string-ascii 100)) (notes (optional (string-ascii 200))))
    (let ((product-data (unwrap! (map-get? products product-id) err-not-found)))
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (is-eq tx-sender (get current-owner product-data)) err-unauthorized)
        (asserts! (not (is-eq (get status product-data) "recalled")) err-product-recalled)
        
        ;; Transfer ownership
        (map-set products product-id (merge product-data {
            current-owner: new-owner,
            current-location: new-location,
            status: "in-transit",
            last-updated: stacks-block-height
        }))
        
        ;; Add supply chain event
        (try! (add-supply-chain-event product-id "transferred" new-location new-owner notes))
        
        (ok true)))

(define-public (update-product-status (product-id (string-ascii 64)) (new-status (string-ascii 20)) 
                                     (quality-grade (string-ascii 10)))
    (let ((product-data (unwrap! (map-get? products product-id) err-not-found)))
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (can-update-product product-id tx-sender) err-unauthorized)
        (asserts! (is-valid-status new-status) err-invalid-status)
        (asserts! (is-valid-quality-grade quality-grade) err-invalid-parameters)
        
        ;; Update product status and quality
        (map-set products product-id (merge product-data {
            status: new-status,
            quality-grade: quality-grade,
            last-updated: stacks-block-height
        }))
        
        ;; Add supply chain event
        (try! (add-supply-chain-event product-id "status-update" (get current-location product-data) 
                                     (get current-owner product-data) 
                                     (some (concat "Status: " (concat new-status ", Quality: " quality-grade)))))
        
        (ok true)))

(define-public (recall-product (product-id (string-ascii 64)) (recall-reason (string-ascii 200)))
    (let ((product-data (unwrap! (map-get? products product-id) err-not-found)))
        (asserts! (is-eq tx-sender (get manufacturer product-data)) err-unauthorized)
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        
        ;; Mark product as recalled
        (map-set products product-id (merge product-data {
            status: "recalled",
            last-updated: stacks-block-height
        }))
        
        ;; Add supply chain event
        (try! (add-supply-chain-event product-id "recalled" (get current-location product-data) 
                                     (get current-owner product-data) (some recall-reason)))
        
        ;; Update manufacturer statistics
        (let ((profile (unwrap! (map-get? manufacturer-profiles tx-sender) err-not-found)))
            (map-set manufacturer-profiles tx-sender (merge profile {
                recalled-products: (+ (get recalled-products profile) u1),
                reputation-score: (if (> (get reputation-score profile) u50) 
                                    (- (get reputation-score profile) u50) u0)
            })))
        
        (ok true)))

(define-public (add-product-certification (product-id (string-ascii 64)) (iso-cert bool) (organic-cert bool) 
                                        (fair-trade bool) (certifying-body (string-ascii 100)) 
                                        (cert-date uint) (cert-expiry uint) (cert-hash (string-ascii 64)))
    (let ((product-data (unwrap! (map-get? products product-id) err-not-found)))
        (asserts! (is-eq tx-sender (get manufacturer product-data)) err-unauthorized)
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        
        (map-set product-certifications product-id {
            iso-certified: iso-cert,
            organic-certified: organic-cert,
            fair-trade: fair-trade,
            certifying-body: (some certifying-body),
            certification-date: (some cert-date),
            certification-expiry: (some cert-expiry),
            certificate-hash: (some cert-hash)
        })
        
        (ok true)))

(define-public (emergency-pause (paused bool))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused paused)
        (ok paused)))

;; read-only functions
(define-read-only (get-product-details (product-id (string-ascii 64)))
    (map-get? products product-id))

(define-read-only (get-manufacturer-profile (manufacturer principal))
    (map-get? manufacturer-profiles manufacturer))

(define-read-only (get-supply-chain-event (event-id uint))
    (map-get? supply-chain-events event-id))

(define-read-only (get-batch-info (batch-number (string-ascii 32)))
    (map-get? batch-registry batch-number))

(define-read-only (get-product-certifications (product-id (string-ascii 64)))
    (map-get? product-certifications product-id))

(define-read-only (get-contract-stats)
    {
        total-products: (var-get total-products),
        total-manufacturers: (var-get total-manufacturers),
        next-event-id: (var-get next-event-id),
        contract-paused: (var-get contract-paused)
    })

(define-read-only (is-product-recalled (product-id (string-ascii 64)))
    (match (map-get? products product-id)
        product-data (is-eq (get status product-data) "recalled")
        false))

(define-read-only (get-product-supply-chain (product-id (string-ascii 64)))
    ;; In a full implementation, this would return a list of all events for the product
    ;; For simplicity, returning basic product info
    (map-get? products product-id))

