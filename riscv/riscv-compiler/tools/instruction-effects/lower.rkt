#lang racket
;;; tools/instruction-effects/lower.rkt
;;;
;;; 第 3 层：roles -> effect。
;;;
;;; 这一层只做机械展开：
;;;   - 寄存器对 -> 两个 GPR
;;;   - 向量组 -> vN .. vN+count-1
;;;   - CSR 条件 -> 是否真的读写
;;;   - x0 -> 从读写集删除
;;;
;;; 物理名才展开；不透明身份（虚拟寄存器）原样保留，不猜第二个寄存器。
;;; 它不判断 FP/GPR/vector 类别，也不查 instruction-info。

(require racket/list
         racket/match
         "../../../riscv-asm/base/register.rkt"
         "types.rkt"
         "tables.rkt"
         "registers.rkt"
         "roles.rkt")

(provide roles->effect)

(define (zero-immediate? v)
  (and (exact-integer? v) (zero? v)))

(define (make-vector-group who base count source)
  (define b (need-vreg who base))
  (cond
    ;; 不透明身份无法推出组内成员，保留 count 供调试，输出时只回答基名。
    [(not (physical-vreg? b))
     (vector-group b count source)]
    [else
     (define bn (vector-register-number b))
     (when (> (+ bn count) 32)
       (error who "vector group ~a+~a runs past v31" b count))
     (vector-group b count source)]))

(define (vector-write-group who name base lmul)
  (define fixed (fixed-vector-write-group-size name))
  (make-vector-group who base
                     (or fixed (lmul-register-count lmul))
                     (if fixed 'fixed 'lmul)))

(define (vector-read-group who name token base lmul)
  (define fixed (fixed-vector-read-group-size name token))
  (make-vector-group who base
                     (or fixed (lmul-register-count lmul))
                     (if fixed 'fixed 'lmul)))

(define (roles->effect roles lmul)
  (define gpr-reads '())
  (define fpr-reads '())
  (define vector-reads '())
  (define csr-reads '())
  (define gpr-writes '())
  (define fpr-writes '())
  (define vector-writes '())
  (define csr-writes '())

  (define (add-gpr-read! x)  (set! gpr-reads (append gpr-reads (drop-zero (list x)))))
  (define (add-fpr-read! x)  (set! fpr-reads (append fpr-reads (list x))))
  (define (add-vector-read! v) (set! vector-reads (append vector-reads (list v))))
  (define (add-csr-read! c)  (set! csr-reads (append csr-reads (list c))))
  (define (add-gpr-write! x) (set! gpr-writes (append gpr-writes (drop-zero (list x)))))
  (define (add-fpr-write! x) (set! fpr-writes (append fpr-writes (list x))))
  (define (add-vector-write! v) (set! vector-writes (append vector-writes (list v))))
  (define (add-csr-write! c) (set! csr-writes (append csr-writes (list c))))

  (for ([role (in-list (roles-items roles))])
    (match role
      ;; --- reads ---
      [(list 'read-gpr v)
       (add-gpr-read! (need-gpr 'roles->effect v))]
      [(list 'read-fpr v)
       (add-fpr-read! (need-fpr 'roles->effect v))]
      [(list 'read-gpr-pair v)
       (for ([x (in-list (pair-gpr-registers 'roles->effect v))])
         (add-gpr-read! x))]
      [(list 'read-vector token v)
       (add-vector-read!
        (vector-read-group 'roles->effect (roles-instruction-name roles) token v lmul))]
      [(list 'implicit-read-gpr x)
       (add-gpr-read! x)]
      [(list 'read-mask)
       (add-vector-read! (vector-group 'v0 1 'fixed))]
      [(list 'read-csr name number)
       (add-csr-read! (csr-access name number))]
      [(list 'read-csr-fixed name number)
       (add-csr-read! (csr-access name number))]

      ;; --- writes ---
      [(list 'write-gpr v)
       (add-gpr-write! (need-gpr 'roles->effect v))]
      [(list 'write-fpr v)
       (add-fpr-write! (need-fpr 'roles->effect v))]
      [(list 'write-gpr-pair v)
       (for ([x (in-list (pair-gpr-registers 'roles->effect v))])
         (add-gpr-write! x))]
      [(list 'write-vector v)
       (add-vector-write!
        (vector-write-group 'roles->effect (roles-instruction-name roles) v lmul))]
      [(list 'implicit-write-gpr x)
       (add-gpr-write! x)]
      [(list 'write-csr name number)
       (add-csr-write! (csr-access name number))]
      [(list 'write-csr-if-rs1-nonzero name number rs1)
       (unless (zero-register? rs1)
         (add-csr-write! (csr-access name number)))]
      [(list 'write-csr-if-zimm-nonzero name number zimm)
       (unless (zero-immediate? zimm)
         (add-csr-write! (csr-access name number)))]
      [(list 'write-csr-fixed name number)
       (add-csr-write! (csr-access name number))]

      [else (error 'roles->effect "bad role: ~e" role)]))

  (effect (unique gpr-reads)
          (unique fpr-reads)
          (unique vector-reads)
          (unique csr-reads)
          (unique gpr-writes)
          (unique fpr-writes)
          (unique vector-writes)
          (unique csr-writes)
          lmul))
