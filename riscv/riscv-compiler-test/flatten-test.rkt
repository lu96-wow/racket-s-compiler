#lang racket
;;; flatten-test.rkt -- label 链整理
;;;
;;; 契约: 没有 module / provide / require；label 链就是最终名字，原样保留。

(require rackunit
         "helpers.rkt"
         (only-in "../riscv-compiler/flatten/flatten.rkt"
                  flatten-program flatten-inputs flatten-items))

(define (flat x) (flatten-program x))

;; ---------------------------------------------------------------------------
;; label 链 / 引用 / 多名字
;; ---------------------------------------------------------------------------

(check-equal? (flat '((label root) (jal x0 (root))))
              '((label root) (jal x0 (root))))

(check-equal? (flat '((label a f) (jal x0 (a f))))
              '((label a f) (jal x0 (a f))))

;; 同一位置连续多条 label = 多个名字
(check-equal? (flat '((label a f) (label a g) (jal x0 (a g))))
              '((label a f) (label a g) (jal x0 (a g))))

;; 同一位置重复写同一个名字只保留一次
(check-equal? (flat '((label a f) (label a f) (jal x0 (a f))))
              '((label a f) (jal x0 (a f))))

;; 只整理 label; 寄存器 / 立即数 / 链原样不动
(check-equal? (flat '((label f)
                      (add t0 t1 42)
                      (lw t0 t1 8)
                      (jal x0 t0)))
              '((label f) (add t0 t1 42) (lw t0 t1 8) (jal x0 t0)))

;; 地址表达式里的链不动
(check-equal? (flat '((label f) (label g)
                      (b64 (+ (f) 8))
                      (b32 (- (g) (f)))
                      (b64 (+ (- (g) (f)) 4))))
              '((label f) (label g)
                (b64 (+ (f) 8))
                (b32 (- (g) (f)))
                (b64 (+ (- (g) (f)) 4))))

;; ---------------------------------------------------------------------------
;; 名字表
;; ---------------------------------------------------------------------------

(define-values (outs names)
  (flatten-inputs
   (list '((label a f))
         '((label g)
           (add t0 t1 2)
           (label h)))))

(check-equal? outs
              '(((label a f))
                ((label g) (add t0 t1 2) (label h))))
(check-equal? (hash-ref names '(a f)) 0)
(check-equal? (hash-ref names '(g)) 1)
(check-equal? (hash-ref names '(h)) 2)

; 相邻 label 属于同一个位置槽
(let-values ([(outs2 names2)
              (flatten-inputs (list '((label a) (label b) (nop) (label c))))])
  (check-equal? outs2 '(((label a) (label b) (nop) (label c))))
  (check-equal? (hash-ref names2 '(a)) 0)
  (check-equal? (hash-ref names2 '(b)) 0)
  (check-equal? (hash-ref names2 '(c)) 1))

;; ---------------------------------------------------------------------------
;; 容器 / 幂等 / flatten-items
;; ---------------------------------------------------------------------------

(check-equal? (flat '(begin (label a f))) '((label a f)))
(check-equal? (flat '(quote ((label a f)))) '((label a f)))

(define once (flat '((label a f) (label a g) (jal x0 (a g)))))
(check-equal? (flat once) once)

(define-values (items names2)
  (flatten-items '((label a f))))
(check-equal? items '(((label a f))))
(check-equal? (hash-ref names2 '(a f)) 0)

;; ---------------------------------------------------------------------------
;; 错误
;; ---------------------------------------------------------------------------

(check-error "同一链两个位置"
             (lambda () (flat '((label f) (add t0 t1 t2) (label f)))))
(check-error "label 没有名字"
             (lambda () (flat '((label)))))
(check-error "label 链里混进非名字"
             (lambda () (flat '((label a (b))))))
(check-error "module 已删除"
             (lambda () (flat '((module a (label f))))))
(check-error "provide 已删除"
             (lambda () (flat '((provide f) (label f)))))
(check-error "require 已删除"
             (lambda () (flat '((require a) (label f)))))

(finish-tests "flatten")
