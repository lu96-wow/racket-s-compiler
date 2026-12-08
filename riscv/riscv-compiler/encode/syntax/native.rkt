#lang racket
;;; encode/syntax/native.rkt
;;;
;;; riscv-opcodes native 语法计划。
;;;
;;; native 顺序 = instruction-info-operands 的顺序（去掉 aq / rl）。
;;; aq / rl 仍然用助记符后缀，不占表面操作数。
;;;
;;; 这里不做重排：native 就是生成函数的参数顺序。
;;; 操作数顺序只来自 instruction-info-operands；没有第二种方言。

(require racket/list
         "../../../riscv-asm/generated/lib/info/struct.rkt"
         "operand-kind.rkt"
         "regclass.rkt")

(provide native-plan-of
         native-plan-arity
         native-plan-arities
         native-plan-has-flags?
         native-plan->args)

;; 一个 operand token 怎么解释：csr / zimm5 / fpr / rm / 其余 GPR 或整数。
(define (token-kind info token)
  (operand-token-class info token))

;; plan = ((kind source-index) ... | 'aq | 'rl)
;;
;; source-index 是去掉 aq/rl 后的表面操作数位置。
(define (native-plan-of info)
  (define tokens (instruction-info-operands info))
  (define-values (rev-plan _next)
    (for/fold ([rev '()] [next 0])
              ([tok (in-list tokens)])
      (cond
        [(string=? tok "aq") (values (cons 'aq rev) next)]
        [(string=? tok "rl") (values (cons 'rl rev) next)]
        [else
         (values (cons (list (token-kind info tok) next) rev) (add1 next))])))
  (reverse rev-plan))

(define (plan-position p)
  (and (pair? p) (exact-integer? (cadr p)) (cadr p)))

(define (native-plan-arity plan)
  (define xs (filter values (map plan-position plan)))
  (if (null? xs) 0 (add1 (apply max xs))))

;; rm 是最后一个操作数时，允许省略（默认 dyn）。
;; 其它操作数不允许省略。
(define (trailing-rm? plan)
  (and (pair? plan)
       (let ([last (car (reverse plan))])
         (and (pair? last) (eq? (car last) 'rm)))))

(define (native-plan-arities plan)
  (define n (native-plan-arity plan))
  (if (and (trailing-rm? plan) (positive? n))
      (list n (sub1 n))
      (list n)))

(define (native-plan-has-flags? plan)
  (and (ormap (lambda (p) (memq p '(aq rl))) plan) #t))

(define (native-plan->args plan target operands aq rl)
  (for/list ([p (in-list plan)])
    (cond
      [(eq? p 'aq) aq]
      [(eq? p 'rl) rl]
      [(pair? p)
       (define kind (car p))
       (define idx (cadr p))
       (cond
         [(< idx (length operands))
          (operand-kind-value target kind (list-ref operands idx))]
         ;; 只有末尾 rm 可以省略，默认 dyn。
         [(eq? kind 'rm) (operand-kind-value target kind 'dyn)]
         [else
          (error 'encode-instruction
                 "missing operand #~a for kind ~a" idx kind)])]
      [else (error 'encode-instruction "bad native-plan entry: ~e" p)])))
