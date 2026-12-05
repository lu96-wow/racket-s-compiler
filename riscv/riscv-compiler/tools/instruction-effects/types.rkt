#lang racket
;;; tools/instruction-effects/types.rkt
;;;
;;; 层间结果类型。这里只有数据，没有查表、没有分类规则。

(require racket/list)

(provide (struct-out vector-write)
         (struct-out csr-write)
         (struct-out effect)
         unique)

(struct vector-write (base count source) #:transparent)
;; source: 'fixed | 'lmul

(struct csr-write (name number) #:transparent)

(struct effect
  (gpr-writes     ; (listof symbol) x1..x31
   fpr-writes     ; (listof symbol) f0..f31
   vector-writes  ; (listof vector-write)
   csr-writes     ; (listof csr-write)
   lmul           ; LMUL used while lowering vector groups
   gpr-reads      ; (listof symbol) x1..x31
   fpr-reads      ; (listof symbol) f0..f31
   vector-reads   ; (listof vector-write)
   csr-reads)     ; (listof csr-write)
  #:transparent)

(define (unique xs) (remove-duplicates xs))
