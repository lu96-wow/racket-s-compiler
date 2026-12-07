#lang racket/base

;;; meta.rkt
;;;
;;; 带标签 s-exp 元数据的公共读取器。
;;;
;;; 很多层都长这样：
;;;
;;;   (symbol 链 地址)
;;;   (field (name x) (type b32) (offset 0) ...)
;;;   (segment (name c) (kind code) ...)
;;;
;;; 也处理行列表：
;;;
;;;   ((phase measured) (segments ...) ...)
;;;
;;; 以前每层都写一遍 (assoc tag (cdr form)) / (assoc key rows) + 长度检查。
;;; 这里只保留这一种做法。

(require "sexp.rkt")

(provide tagged-form?
         tag-ref
         tag-ref*
         tag-values
         tag-values*
         row-ref*
         row-values*)

(define (tagged-form? x tag)
  (and (form? x) (eq? (car x) tag)))

;; (tag-ref who form 'name) -> form 里 (name 值) 的值
(define (tag-ref who form tag)
  (define row (tag-row form tag))
  (unless (and row (= 2 (length row)))
    (error who "~a 需要 (~a 值): ~e" who tag form))
  (cadr row))

(define (tag-ref* form tag default)
  (define row (tag-row form tag))
  (if (and row (= 2 (length row)))
      (cadr row)
      default))

;; (tag-values who form 'name) -> form 里 (name 值 ...) 的值列表
(define (tag-values who form tag)
  (define row (tag-row form tag))
  (unless row
    (error who "~a 需要 (~a 值 ...): ~e" who tag form))
  (cdr row))

(define (tag-values* form tag default)
  (define row (tag-row form tag))
  (if row (cdr row) default))

(define (tag-row form tag)
  (and (form? form) (assq tag (cdr form))))

;; 行列表: ((key value ...) ...)，例如 layout / code 的字段表。
(define (row-ref* rows key default)
  (define row (find-row rows key))
  (if (and row (= 2 (length row))) (cadr row) default))

(define (row-values* rows key default)
  (define row (find-row rows key))
  (if row (cdr row) default))

(define (find-row rows key)
  (and (list? rows) (assoc key rows)))
