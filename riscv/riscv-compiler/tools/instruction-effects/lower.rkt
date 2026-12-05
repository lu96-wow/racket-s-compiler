#lang racket
;;; tools/instruction-effects/lower.rkt
;;;
;;; 第 3 层：roles -> effect。
;;;
;;; 这一层只做机械展开：
;;;   - 寄存器对 -> 两个 GPR
;;;   - 向量组 -> vN .. vN+count-1
;;;   - CSR 条件 -> 是否真的写
;;;   - x0 -> 从写集删除
;;;
;;; 读写都走同一套角色；这一层不判断 FP/GPR/vector 类别，
;;; 也不查 instruction-info。

(require racket/list
         racket/match
         "../../../riscv-asm/base/register.rkt"
         "types.rkt"
         "tables.rkt"
         "registers.rkt"
         "roles.rkt")

(provide roles->effect
         vector-group
         vector-read-group)

(define (zero-immediate? v)
  (and (exact-integer? v) (zero? v)))

(define (vector-group who name base lmul)
  (define fixed (fixed-vector-group-size name))
  (define n (or fixed (lmul-register-count lmul)))
  (define b (need-vreg who base))
  (define bn (vector-register-number b))
  (when (> (+ bn n) 32)
    (error who "vector group ~a+~a runs past v31" b n))
  (vector-write b n (if fixed 'fixed 'lmul)))

(define (vector-read-group who name token base lmul)
  (define fixed (fixed-vector-source-group-size name token))
  (define n (or fixed (lmul-register-count lmul)))
  (define b (need-vreg who base))
  (define bn (vector-register-number b))
  (when (> (+ bn n) 32)
    (error who "vector group ~a+~a runs past v31" b n))
  (vector-write b n (if fixed 'fixed 'lmul)))

(define (roles->effect roles lmul)
  (define gprs '())
  (define fprs '())
  (define vectors '())
  (define csrs '())
  (define gpr-reads '())
  (define fpr-reads '())
  (define vector-reads '())
  (define csr-reads '())

  (define (add-gpr! x) (set! gprs (append gprs (drop-zero (list x)))))
  (define (add-fpr! x) (set! fprs (append fprs (list x))))
  (define (add-vector! vw) (set! vectors (append vectors (list vw))))
  (define (add-csr! cw) (set! csrs (append csrs (list cw))))
  (define (add-gpr-read! x) (set! gpr-reads (append gpr-reads (drop-zero (list x)))))
  (define (add-fpr-read! x) (set! fpr-reads (append fpr-reads (list x))))
  (define (add-vector-read! vw) (set! vector-reads (append vector-reads (list vw))))
  (define (add-csr-read! cw) (set! csr-reads (append csr-reads (list cw))))

  (for ([role (in-list (roles-list roles))])
    (match role
      ;; --- 写 ---
      [(list 'def-gpr v)
       (add-gpr! (need-gpr 'roles->effect v))]
      [(list 'def-fpr v)
       (add-fpr! (need-fpr 'roles->effect v))]
      [(list 'def-gpr-pair v)
       (for ([x (in-list (pair-gpr-registers 'roles->effect v))])
         (add-gpr! x))]
      [(list 'def-vector v)
       (add-vector! (vector-group 'roles->effect (roles-name roles) v lmul))]
      [(list 'implicit-gpr x)
       (add-gpr! x)]
      [(list 'csr-write name number)
       (add-csr! (csr-write name number))]
      [(list 'csr-write-if-rs1-nonzero name number rs1)
       (unless (zero-register? rs1)
         (add-csr! (csr-write name number)))]
      [(list 'csr-write-if-zimm-nonzero name number zimm)
       (unless (zero-immediate? zimm)
         (add-csr! (csr-write name number)))]
      [(list 'csr-write-fixed name number)
       (add-csr! (csr-write name number))]

      ;; --- 读 ---
      [(list 'def-gpr-read v)
       (add-gpr-read! (need-gpr 'roles->effect v))]
      [(list 'def-fpr-read v)
       (add-fpr-read! (need-fpr 'roles->effect v))]
      [(list 'def-gpr-pair-read v)
       (for ([x (in-list (pair-gpr-registers 'roles->effect v))])
         (add-gpr-read! x))]
      [(list 'def-vector-read token v)
       (add-vector-read!
        (vector-read-group 'roles->effect (roles-name roles) token v lmul))]
      [(list 'implicit-gpr-read x)
       (add-gpr-read! x)]
      [(list 'mask-read)
       (add-vector-read! (vector-write 'v0 1 'fixed))]
      [(list 'csr-read name number)
       (add-csr-read! (csr-write name number))]
      [(list 'csr-read-fixed name number)
       (add-csr-read! (csr-write name number))]

      [else (error 'roles->effect "bad role: ~e" role)]))

  (effect (unique gprs)
          (unique fprs)
          (unique vectors)
          (unique csrs)
          lmul
          (unique gpr-reads)
          (unique fpr-reads)
          (unique vector-reads)
          (unique csr-reads)))
