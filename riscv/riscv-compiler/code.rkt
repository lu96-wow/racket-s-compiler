#lang racket
;;; code.rkt
;;;
;;; backend 的代码输入契约。
;;;
;;; 前端把最终的块和物理 fallthrough 事实交到这里:
;;;
;;;   (code
;;;     (blocks
;;;       (block (<label-chain> ...) item ...)
;;;       ...)
;;;     (falls
;;;       (fall <from-index> <to-index>)
;;;       ...))
;;;
;;; 只保留 backend 需要的两样东西:
;;;   - blocks : 块身份(下标) + 块内 item
;;;   - falls  : 物理顺序上必须紧挨着的块对
;;;
;;; 没有 succ / root? / CFG。可达性、DCE、块顺序都由前端决定。

(require "sexp.rkt"
         "meta.rkt")

(provide code?
         code-blocks
         code-falls
         make-code
         block-head
         block-items
         make-block
         fall-from
         fall-to
         make-fall
         code->sexp
         sexp->code)

;; ---------------------------------------------------------------------------
;; 形状
;; ---------------------------------------------------------------------------

(define (code? x)
  (and (form? x)
       (eq? (car x) 'code)
       (row? 'blocks x)
       (row? 'falls x)))

(define (row? key x)
  (define row (and (form? x) (assq key (cdr x))))
  (and row (list? (cdr row))))

(define (code-blocks c)
  (unless (code? c) (error 'code "expected code: ~e" c))
  (tag-values 'code c 'blocks))

(define (code-falls c)
  (unless (code? c) (error 'code "expected code: ~e" c))
  (tag-values 'code c 'falls))

(define (make-code blocks falls)
  (list 'code
        (cons 'blocks blocks)
        (cons 'falls falls)))

;; 块 = (block (<label-chain> ...) item ...)
(define (block-head b) (cadr b))
(define (block-items b) (cddr b))
(define (make-block head items) (cons 'block (cons head items)))

;; fall = (fall from to)
(define (fall-from f) (cadr f))
(define (fall-to f) (caddr f))
(define (make-fall from to) (list 'fall from to))

;; ---------------------------------------------------------------------------
;; 打印 / 读字面量
;; ---------------------------------------------------------------------------

(define (code->sexp c)
  (make-code (code-blocks c) (code-falls c)))

;; 收:
;;   (code (blocks ...) (falls ...))
;;   ((blocks ...) (falls ...))
(define (sexp->code datum)
  (define rows
    (cond
      [(and (form? datum) (eq? (car datum) 'code)) (cdr datum)]
      [(list? datum) datum]
      [else (error 'code "expected code / ((blocks ...) (falls ...)): ~e" datum)]))
  (define blocks (row-values* rows 'blocks #f))
  (unless blocks
    (error 'code "code is missing (blocks ...): ~e" datum))
  (make-code blocks
             (or (row-values* rows 'falls #f) '())))
