#lang racket
;;; tools/instruction-effects/roles.rkt
;;;
;;; 第 2 层：resolved -> roles。
;;;
;;; 这一层只回答“这个操作数在语义上是什么角色”：
;;;
;;;   (write-gpr x10)
;;;   (write-fpr f0)
;;;   (write-gpr-pair x10)
;;;   (write-vector v4)
;;;   (implicit-write-gpr x2)
;;;   (write-csr mstatus 768)
;;;   (write-csr-if-rs1-nonzero mstatus 768 x0)
;;;   (write-csr-if-zimm-nonzero mstatus 768 1)
;;;   (write-csr-fixed vl 3104)
;;;   (read-gpr x11)
;;;   (read-vector "vs2" v2)
;;;   (read-csr mstatus 768)
;;;
;;; 它不展开寄存器对、不展开向量组、不丢 x0；这些在 lower 层做。

(require racket/list
         racket/match
         racket/string
         "../../encode/syntax/csr.rkt"
         "context.rkt"
         "tables.rkt"
         "registers.rkt")

(provide resolved->roles
         roles-instruction-name
         roles-items)

;; ---------------------------------------------------------------------------
;; 小工具
;; ---------------------------------------------------------------------------

(define (zero-immediate? v)
  (and (exact-integer? v) (zero? v)))

(define (token-value tokens token)
  (cond
    [(assoc token tokens) => cdr]
    [else (error 'resolved->roles "missing operand ~a in ~s" token tokens)]))

(define (write-gpr-role v) (list 'write-gpr (need-gpr 'resolved->roles v)))
(define (write-fpr-role v) (list 'write-fpr (need-fpr 'resolved->roles v)))
(define (write-vector-role v) (list 'write-vector (need-vreg 'resolved->roles v)))
(define (write-gpr-pair-role v) (list 'write-gpr-pair (need-gpr 'resolved->roles v)))
(define (implicit-write-gpr-role x) (list 'implicit-write-gpr x))
(define (read-gpr-role v) (list 'read-gpr (need-gpr 'resolved->roles v)))
(define (read-fpr-role v) (list 'read-fpr (need-fpr 'resolved->roles v)))
(define (read-gpr-pair-role v) (list 'read-gpr-pair (need-gpr 'resolved->roles v)))
(define (read-vector-role token v)
  (list 'read-vector token (need-vreg 'resolved->roles v)))
(define (implicit-read-gpr-role x) (list 'implicit-read-gpr x))
(define read-mask-role '(read-mask))

;; ---------------------------------------------------------------------------
;; token -> role
;; ---------------------------------------------------------------------------

(define (destination-token->roles name ext xlen token tokens)
  (cond
    [(not (recognized-destination-token? token)) '()]
    [else
     (define v (token-value tokens token))
     (cond
       [(equal? token "vd")
        (list (write-vector-role v))]

       [(member token pair-tokens)
        (list (write-gpr-pair-role v))]

       [(equal? token "rd_p")
        (if (fp-extension? ext)
            (list (write-fpr-role v))
            (list (write-gpr-role v)))]

       [(equal? token "rd")
        (cond
          [(or (eq? name 'amocas.q)
               (and (eq? name 'amocas.d) (eq? xlen 'rv32)))
           (list (write-gpr-pair-role v))]
          [(and (vector-extension? ext) (eq? name 'vfmv.f.s))
           (list (write-fpr-role v))]
          [(fp-extension? ext)
           (if (fp-gpr-destination? name)
               (list (write-gpr-role v))
               (list (write-fpr-role v)))]
          [(vector-extension? ext)
           (list (write-gpr-role v))]
          [else
           (list (write-gpr-role v))])]

       [(member token single-gpr-tokens)
        (list (write-gpr-role v))]

       [else '()])]))

(define (destination-roles name ext xlen tokens)
  (append*
   (for/list ([token (in-list (map car tokens))])
     (destination-token->roles name ext xlen token tokens))))

;; ---------------------------------------------------------------------------
;; 隐式写
;; ---------------------------------------------------------------------------

;; c_rlist 是编码字段 4..15；nreg = (rlist == 15) ? 13 : rlist - 3。
(define (rlist-registers who rlist)
  (define nreg
    (cond
      [(exact-integer? rlist)
       (unless (<= 4 rlist 15)
         (error who "c_rlist must be 4..15, got ~e" rlist))
       (if (= rlist 15) 13 (- rlist 3))]
      [(list? rlist)
       (error who
              "c_rlist must be the encoded integer 4..15; explicit register lists are not encoded by this tool: ~e"
              rlist)]
      [else (error who "c_rlist must be an integer 4..15, got ~e" rlist)]))
  (define ordered
    (append '(x1 x8 x9)
            (for/list ([n (in-range 18 28)]) (string->symbol (format "x~a" n)))))
  (take ordered nreg))

(define (c-sreg-value who v)
  (define x (need-gpr who v))
  (cond
    ;; 不透明身份不校验编码范围；物理名才限 x8..x15。
    [(not (physical-gpr? x)) x]
    [else
     (define n (register-number x))
     (unless (<= 8 n 15)
       (error who "Zcmp sreg operand must be x8..x15, got ~a" x))
     x]))

(define (implicit-write-roles name tokens)
  (define (implicit-gprs xs) (map implicit-write-gpr-role xs))
  (case name
    [(c.addi16sp) (implicit-gprs '(x2))]
    [(c.jal c.jalr cm.jalt) (implicit-gprs '(x1))]
    [(cm.push) (implicit-gprs '(x2))]
    [(cm.pop cm.popret)
     (implicit-gprs
      (append (rlist-registers 'resolved->roles (token-value tokens "c_rlist"))
              '(x2)))]
    [(cm.popretz)
     (implicit-gprs
      (append (rlist-registers 'resolved->roles (token-value tokens "c_rlist"))
              '(x2 x10)))]
    [(cm.mvsa01)
     (implicit-gprs
      (list (c-sreg-value 'resolved->roles (token-value tokens "c_sreg1"))
            (c-sreg-value 'resolved->roles (token-value tokens "c_sreg2"))))]
    [(cm.mva01s) (implicit-gprs '(x10 x11))]
    [else '()]))

;; ---------------------------------------------------------------------------
;; token -> read role
;; ---------------------------------------------------------------------------

(define (gpr-source-token->roles name ext xlen token v)
  (cond
    [(member token source-pair-tokens)
     (list (read-gpr-pair-role v))]

    [(member token read-write-tokens)
     (list (read-gpr-role v))]

    [(equal? token "rs1_p")
     (list (read-gpr-role v))]

    [(equal? token "rs2_p")
     (if (and (fp-extension? ext) (string-prefix? (symbol->string name) "c.f"))
         (list (read-fpr-role v))
         (list (read-gpr-role v)))]

    [(equal? token "c_rs2")
     (if (fp-extension? ext)
         (list (read-fpr-role v))
         (list (read-gpr-role v)))]

    [(and (equal? token "rs2")
          (or (eq? name 'amocas.q)
              (and (eq? name 'amocas.d) (eq? xlen 'rv32))))
     (list (read-gpr-pair-role v))]

    [(member token '("rs1_n0" "c_rs1_n0" "c_rs2_n0"))
     (list (read-gpr-role v))]

    [(equal? token "rs1")
     (cond
       [(vector-extension? ext)
        (if (vector-source-is-fpr? name token)
            (list (read-fpr-role v))
            (list (read-gpr-role v)))]
       [(fp-extension? ext)
        (if (fp-source-is-gpr? name token)
            (list (read-gpr-role v))
            (list (read-fpr-role v)))]
       [else (list (read-gpr-role v))])]

    [(equal? token "rs2")
     (cond
       [(vector-extension? ext) (list (read-gpr-role v))]
       [(fp-extension? ext)
        (if (fp-source-is-gpr? name token)
            (list (read-gpr-role v))
            (list (read-fpr-role v)))]
       [else (list (read-gpr-role v))])]

    [(equal? token "rs3")
     (if (fp-extension? ext)
         (list (read-fpr-role v))
         (list (read-gpr-role v)))]

    [else '()]))

(define (source-roles name ext xlen tokens)
  (append*
   (for/list ([token (in-list (map car tokens))])
     (cond
       [(equal? token "vm")
        (if (zero-immediate? (token-value tokens token))
            (list read-mask-role)
            '())]

       [(member token source-vector-tokens)
        (list (read-vector-role token (token-value tokens token)))]

       [(and (equal? token "rs1") (fli-rs1-immediate? name))
        '()]

       [(or (member token source-gpr-tokens)
            (member token source-pair-tokens)
            (member token read-write-tokens))
        (gpr-source-token->roles name ext xlen token (token-value tokens token))]

       [else '()]))))

;; ---------------------------------------------------------------------------
;; 隐式读
;; ---------------------------------------------------------------------------

(define (implicit-read-roles name tokens)
  (define (implicit-gprs xs) (map implicit-read-gpr-role xs))
  (case name
    [(c.addi4spn c.addi16sp) (implicit-gprs '(x2))]
    [(c.lwsp c.ldsp c.flwsp c.fldsp) (implicit-gprs '(x2))]
    [(c.swsp c.sdsp c.fswsp c.fsdsp) (implicit-gprs '(x2))]
    [(cm.push)
     (implicit-gprs
      (append (rlist-registers 'resolved->roles (token-value tokens "c_rlist"))
              '(x2)))]
    [(cm.pop cm.popret cm.popretz) (implicit-gprs '(x2))]
    [(cm.mvsa01) (implicit-gprs '(x10 x11))]
    [(cm.mva01s)
     (implicit-gprs
      (list (c-sreg-value 'resolved->roles (token-value tokens "c_sreg1"))
            (c-sreg-value 'resolved->roles (token-value tokens "c_sreg2"))))]
    [(ret sspush.x1 c.sspush.x1 sspopchk.x1 c.mop.1) (implicit-gprs '(x1))]
    [(sspush.x5 sspopchk.x5 c.sspopchk.x5 c.mop.5) (implicit-gprs '(x5))]
    [else '()]))

;; ---------------------------------------------------------------------------
;; CSR 写
;; ---------------------------------------------------------------------------

(define (csr-name-and-number target v)
  (define n (csr-value target v))
  (cons (if (symbol? v) v n) n))

(define (write-csr-role target v)
  (define p (csr-name-and-number target v))
  (list 'write-csr (car p) (cdr p)))

(define (write-csr-if-rs1-nonzero-role target csr rs1)
  (define p (csr-name-and-number target csr))
  (list 'write-csr-if-rs1-nonzero (car p) (cdr p) rs1))

(define (write-csr-if-zimm-nonzero-role target csr zimm)
  (define p (csr-name-and-number target csr))
  (list 'write-csr-if-zimm-nonzero (car p) (cdr p) zimm))

(define (write-csr-fixed-role target name)
  (list 'write-csr-fixed name (csr-value target name)))

(define (csr-write-roles target name tokens)
  (cond
    [(memq name csr-always-names)
     (list (write-csr-role target (token-value tokens "csr")))]
    [(memq name csr-rs1-nonzero-names)
     (list (write-csr-if-rs1-nonzero-role target
                            (token-value tokens "csr")
                            (token-value tokens "rs1")))]
    [(memq name csr-zimm-nonzero-names)
     (list (write-csr-if-zimm-nonzero-role target
                             (token-value tokens "csr")
                             (token-value tokens "zimm5")))]
    [(memq name csr-zimm-always-names)
     (list (write-csr-role target (token-value tokens "csr")))]
    [(hash-ref csr-fixed-table name #f) =>
     (lambda (fixed) (list (write-csr-fixed-role target fixed)))]
    [(memq name csr-vset-names)
     (list (write-csr-fixed-role target 'vl)
           (write-csr-fixed-role target 'vtype))]
    [(memq name csr-ssp-names)
     (list (write-csr-fixed-role target 'ssp))]
    ;; 故意不建模：
    ;;   mret / sret / dret / mnret 对 mstatus/sstatus/hstatus/vsstatus/
    ;;   dcsr/mnstatus 的隐式字段修改依赖当前特权模式、CSR 当前值、
    ;;   已实现扩展和平台配置。只给一条指令 s-exp 无法静态确定。
    ;; 需要时应在更高层用显式声明/上下文建模，而不是混进 csr-writes。
    [else '()]))

;; ---------------------------------------------------------------------------
;; CSR 读
;; ---------------------------------------------------------------------------

(define (read-csr-role target v)
  (define p (csr-name-and-number target v))
  (list 'read-csr (car p) (cdr p)))

(define (read-csr-fixed-role target name)
  (list 'read-csr-fixed name (csr-value target name)))

(define (vector-csr-read-roles target ext name)
  ;; LLVM 对所有非 vset* 的向量指令都建模 Uses = [VL, VTYPE]。
  (if (and (vector-extension? ext)
           (not (memq name csr-vset-names)))
      (append
       (if (vector-frm-read? name)
           (list (read-csr-fixed-role target 'frm))
           '())
       (list (read-csr-fixed-role target 'vl)
             (read-csr-fixed-role target 'vtype)))
      '()))

(define (dynamic-rounding-mode? v)
  (or (equal? v 7)
      (eq? v 'dyn)
      (and (string? v) (string=? v "dyn"))))

(define (csr-read-roles target name tokens)
  (cond
    [(and (assoc "rm" tokens)
          (dynamic-rounding-mode? (cdr (assoc "rm" tokens))))
     (list (read-csr-fixed-role target 'frm))]
    [(or (memq name csr-always-names)
         (memq name csr-rs1-nonzero-names)
         (memq name csr-zimm-nonzero-names)
         (memq name csr-zimm-always-names)
         (memq name '(csrr)))
     (list (read-csr-role target (token-value tokens "csr")))]

    [(hash-ref csr-fixed-table name #f) =>
     (lambda (fixed) (list (read-csr-fixed-role target fixed)))]

    [(memq name '(frcsr frrm frflags))
     (list (read-csr-fixed-role target
                                (case name
                                  [(frcsr) 'fcsr]
                                  [(frrm) 'frm]
                                  [(frflags) 'fflags])))]
    [(eq? name 'rdcycle)
     (list (read-csr-fixed-role target 'cycle))]
    [(eq? name 'rdcycleh)
     (list (read-csr-fixed-role target 'cycleh))]
    [(eq? name 'rdtime)
     (list (read-csr-fixed-role target 'time))]
    [(eq? name 'rdtimeh)
     (list (read-csr-fixed-role target 'timeh))]
    [(eq? name 'rdinstret)
     (list (read-csr-fixed-role target 'instret))]
    [(eq? name 'rdinstreth)
     (list (read-csr-fixed-role target 'instreth))]
    [(or (memq name csr-ssp-names) (eq? name 'ssrdp))
     (list (read-csr-fixed-role target 'ssp))]
    [else '()]))

;; ---------------------------------------------------------------------------
;; 编译器显式伪形式
;; ---------------------------------------------------------------------------

(define (pseudo-write-roles name ops)
  (define (arity n)
    (unless (= (length ops) n)
      (error 'resolved->roles "~a expects ~a operand(s), got ~a: ~e"
             name n (length ops) ops)))
  (case name
    [(li la-pcrel)
     (arity 2)
     (list (write-gpr-role (car ops)))]
    [(la-pcrel-li-add)
     (arity 3)
     (list (write-gpr-role (car ops)) (write-gpr-role (cadr ops)))]
    [(branch-jal)
     (arity 4)
     '()]
    [(branch-auipc-jalr)
     (arity 5)
     (list (write-gpr-role (car ops)))]
    [(jump-auipc-jalr)
     (arity 3)
     (list (write-gpr-role (car ops)) (write-gpr-role (cadr ops)))]
    [else (error 'resolved->roles "unknown pseudo form: ~a" name)]))

;; ---------------------------------------------------------------------------
;; 入口
;; ---------------------------------------------------------------------------

(define (resolved->roles ctx resolved)
  (match resolved
    [(list 'resolved (list 'native name) (list 'extension ext)
           (list 'tokens tokens) (list 'operands-bound? #f))
     (list 'roles name)]
    [(list 'resolved (list 'native name) (list 'extension ext)
           (list 'tokens tokens) (list 'operands-bound? #t))
     (list* 'roles name
            (append (implicit-write-roles name tokens)
                    (destination-roles name ext (context-xlen ctx) tokens)
                    (csr-write-roles (context->target ctx) name tokens)
                    (implicit-read-roles name tokens)
                    (source-roles name ext (context-xlen ctx) tokens)
                    (csr-read-roles (context->target ctx) name tokens)
                    (vector-csr-read-roles (context->target ctx) ext name)))]
    [(list 'resolved (list 'pseudo name) (list 'operands ops))
     (list* 'roles name (pseudo-write-roles name ops))]
    [(list 'resolved (list 'non-code name) (list 'operands ops))
     (list 'roles name)]
    [else (error 'resolved->roles "bad resolved form: ~e" resolved)]))

(define (roles-instruction-name roles) (cadr roles))
(define (roles-items roles) (cddr roles))
