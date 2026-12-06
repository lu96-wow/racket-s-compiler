#lang racket
;;; tools/instruction-effects/types.rkt
;;;
;;; 层间结果类型。这里只有数据，没有查表、没有分类规则。

(require racket/list)

(provide (struct-out vector-group)
         (struct-out csr-access)
         (struct-out effect)
         unique)

;; 向量寄存器组：读和写都使用这个结构。
;; source:
;;   'fixed  组大小由助记符决定
;;   'lmul   组大小来自 #:lmul
(struct vector-group (base count source) #:transparent)

;; CSR 访问：读和写都使用这个结构。
(struct csr-access (name number) #:transparent)

(struct effect
  (gpr-reads      ; (listof symbol) x1..x31
   fpr-reads      ; (listof symbol) f0..f31
   vector-reads   ; (listof vector-group)
   csr-reads      ; (listof csr-access)
   gpr-writes     ; (listof symbol) x1..x31
   fpr-writes     ; (listof symbol) f0..f31
   vector-writes  ; (listof vector-group)
   csr-writes     ; (listof csr-access)
   lmul)          ; LMUL used while lowering vector groups
  #:transparent)

(define (unique xs) (remove-duplicates xs))
