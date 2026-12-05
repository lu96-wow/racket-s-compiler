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

(provide effect-register-list
         effect-csr-list
         effect-read-register-list
         effect-csr-read-list
         effect->sexp)

(define (effect-register-list e)
  (unique
   (append (effect-gpr-writes e)
           (effect-fpr-writes e)
           (append*
            (for/list ([vw (in-list (effect-vector-writes e))])
              (for/list ([i (in-range (vector-write-count vw))])
                (vector-name (+ (vector-register-number (vector-write-base vw)) i))))))))

(define (effect-csr-list e)
  (unique (map csr-write-name (effect-csr-writes e))))

(define (effect-read-register-list e)
  (unique
   (append (effect-gpr-reads e)
           (effect-fpr-reads e)
           (append*
            (for/list ([vw (in-list (effect-vector-reads e))])
              (for/list ([i (in-range (vector-write-count vw))])
                (vector-name (+ (vector-register-number (vector-write-base vw)) i))))))))

(define (effect-csr-read-list e)
  (unique (map csr-write-name (effect-csr-reads e))))

(define (effect->sexp e)
  `(effects
    (reads
      (gpr ,(effect-gpr-reads e))
      (fpr ,(effect-fpr-reads e))
      (vector ,(for/list ([vw (in-list (effect-vector-reads e))])
                 (list (vector-write-base vw)
                       (vector-write-count vw)
                       (vector-write-source vw))))
      (csr ,(for/list ([cw (in-list (effect-csr-reads e))])
              (list (csr-write-name cw) (csr-write-number cw)))))
    (writes
      (gpr ,(effect-gpr-writes e))
      (fpr ,(effect-fpr-writes e))
      (vector ,(for/list ([vw (in-list (effect-vector-writes e))])
                 (list (vector-write-base vw)
                       (vector-write-count vw)
                       (vector-write-source vw))))
      (csr ,(for/list ([cw (in-list (effect-csr-writes e))])
              (list (csr-write-name cw) (csr-write-number cw)))))
    (lmul ,(effect-lmul e))))
