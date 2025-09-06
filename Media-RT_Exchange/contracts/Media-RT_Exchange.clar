;; Media Rights Trading Exchange Smart Contract
;; Allows minting, trading, and managing media rights as NFTs

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-token-owner (err u101))
(define-constant err-listing-not-found (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-token-not-found (err u104))
(define-constant err-listing-expired (err u105))
(define-constant err-invalid-price (err u106))
(define-constant err-royalty-too-high (err u107))
(define-constant err-unauthorized (err u108))
(define-constant err-token-exists (err u109))
(define-constant err-invalid-duration (err u110))

;; Data Variables
(define-data-var last-token-id uint u0)
(define-data-var platform-fee-rate uint u250) ;; 2.5% platform fee (250/10000)
(define-data-var listing-counter uint u0)

;; NFT Definition
(define-non-fungible-token media-rights uint)

;; Data Maps
(define-map tokens 
  uint
  { 
    owner: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    media-type: (string-ascii 20),
    creator: principal,
    royalty-percentage: uint,
    metadata-uri: (optional (string-ascii 200))
  }
)

(define-map listings
  uint
  {
    token-id: uint,
    seller: principal,
    price: uint,
    listing-id: uint,
    duration-blocks: uint,
    start-burn-height: uint,
    active: bool
  }
)

(define-map royalties
  uint
  { 
    creator: principal,
    percentage: uint 
  }
)

;; Helper Functions
(define-private (get-burn-block-height)
  burn-block-height
)

(define-private (is-token-owner (token-id uint) (user principal))
  (is-eq (unwrap! (nft-get-owner? media-rights token-id) false) user)
)

(define-private (calculate-royalty (price uint) (royalty-percentage uint))
  (/ (* price royalty-percentage) u10000)
)

(define-private (calculate-platform-fee (price uint))
  (/ (* price (var-get platform-fee-rate)) u10000)
)

(define-private (is-listing-expired (listing-data (tuple (token-id uint) (seller principal) (price uint) (listing-id uint) (duration-blocks uint) (start-burn-height uint) (active bool))))
  (> (get-burn-block-height) (+ (get start-burn-height listing-data) (get duration-blocks listing-data)))
)

;; Public Functions

;; Mint a new media rights token
(define-public (mint-media-rights 
  (title (string-ascii 100))
  (description (string-ascii 500))
  (media-type (string-ascii 20))
  (royalty-percentage uint)
  (metadata-uri (optional (string-ascii 200)))
)
  (let
    (
      (token-id (+ (var-get last-token-id) u1))
    )
    (asserts! (<= royalty-percentage u1000) err-royalty-too-high) ;; Max 10% royalty
    
    ;; Mint the NFT
    (try! (nft-mint? media-rights token-id tx-sender))
    
    ;; Store token metadata
    (map-set tokens
      token-id
      {
        owner: tx-sender,
        title: title,
        description: description,
        media-type: media-type,
        creator: tx-sender,
        royalty-percentage: royalty-percentage,
        metadata-uri: metadata-uri
      }
    )
    
    ;; Set royalty info
    (map-set royalties
      token-id
      {
        creator: tx-sender,
        percentage: royalty-percentage
      }
    )
    
    ;; Update last token ID
    (var-set last-token-id token-id)
    
    (ok token-id)
  )
)

;; List a token for sale
(define-public (list-token (token-id uint) (price uint) (duration-blocks uint))
  (let
    (
      (listing-id (+ (var-get listing-counter) u1))
      (current-burn-height (get-burn-block-height))
    )
    (asserts! (is-token-owner token-id tx-sender) err-not-token-owner)
    (asserts! (> price u0) err-invalid-price)
    (asserts! (> duration-blocks u0) err-invalid-duration)
    
    (map-set listings
      listing-id
      {
        token-id: token-id,
        seller: tx-sender,
        price: price,
        listing-id: listing-id,
        duration-blocks: duration-blocks,
        start-burn-height: current-burn-height,
        active: true
      }
    )
    
    (var-set listing-counter listing-id)
    (ok listing-id)
  )
)

;; Cancel a listing
(define-public (cancel-listing (listing-id uint))
  (let
    (
      (listing (unwrap! (map-get? listings listing-id) err-listing-not-found))
    )
    (asserts! (is-eq (get seller listing) tx-sender) err-unauthorized)
    (asserts! (get active listing) err-listing-not-found)
    
    (map-set listings
      listing-id
      (merge listing { active: false })
    )
    
    (ok true)
  )
)

;; Buy a listed token
(define-public (buy-token (listing-id uint))
  (let
    (
      (listing (unwrap! (map-get? listings listing-id) err-listing-not-found))
      (token-id (get token-id listing))
      (price (get price listing))
      (seller (get seller listing))
      (royalty-info (unwrap! (map-get? royalties token-id) err-token-not-found))
      (creator (get creator royalty-info))
      (royalty-amount (calculate-royalty price (get percentage royalty-info)))
      (fee-amount (calculate-platform-fee price))
      (seller-amount (- (- price royalty-amount) fee-amount))
    )
    
    ;; Verify listing is active and not expired
    (asserts! (get active listing) err-listing-not-found)
    (asserts! (not (is-listing-expired listing)) err-listing-expired)
    (asserts! (not (is-eq tx-sender seller)) err-unauthorized)
    
    ;; Transfer the NFT
    (try! (nft-transfer? media-rights token-id seller tx-sender))
    
    ;; Transfer STX from buyer to seller
    (try! (stx-transfer? seller-amount tx-sender seller))
    
    ;; Pay royalties to creator (if different from seller)
    (if (not (is-eq creator seller))
      (try! (stx-transfer? royalty-amount tx-sender creator))
      true
    )
    
    ;; Pay platform fee to contract owner
    (try! (stx-transfer? fee-amount tx-sender contract-owner))
    
    ;; Update token owner in our mapping
    (match (map-get? tokens token-id)
      token-data (map-set tokens token-id (merge token-data { owner: tx-sender }))
      false
    )
    
    ;; Deactivate listing
    (map-set listings
      listing-id
      (merge listing { active: false })
    )
    
    (ok true)
  )
)

;; Transfer token to another user (direct transfer, not sale)
(define-public (transfer-token (token-id uint) (recipient principal))
  (begin
    (asserts! (is-token-owner token-id tx-sender) err-not-token-owner)
    
    ;; Transfer the NFT
    (try! (nft-transfer? media-rights token-id tx-sender recipient))
    
    ;; Update our mapping
    (match (map-get? tokens token-id)
      token-data (map-set tokens token-id (merge token-data { owner: recipient }))
      false
    )
    
    (ok true)
  )
)

;; Update platform fee (owner only)
(define-public (set-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u1000) err-royalty-too-high) ;; Max 10% platform fee
    (var-set platform-fee-rate new-fee)
    (ok true)
  )
)

;; Read-only Functions

;; Get token info
(define-read-only (get-token-info (token-id uint))
  (map-get? tokens token-id)
)

;; Get token owner using NFT function
(define-read-only (get-token-owner (token-id uint))
  (nft-get-owner? media-rights token-id)
)

;; Get listing info
(define-read-only (get-listing-info (listing-id uint))
  (map-get? listings listing-id)
)

;; Get royalty info
(define-read-only (get-royalty-info (token-id uint))
  (map-get? royalties token-id)
)

;; Get last token ID
(define-read-only (get-last-token-id)
  (var-get last-token-id)
)

;; Get current listing counter
(define-read-only (get-listing-counter)
  (var-get listing-counter)
)

;; Get platform fee rate
(define-read-only (get-platform-fee)
  (var-get platform-fee-rate)
)

;; Check if listing is active and valid
(define-read-only (is-listing-valid (listing-id uint))
  (match (map-get? listings listing-id)
    listing (and 
              (get active listing)
              (not (is-listing-expired listing)))
    false
  )
)

;; Get current burn block height
(define-read-only (get-current-burn-height)
  (get-burn-block-height)
)

;; Check if a token exists
(define-read-only (token-exists (token-id uint))
  (is-some (nft-get-owner? media-rights token-id))
)