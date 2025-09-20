;; Authenticity Verification Smart Contract
;; Verify product authenticity and prevent counterfeiting

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-invalid-parameters (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-already-verified (err u205))
(define-constant err-verification-failed (err u206))
(define-constant max-verification-attempts u10)

;; data structures  
(define-map authenticity-tokens (string-ascii 64) {
    product-id: (string-ascii 64),
    manufacturer: principal,
    token-hash: (string-ascii 64),
    qr-code: (string-ascii 200),
    nfc-data: (string-ascii 100),
    created-at: uint,
    is-active: bool,
    verification-count: uint,
    last-verified: (optional uint)
})

(define-map verification-records uint {
    product-id: (string-ascii 64),
    verifier: principal,
    verification-method: (string-ascii 20), ;; "qr", "nfc", "manual"
    result: bool, ;; true = authentic, false = counterfeit
    location: (optional (string-ascii 100)),
    timestamp: uint,
    notes: (optional (string-ascii 200))
})

(define-map manufacturer-reputation principal {
    total-products: uint,
    verified-authentic: uint,
    reported-counterfeit: uint,
    reputation-score: uint, ;; 0-1000
    is-verified-manufacturer: bool,
    last-updated: uint
})

(define-map counterfeit-reports uint {
    product-id: (string-ascii 64),
    reporter: principal,
    report-type: (string-ascii 30), ;; "suspected", "confirmed"
    description: (string-ascii 300),
    evidence-hash: (optional (string-ascii 64)),
    status: (string-ascii 20), ;; "pending", "investigating", "confirmed", "dismissed"
    created-at: uint,
    resolved-at: (optional uint)
})

(define-map consumer-verifications principal {
    total-verifications: uint,
    successful-verifications: uint,
    reported-counterfeits: uint,
    reputation-score: uint,
    joined-at: uint
})

;; data vars
(define-data-var next-verification-id uint u1)
(define-data-var next-report-id uint u1)
(define-data-var total-authenticity-tokens uint u0)
(define-data-var total-verifications uint u0)
(define-data-var total-counterfeit-reports uint u0)
(define-data-var contract-active bool true)

;; private functions
(define-private (generate-token-hash (product-id (string-ascii 64)) (manufacturer principal))
    ;; Simplified hash generation - in production would use proper cryptographic hash
    (concat product-id (concat "-" (unwrap-panic (principal-to-string manufacturer)))))

(define-private (update-manufacturer-reputation (manufacturer principal) (is-authentic bool))
    (let ((current-rep (default-to 
                        {total-products: u0, verified-authentic: u0, reported-counterfeit: u0, 
                         reputation-score: u500, is-verified-manufacturer: false, last-updated: u0} 
                        (map-get? manufacturer-reputation manufacturer))))
        (map-set manufacturer-reputation manufacturer (merge current-rep {
            total-products: (+ (get total-products current-rep) u1),
            verified-authentic: (if is-authentic 
                                  (+ (get verified-authentic current-rep) u1) 
                                  (get verified-authentic current-rep)),
            reported-counterfeit: (if is-authentic 
                                   (get reported-counterfeit current-rep)
                                   (+ (get reported-counterfeit current-rep) u1)),
            reputation-score: (if is-authentic 
                               (min (+ (get reputation-score current-rep) u10) u1000)
                               (max (- (get reputation-score current-rep) u50) u0)),
            last-updated: stacks-block-height
        }))))

(define-private (is-valid-verification-method (method (string-ascii 20)))
    (or (is-eq method "qr") (is-eq method "nfc") (is-eq method "manual")))

;; public functions
(define-public (create-authenticity-token (product-id (string-ascii 64)) (qr-code (string-ascii 200)) 
                                         (nfc-data (string-ascii 100)))
    (let ((token-hash (generate-token-hash product-id tx-sender)))
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (is-none (map-get? authenticity-tokens product-id)) err-already-exists)
        (asserts! (> (len product-id) u0) err-invalid-parameters)
        
        (map-set authenticity-tokens product-id {
            product-id: product-id,
            manufacturer: tx-sender,
            token-hash: token-hash,
            qr-code: qr-code,
            nfc-data: nfc-data,
            created-at: stacks-block-height,
            is-active: true,
            verification-count: u0,
            last-verified: none
        })
        
        (var-set total-authenticity-tokens (+ (var-get total-authenticity-tokens) u1))
        (ok token-hash)))

(define-public (verify-product-authenticity (product-id (string-ascii 64)) (verification-method (string-ascii 20))
                                           (provided-hash (string-ascii 64)) (location (optional (string-ascii 100))))
    (let ((token-data (unwrap! (map-get? authenticity-tokens product-id) err-not-found))
          (verification-id (var-get next-verification-id))
          (is-authentic (is-eq (get token-hash token-data) provided-hash)))
        
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (get is-active token-data) err-unauthorized)
        (asserts! (is-valid-verification-method verification-method) err-invalid-parameters)
        
        ;; Record verification
        (map-set verification-records verification-id {
            product-id: product-id,
            verifier: tx-sender,
            verification-method: verification-method,
            result: is-authentic,
            location: location,
            timestamp: stacks-block-height,
            notes: none
        })
        
        ;; Update token verification count
        (map-set authenticity-tokens product-id (merge token-data {
            verification-count: (+ (get verification-count token-data) u1),
            last-verified: (some stacks-block-height)
        }))
        
        ;; Update manufacturer reputation
        (try! (update-manufacturer-reputation (get manufacturer token-data) is-authentic))
        
        (var-set next-verification-id (+ verification-id u1))
        (var-set total-verifications (+ (var-get total-verifications) u1))
        
        (ok is-authentic)))

(define-public (report-counterfeit (product-id (string-ascii 64)) (description (string-ascii 300))
                                  (evidence-hash (optional (string-ascii 64))))
    (let ((report-id (var-get next-report-id)))
        (asserts! (var-get contract-active) err-unauthorized)
        (asserts! (> (len product-id) u0) err-invalid-parameters)
        
        (map-set counterfeit-reports report-id {
            product-id: product-id,
            reporter: tx-sender,
            report-type: "suspected",
            description: description,
            evidence-hash: evidence-hash,
            status: "pending",
            created-at: stacks-block-height,
            resolved-at: none
        })
        
        (var-set next-report-id (+ report-id u1))
        (var-set total-counterfeit-reports (+ (var-get total-counterfeit-reports) u1))
        
        (ok report-id)))

;; read-only functions
(define-read-only (get-authenticity-token (product-id (string-ascii 64)))
    (map-get? authenticity-tokens product-id))

(define-read-only (get-verification-record (verification-id uint))
    (map-get? verification-records verification-id))

(define-read-only (get-manufacturer-reputation (manufacturer principal))
    (map-get? manufacturer-reputation manufacturer))

(define-read-only (get-counterfeit-report (report-id uint))
    (map-get? counterfeit-reports report-id))

(define-read-only (get-contract-stats)
    {
        total-authenticity-tokens: (var-get total-authenticity-tokens),
        total-verifications: (var-get total-verifications),
        total-counterfeit-reports: (var-get total-counterfeit-reports),
        contract-active: (var-get contract-active)
    })

