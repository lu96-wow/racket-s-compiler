#lang racket
;;; flow/flow.rkt
;;;
;;; 构建流: 用一张 stage 表 + 一个名字列表把各层串起来。
;;;
;;;   (run-flow target
;;;             (list 'expand-data 'flatten 'lower-code 'validate
;;;                   'emit-unit 'layout 'check 'bind-labels 'encode 'emit-program)
;;;             '((rich-data . …) (program-items . …) (layout-spec . …)))
;;;
;;;   输入是 canonical native；没有可选别名层。
;;;
;;;   核心后端只有 validate → layout → check → bind-labels → encode（见 core-flow），
;;;   输入 code + data-items + layout-spec。flatten / emit-unit / emit-program
;;;   是**可选功能层**：只有需要 label 名字表或跨单元接口时才加进流。
;;;
;;; 每个 stage 声明两件事:
;;;   requires : 跑之前"在途值"里必须有哪些名字
;;;   provides : 跑完写入哪些名字（可以多个 = 多向传递）
;;;
;;; 于是:
;;;   * 可选   = 不写进列表
;;;   * 顺序   = 列表顺序
;;;   * 平层   = 两个 stage 的 provides 相同（例如 layout 与 check 都产 measured-layout），
;;;              写哪个、写几次都由列表决定
;;;   * 依赖   = 运行到某步时按 requires 检查，缺了就报错并给出"谁能提供"
;;;   * target = run-flow 的显式参数，stage run 接收 (target in)
;;;
;;; stage 名字是契约；目录名现在也叫这个，但**流只认名字**，不认目录结构。

(require (only-in "../program.rkt" make-program)
         (only-in "../unit.rkt" make-unit)
         (only-in "../expand-data/expand.rkt" expand-data)
         (only-in "../flatten/flatten.rkt" flatten-inputs)
         (only-in "../externs.rkt" extern-names extern-rows)
         (only-in "../target.rkt" target-xlen)
         (only-in "../frontend/blockify.rkt" blockify)
         (only-in "../code/validate.rkt" validate-code)
         (only-in "../layout/layout.rkt" layout-program)
         (only-in "../check/check.rkt" check-layout)
         (only-in "../bind-labels/bind.rkt" bind-labels)
         (only-in "../encode/encode.rkt" encode-layout))

(provide (struct-out stage)
         stage-table
         stage-names
         providers-of
         stage-groups
         group-names
         select-stages
         run-flow
         run-stage
         compile
         flow-value
         core-flow
         default-flow)

;; ---------------------------------------------------------------------------
;; 在途值（名字就是契约）
;;
;;   rich-data      人写的 rich 数据（expand-data 的输入）
;;   extern-units   上一份 build 的 unit（布局前接口）                    [可选]
;;   unit            布局前接口（label 声明 / 类型）                      [可选]
;;   data-items     核心数据 item（label / bytes / fill / value / align / pad）
;;   program-items  扁平的程序 item（label 链直接是最终名字）
;;   names          flatten 建的名字表（链 -> 位置）                       [可选]
;;   code           前端产出的 (code (blocks ...) (falls ...))
;;   measured-layout 度量/检查产物（segments + anchors + problems）
;;   bound-layout    绑定产物（segments + anchors + symbols + problems）
;;   build           最终产物；核心是 link + provides + segment，unit 按需出现
;;
;;   外部输入（seed）：code / data-items / layout-spec
;;   前端便利 seed（可选）：rich-data / program-items / externs
;; ---------------------------------------------------------------------------

(struct stage (name requires provides run doc) #:transparent)

;; requires 里的一项: 名字, 或 (optional 名字)。
;;   (optional x) = 在途值里有 x 就作为输入传进去, 没有也不报错。
;;   层的 run 必须能处理"缺这个输入"的情况(给缺省)。
(define (optional-requirement? r) (and (pair? r) (eq? (car r) 'optional)))
(define (requirement-name r) (if (optional-requirement? r) (cadr r) r))

(define stage-table
  (hash
   'expand-data
   (stage 'expand-data '(rich-data) '(data-items)
          (lambda (_target in) (hash 'data-items (expand-data (hash-ref in 'rich-data))))
          "数据定义: rich 数据 -> 核心 item（宽度/值域/字符串/数组/地址字）")

   'flatten
   (stage 'flatten
          '(program-items data-items)
          '(program-items data-items names)
          (lambda (_target in)
            (define-values (outs names)
              (flatten-inputs (list (hash-ref in 'program-items)
                                    (hash-ref in 'data-items))))
            (hash 'program-items (list-ref outs 0)
                  'data-items (list-ref outs 1)
                  'names names))
          "label 链整理 + 名字表（程序和数据共享一张表）；没有 module")

   'lower-code
   (stage 'lower-code '((optional program-items) (optional code)) '(code)
          (lambda (_target in)
            (hash 'code
                  (or (hash-ref in 'code #f)
                      (and (hash-ref in 'program-items #f)
                           (blockify (hash-ref in 'program-items)))
                      (error 'flow "lower-code 需要 code 或 program-items"))))
          "前端结构: 扁平 item -> code(blocks + falls)；不建 succ/root，不做 DCE")

   'validate
   (stage 'validate '(code) '(code)
          (lambda (_target in)
            (hash 'code (validate-code (hash-ref in 'code))))
          "校验 code 的显式控制转移 arity/形状；不改代码")

   'emit-unit
   (stage 'emit-unit
          '(code data-items)
          '(unit)
          (lambda (target in)
            (hash 'unit
                  (make-unit target
                             (hash-ref in 'code)
                             (hash-ref in 'data-items))))
          "布局前接口: label 声明 / label kind；不含地址/offset")

   'layout
   (stage 'layout '(code data-items layout-spec (optional externs))
          '(measured-layout)
          (lambda (target in)
            (hash 'measured-layout
                  (layout-program target
                                  (hash-ref in 'code)
                                  (hash-ref in 'data-items)
                                  (hash-ref in 'layout-spec)
                                  (extern-rows (hash-ref in 'externs '())))))
          "布局度量: 放置 + 尺寸 + anchors/problems（无绝对地址，不选形式）")

   'check
   (stage 'check '(measured-layout) '(measured-layout)
          (lambda (target in)
            (hash 'measured-layout
                  (check-layout target (hash-ref in 'measured-layout))))
          "显式形式检查: 目标/范围/scratch/近 la；只报 problems，不改尺寸")

   'bind-labels
   (stage 'bind-labels '(measured-layout) '(bound-layout)
          (lambda (_target in)
            (hash 'bound-layout
                  (bind-labels (hash-ref in 'measured-layout))))
          "地址绑定: anchors -> symbols（偏移 -> 绝对地址）+ link/provides + 宽度/容量检查")

   'encode
   (stage 'encode
          '(bound-layout (optional unit))
          '(build)
          (lambda (target in)
            (hash 'build
                  (encode-layout target
                                 (hash-ref in 'bound-layout)
                                 #:unit (hash-ref in 'unit '()))))
          "编码: bound-layout -> (build …)；有 problem 就拒绝出产物")

   'emit-program
   (stage 'emit-program
          '(build (optional unit) code data-items
                  (optional extern-units)
                  (optional externs))
          '(program)
          (lambda (_target in)
            (hash 'program
                  (make-program (hash-ref in 'unit '())
                                (hash-ref in 'code)
                                (hash-ref in 'data-items)
                                (hash-ref in 'build)
                                (hash-ref in 'extern-units '())
                                (hash-ref in 'externs '()))))
          "最终 s-exp: (program (internal ...) (external ...))")))

;; ---------------------------------------------------------------------------
;; 查询
;; ---------------------------------------------------------------------------

(define (stage-names) (sort (hash-keys stage-table) symbol<?))

(define (providers-of value)
  (sort (for/list ([st (in-list (hash-values stage-table))]
                   #:when (memq value (stage-provides st)))
          (stage-name st))
        symbol<?))

;; 核心后端: 只吃 code + data-items + layout-spec，不认 unit。
(define core-flow
  '(validate layout check bind-labels encode))

;; 默认流: 核心后端 + 全部可选功能层（label 名字表 / 跨单元接口 / program 壳）。
;; 可选层不写进流就等于关闭；默认保留是为了兼容完整流水线的调用方。
(define default-flow
  '(expand-data flatten lower-code validate emit-unit layout check bind-labels encode emit-program))

;; ---------------------------------------------------------------------------
;; 选择器: 层名 / 层组 / 任意片段
;; ---------------------------------------------------------------------------

;; 层组 = 常用片段的预定义列表。组名不能和层名重名。
;; 组里只写层名; 想临时组合就直接写列表, 不必先定义组。
;;
;; 核心后端和后端组都只含尺寸/地址/编码层；下面这些是**可选功能**：
;;   data   = expand-data       rich 数据 -> 核心 data item
;;   lower  = lower-code        扁平 item -> code
;;   labels  = flatten          label 链整理 + 名字表
;;   (emit-unit / emit-program 是跨单元接口与最终 program 壳，按需单写)
(define stage-groups
  (hash
   'core     core-flow
   'data     '(expand-data)
   'lower    '(lower-code)
   'labels   '(flatten)
   'frontend '(expand-data flatten lower-code)
   'backend  core-flow
   'all      default-flow
   'full     default-flow))

(define (group-names)
  (sort (hash-keys stage-groups) symbol<?))

;; 启动时自检: 组名不占层名, 组里只有已知层。
(for ([(g stages) (in-hash stage-groups)])
  (when (hash-has-key? stage-table g)
    (error 'flow "stage group ~a conflicts with a stage name" g))
  (unless (and (list? stages)
               (andmap symbol? stages)
               (andmap (lambda (s) (hash-has-key? stage-table s)) stages))
    (error 'flow "bad stage group ~a: ~e" g stages)))

;; selector -> 扁平层名列表
;;
;;   'validate               单层
;;   'frontend               层组
;;   '(frontend backend)     多个层/组, 按顺序展开
;;   '((expand-data flatten)) 任意片段; 嵌套列表也按顺序展开
;;
;; 返回的列表仍然由 run-flow 按顺序执行, 所以"层组"只是写法, 没有额外语义。
(define (select-stages selector)
  (define (walk x)
    (cond
      [(symbol? x)
       (cond
         [(hash-has-key? stage-table x) (list x)]
         [(hash-has-key? stage-groups x) (hash-ref stage-groups x)]
         [else
          (error 'select-stages
                 "未知的层或层组 `~a`；已知层: ~a；已知组: ~a"
                 x (stage-names) (group-names))])]
      [(list? x) (append* (for/list ([y (in-list x)]) (walk y)))]
      [else
       (error 'select-stages
              "选择器只能是层名/组名或它们的列表: ~e" x)]))
  (walk selector))

;; ---------------------------------------------------------------------------
;; 跑
;; ---------------------------------------------------------------------------

;; seed 既可以是 (名字 . 值) 列表, 也可以直接是上一趟 run-flow 的 context。
;; 后者用来做"片段测试": 跑完前面, 把 context 喂给下一段。
(define (seed-context seeds)
  (define ctx (make-hash))
  (cond
    [(hash? seeds)
     (for ([(k v) (in-hash seeds)]) (hash-set! ctx k v))]
    [(and (list? seeds) (andmap pair? seeds))
     (for ([p (in-list seeds)]) (hash-set! ctx (car p) (cdr p)))]
    [else
     (error 'run-flow
            "seeds 必须是 (名字 . 值) 列表或 context hash: ~e" seeds)])
  ctx)

(define (run-flow target selector [seeds '()])
  (define names (select-stages selector))
  (define ctx (seed-context seeds))
  (for ([n (in-list names)] [step (in-naturals)])
    (define st (hash-ref stage-table n))
    (for ([r (in-list (stage-requires st))]
          #:unless (optional-requirement? r))
      (unless (hash-has-key? ctx (requirement-name r))
        (error 'run-flow
               "第 ~a 步 `~a` 需要 `~a`，但它前面没有层产出它，seed 里也没有。~a"
               step n (requirement-name r)
               (let ([ps (providers-of (requirement-name r))])
                 (if (null? ps) "" (format "能产出它的是: ~a" ps))))))
    ;; 可选输入: 在途值里有才传进去(层自己给缺省)
    (define in (for/hash ([r (in-list (stage-requires st))]
                          #:when (hash-has-key? ctx (requirement-name r)))
                 (values (requirement-name r) (hash-ref ctx (requirement-name r)))))
    (for ([(k v) (in-hash ((stage-run st) target in))]) (hash-set! ctx k v)))
  ctx)

;; 单层: 只返回这层 provides 的值, 不带 seed 和其它上下文。
;; 要跑片段/层组用 run-flow。
(define (run-stage target name [seeds '()])
  (unless (and (symbol? name) (hash-has-key? stage-table name))
    (error 'run-stage
           "~a 不是层名；已知层: ~a；已知组: ~a（层组/片段用 run-flow）"
           name (stage-names) (group-names)))
  (define st (hash-ref stage-table name))
  (define ctx (run-flow target (list name) seeds))
  (for/hash ([v (in-list (stage-provides st))])
    (values v (hash-ref ctx v))))

(define (flow-value ctx name)
  (hash-ref ctx name
            (lambda () (error 'flow-value "流里没有 `~a`（有的: ~a）" name (hash-keys ctx)))))

;; 统一编译入口: target + seed (+ 可选 flow) -> build。
;; 只做组合, 不增加任何层语义。
(define (compile target seeds [flow default-flow])
  (flow-value (run-flow target flow seeds) 'build))
