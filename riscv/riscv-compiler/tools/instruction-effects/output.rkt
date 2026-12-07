#lang racket
;;; tools/instruction-effects/output.rkt
;;;
;;; 第 4 层：effect -> 对外表示。
;;;
;;; 这里只做投影：
;;;   - effect -> x/f/v 的扁平列表
;;;   - effect -> CSR 名字列表
;;;   - effect -> 可读 s-exp
;;;
;;; 不查 ISA 表，不做寄存器分类。

(require racket/list
         "types.rkt"
         "registers.rkt")

(provide effect-write-register-list
         effect-csr-write-list
         effect-read-register-list
         effect-csr-read-list
         effect->sexp)

(define (vector-groups->registers groups)
  (append*
   (for/list ([g (in-list groups)])
     (define base (vector-group-base g))
     (cond
       ;; 物理名展开成 vN .. vN+count-1；不透明身份只回答基名。
       [(not (physical-vreg? base)) (list base)]
       [else
        (for/list ([i (in-range (vector-group-count g))])
          (vector-name (+ (vector-register-number base) i)))]))))

(define (effect-read-register-list e)
  (unique
   (append (effect-gpr-reads e)
           (effect-fpr-reads e)
           (vector-groups->registers (effect-vector-reads e)))))

(define (effect-write-register-list e)
  (unique
   (append (effect-gpr-writes e)
           (effect-fpr-writes e)
           (vector-groups->registers (effect-vector-writes e)))))

(define (effect-csr-read-list e)
  (unique (map csr-access-name (effect-csr-reads e))))

(define (effect-csr-write-list e)
  (unique (map csr-access-name (effect-csr-writes e))))

(define (vector-groups->sexp groups)
  (for/list ([g (in-list groups)])
    (list (vector-group-base g)
          (vector-group-count g)
          (vector-group-source g))))

(define (csr-accesses->sexp accesses)
  (for/list ([a (in-list accesses)])
    (list (csr-access-name a) (csr-access-number a))))

(define (effect->sexp e)
  `(effects
    (reads
      (gpr ,(effect-gpr-reads e))
      (fpr ,(effect-fpr-reads e))
      (vector ,(vector-groups->sexp (effect-vector-reads e)))
      (csr ,(csr-accesses->sexp (effect-csr-reads e))))
    (writes
      (gpr ,(effect-gpr-writes e))
      (fpr ,(effect-fpr-writes e))
      (vector ,(vector-groups->sexp (effect-vector-writes e)))
      (csr ,(csr-accesses->sexp (effect-csr-writes e))))
    (lmul ,(effect-lmul e))))
