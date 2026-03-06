;; Worker Payment Wallet Smart Contract
;; A crypto-backed micropayment system for daily workers

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-already-registered (err u101))
(define-constant err-not-registered (err u102))
(define-constant err-insufficient-balance (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-payment-failed (err u105))
(define-constant err-no-pending-payment (err u106))
(define-constant err-payment-not-due (err u107))
(define-constant err-worker-not-found (err u108))
(define-constant err-employer-not-found (err u109))
(define-constant err-invalid-withdrawal (err u110))
(define-constant err-transfer-failed (err u111))
(define-constant err-pool-exists (err u112))
(define-constant err-pool-not-found (err u113))
(define-constant min-payment-amount u1000)
(define-constant max-batch-size u50)

;; Data Variables
(define-data-var total-workers uint u0)
(define-data-var total-employers uint u0)
(define-data-var total-payments-processed uint u0)
(define-data-var total-amount-distributed uint u0)
(define-data-var contract-paused bool false)

;; Worker Profile Structure
(define-map workers
  principal
  {
    balance: uint,
    total-earned: uint,
    total-withdrawn: uint,
    payment-count: uint,
    registered-at: uint,
    is-active: bool,
    last-payment-block: uint
  }
)

;; Employer Pool Structure
(define-map employer-pools
  principal
  {
    pool-balance: uint,
    total-deposited: uint,
    total-paid-out: uint,
    workers-paid: uint,
    created-at: uint,
    is-active: bool
  }
)

;; Payment History Records
(define-map payment-history
  { payment-id: uint }
  {
    employer: principal,
    worker: principal,
    amount: uint,
    timestamp: uint,
    payment-type: (string-ascii 20)
  }
)

;; Scheduled Payments
(define-map scheduled-payments
  { schedule-id: uint }
  {
    employer: principal,
    worker: principal,
    amount: uint,
    release-block: uint,
    is-executed: bool,
    created-at: uint
  }
)

;; Worker Employment Records
(define-map worker-employers
  { worker: principal, employer: principal }
  {
    total-received: uint,
    payment-count: uint,
    first-payment: uint,
    last-payment: uint
  }
)

;; Payment ID tracking
(define-data-var next-payment-id uint u1)
(define-data-var next-schedule-id uint u1)

;; Helper Functions
(define-private (is-worker-registered (worker principal))
  (is-some (map-get? workers worker))
)

(define-private (is-employer-registered (employer principal))
  (is-some (map-get? employer-pools employer))
)

(define-private (increment-payment-id)
  (let ((current-id (var-get next-payment-id)))
    (var-set next-payment-id (+ current-id u1))
    current-id
  )
)

(define-private (increment-schedule-id)
  (let ((current-id (var-get next-schedule-id)))
    (var-set next-schedule-id (+ current-id u1))
    current-id
  )
)

;; Public Functions

;; Register as a worker
(define-public (register-worker)
  (let ((worker tx-sender))
    (asserts! (not (is-worker-registered worker)) err-already-registered)
    (map-set workers worker {
      balance: u0,
      total-earned: u0,
      total-withdrawn: u0,
      payment-count: u0,
      registered-at: stacks-block-height,
      is-active: true,
      last-payment-block: u0
    })
    (var-set total-workers (+ (var-get total-workers) u1))
    (ok true)
  )
)

;; Create employer payment pool
(define-public (create-employer-pool)
  (let ((employer tx-sender))
    (asserts! (not (is-employer-registered employer)) err-pool-exists)
    (map-set employer-pools employer {
      pool-balance: u0,
      total-deposited: u0,
      total-paid-out: u0,
      workers-paid: u0,
      created-at: stacks-block-height,
      is-active: true
    })
    (var-set total-employers (+ (var-get total-employers) u1))
    (ok true)
  )
)

;; Deposit funds into employer pool
(define-public (deposit-funds (amount uint))
  (let 
    (
      (employer tx-sender)
      (pool-data (unwrap! (map-get? employer-pools employer) err-pool-not-found))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (map-set employer-pools employer
      (merge pool-data {
        pool-balance: (+ (get pool-balance pool-data) amount),
        total-deposited: (+ (get total-deposited pool-data) amount)
      })
    )
    (ok true)
  )
)

;; Pay a single worker
(define-public (pay-worker (worker principal) (amount uint))
  (let
    (
      (employer tx-sender)
      (pool-data (unwrap! (map-get? employer-pools employer) err-employer-not-found))
      (worker-data (unwrap! (map-get? workers worker) err-worker-not-found))
      (payment-id (increment-payment-id))
    )
    (asserts! (>= amount min-payment-amount) err-invalid-amount)
    (asserts! (>= (get pool-balance pool-data) amount) err-insufficient-balance)
    (asserts! (get is-active worker-data) err-not-authorized)
    
    ;; Update employer pool
    (map-set employer-pools employer
      (merge pool-data {
        pool-balance: (- (get pool-balance pool-data) amount),
        total-paid-out: (+ (get total-paid-out pool-data) amount),
        workers-paid: (+ (get workers-paid pool-data) u1)
      })
    )
    
    ;; Update worker balance
    (map-set workers worker
      (merge worker-data {
        balance: (+ (get balance worker-data) amount),
        total-earned: (+ (get total-earned worker-data) amount),
        payment-count: (+ (get payment-count worker-data) u1),
        last-payment-block: stacks-block-height
      })
    )
    
    ;; Record payment history
    (map-set payment-history
      { payment-id: payment-id }
      {
        employer: employer,
        worker: worker,
        amount: amount,
        timestamp: stacks-block-height,
        payment-type: "direct-payment"
      }
    )
    
    ;; Update worker-employer relationship
    (match (map-get? worker-employers { worker: worker, employer: employer })
      existing-relation
        (map-set worker-employers
          { worker: worker, employer: employer }
          (merge existing-relation {
            total-received: (+ (get total-received existing-relation) amount),
            payment-count: (+ (get payment-count existing-relation) u1),
            last-payment: stacks-block-height
          })
        )
      (map-set worker-employers
        { worker: worker, employer: employer }
        {
          total-received: amount,
          payment-count: u1,
          first-payment: stacks-block-height,
          last-payment: stacks-block-height
        }
      )
    )
    
    ;; Update global stats
    (var-set total-payments-processed (+ (var-get total-payments-processed) u1))
    (var-set total-amount-distributed (+ (var-get total-amount-distributed) amount))
    
    (ok payment-id)
  )
)

;; Withdraw worker earnings
(define-public (withdraw-earnings (amount uint))
  (let
    (
      (worker tx-sender)
      (worker-data (unwrap! (map-get? workers worker) err-not-registered))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= (get balance worker-data) amount) err-insufficient-balance)
    
    ;; Transfer funds from contract to worker
    (try! (as-contract (stx-transfer? amount tx-sender worker)))
    
    ;; Update worker data
    (map-set workers worker
      (merge worker-data {
        balance: (- (get balance worker-data) amount),
        total-withdrawn: (+ (get total-withdrawn worker-data) amount)
      })
    )
    
    (ok true)
  )
)

;; Schedule a future payment
(define-public (schedule-payment (worker principal) (amount uint) (release-block uint))
  (let
    (
      (employer tx-sender)
      (pool-data (unwrap! (map-get? employer-pools employer) err-employer-not-found))
      (schedule-id (increment-schedule-id))
    )
    (asserts! (is-worker-registered worker) err-worker-not-found)
    (asserts! (>= amount min-payment-amount) err-invalid-amount)
    (asserts! (> release-block stacks-block-height) err-invalid-amount)
    (asserts! (>= (get pool-balance pool-data) amount) err-insufficient-balance)
    
    (map-set scheduled-payments
      { schedule-id: schedule-id }
      {
        employer: employer,
        worker: worker,
        amount: amount,
        release-block: release-block,
        is-executed: false,
        created-at: stacks-block-height
      }
    )
    
    (ok schedule-id)
  )
)

;; Execute a scheduled payment
(define-public (execute-scheduled-payment (schedule-id uint))
  (let
    (
      (schedule-data (unwrap! (map-get? scheduled-payments { schedule-id: schedule-id }) err-no-pending-payment))
      (employer (get employer schedule-data))
      (worker (get worker schedule-data))
      (amount (get amount schedule-data))
    )
    (asserts! (not (get is-executed schedule-data)) err-payment-failed)
    (asserts! (>= stacks-block-height (get release-block schedule-data)) err-payment-not-due)
    (asserts! (or (is-eq tx-sender employer) (is-eq tx-sender worker)) err-not-authorized)
    
    ;; Mark as executed
    (map-set scheduled-payments
      { schedule-id: schedule-id }
      (merge schedule-data { is-executed: true })
    )
    
    ;; Execute the payment
    (try! (pay-worker worker amount))
    
    (ok true)
  )
)

;; Deactivate worker account
(define-public (deactivate-worker)
  (let
    (
      (worker tx-sender)
      (worker-data (unwrap! (map-get? workers worker) err-not-registered))
    )
    (map-set workers worker
      (merge worker-data { is-active: false })
    )
    (ok true)
  )
)

;; Reactivate worker account
(define-public (reactivate-worker)
  (let
    (
      (worker tx-sender)
      (worker-data (unwrap! (map-get? workers worker) err-not-registered))
    )
    (map-set workers worker
      (merge worker-data { is-active: true })
    )
    (ok true)
  )
)

;; Emergency withdraw for employer
(define-public (emergency-withdraw-employer (amount uint))
  (let
    (
      (employer tx-sender)
      (pool-data (unwrap! (map-get? employer-pools employer) err-employer-not-found))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= (get pool-balance pool-data) amount) err-insufficient-balance)
    
    ;; Transfer funds back to employer
    (try! (as-contract (stx-transfer? amount tx-sender employer)))
    
    ;; Update pool balance
    (map-set employer-pools employer
      (merge pool-data {
        pool-balance: (- (get pool-balance pool-data) amount)
      })
    )
    
    (ok true)
  )
)

;; Read-Only Functions

;; Get worker balance and info
(define-read-only (get-worker-info (worker principal))
  (map-get? workers worker)
)

;; Get worker balance only
(define-read-only (get-worker-balance (worker principal))
  (match (map-get? workers worker)
    worker-data (ok (get balance worker-data))
    err-worker-not-found
  )
)

;; Get employer pool info
(define-read-only (get-employer-pool (employer principal))
  (map-get? employer-pools employer)
)

;; Get employer pool balance
(define-read-only (get-employer-balance (employer principal))
  (match (map-get? employer-pools employer)
    pool-data (ok (get pool-balance pool-data))
    err-employer-not-found
  )
)

;; Get payment history by ID
(define-read-only (get-payment-record (payment-id uint))
  (map-get? payment-history { payment-id: payment-id })
)

;; Get scheduled payment details
(define-read-only (get-scheduled-payment (schedule-id uint))
  (map-get? scheduled-payments { schedule-id: schedule-id })
)

;; Get worker-employer relationship
(define-read-only (get-worker-employer-stats (worker principal) (employer principal))
  (map-get? worker-employers { worker: worker, employer: employer })
)

;; Get total workers registered
(define-read-only (get-total-workers)
  (ok (var-get total-workers))
)

;; Get total employers registered
(define-read-only (get-total-employers)
  (ok (var-get total-employers))
)

;; Get total payments processed
(define-read-only (get-total-payments)
  (ok (var-get total-payments-processed))
)

;; Get total amount distributed
(define-read-only (get-total-distributed)
  (ok (var-get total-amount-distributed))
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  (ok {
    total-workers: (var-get total-workers),
    total-employers: (var-get total-employers),
    total-payments: (var-get total-payments-processed),
    total-distributed: (var-get total-amount-distributed),
    contract-paused: (var-get contract-paused)
  })
)

;; Check if worker is registered
(define-read-only (is-registered-worker (worker principal))
  (ok (is-worker-registered worker))
)

;; Check if employer is registered
(define-read-only (is-registered-employer (employer principal))
  (ok (is-employer-registered employer))
)

;; Get next payment ID
(define-read-only (get-next-payment-id)
  (ok (var-get next-payment-id))
)

;; Get next schedule ID
(define-read-only (get-next-schedule-id)
  (ok (var-get next-schedule-id))
)

;; title: worker-payment-wallet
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

