#lang racket
;;; test/compiler-test.rkt
;;;
;;; 汇编器契约测试:
;;;   - native 是默认基础语法
;;;   - 便利别名是另一个可选层
;;;   - code / layout / check / encode 不再假设“目标在最后一个操作数”

(require rackunit
         (only-in "../flow/flow.rkt"
                  run-flow flow-value default-flow)
         (only-in "../target.rkt" target-rv64-base)
         (only-in "../layout/layout.rkt" layout-problems)
         (only-in "../code/insn.rkt"
                  jump-target jump-target-position jump-register)
         (only-in "../encode/syntax/coverage.rkt" syntax-coverage)
         (only-in "../frontend/blockify.rkt" blockify))

(define target target-rv64-base)

;; ---------------------------------------------------------------------------
;; 小工具
;; ---------------------------------------------------------------------------

;; build = (build (link …) (segment …) …); 取段先按 tag 过滤。
(define (segments-of build)
  (filter (lambda (x) (eq? (car x) 'segment)) (cdr build)))

(define (seg-of build name)
  (findf (lambda (s)
           (eq? (cadr (assoc 'name (cdr s))) name))
         (segments-of build)))

(define (link-of build)
  (or (findf (lambda (x) (eq? (car x) 'link)) (cdr build))
      (error 'link-of "no link table in ~e" build)))

(define (seg-size build name)
  (cadr (assoc 'size (cdr (seg-of build name)))))

(define (seg-bytes build name)
  (for/list ([b (in-bytes (cadr (assoc 'bytes (cdr (seg-of build name)))))]) b))

(define (run-code selector src spec [rich '()])
  (run-flow target selector
            (list (cons 'rich-data rich)
                  (cons 'program-items src)
                  (cons 'layout-spec spec))))

(define code-spec
  '((segments (segment (name c) (kind code) (start #x1000) (end #x1100) (align 4)))
    (place c (main) (hot) (end))))

(define native-src
  '((label main)
    (sw 8 sp t0)
    (beq (hot) a0 a1)
    (jal x0 (end))
    (label hot)
    (ld t0 sp 8)
    (jalr x0 ra 0)
    (label end)
    (jalr x0 ra 0)))

;; golden bytes：native 写法逐字节对照。
(define expected-code-bytes
  '(35 36 81 0
    99 4 181 0
    111 0 192 0
    131 50 129 0
    103 128 0 0
    103 128 0 0))

;; ---------------------------------------------------------------------------
;; native 是唯一输入
;; ---------------------------------------------------------------------------

(define native-out (run-code default-flow native-src code-spec))
(check-equal? (layout-problems (flow-value native-out 'bound-layout)) '())
(check-equal? (seg-size (flow-value native-out 'build) 'c) 24)
(check-equal? (seg-bytes (flow-value native-out 'build) 'c) expected-code-bytes)

;; ---------------------------------------------------------------------------
;; native 分支操作数位置
;; ---------------------------------------------------------------------------

(check-equal? (jump-target '(beq (L) a0 a1)) '(L))
(check-equal? (jump-target '(ble (L) a0 a1)) '(L))
(check-equal? (jump-target '(beqz (L) a0)) '(L))
(check-equal? (jump-target '(c.beqz a0 (L))) '(L))
(check-equal? (jump-target '(j (L))) '(L))
(check-equal? (jump-target '(jal ra (L))) '(L))

(check-equal? (jump-target-position '(beq (L) a0 a1)) 0)
(check-equal? (jump-target-position '(c.beqz a0 (L))) 1)
(check-equal? (jump-target-position '(jal ra (L))) 1)
(check-equal? (jump-target-position '(j (L))) 0)

(check-equal? (jump-register '(jal ra (L))) 'ra)
(check-equal? (jump-register '(j (L))) 'x0)
(check-equal? (jump-register '(jalr x0 ra 0)) 'x0)

;; ---------------------------------------------------------------------------
;; native pseudo 分支也能显式写远形式
;; ---------------------------------------------------------------------------

(define far-src
  '((label main)
    ;; 前端显式选择远形式: ble = bge a1 a0, 用 branch-jal 而不是让后端自动升级
    (branch-jal bge a1 a0 (far))
    (label hot)
    (jalr x0 ra 0)
    (label far)
    (jalr x0 ra 0)))

(define far-spec
  '((segments (segment (name c) (kind code) (start #x1000) (end #x1100) (align 4))
              (segment (name d) (kind code) (start #x10000) (end #x11000) (align 4)))
    (place c (main) (hot))
    (place d (far))))

(define far-out (run-code default-flow far-src far-spec))
(check-equal? (layout-problems (flow-value far-out 'bound-layout)) '())
(check-equal? (seg-size (flow-value far-out 'build) 'c) 12)

;; ---------------------------------------------------------------------------
;; 数据 / li / la 不受顺序重构影响
;; ---------------------------------------------------------------------------

(define lit-src
  '((label main)
    (li t0 #x12345678)
    (la-pcrel t1 (d t))
    (jalr x0 ra 0)))

(define lit-rich
  '((label d t)
    (utf-stringz "x")))

(define lit-spec
  '((segments (segment (name c) (kind code) (start #x1000) (end #x1100) (align 4))
              (segment (name d) (kind data) (start #x8000) (end #x9000) (align 8)))
    (place c (main))
    (place d (d t))))

(define lit-out (run-code default-flow lit-src lit-spec lit-rich))
(check-equal? (seg-size (flow-value lit-out 'build) 'c) 20)
(check-equal? (seg-size (flow-value lit-out 'build) 'd) 2)
(check-equal? (seg-bytes (flow-value lit-out 'build) 'd) '(120 0))

;; ---------------------------------------------------------------------------
;; 远跳转: auipc+jalr 八字节, link 非零时它自己当 base, link=x0 时用显式 scratch
;; ---------------------------------------------------------------------------

(define farjump-spec
  '((segments (segment (name c) (kind code) (start #x1000) (end #x1100) (align 4))
              (segment (name d) (kind code) (start #x200000) (end #x201000) (align 4)))
    (place c (main) (after))
    (place d (far))))

;; beq 提供一条可达的 fallthrough, 中间夹一条 tail 远跳。
(define (farjump-bytes tail)
  (define out
    (run-code default-flow
              `((label main) (beq (after) a0 a1)
                ,tail
                (label after) (jalr x0 ra 0)
                (label far) (jalr x0 ra 0))
              farjump-spec))
  (check-equal? (layout-problems (flow-value out 'bound-layout)) '())
  (seg-bytes (flow-value out 'build) 'c))

;; 前端显式写 (jump-auipc-jalr ra ra (far)): auipc ra; jalr ra, ra, -4
(check-equal? (farjump-bytes '(jump-auipc-jalr ra ra (far)))
              '(99 6 181 0        ; bne a0, a1, +12   (跳过 8 字节的远跳)
                151 240 31 0      ; auipc ra, 0x1ff   -> 0x200004
                231 128 192 255   ; jalr ra, ra, -4   -> 0x200000
                103 128 0 0))     ; after: jalr x0, ra, 0

;; link 是零寄存器: auipc 的落点必须换成显式 scratch(t0), 不是 x0
(check-equal? (farjump-bytes '(jump-auipc-jalr x0 t0 (far)))
              '(99 6 181 0
                151 242 31 0      ; auipc t0, 0x1ff
                103 128 194 255   ; jalr x0, t0, -4
                103 128 0 0))

;; ---------------------------------------------------------------------------
;; 普通短形式超范围: check 报 problem, encode 拒绝; 不自动升级
;; ---------------------------------------------------------------------------

(define short-far-spec
  '((segments (segment (name c) (kind code) (start #x1000) (end #x1100) (align 4))
              (segment (name d) (kind code) (start #x200000) (end #x201000) (align 4)))
    (place c (main) (mid))
    (place d (far))))

(define short-far-src
  '((label main) (jal ra (far))
    (label mid) (jalr x0 ra 0)
    (label far) (jalr x0 ra 0)))

(define short-far-out
  (run-code (remove* '(encode emit-program) default-flow) short-far-src short-far-spec))
(check-true (pair? (layout-problems (flow-value short-far-out 'bound-layout))))
(check-not-false (memq 'out-of-range
                        (map car (layout-problems (flow-value short-far-out 'bound-layout)))))
(check-exn exn:fail?
           (lambda () (run-code default-flow short-far-src short-far-spec)))

;; ---------------------------------------------------------------------------
;; 产物带 link 表: (build (link (base …) (symbol 链 地址) …) (segment …) …)
;;
;; 只投影"名字 -> 绝对地址"两列; 段名/偏移是内部账, 不进 link 表。
;; ---------------------------------------------------------------------------

(define link-build (flow-value (run-code default-flow lit-src lit-spec lit-rich) 'build))

(check-equal? (car link-build) 'build)
(check-equal? (cadr link-build)                    ; spec 没给 (origin …) -> base 0
              '(link (base 0) (symbol (main) #x1000) (symbol (d t) #x8000)))
;; (link …) 之外仍然是段, 顺序和 layout 一致。
(check-equal? (map (lambda (x) (cadr (assoc 'name (cdr x)))) (segments-of link-build))
              '(c d))

;; base 跟着 spec 的 (origin …) 走。
(define origin-spec
  '((origin #x400000)
    (segments (segment (name c) (kind code) (start #x401000) (end #x402000) (align 4)))
    (place c (main))))
(define origin-build
  (flow-value (run-code default-flow '((label main) (jalr x0 ra 0)) origin-spec) 'build))
(check-equal? (link-of origin-build) '(link (base #x400000) (symbol (main) #x401000)))

;; 行按地址升序, 和段声明顺序无关。
(define shuffled-spec
  '((segments (segment (name hi) (kind code) (start #x9000) (end #x9FFF) (align 4))
              (segment (name lo) (kind code) (start #x1000) (end #x1FFF) (align 4)))
    (place hi (high))
    (place lo (low) (mid))))
(define shuffled-build
  (flow-value (run-code default-flow
                        '((label low) (branch-jal beq a0 a1 (high))
                          (label mid) (jalr x0 ra 0)
                          (label high) (jalr x0 ra 0))
                        shuffled-spec)
              'build))
;; 段声明顺序是 hi 在前, link 表仍然按地址升序。
(check-equal? (link-of shuffled-build)
              '(link (base 0)
                     (symbol (low) #x1000)
                     (symbol (mid) #x1008)
                     (symbol (high) #x9000)))

;; ---------------------------------------------------------------------------
;; native 覆盖应当是完整的
;; ---------------------------------------------------------------------------

(check-equal? (hash-ref (syntax-coverage) 'native-missing) 0)

;; ---------------------------------------------------------------------------
;; code 内嵌数据: inline-data
;;
;; inline-data 是 code 段里的静态数据。它是 block terminator: 执行不能
;; fallthrough 进去, 它后面的 label 必须是新 block 的 head, 可以 place。
;; ---------------------------------------------------------------------------

(define inline-src
  '((label main)
    (jal x0 (after))
    (align 8)
    (inline-data
      (value 8 (d table))
      (value 8 0))
    (label after)
    (jalr x0 ra 0)))

(define inline-rich '((label d table) (value 8 1)))

(define inline-spec
  '((segments (segment (name c) (kind code) (start #x1000) (end #x1100) (align 4))
              (segment (name d) (kind data) (start #x8000) (end #x9000) (align 8)))
    (place c (main) (after))
    (place d (d table))))

(define inline-out (run-code default-flow inline-src inline-spec inline-rich))
(define inline-bound (flow-value inline-out 'bound-layout))
(define inline-build (flow-value inline-out 'build))

(check-equal? (layout-problems inline-bound) '())
(check-equal? (seg-size inline-build 'c) 28)
(check-equal? (take (drop (seg-bytes inline-build 'c) 8) 16)
              '(0 128 0 0 0 0 0 0
                0 0 0 0 0 0 0 0))
(check-equal? (link-of inline-build)
              '(link (base 0)
                     (symbol (main) #x1000)
                     (symbol (after) #x1018)
                     (symbol (d table) #x8000)))

;; bytes / fill 的数字不能被 flatten 当成链。
(define inline-data-src
  '((label main)
    (jal x0 (after))
    (align 8)
    (inline-data
      (value 4 (d table))
      (bytes 1 2 3 4)
      (fill 4 255))
    (label after)
    (jalr x0 ra 0)))

(define inline-data-out
  (run-code default-flow inline-data-src inline-spec
            '((label d table) (value 8 1))))
(check-equal? (layout-problems (flow-value inline-data-out 'bound-layout)) '())
(check-equal? (take (drop (seg-bytes (flow-value inline-data-out 'build) 'c) 8) 12)
              '(0 128 0 0 1 2 3 4 255 255 255 255))

;; inline 内部的 value 走普通地址表达式: 加法 / 两个 label 的差。
(define inline-expr-src
  '((label main)
    (jal x0 (after))
    (align 8)
    (inline-data
      (value 8 (+ (d table) 8))
      (value 4 (- (d end) (d table))))
    (label after)
    (jalr x0 ra 0)))

(define inline-expr-spec
  '((segments (segment (name c) (kind code) (start #x1000) (end #x1100) (align 4))
              (segment (name d) (kind data) (start #x8000) (end #x9000) (align 8)))
    (place c (main) (after))
    (place d (d table) (d end))))

(define inline-expr-out
  (run-code default-flow inline-expr-src inline-expr-spec
            '((label d table) (value 8 1) (label d end))))
(check-equal? (layout-problems (flow-value inline-expr-out 'bound-layout)) '())
(check-equal? (take (drop (seg-bytes (flow-value inline-expr-out 'build) 'c) 8) 12)
              '(8 128 0 0 0 0 0 0 8 0 0 0))

;; inline 内部的 value 也要做最终宽度检查。
(define inline-narrow
  (run-flow target (remove* '(encode emit-program) default-flow)
            (list (cons 'program-items
                        '((label main) (jal x0 (after))
                          (align 8)
                          (inline-data (value 1 (d table)) (fill 3 0))
                          (label after) (jalr x0 ra 0)))
                  (cons 'rich-data '((label d table) (value 8 1)))
                  (cons 'layout-spec inline-spec))))
(check-not-false
 (memq 'value-out-of-range
       (map car (layout-problems (flow-value inline-narrow 'bound-layout)))))

;; 负例: inline-data 不能出现在 data 段。
(define inline-in-data
  (run-flow target '(layout)
            (list (cons 'code (blockify '((label main) (jalr x0 ra 0))))
                  (cons 'data-items '((label d table) (inline-data (value 8 1))))
                  (cons 'layout-spec
                        '((segments (segment (name c) (kind code) (start #x1000) (end #x1100) (align 4))
                                    (segment (name d) (kind data) (start #x8000) (end #x9000) (align 8)))
                          (place c (main))
                          (place d (d table)))))))
(check-not-false
 (memq 'data-code-mixed
       (map car (layout-problems (flow-value inline-in-data 'measured-layout)))))

;; 负例: inline 内不能有 label / align / reserve。
(check-exn exn:fail?
           (lambda ()
             (run-code default-flow
                       '((label main) (jal x0 (after))
                         (inline-data (label inside) (value 8 1))
                         (label after) (jalr x0 ra 0))
                       inline-spec)))
(check-exn exn:fail?
           (lambda ()
             (run-code default-flow
                       '((label main) (jal x0 (after))
                         (inline-data (align 8) (value 8 1))
                         (label after) (jalr x0 ra 0))
                       inline-spec)))

;; 负例: inline block 不能有 label head。
(check-exn exn:fail?
           (lambda ()
             (run-code default-flow
                       '((label main)
                         (align 8)
                         (inline-data (value 8 1))
                         (label after) (jalr x0 ra 0))
                       inline-spec)))

;; 负例: inline 不能是第一个 block。
(check-exn exn:fail?
           (lambda ()
             (run-code default-flow
                       '((inline-data (value 8 1))
                         (label after) (jalr x0 ra 0))
                       inline-spec)))

;; 负例: 控制转移不能指向 inline 内部(里面没有 label, 所以是 undefined)。
(check-exn exn:fail?
           (lambda ()
             (run-code default-flow
                       '((label main) (j (inside))
                         (align 8)
                         (inline-data (value 8 1))
                         (label after) (jalr x0 ra 0))
                       inline-spec)))

(displayln "compiler tests: ok")
