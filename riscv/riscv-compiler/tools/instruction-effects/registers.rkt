#lang racket
;;; tools/instruction-effects/registers.rkt
;;;
;;; 寄存器名规范化与寄存器对展开。
;;; 这里不认识具体指令的语义，只做两件事：
;;;
;;;   1. 已知物理名（xN/fN/vN、ABI 别名、整数 0..31）规范化成 xN/fN/vN；
;;;   2. 其它任何非 #f 值都当成“不透明寄存器身份”，原样透传。
;;;
;;; 第 2 条让前端可以用自己的命名（虚拟寄存器等）当作读/写位置名：
;;; 工具不去校验它是不是真实架构寄存器，只原样回答。

(require racket/list
         racket/string
         "../../../riscv-asm/base/register.rkt")

(provide register-number
         fpr-name
         vector-name
         vector-register-number
         physical-gpr?
         physical-fpr?
         physical-vreg?
         physical-register?
         opaque-register?
         need-gpr
         need-fpr
         need-vreg
         drop-zero
         pair-gpr-registers
         check-lmul
         lmul-register-count)

(define x-name->number
  (for/hash ([x (in-list x-registers)] [n (in-naturals)]) (values x n)))

(define (register-number name)
  (hash-ref x-name->number name))

(define fpr-abi-names
  (hash 'ft0 0 'ft1 1 'ft2 2 'ft3 3 'ft4 4 'ft5 5 'ft6 6 'ft7 7
        'fs0 8 'fs1 9
        'fa0 10 'fa1 11 'fa2 12 'fa3 13 'fa4 14 'fa5 15 'fa6 16 'fa7 17
        'fs2 18 'fs3 19 'fs4 20 'fs5 21 'fs6 22 'fs7 23
        'fs8 24 'fs9 25 'fs10 26 'fs11 27
        'ft8 28 'ft9 29 'ft10 30 'ft11 31))

(define (fpr-name value)
  (define n
    (cond
      [(exact-integer? value) (and (<= 0 value 31) value)]
      [(symbol? value)
       (or (hash-ref fpr-abi-names value #f)
           (let ([s (symbol->string value)])
             (and (regexp-match? #rx"^f([0-9]|[12][0-9]|3[01])$" s)
                  (string->number (substring s 1)))))]
      [else #f]))
  (and n (string->symbol (format "f~a" n))))

(define (vector-name value)
  (define n
    (cond
      [(exact-integer? value) (and (<= 0 value 31) value)]
      [(symbol? value)
       (let ([s (symbol->string value)])
         (and (regexp-match? #rx"^v([0-9]|[12][0-9]|3[01])$" s)
              (string->number (substring s 1))))]
      [else #f]))
  (and n (string->symbol (format "v~a" n))))

(define (vector-register-number name)
  (string->number (substring (symbol->string name) 1)))

(define (gpr-name value)
  (register-x-name value))

;; ---------------------------------------------------------------------------
;; 物理名 vs 不透明身份
;; ---------------------------------------------------------------------------

(define (physical-gpr? value) (and (gpr-name value) #t))
(define (physical-fpr? value) (and (fpr-name value) #t))
(define (physical-vreg? value) (and (vector-name value) #t))

(define (physical-register? value)
  (and (or (physical-gpr? value)
           (physical-fpr? value)
           (physical-vreg? value))
       #t))

;; 除 #f 以外，所有不是物理名的值都是不透明身份。
(define (opaque-register? value)
  (and (not (eq? value #f)) (not (physical-register? value))))

;; need-* 只保证“有一个名字”：
;;   物理名 -> xN/fN/vN；
;;   其它   -> 原样返回（虚拟寄存器 / 前端自定义命名）。
(define (need-gpr who value)
  (cond
    [(gpr-name value)]
    [(eq? value #f) (error who "missing GPR operand")]
    [else value]))

(define (need-fpr who value)
  (cond
    [(fpr-name value)]
    [(eq? value #f) (error who "missing FPR operand")]
    [else value]))

(define (need-vreg who value)
  (cond
    [(vector-name value)]
    [(eq? value #f) (error who "missing vector register operand")]
    [else value]))

(define (drop-zero xs)
  (remove 'x0 xs))

(define (pair-gpr-registers who base)
  (define b (need-gpr who base))
  (cond
    ;; 不透明身份推不出第二个寄存器，只回答基名；语义由前端自己负责。
    [(not (physical-gpr? b)) (list b)]
    [else
     (define n (register-number b))
     (when (odd? n)
       (error who "~a is not an even register; pair write needs an even base" base))
     (when (= n 31)
       (error who "register pair starting at ~a runs past x31" base))
     (drop-zero (list b
                      (string->symbol (format "x~a" (+ n 1)))))]))

(define valid-lmuls '(1/8 1/4 1/2 1 2 4 8))

(define (check-lmul x)
  (unless (member x valid-lmuls)
    (error 'instruction-effect
           "LMUL must be one of ~s, got ~e" valid-lmuls x))
  x)

(define (lmul-register-count lmul)
  (if (< lmul 1) 1 lmul))
