#lang racket
;;; tools/instruction-effects/registers.rkt
;;;
;;; 寄存器名规范化与寄存器对展开。
;;; 这里只认 x/f/v 名字，不知道具体指令的语义。

(require racket/list
         racket/string
         "../../../riscv-asm/base/register.rkt")

(provide x-registers
         register-number
         fpr-name
         vector-name
         vector-register-number
         gpr-name
         need-gpr
         need-fpr
         need-vreg
         drop-zero
         gpr-writes-from-values
         pair-gpr-registers
         valid-lmuls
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

(define (need-gpr who value)
  (or (gpr-name value)
      (error who "not a GPR: ~e" value)))

(define (need-fpr who value)
  (or (fpr-name value)
      (error who "not an FPR: ~e" value)))

(define (need-vreg who value)
  (or (vector-name value)
      (error who "not a vector register: ~e" value)))

(define (drop-zero xs)
  (remove 'x0 xs))

(define (gpr-writes-from-values . values)
  (drop-zero (map (lambda (v) (need-gpr 'roles-of v)) values)))

(define (pair-gpr-registers who base)
  (define n (register-number (need-gpr who base)))
  (when (odd? n)
    (error who "~a is not an even register; pair write needs an even base" base))
  (when (= n 31)
    (error who "register pair starting at ~a runs past x31" base))
  (drop-zero (list (string->symbol (format "x~a" n))
                   (string->symbol (format "x~a" (+ n 1))))))

(define valid-lmuls '(1/8 1/4 1/2 1 2 4 8))

(define (check-lmul x)
  (unless (member x valid-lmuls)
    (error 'instruction-effect
           "LMUL must be one of ~s, got ~e" valid-lmuls x))
  x)

(define (lmul-register-count lmul)
  (if (< lmul 1) 1 lmul))
