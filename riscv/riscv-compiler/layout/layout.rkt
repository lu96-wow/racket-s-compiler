#lang racket
;;; layout/layout.rkt
;;;
;;; 布局度量: code + data + layout 输入
;;;   -> ((phase measured) (segments ...) (anchors ...) (problems ...))
;;;
;;; 本层只产出“位置”，不产出绝对地址:
;;;   anchors  = label 的身份 + 段 + 段内偏移
;;;   problems = 放置 / 段 / fallthrough
;;;
;;; 绝对地址由 bind-labels 一次性绑定；目标距离、显式形式是否成立、
;;; value 宽度和段容量分别由 check / bind-labels 做最终检查。
;;; 只算, 不选择: 不升级远形式、不造 label、不填 scratch、不重排。
;;;
;;; 输入:
;;;   code    : 前端产出的 code
;;;             blocks : ((block <头 label 链列表> item ...) ...)   ; 身份 + 程序
;;;             falls  : ((fall from-id to-id) ...)                 ; 物理 fallthrough
;;;   data    : 普通 item 列表 ((label ...) (bytes ...) (fill n b)
;;;                              (value 宽度 值) (align n) (reserve n) ...)
;;;   layout  : ((segments (segment 名 kind start end align) ...)
;;;              (place 段名 链 ...) ...)
;;;
;;; 段 kind 只回答两个问题: 收哪些 item 类、对齐补出来的空间怎么落（见 forms.rkt）。
;;;   code/data -> (align n) 变 (pad n)，要材料化
;;;   hole      -> (align n) 变 (reserve n)，只推进位置，文件里没有字节
;;; 所以 hole 段的 items 永远只含 label / reserve; 清不清零不是本层的事。
;;;
;;; 代码里没有 section: 段归属只写在 layout 的 place 行里。
;;;
;;; 放置:
;;;   - 单位 = code 的块(代码) / 游程 run(数据, 没有控制流)
;;;   - place 行按**精确链**匹配块头或数据游程的 label
;;;   - 命中的块是一个 region 的锚点; 之后直到下一个锚点的块跟随它
;;;   - 段内顺序 = 源顺序; 不做前缀、不做按 kind 的自动落位
;;;   - 放完检查 fallthrough: 顺序后继必须紧挨在后面, 否则 broken-fallthrough

(require "../sexp.rkt"
         "../meta.rkt"
         "forms.rkt"
         (only-in "../code.rkt" code? code-blocks code-falls
                  block-head block-items fall-from fall-to))

(provide layout-program
         as-items
         layout-phase
         layout-origin
         layout-externs
         layout-problems
         layout-segments
         layout-anchors
         (struct-out run))

;; ---------------------------------------------------------------------------
;; 输入整形
;; ---------------------------------------------------------------------------



(define (clauses layout-spec key)
  (for/list ([x (in-list (as-items layout-spec))]
             #:when (and (form? x) (eq? (car x) key)))
    x))

;; ---------------------------------------------------------------------------
;; 段表 / place 行
;; ---------------------------------------------------------------------------

(struct segment (name kind start end align) #:transparent)

;; 解析后的段声明: start/end/size 仍可能是 #f, 要等地址求解后才变成整数。
(struct segment-decl (name kind start end size align) #:transparent)

;; 段声明: (segment (name s) (kind code) [(start x)] [(end y)|(size n)] (align k))
;;   (start …)  解: 给了就是固定地址(手写 spec / freestanding)
;;   (size …)   约束: 相对容量 -> end = start + size
;;   (end …)    约束: 绝对容量
;;   (align …)  约束: 段起点必须对齐到它; 缺 start 时 layout 用它递增求解
;; start 可以缺省 —— 地址由本层求解, 所以"页边界"这类约束能以 (align …)
;; 的形式流进来, 不必让上一层自己猜地址。end / size 至少给一个。
;; 产物多 (items …) (size …)，最终产物 (build) 把 items 换成 (bytes …)。
(define (align-up n align)
  (* align (quotient (+ n (sub1 align)) align)))

;; 从当前地址 base 对齐到 n 需要补多少字节。
(define (alignment-padding n base)
  (modulo (- n (modulo base n)) n))

;; 一条声明 -> segment-decl; start/end/size 允许 #f。
(define (parse-segment s)
  (unless (segment-form? s)
    (error 'layout "bad segment: ~e" s))
  (define (field key) (segment-field* s key #f))
  (define name  (field 'name))
  (define kind  (field 'kind))
  (define start (field 'start))
  (define end   (field 'end))
  (define size  (field 'size))
  (define align (field 'align))
  (unless (and (symbol? name)
               (segment-kind? kind)
               (or (not start) (exact-nonnegative-integer? start))
               (or (not end) (exact-nonnegative-integer? end))
               (or (not size) (exact-nonnegative-integer? size))
               (or end size)
               (exact-positive-integer? align))
    (error 'layout "bad segment: ~e" s))
  (segment-decl name kind start end size align))

(define (parse-segments layout-spec)
  (append*
   (for/list ([cl (in-list (clauses layout-spec 'segments))])
     (for/list ([s (in-list (cdr cl))])
       (parse-segment s)))))

;; 地址求解: start 缺省时按声明顺序递增。
;;   游标从 spec 的 (origin …) 起步(缺省 0), start = 对齐后的游标
;;   给了 start 就用它; end 缺省时 = start + 容量
;; 过了这一步, 段的 start/end 一定是整数, 下游不再需要关心地址从哪来。
(define (resolve-segment-starts decls origin)
  (define cursor origin)
  (for/list ([d (in-list decls)])
    (define align (segment-decl-align d))
    (define start* (or (segment-decl-start d) (align-up cursor align)))
    (define end* (or (segment-decl-end d) (+ start* (segment-decl-size d))))
    (set! cursor end*)
    (segment (segment-decl-name d) (segment-decl-kind d) start* end* align)))

;; 这次布局用的**镜像基址**: spec 里唯一的 (origin …), 缺省 0。
;; 它不参与布局计算以外的任何事, 但要跟着产物走: 绝对地址是“相对谁”的数,
;; 整体搬到别的地址时所有地址加 (新 base - base), 所以下游(link 表)必须知道它。
(define (origin-of layout-spec)
  (define rows (clauses layout-spec 'origin))
  (case (length rows)
    [(0) 0]
    [(1)
     (define row (car rows))
     (unless (= 2 (length row))
       (error 'layout "bad origin: ~e" row))
     (define origin (cadr row))
     (unless (exact-nonnegative-integer? origin)
       (error 'layout "origin must be a non-negative integer: ~e" origin))
     origin]
    [else
     (error 'layout "duplicate origin clause: ~e" rows)]))

(define (parse-places layout-spec)
  (for/list ([cl (in-list (clauses layout-spec 'place))])
    (unless (and (>= (length cl) 3) (symbol? (cadr cl)))
      (error 'layout "bad place: ~e" cl))
    (cons (cadr cl)
          (for/list ([c (in-list (cddr cl))])
            (or (normalize-path c) (error 'layout "bad chain in place: ~e" c))))))

;; ---------------------------------------------------------------------------
;; 段表自检
;; ---------------------------------------------------------------------------

(define (validate-segments segs problem!)
  (define names (map segment-name segs))
  (unless (= (length names) (length (remove-duplicates names)))
    (problem! `(segment-name-duplicated ,names)))
  (for ([s (in-list segs)])
    ;; 空段合法: start 可以等于 end(还没有内容的 section, 一个还没占地址的空洞…)。
    ;; 和 amd64 同一条规则; 只有 end < start 才是坏范围。
    (unless (<= (segment-start s) (segment-end s))
      (problem! `(segment-bad-range ,(segment-name s))))
    (unless (zero? (modulo (segment-start s) (segment-align s)))
      (problem! `(segment-misaligned ,(segment-name s) ,(segment-start s) ,(segment-align s)))))
  (define n (length segs))
  (for* ([i (in-range n)] [j (in-range n)] #:when (< i j))
    (define a (list-ref segs i))
    (define b (list-ref segs j))
    (when (and (< (segment-start a) (segment-end b))
               (< (segment-start b) (segment-end a)))
      (problem! `(segment-overlap ,(segment-name a) ,(segment-name b))))))

;; ---------------------------------------------------------------------------
;; 两种放置单位
;; ---------------------------------------------------------------------------

;; 代码: 前端产出的 code(s-exp)
(define (code-parts c)
  (unless (code? c)
    (error 'layout "expected code (blocks + falls); got: ~e" c))
  (values (code-blocks c) (code-falls c)))

;; 数据: 从一条 label 到下一条 label 之间的 item
(struct run (labels items) #:transparent)

(define (finish-run labels items runs)
  (if (or (pair? labels) (pair? items))
      (cons (run (reverse labels) (reverse items)) runs)
      runs))

(define (split-runs items)
  (define-values (runs labels cur-items)
    (for/fold ([runs '()] [labels '()] [cur-items '()])
              ([it (in-list items)])
      (cond
        [(label-form? it)
         ;; label 之前有 item: 上一段游程到此结束
         (if (pair? cur-items)
             (values (cons (run (reverse labels) (reverse cur-items)) runs)
                     (list (cdr it))
                     '())
             (values runs (cons (cdr it) labels) cur-items))]
        [else (values runs labels (cons it cur-items))])))
  (reverse (finish-run labels cur-items runs)))

;; ---------------------------------------------------------------------------
;; 放置
;; ---------------------------------------------------------------------------

(define (rules-of places by-name problem!)
  (for ([p (in-list places)])
    (unless (hash-ref by-name (car p) #f)
      (problem! `(unknown-segment ,(car p)))))
  (append* (for/list ([p (in-list places)]
                      #:when (hash-ref by-name (car p) #f))
             (for/list ([c (in-list (cdr p))]) (cons c (car p))))))

;; 某组 label 命中了哪些段(按规则, 精确匹配); 命中的链记到 matched 里
(define (matching-segments labels rules matched)
  (remove-duplicates
   (for*/list ([chain (in-list labels)]
               [rule (in-list rules)]
               #:when (equal? chain (car rule)))
     (hash-set! matched chain #t)
     (cdr rule))))

;; 代码块: 锚点 + 其后跟随的块; 每项是 (cons 全局下标 块)
;; 唯一的放置判定: 0 个命中 -> #f, 1 个 -> 段名, 多个 -> problem。
;; 命中的链同时记到 matched, 供最后检查 unmatched-place。
(define (match-placement labels rules matched problem!)
  (define hits (matching-segments labels rules matched))
  (case (length hits)
    [(0) #f]
    [(1) (car hits)]
    [else
     (problem! `(ambiguous-placement ,(car labels) ,@hits))
     #f]))

;; 代码块: 锚点 + 其后跟随的块; 每项是 (cons 全局下标 块)
(define (place-blocks blocks rules matched problem!)
  (define by-seg (make-hash))                 ; 段名 -> ((idx . block) ...) 源顺序
  (define current (box #f))
  (define (add! seg entry)
    (hash-update! by-seg seg (lambda (l) (append l (list entry))) '()))
  (for ([b (in-list blocks)] [idx (in-naturals)])
    (define entry (cons idx b))
    (define seg (match-placement (block-head b) rules matched problem!))
    (cond
      [seg
       (set-box! current seg)
       (add! seg entry)]
      ;; 没有锚点的块跟随上一个锚点所在段
      [(unbox current) (add! (unbox current) entry)]
      [else (problem! `(unplaced-block ,idx ,(block-head b)))]))
  by-seg)

;; 数据游程: 精确匹配, 不跟随(数据没有顺序执行)
(define (place-runs runs rules matched problem!)
  (define by-seg (make-hash))
  (for ([r (in-list runs)])
    (define labels (run-labels r))
    (cond
      [(null? labels) (problem! `(unlabeled-run ,(run-items r)))]
      [else
       (define seg (match-placement labels rules matched problem!))
       (if seg
           (hash-update! by-seg seg (lambda (l) (append l (list r))) '())
           (problem! `(unplaced ,(car labels))))]))
  by-seg)

;; ---------------------------------------------------------------------------
;; 度量: 段内单游标, align 补齐, 逐条累加
;; ---------------------------------------------------------------------------

(struct measured (segment items size blocks) #:transparent)
;; items   : (listof (list 'offset 偏移 item))
;; blocks  : 代码段里块的顺序 (listof (cons 全局下标 block)), 数据段为空

(define (measure target seg blks runs problem!)
  (define seg-name (segment-name seg))
  (define seg-kind (segment-kind seg))
  (define cursor 0)
  (define out '())

  ;; item 类别的合法性只有一张表(forms.rkt 的 item-kind-allowed-in?);
  ;; 这里只把"不合法"翻译成本层的问题名, 不在这里塞策略。
  (define (check-item-kind! it)
    (define ik (item-kind it))
    (unless (item-kind-allowed-in? ik seg-kind)
      (problem!
       (cond
         [(eq? seg-kind 'hole) `(hole-materialized-item ,seg-name ,cursor ,it)]
         [(eq? ik 'space)      `(reserve-outside-hole ,seg-name ,cursor ,it)]
         [(and (eq? ik 'materialized) (eq? seg-kind 'code))
          `(code-data-mixed ,seg-name ,cursor ,it)]
         [else `(data-code-mixed ,seg-name ,cursor ,it)]))))

  (define (emit! it sz)
    (check-item-kind! it)
    (set! out (cons (list 'offset cursor it) out))
    (set! cursor (+ cursor sz)))

  (define (emit-item! it)
    (cond
      [(align-form? it)
       (define n (cadr it))
       ;; "code 段的 align 必须是 4 的倍数"是 ISA 合法性, 不归本层: 只对齐, 不判。
       ;; align 是**绝对地址**对齐: 段 start 不一定被 item 的 n 整除,
       ;; 所以用 (start + cursor) 算, 不能只用段内 cursor。
       ;;
       ;; 产物里写**事实**不写请求, 但补出来的空间算不算文件字节由段 kind 定:
       ;;   code / data -> (pad k)       要材料化(nop / 0)
       ;;   hole        -> (reserve k)   只推进位置, 文件里没有
       ;; 这一句就是本层唯一的 kind 分叉: 它让 hole 段的 items 永远只含
       ;; label / reserve, encode 不用再判"洞从哪儿开始"。
       (define pad (alignment-padding n (+ (segment-start seg) cursor)))
       (emit! (if (eq? seg-kind 'hole) (list 'reserve pad) (list 'pad pad))
              pad)]
      [else (emit! it (item-size target it))]))

  (define (emit-labeled! labels items)
    (for ([chain (in-list labels)])
      (emit! (cons 'label chain) 0))
    (for ([it (in-list items)])
      (emit-item! it)))

  (for ([e (in-list blks)])
    (define b (cdr e))
    (emit-labeled! (block-head b) (block-items b)))

  (for ([r (in-list runs)])
    (emit-labeled! (run-labels r) (run-items r)))

  (measured seg (reverse out) cursor blks))

(define (measure-all target segs code-by-seg data-by-seg problem!)
  (for/list ([seg (in-list segs)])
    (define name (segment-name seg))
    (measure target seg (hash-ref code-by-seg name '()) (hash-ref data-by-seg name '()) problem!)))

;; ---------------------------------------------------------------------------
;; fallthrough 检查: 顺序后继必须紧挨着
;; ---------------------------------------------------------------------------

(define (check-fallthrough measured-segs falls problem!)
  (define pos (make-hash))                      ; 块下标 -> (cons 段名 段内序号)
  (define labels-of (make-hash))                ; 块下标 -> 块头 labels
  (for ([m (in-list measured-segs)])
    (for ([e (in-list (measured-blocks m))] [i (in-naturals)])
      (hash-set! pos (car e) (cons (segment-name (measured-segment m)) i))
      (hash-set! labels-of (car e) (block-head (cdr e)))))
  (for ([f (in-list falls)])
    (define from (fall-from f))
    (define to (fall-to f))
    (define p (hash-ref pos from #f))
    (define q (hash-ref pos to #f))
    (unless (and p q
                 (equal? (car p) (car q))
                 (= (cdr q) (add1 (cdr p))))
      (problem! `(broken-fallthrough ,from ,to
                                     ,(hash-ref labels-of from '())
                                     ,(hash-ref labels-of to '()))))))

;; ---------------------------------------------------------------------------
;; anchors / 临时位置
;; ---------------------------------------------------------------------------

;; anchor 行: (anchor 链 段名 偏移) —— 只有位置, 没有绝对地址
(define (collect-anchors measured-segs)
  (for*/list ([m (in-list measured-segs)]
              [entry (in-list (measured-items m))]
              #:when (label-form? (caddr entry)))
    (define off (cadr entry))
    (define path (cdr (caddr entry)))
    (define seg (measured-segment m))
    (list 'anchor path (segment-name seg) off)))

;; ---------------------------------------------------------------------------
;; 输出
;; ---------------------------------------------------------------------------

(define (make-measured-layout origin externs measured-segs anchors problems)
  (list (list 'phase 'measured)
        (list 'origin origin)
        (cons 'externs externs)
        (cons 'segments
              (for/list ([m (in-list measured-segs)])
                (define seg (measured-segment m))
                (list 'segment
                      (list 'name (segment-name seg))
                      (list 'kind (segment-kind seg))
                      (list 'start (segment-start seg))
                      (list 'end (segment-end seg))
                      (list 'align (segment-align seg))
                      (cons 'items (measured-items m))
                      (list 'size (measured-size m)))))
        (cons 'anchors anchors)
        (cons 'problems problems)))

;; ---------------------------------------------------------------------------
;; 入口
;; ---------------------------------------------------------------------------

(define (layout-program target code data layout-spec [externs '()])
  (define origin (origin-of layout-spec))
  (define segs (resolve-segment-starts (parse-segments layout-spec) origin))
  (define places (parse-places layout-spec))
  (define problems '())
  (define (problem! p) (set! problems (cons p problems)))

  (validate-segments segs problem!)
  (define by-name (for/hash ([s (in-list segs)]) (values (segment-name s) s)))
  (define rules (rules-of places by-name problem!))

  (define-values (blocks falls) (code-parts code))
  (define matched (make-hash))             ; 用到过的 place 链
  (define code-by-seg (place-blocks blocks rules matched problem!))
  (define data-by-seg (place-runs (split-runs (as-items data)) rules matched problem!))

  ;; place 里的链一次都没命中: 写错名字, 或指的是块内的位置标记(块不能拆)
  (for ([rule (in-list rules)])
    (unless (hash-ref matched (car rule) #f)
      (problem! `(unmatched-place ,(car rule)))))
  (define measured-segs (measure-all target segs code-by-seg data-by-seg problem!))
  (check-fallthrough measured-segs falls problem!)
  (define anchors (collect-anchors measured-segs))

  (make-measured-layout origin externs measured-segs anchors
                (reverse problems)))

;; 产物字段的便捷访问器(测试/上层用)。
;; layout 是行列表; 标量行和多值行分开读。
(define (layout-row-value layout key)
  (row-ref* layout key #f))

(define (layout-row-values layout key)
  (row-values* layout key #f))

(define (layout-phase layout) (layout-row-value layout 'phase))

;; 这次布局用的镜像基址(spec 的 (origin …), 缺省 0)。
(define (layout-origin layout) (layout-row-value layout 'origin))

;; 输入侧 link 表的行 ((symbol 链 地址|#f) …), 原样带下去给 bind-labels。
(define (layout-externs layout) (layout-row-values layout 'externs))
(define (layout-problems layout) (layout-row-values layout 'problems))
(define (layout-segments layout) (layout-row-values layout 'segments))
(define (layout-anchors layout) (layout-row-values layout 'anchors))
