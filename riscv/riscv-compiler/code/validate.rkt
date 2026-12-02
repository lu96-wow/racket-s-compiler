#lang racket
;;; code/validate.rkt
;;;
;;; backend 入口的纯检查：不改代码、不建 CFG。
;;;
;;; 也检查 inline-data 的块形状:
;;;   - inline-data 是 block terminator, 不能有 label head;
;;;   - 块形状只能是 (align|pad)* (inline-data)+;
;;;   - 不能是第一个块, 前一个块必须以 ends-block? item 结束。
;;;
;;; 显式控制转移的 arity / 形状:
;;;   (jal g)                     -> 拒绝: link 是前端的决定，不猜 ABI
;;;   (branch-jal beq a b L)      -> 固定 arity
;;;   (branch-auipc-jalr ...)     -> 固定 arity
;;;   (jump-auipc-jalr ...)       -> 固定 arity
;;;   (la-pcrel / la-pcrel-li-add) -> 固定 arity

(require "insn.rkt"
         "../code.rkt"
         "../sexp.rkt")

(provide validate-code)

;; inline-data 内部只收核心 data item; label / align / reserve / 指令都拒绝。
(define (validate-inline-items! it)
  (for ([x (in-list (inline-data-items it))])
    (unless (or (value-form? x) (bytes-form? x) (fill-form? x))
      (error 'validate "inline-data 内部只允许 value / bytes / fill: ~e" x))))

(define (inline-prefix-item? x)
  (or (align-form? x) (pad-form? x)))

;; (align|pad)* (inline-data)+; inline-data 之后不能再有 align/pad/指令。
(define (valid-inline-block-shape? items)
  (define rest (dropf items inline-prefix-item?))
  (and (pair? rest) (andmap inline-data-form? rest)))

(define (validate-inline-blocks! c)
  (define blocks (code-blocks c))
  (for ([b (in-list blocks)] [i (in-naturals)])
    (define items (block-items b))
    (define inline? (ormap inline-data-form? items))
    (when inline?
      (unless (null? (block-head b))
        (error 'validate "inline-data block 不能有 label head: ~e" (block-head b)))
      (unless (valid-inline-block-shape? items)
        (error 'validate "inline-data block 只能包含 align/pad + inline-data: ~e" items))
      (when (zero? i)
        (error 'validate "inline-data 不能是第一个 block"))
      (define prev (list-ref blocks (sub1 i)))
      (define last-item (and (pair? (block-items prev))
                             (last (block-items prev))))
      (unless (and last-item (ends-block? last-item))
        (error 'validate "inline-data 前一个 block 会 fallthrough: ~e" prev))
      (for ([x (in-list items)]
            #:when (inline-data-form? x))
        (validate-inline-items! x)))))

(define (validate-code c)
  (unless (code? c)
    (error 'validate "expected code (blocks + falls): ~e" c))
  (for ([b (in-list (code-blocks c))])
    (for ([it (in-list (block-items b))])
      (check-transfer-arity! it)))
  (validate-inline-blocks! c)
  c)
