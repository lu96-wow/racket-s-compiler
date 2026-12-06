#lang racket
;;; flatten/flatten.rkt
;;;
;;; label 链整理。没有 module / provide / require；名字就是完整链。
;;;
;;; 名字(name) : symbol | string | number  (只要求 equal? 能比较)
;;; 链(path)   : 非空名字列表, 例如 (a g)
;;;
;;; 一个位置可以有多个名字: 连续写多条 label 即可。
;;;
;;;   (label a f)
;;;   (label a g)      ; 同一位置, 两个链 = 两个名字
;;;
;;; 本层只做三件事:
;;;   * 拒绝已经删掉的 module / provide / require 形式；
;;;   * 检查 label 形状，并拒绝同一条链出现在两个位置；
;;;   * 收集“链 -> 位置槽”的名字表。
;;;
;;; 链本身已经是最终身份，不需要改写；链 -> 偏移 是 layout 的事。

(require (only-in "../sexp.rkt"
                  form? name? path? as-items))

(provide name?
         path?
         flatten-program
         flatten-inputs
         flatten-items)

;; ---------------------------------------------------------------------------
;; 形状
;; ---------------------------------------------------------------------------

(define (label-ish? x)
  (and (form? x) (eq? (car x) 'label)))

(define (removed-form? x)
  (and (form? x) (memq (car x) '(module provide require))))

(define (check-item! it)
  (cond
    [(removed-form? it)
     (error 'flatten "module / provide / require 已删除: ~e" it)]
    [(label-ish? it)
     (unless (and (path? (cdr it)))
       (error 'flatten "label needs at least one name, and only names: ~e" it))]
    [else (void)]))

;; ---------------------------------------------------------------------------
;; 入口
;; ---------------------------------------------------------------------------

;; 扫一个输入: 返回 (values 输出 item 列表 下一个位置槽)。
;; 名字表跨输入共享; 相邻 label 属于同一个槽, 非 label 之后的下一条 label 开新槽。
(define (scan-input input names slot)
  (define-values (rev-out _previous-was-label? _emitted-here slot*)
    (for/fold ([rev-out '()] [previous-was-label? #f] [emitted-here '()] [slot slot])
              ([it (in-list (as-items input))])
      (check-item! it)
      (cond
        [(label-ish? it)
         (define slot* (if previous-was-label? slot (add1 slot)))
         (define chain (cdr it))
         (define known (hash-ref names chain #f))
         (when known
           (unless (= known slot*)
             (error 'flatten "label ~s is defined in two places" chain)))
         (unless known (hash-set! names chain slot*))
         (if (member chain emitted-here)
             (values rev-out #t emitted-here slot*)     ; 同位置重复名字只写一次
             (values (cons it rev-out) #t (cons chain emitted-here) slot*))]
        [else
         (values (cons it rev-out) #f '() slot)])))
  (values (reverse rev-out) slot*))

;; flatten-inputs : (listof 输入)
;; -> (values (listof 原样 item 列表) 名字表)
;;   名字表 : 链 -> 位置槽。相邻的 label 形式属于同一个槽。
;;   多个输入共享一张名字表；输入顺序和 item 顺序都保持不变。
(define (flatten-inputs inputs)
  (define names (make-hash))
  (define-values (outs _slot)
    (for/fold ([outs '()] [slot -1]) ([input (in-list inputs)])
      (define-values (out slot*) (scan-input input names slot))
      (values (cons out outs) slot*)))
  (values (reverse outs) names))

;; flatten-program : (listof item) -> (listof item)   ; 单个输入
(define (flatten-program prog)
  (define-values (outs _names) (flatten-inputs (list prog)))
  (car outs))

;; flatten-items : 程序体 -> (values item 列表 名字表)
(define (flatten-items items)
  (flatten-inputs (list items)))
