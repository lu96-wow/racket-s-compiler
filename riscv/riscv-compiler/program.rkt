#lang racket/base

;;; program.rkt
;;;
;;; 最终对外 s-exp：
;;;
;;;   (program
;;;     (internal
;;;       [(declarations (label 链 kind) ...)]
;;;       (rich-data ...)
;;;       (functions ...)
;;;       (offsets (offset 链 offset) ...))
;;;     (external
;;;       (rich-data ...)
;;;       (functions ...)
;;;       (offsets (offset 链 offset) ...)))
;;;
;;; internal 是本程序定义的；external 是本程序引用但不在本程序里的。
;;; 名字就是 label 链，没有 module 壳。
;;;
;;; 没有 label head 的 code block 是匿名块，在 functions 里写成
;;; (function () (body item ...))。它通常承载 inline-data；因为无名字，
;;; 不进 declarations，也没有对应 offset。

(require racket/list
         "sexp.rkt"
         "meta.rkt"
         "unit.rkt"
         (only-in "code.rkt" code-blocks block-head block-items)
         (only-in "externs.rkt" extern-link-tables))

(provide make-program
         program-internal
         program-external)

;; ---------------------------------------------------------------------------
;; 小工具
;; ---------------------------------------------------------------------------

(define (link-values build)
  (or (tag-values* build 'link #f) '()))

(define (link-rows build)
  (define values (link-values build))
  (if (pair? values) (cdr values) '()))

(define (link-base build)
  (define values (link-values build))
  (if (pair? values) (car values) '(base 0)))

;; 连续 label + items 组成一个 data 块。
;; labels 是"链的列表": 一个位置可能有多个名字 ((d a) (d b))。
(define (split-data-runs items)
  (define runs '())
  (define cur-labels '())              ; 逆序的链列表
  (define cur-items '())
  (define (flush!)
    (when (or (pair? cur-labels) (pair? cur-items))
      (set! runs (cons (list (reverse cur-labels) (reverse cur-items)) runs))
      (set! cur-labels '())
      (set! cur-items '())))
  (for ([it (in-list items)])
    (cond
      [(label-form? it)
       (when (pair? cur-items) (flush!))
       (set! cur-labels (cons (cdr it) cur-labels))]
      [else (set! cur-items (cons it cur-items))]))
  (flush!)
  (reverse runs))

;; 单 label 仍是 (data (d table) body ...);
;; 同一位置多 label 写成 (data (d a) (d b) body ...)。
(define (data-runs->sexp items)
  (for/list ([run (in-list (split-data-runs items))])
    (define labels (car run))
    (define body (cadr run))
    (cons 'data (append labels body))))

(define (code-blocks->functions code)
  (for/list ([b (in-list (code-blocks code))])
    (list 'function (block-head b) (cons 'body (block-items b)))))

;; ---------------------------------------------------------------------------
;; 外部声明
;; ---------------------------------------------------------------------------

(define (external-units-decls extern-units)
  (define units (parse-units extern-units))
  (define label-decls (unit->label-decls units))
  (define data-decls
    (for/list ([d (in-list label-decls)]
               #:when (eq? (caddr d) 'data))
      (list 'data (cadr d))))
  (define function-decls
    (for/list ([d (in-list label-decls)]
               #:when (eq? (caddr d) 'function))
      (list 'function (cadr d))))
  (values function-decls data-decls))

(define (external-offsets tables names)
  (define allowed (make-hash))
  (for ([n (in-list names)]) (hash-set! allowed n #t))
  (append*
   (for/list ([t (in-list tables)])
     (define base (car t))
     (define rows (cdr t))
     (for/list ([row (in-list rows)]
                #:when (hash-ref allowed (cadr row) #f))
       (list 'offset (cadr row)
             (and (caddr row) (- (caddr row) base)))))))

;; ---------------------------------------------------------------------------
;; internal / external
;; ---------------------------------------------------------------------------

(define (internal-unit unit code data-items build)
  (define base (link-base build))
  (define base-value (cadr base))
  ;; unit 是可选接口：没跑 emit-unit 时不输出 declarations。
  (append
   (list 'internal)
   (if (pair? unit)
       (list (cons 'declarations (unit->label-decls (list unit))))
       '())
   (list
    (cons 'rich-data (data-runs->sexp data-items))
    (cons 'functions (code-blocks->functions code))
    (cons 'offsets
          (for/list ([row (in-list (link-rows build))])
            (list 'offset (cadr row)
                  (- (caddr row) base-value)))))))

(define (external-section extern-units externs)
  (define tables (extern-link-tables externs))
  (define-values (functions data)
    (external-units-decls extern-units))
  (define names
    (append (map cadr functions) (map cadr data)))
  (list 'external
        (cons 'rich-data data)
        (cons 'functions functions)
        (cons 'offsets (external-offsets tables names))))

;; ---------------------------------------------------------------------------
;; 入口
;; ---------------------------------------------------------------------------

(define (make-program unit code data-items build extern-units externs)
  (list 'program
        (internal-unit unit code data-items build)
        (external-section extern-units externs)))

(define (program-internal p)
  (cadr p))

(define (program-external p)
  (caddr p))
