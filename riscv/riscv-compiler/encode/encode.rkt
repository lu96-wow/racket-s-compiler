#lang racket
;;; encode/encode.rkt
;;;
;;; 最后一步: bound-layout -> (build ...)，每个段一坨字节。
;;;
;;; 输入是 bind-labels 之后的 layout:
;;;   ((phase bound)
;;;    (segments (segment (name s) (kind code) (start x) (end y) (align n)
;;;                       (items (offset k item) ...) (size n)) ...)
;;;    (anchors ...)
;;;    (symbols (symbol 链 段名 偏移 绝对地址) ...)
;;;    (problems))
;;;
;;; 每条 item 怎么落成字节:
;;;   label     不占字节
;;;   pad n     补 n 字节: code 段填合法指令(nop / c.nop), 其余填 0
;;;   bytes     原样
;;;   fill n b  n 个 b
;;;   value w v w 字节, 端序由 target.rkt 定; v 是整数或地址表达式
;;;   reserve n hole 段里的"n 字节位置": 不写字节
;;;   真指令    riscv-asm 编码; 目标地址 = 符号表 + 加数, 分支/跳转取相对偏移
;;;   远形式 / li / la   先由 riscv-help 展开成几条真指令, 再逐条编码
;;;
;;; kind = hole 的段走另一条路: 地址范围存在, 文件里没有字节,
;;; 产物是 (size n) + (bytes #"")。洞的内容不归本产物定义。
;;;
;;; (offset k ...) 是**断言**: 写出去的字节数必须正好让它落在 k。
;;; 不符说明 layout 和 encode 对尺寸的理解不一致, 直接报错(这是抓这类 bug 的地方)。

(require (only-in "../layout/layout.rkt"
                  layout-problems layout-phase layout-segments)
         "../layout/forms.rkt"
         (only-in "../bind-labels/bind.rkt"
                  layout-symbols layout-link layout-provides
                  symbol-row symbol-address eval-symbol-address)
         (only-in "../../riscv-help/main.rkt"
                  jump-jal jump-auipc-jalr
                  li load-pcrel load-pcrel-far)
         (only-in "../../riscv-help/ranges.rkt" split-hi-lo)
         (only-in "../../riscv-asm/base/register.rkt" register->number)
         "../target.rkt"
         "native-help.rkt"
         "insn.rkt")

(provide encode-layout)

;; ---------------------------------------------------------------------------
;; 小工具
;; ---------------------------------------------------------------------------

;; (offset k ...) 是断言: 走到这条 item 时, 已落的位置必须正好是 k。
;; 两种段(材料化 / hole)共用同一条断言, 所以两边的报错不会分叉。
(define (check-offset! name expected actual it)
  (unless (= expected actual)
    (error 'encode
           "段 ~a 的偏移不一致: layout 说 ~a, encode 算到 ~a (item ~e)"
           name expected actual it)))

;; 符号行是 (symbol 链 段名 偏移 绝对地址); 查找/取地址复用 bind-labels 的实现
(define (resolve-symbol symbols chain)
  (define row (symbol-row symbols chain))
  (unless row (error 'encode "undefined symbol: ~s" chain))
  (symbol-address row))

(define (value->bytes width value symbols)
  (integer->bytes width (eval-symbol-address value symbols)))

;; 操作数: 寄存器名/立即数原样交给 insn.rkt;
;; 控制转移的目标是链 -> 在原位置换成相对当前 item 的偏移。
(define (operands-at it here symbols)
  (cond
    [(control-form? it)
     (define target (normalize-path (control-target it)))
     (define pos (control-target-position it))
     (define ops (cdr it))
     (append (take ops pos)
             (list (- (resolve-symbol symbols target) here))
             (drop ops (add1 pos)))]
    [else (cdr it)]))

;; ---------------------------------------------------------------------------
;; 显式形式: 按固定序列展开成真指令
;; ---------------------------------------------------------------------------

;; branch-auipc-jalr 的 auipc 落点交给 riscv-help 的 jump-auipc-jalr: 它内部
;; 用 zero-register? 判 link, 整数 / x 名 / 别名都能正确分派。
;; 输出寄存器一律用架构名(x0..x31), 不写 ABI 别名。

;; 显式形式的目标都在 `code/insn.rkt` 的 jump-target-position 里定义;
;; 这里不重复猜操作数下标。
(define (control-distance it here symbols)
  (define target (normalize-path (control-target it)))
  (- (resolve-symbol symbols target) here))

;; (branch-jal cond rs1 rs2 L) = 反向条件分支 + jal
(define (encode-branch-jal it here symbols)
  (define cond (cadr it))
  (define d (control-distance it here symbols))
  (native-branch-long cond
                      (register->number (caddr it))
                      (register->number (cadddr it))
                      d
                      (lambda (offset) (jump-jal 'x0 offset))))

;; (branch-auipc-jalr tmp cond rs1 rs2 L) = 反向条件分支 + auipc+jalr
(define (encode-branch-auipc-jalr it here symbols)
  (define s (cadr it))
  (define cond (caddr it))
  (define d (control-distance it here symbols))
  (native-branch-long cond
                      (register->number (cadddr it))
                      (register->number (list-ref it 4))
                      d
                      (lambda (offset) (jump-auipc-jalr 'x0 offset #:scratch (list s)))))

;; (jump-auipc-jalr link base L): auipc base, hi ; jalr link, base, lo
;; base 和 link 都是显式操作数; link=x0 时 base 就是 scratch。
(define (encode-jump-auipc-jalr it here symbols)
  (define link (cadr it))
  (define base (caddr it))
  (define d (control-distance it here symbols))
  (define-values (hi lo) (split-hi-lo d))
  (list (list 'auipc base hi)
        (list 'jalr link base lo)))

;; (la-pcrel-li-add rd tmp 链): auipc + li + add, 然后用 nop 补到固定尺寸。
;; 为什么要补: layout 记的是**上界**(li 的最坏情况), 实际 li 往往更短;
;; 尺寸必须和 layout 说的一致, 否则后面的 offset 全错。
(define (la-pcrel-li-add-expansion target it here symbols)
  (define rd (cadr it))
  (define tmp (caddr it))
  (define d (- (eval-symbol-address (cadddr it) symbols) here))
  (define insns (load-pcrel-far rd d #:word-size (target-xlen target) #:scratch (list tmp)))
  (define used (* 4 (length insns)))
  (define total (item-size target it))
  (unless (<= used total)
    (error 'encode "(la-pcrel-li-add …) 展开成 ~a 字节, 超过 layout 给的 ~a" used total))
  (values insns (- total used)))

;; 一条代码 item 可能展开成几条真指令; 返回值是 byte list 的列表。
;;   plain  : 操作数里可能有链, 先换成偏移
;;   显式形式 / li / la-pcrel : riscv-help 已经给出带数字偏移的真指令
(define (encode-code-bytes target it here symbols)
  (define chunks '())
  (define (emit! bs) (set! chunks (cons bs chunks)))
  (define (emit-instruction! name operands)
    (define-values (word n) (encode-instruction target name operands))
    (emit! (integer->bytes n word)))
  (define (emit-all! insns)
    (for ([i (in-list insns)])
      (emit-instruction! (car i) (cdr i))))
  (unless (form? it)
    (error 'encode "code item 不是可编码的指令形式: ~e" it))
  (case (car it)
    [(la-pcrel-li-add)
     (define-values (insns pad) (la-pcrel-li-add-expansion target it here symbols))
     (emit-all! insns)
     (emit! (padding-bytes target 'code pad))]
    [(branch-jal)        (emit-all! (encode-branch-jal it here symbols))]
    [(branch-auipc-jalr) (emit-all! (encode-branch-auipc-jalr it here symbols))]
    [(jump-auipc-jalr)   (emit-all! (encode-jump-auipc-jalr it here symbols))]
    ;; (li rd 常量): 尺寸由 layout 用 instruction-size 精确算过, 这里用同一个展开器
    [(li) (emit-all! (li (cadr it) (caddr it) #:word-size (target-xlen target)))]
    ;; (la-pcrel rd expr): auipc + addi, 8 字节; layout/check 已经保证够得着
    [(la-pcrel) (define d (- (eval-symbol-address (caddr it) symbols) here))
                (emit-all! (load-pcrel (cadr it) d))]
    [else (emit-instruction! (car it) (operands-at it here symbols))])
  (reverse chunks))

;; ---------------------------------------------------------------------------
;; 段
;; ---------------------------------------------------------------------------

;; 一条 item 占多少字节由它自己决定; 两种段共用同一个 offset 游标与断言。
;; handle-item 返回"这条 item 推进了多少字节"。
(define (walk-segment name segment-start entries handle-item)
  (define cursor 0)
  (for ([entry (in-list entries)])
    (define item-offset (cadr entry))
    (define it (caddr entry))
    (check-offset! name item-offset cursor it)
    (set! cursor (+ cursor (handle-item it (+ segment-start item-offset)))))
  cursor)

;; value / bytes / fill 是数据 item 的三种落字节方式; data 段和 inline-data 共用。
(define (data-item-bytes x symbols)
  (cond
    [(value-form? x)
     (value->bytes (value-width x) (value-payload x) symbols)]
    [(bytes-form? x) (cdr x)]
    [(fill-form? x) (make-list (cadr x) (caddr x))]
    [else (error 'encode "bad data item: ~e" x)]))

;; hole 段: 地址范围存在, 文件里没有字节。
;; 本层**不解释**这些地址里放的是什么 —— 由加载器 / 程序 / 硬件定义, 与产物无关;
;; 这里只保证"位置"被完整推进了, 然后交出一段空字节。
;; items 只可能是 label / reserve(layout 已把 align 归一化成 reserve)。
;; 出现别的说明 layout 和 encode 对"这段是不是洞"的理解不一致, 直接报错。
(define (encode-hole-segment seg)
  (define name (segment-field seg 'name))
  (define start (segment-field seg 'start))
  (define size (segment-field seg 'size))
  (define reached
    (walk-segment
     name start (segment-items seg)
     (lambda (it _here)
       (cond
         [(label-form? it) 0]
         [(reserve-form? it) (reserve-size it)]
         [else
          (error 'encode
                 "hole 段 ~a 里出现了要写字节的 item(洞的内容不归本产物定义): ~e"
                 name it)]))))
  (unless (= reached size)
    (error 'encode "段 ~a 的尺寸不一致: 产物说 ~a, 位置只推进了 ~a" name size reached))
  (list 'segment
        (list 'name name)
        (list 'kind 'hole)
        (list 'start (segment-field seg 'start))
        (list 'size size)
        (list 'bytes #"")))

(define (encode-materialized-segment target seg symbols)
  (define name (segment-field seg 'name))
  (define kind (segment-field seg 'kind))
  (define start (segment-field seg 'start))
  (define size (segment-field seg 'size))
  (define entries (segment-items seg))

  (define chunks '())                     ; 逆序的 byte list
  (define (item-bytes it here)
    (cond
      [(label-form? it) '()]
      ;; (pad n): layout 已经把"对齐请求"换算成"要补多少个字节"
      [(pad-form? it) (padding-bytes target kind (cadr it))]
      ;; inline-data 是 code item, 但按 data item 落字节, 不交给 encode-code。
      [(inline-data-form? it)
       (append* (for/list ([x (in-list (inline-data-items it))])
                  (data-item-bytes x symbols)))]
      [(or (value-form? it) (bytes-form? it) (fill-form? it))
       (data-item-bytes it symbols)]
      [else (append* (encode-code-bytes target it here symbols))]))

  (define reached
    (walk-segment
     name start entries
     (lambda (it here)
       (define bs (item-bytes it here))
       (set! chunks (cons bs chunks))
       (length bs))))

  (unless (= reached size)
    (error 'encode "段 ~a 的尺寸不一致: 产物说 ~a, 实际写了 ~a 字节" name size reached))

  ;; 最终产物的段和布局产物同一个形状家族, 只是把 items 换成 bytes;
  ;; kind 要留着 —— loader 靠它决定可执行还是可写。
  (list 'segment
        (list 'name name)
        (list 'kind kind)
        (list 'start start)
        (list 'size size)
        (list 'bytes (list->bytes (append* (reverse chunks))))))

;; 两种段两种写法: 材料化的逐条落字节; hole 只推进位置。
;; 没有第三个分支 —— "洞从哪儿开始" 不作为状态存在, 它由段的 kind 声明。
(define (encode-segment target seg symbols)
  (if (eq? (segment-field seg 'kind) 'hole)
      (encode-hole-segment seg)
      (encode-materialized-segment target seg symbols)))

;; ---------------------------------------------------------------------------
;; 入口
;; ---------------------------------------------------------------------------

(define (encode-layout target bound-layout
                       #:unit [unit '()])
  (unless (eq? (layout-phase bound-layout) 'bound)
    (error 'encode
           "需要 bind-labels 之后的 bound-layout；先跑 bind-labels（当前 phase: ~e）"
           (layout-phase bound-layout)))
  (define problems (layout-problems bound-layout))
  (when (pair? problems)
    (error 'encode "bound-layout 还有未解决的 problems, 拒绝出产物:~%~a"
           (string-join
            (for/list ([p (in-list problems)])
              (format "  ~s" p))
            "\n")))
  (define symbols (layout-symbols bound-layout))
  ;; link / provides 原样搬运: 它们是 bind-labels 已经算好的, 本层不重算。
  (define link (layout-link bound-layout))
  (define provides (layout-provides bound-layout))
  (unless link
    (error 'encode "bound-layout 里没有 link 表: ~e" (map car bound-layout)))
  (unless provides
    (error 'encode "bound-layout 里没有 provides: ~e" (map car bound-layout)))
  ;; 核心产物只有 link + provides + segment；unit 是可选接口。
  (append
   (list 'build
         (cons 'link link)
         (cons 'provides provides))
   (if (null? unit) '() (list (cons 'unit (cdr unit))))
   (for/list ([seg (in-list (layout-segments bound-layout))])
     (encode-segment target seg symbols))))
