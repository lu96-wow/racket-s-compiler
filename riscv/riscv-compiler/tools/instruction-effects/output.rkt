#lang racket
;;; tools/instruction-effects/output.rkt
;;;
;;; 第 4 层：effect -> 对外表示。
;;;
;;; 这里只做投影：
;;;   - effect -> 扁平列表
;;;   - effect -> 纯数据（列表/点对，没有 struct）
;;;
;;; 不查 ISA 表，不做寄存器分类。

(require racket/list
         "types.rkt"
         "registers.rkt")

(provide effect-write-register-list
         effect-csr-write-list
         effect-read-register-list
         effect-csr-read-list
         vector-group->data
         csr-access->data
         effect->data)

;; ---------------------------------------------------------------------------
;; struct -> 纯数据
;; ---------------------------------------------------------------------------

;; vector-group -> (base count source)
(define (vector-group->data g)
  (list (vector-group-base g)
        (vector-group-count g)
        (vector-group-source g)))

;; csr-access -> (name . number)
(define (csr-access->data a)
  (cons (csr-access-name a) (csr-access-number a)))

;; 一边 -> ((gpr . (...)) (fpr . (...)) (vector . (...)) (csr . (...)))
(define (effect-side->data gprs fprs vectors csrs)
  (list (cons 'gpr gprs)
        (cons 'fpr fprs)
        (cons 'vector (map vector-group->data vectors))
        (cons 'csr (map csr-access->data csrs))))

;; effect -> ((reads ...) (writes ...))
;; 每个元素都是 (类别 . 内容)；CSR 项是 (名字 . 编号) 点对。
(define (effect->data e)
  (list
   (cons 'reads
         (effect-side->data (effect-gpr-reads e)
                            (effect-fpr-reads e)
                            (effect-vector-reads e)
                            (effect-csr-reads e)))
   (cons 'writes
         (effect-side->data (effect-gpr-writes e)
                            (effect-fpr-writes e)
                            (effect-vector-writes e)
                            (effect-csr-writes e)))))

;; ---------------------------------------------------------------------------
;; 扁平列表
;; ---------------------------------------------------------------------------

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
