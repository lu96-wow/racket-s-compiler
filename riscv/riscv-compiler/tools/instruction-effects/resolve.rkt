#lang racket
;;; tools/instruction-effects/resolve.rkt
;;;
;;; 第 1 层：归一化 form -> resolved record。
;;;
;;; 这一层只做“查表 + 绑定操作数”：
;;;
;;;   (native add (a0 a1 a2))
;;;     -> (resolved (native add) (extension rv_i)
;;;                  (tokens ((rd . a0) (rs1 . a1) (rs2 . a2)))
;;;                  (operands-bound? #t))
;;;
;;; 它不判断 rd 是 GPR 还是 FPR，也不产生读写集。
;;; 只把 riscv-opcodes / riscv-asm 的事实摆好。

(require racket/list
         racket/match
         "../../encode/syntax/suffix.rkt"
         "../../../riscv-asm/generated/lib/info/lookup.rkt"
         "../../../riscv-asm/generated/lib/info/struct.rkt"
         "context.rkt"
         "form.rkt"
         "tables.rkt")

(provide form->resolved
         lookup-instruction-info
         tokens-without-flags
         resolved-kind
         resolved-name
         resolved-extension
         resolved-tokens
         resolved-operands
         resolved-operands-bound?)

;; ---------------------------------------------------------------------------
;; 查表
;; ---------------------------------------------------------------------------

;; 先按完整名字查；完整名字不存在时才把 .aq/.rl 当后缀拆。
;; lb.aq / sb.rl 是 Zalasr 的真实指令名，不能先拆。
(define (lookup-instruction-info ctx name)
  (define exts (context-extensions ctx))
  (cond
    [(pair? (instruction-info-candidates exts name))
     (resolve-instruction-info exts name)]
    [else
     (define-values (base aq rl) (split-aqrl name))
     (cond
       [(or (positive? aq) (positive? rl))
        (define info (resolve-instruction-info exts base))
        (define tokens (instruction-info-operands info))
        (unless (or (member "aq" tokens) (member "rl" tokens))
          (error 'form->resolved "~a does not take a .aq/.rl suffix" base))
        info]
       [else
        (error 'form->resolved "unknown instruction: ~a" name)])]))

;; ---------------------------------------------------------------------------
;; 操作数绑定
;; ---------------------------------------------------------------------------

(define (tokens-without-flags info)
  (filter (lambda (t) (not (member t '("aq" "rl"))))
          (instruction-info-operands info)))

(define (bind-operands who info operands)
  (define tokens (tokens-without-flags info))
  (unless (= (length tokens) (length operands))
    (error who
           "~a expects ~a operand(s) in native order (~s), got ~a: ~e"
           (instruction-info-name info) (length tokens) tokens
           (length operands) operands))
  (map cons tokens operands))

;; ---------------------------------------------------------------------------
;; form -> resolved
;; ---------------------------------------------------------------------------

(define (form->resolved ctx form)
  (match form
    [(list 'native name operands)
     (define info (lookup-instruction-info ctx name))
     (define ext (instruction-info-extension info))
     (cond
       [(memq name unbound-form-names)
        ;; fence / fence.tso / fence.i / c.nop：表层操作数不与 info token 一一绑定。
        (list 'resolved
              (list 'native name)
              (list 'extension ext)
              (list 'tokens '())
              (list 'operands-bound? #f))]
       [else
        (list 'resolved
              (list 'native name)
              (list 'extension ext)
              (list 'tokens (bind-operands 'form->resolved info operands))
              (list 'operands-bound? #t))])]
    [(list 'pseudo name operands)
     (list 'resolved (list 'pseudo name) (list 'operands operands))]
    [(list 'non-code name operands)
     (list 'resolved (list 'non-code name) (list 'operands operands))]
    [else (error 'form->resolved "bad form: ~e" form)]))

;; ---------------------------------------------------------------------------
;; accessors
;; ---------------------------------------------------------------------------

(define (resolved-kind r) (car (cadr r)))
(define (resolved-name r) (cadr (cadr r)))
(define (resolved-extension r) (cadr (caddr r)))
(define (resolved-tokens r) (cadr (cadddr r)))
(define (resolved-operands-bound? r) (cadr (car (cddddr r))))
(define (resolved-operands r) (cadr (caddr r)))
