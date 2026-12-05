#lang racket
;;; tools/instruction-effects/roles.rkt
;;;
;;; 第 2 层：resolved -> roles。
;;;
;;; 这一层只回答“这个操作数在语义上是什么角色”：
;;;
;;;   (def-gpr x10)
;;;   (def-fpr f0)
;;;   (def-gpr-pair x10)
;;;   (def-vector v4)
;;;   (implicit-gpr x2)
;;;   (csr-write mstatus 768)
;;;   (csr-write-if-rs1-nonzero mstatus 768 x0)
;;;   (csr-write-if-zimm-nonzero mstatus 768 1)
;;;   (csr-write-fixed vl 3104)
;;;
;;; 它不展开寄存器对、不展开向量组、不丢 x0；这些在 writes 层做。

(require racket/list
         racket/match
         racket/string
         "../../encode/syntax/csr.rkt"
         "context.rkt"
         "tables.rkt"
         "registers.rkt")

(provide roles-of
         roles-name
         roles-list
         token-roles
         implicit-roles
         csr-roles
         pseudo-roles
         token-read-roles
         implicit-read-roles
         csr-read-roles)

;; ---------------------------------------------------------------------------
;; 小工具
;; ---------------------------------------------------------------------------

(define (zero-immediate? v)
  (and (exact-integer? v) (zero? v)))

(define (value-of tokens token)
  (cond
    [(assoc token tokens) => cdr]
    [else (error 'roles-of "missing operand ~a in ~s" token tokens)]))

(define (role-gpr v) (list 'def-gpr (need-gpr 'roles-of v)))
(define (role-fpr v) (list 'def-fpr (need-fpr 'roles-of v)))
(define (role-vector v) (list 'def-vector (need-vreg 'roles-of v)))
(define (role-pair v) (list 'def-gpr-pair (need-gpr 'roles-of v)))
(define (role-implicit-gpr x) (list 'implicit-gpr x))
(define (role-gpr-read v) (list 'def-gpr-read (need-gpr 'roles-of v)))
(define (role-fpr-read v) (list 'def-fpr-read (need-fpr 'roles-of v)))
(define (role-pair-read v) (list 'def-gpr-pair-read (need-gpr 'roles-of v)))
(define (role-vector-read token v) (list 'def-vector-read token (need-vreg 'roles-of v)))
(define (role-implicit-gpr-read x) (list 'implicit-gpr-read x))
(define role-mask-read '(mask-read))

;; ---------------------------------------------------------------------------
;; token -> role
;; ---------------------------------------------------------------------------

(define (token->roles name ext token tokens)
  (cond
    [(not (recognized-destination-token? token)) '()]
    [else
     (define v (value-of tokens token))
     (cond
       [(equal? token "vd")
        (list (role-vector v))]

       [(member token pair-tokens)
        (list (role-pair v))]

       [(equal? token "rd_p")
        (if (fp-extension? ext)
            (list (role-fpr v))
            (list (role-gpr v)))]

       [(equal? token "rd")
        (cond
          [(eq? name 'amocas.q)
           (list (role-pair v))]
          [(and (vector-extension? ext) (eq? name 'vfmv.f.s))
           (list (role-fpr v))]
          [(fp-extension? ext)
           (if (fp-rd-gpr? name)
               (list (role-gpr v))
               (list (role-fpr v)))]
          [(vector-extension? ext)
           (list (role-gpr v))]
          [else
           (list (role-gpr v))])]

       [(member token single-gpr-tokens)
        (list (role-gpr v))]

       [else '()])]))

(define (token-roles name ext tokens)
  (append*
   (for/list ([token (in-list (map car tokens))])
     (token->roles name ext token tokens))))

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
  (define n (register-number x))
  (unless (<= 8 n 15)
    (error who "Zcmp sreg operand must be x8..x15, got ~a" x))
  x)

(define (implicit-roles name tokens)
  (define (implicit xs) (map role-implicit-gpr xs))
  (case name
    [(c.addi16sp) (implicit '(x2))]
    [(c.jal c.jalr cm.jalt) (implicit '(x1))]
    [(cm.push) (implicit '(x2))]
    [(cm.pop cm.popret)
     (implicit (append (rlist-registers 'roles-of (value-of tokens "c_rlist"))
                       '(x2)))]
    [(cm.popretz)
     (implicit (append (rlist-registers 'roles-of (value-of tokens "c_rlist"))
                       '(x2 x10)))]
    [(cm.mvsa01)
     (implicit (list (c-sreg-value 'roles-of (value-of tokens "c_sreg1"))
                     (c-sreg-value 'roles-of (value-of tokens "c_sreg2"))))]
    [(cm.mva01s) (implicit '(x10 x11))]
    [else
     (if (memq name implicit-no-gpr-names) '() '())]))

;; ---------------------------------------------------------------------------
;; token -> read role
;; ---------------------------------------------------------------------------

(define (gpr-source-role name ext token v)
  (cond
    [(member token source-pair-tokens)
     (list (role-pair-read v))]

    [(member token read-write-tokens)
     (list (role-gpr-read v))]

    [(equal? token "rs1_p")
     (list (role-gpr-read v))]

    [(equal? token "rs2_p")
     (if (and (fp-extension? ext) (string-prefix? (symbol->string name) "c.f"))
         (list (role-fpr-read v))
         (list (role-gpr-read v)))]

    [(equal? token "c_rs2")
     (if (fp-extension? ext)
         (list (role-fpr-read v))
         (list (role-gpr-read v)))]

    [(member token '("rs1_n0" "c_rs1_n0" "c_rs2_n0"))
     (list (role-gpr-read v))]

    [(equal? token "rs1")
     (cond
       [(vector-extension? ext)
        (if (vector-source-fpr? name token)
            (list (role-fpr-read v))
            (list (role-gpr-read v)))]
       [(fp-extension? ext)
        (if (fp-source-gpr? name token)
            (list (role-gpr-read v))
            (list (role-fpr-read v)))]
       [else (list (role-gpr-read v))])]

    [(equal? token "rs2")
     (cond
       [(vector-extension? ext) (list (role-gpr-read v))]
       [(fp-extension? ext)
        (if (fp-source-gpr? name token)
            (list (role-gpr-read v))
            (list (role-fpr-read v)))]
       [else (list (role-gpr-read v))])]

    [(equal? token "rs3")
     (if (fp-extension? ext)
         (list (role-fpr-read v))
         (list (role-gpr-read v)))]

    [else '()]))

(define (token-read-roles name ext tokens)
  (if (memq name no-write-names)
      '()
      (append*
       (for/list ([token (in-list (map car tokens))])
         (cond
           [(equal? token "vm")
            (if (zero-immediate? (value-of tokens token))
                (list role-mask-read)
                '())]

           [(member token source-vector-tokens)
            (list (role-vector-read token (value-of tokens token)))]

           [(and (eq? name 'amocas.q) (equal? token "rs2"))
            (list (role-pair-read (value-of tokens token)))]

           [(and (equal? token "rs1") (fli-immediate-rs1? name))
            '()]

           [(or (member token source-gpr-tokens)
                (member token source-pair-tokens)
                (member token read-write-tokens))
            (gpr-source-role name ext token (value-of tokens token))]

           [else '()])))))

;; ---------------------------------------------------------------------------
;; 隐式读
;; ---------------------------------------------------------------------------

(define (implicit-read-roles name tokens)
  (define (implicit xs) (map role-implicit-gpr-read xs))
  (case name
    [(c.addi4spn c.addi16sp) (implicit '(x2))]
    [(c.lwsp c.ldsp c.flwsp c.fldsp) (implicit '(x2))]
    [(c.swsp c.sdsp c.fswsp c.fsdsp) (implicit '(x2))]
    [(cm.push)
     (implicit (append (rlist-registers 'roles-of (value-of tokens "c_rlist"))
                       '(x2)))]
    [(cm.pop cm.popret cm.popretz) (implicit '(x2))]
    [(cm.mvsa01) (implicit '(x10 x11))]
    [(cm.mva01s)
     (implicit (list (c-sreg-value 'roles-of (value-of tokens "c_sreg1"))
                     (c-sreg-value 'roles-of (value-of tokens "c_sreg2"))))]
    [(ret sspush.x1 c.sspush.x1 sspopchk.x1) (implicit '(x1))]
    [(sspush.x5 sspopchk.x5 c.sspopchk.x5) (implicit '(x5))]
    [else '()]))

;; ---------------------------------------------------------------------------
;; CSR 写
;; ---------------------------------------------------------------------------

(define (csr-pair target v)
  (define n (csr-value target v))
  (cons (if (symbol? v) v n) n))

(define (csr-role target v)
  (define p (csr-pair target v))
  (list 'csr-write (car p) (cdr p)))

(define (csr-role-if-rs1 target csr rs1)
  (define p (csr-pair target csr))
  (list 'csr-write-if-rs1-nonzero (car p) (cdr p) rs1))

(define (csr-role-if-zimm target csr zimm)
  (define p (csr-pair target csr))
  (list 'csr-write-if-zimm-nonzero (car p) (cdr p) zimm))

(define (csr-role-fixed target name)
  (list 'csr-write-fixed name (csr-value target name)))

(define (csr-roles target name tokens)
  (cond
    [(memq name csr-always-names)
     (list (csr-role target (value-of tokens "csr")))]
    [(memq name csr-rs1-nonzero-names)
     (list (csr-role-if-rs1 target
                            (value-of tokens "csr")
                            (value-of tokens "rs1")))]
    [(memq name csr-zimm-nonzero-names)
     (list (csr-role-if-zimm target
                             (value-of tokens "csr")
                             (value-of tokens "zimm5")))]
    [(memq name csr-zimm-always-names)
     (list (csr-role target (value-of tokens "csr")))]
    [(hash-ref csr-fixed-table name #f) =>
     (lambda (fixed) (list (csr-role-fixed target fixed)))]
    [(memq name csr-vset-names)
     (list (csr-role-fixed target 'vl)
           (csr-role-fixed target 'vtype))]
    [(memq name csr-ssp-names)
     (list (csr-role-fixed target 'ssp))]
    ;; 故意不建模：
    ;;   mret / sret / dret / mnret 对 mstatus/sstatus/hstatus/vsstatus/
    ;;   dcsr/mnstatus 的隐式字段修改依赖当前特权模式、CSR 当前值、
    ;;   已实现扩展和平台配置。只给一条指令 s-exp 无法静态确定。
    ;; 需要时应在更高层用显式声明/上下文建模，而不是混进 csr-writes。
    [else '()]))

;; ---------------------------------------------------------------------------
;; CSR 读
;; ---------------------------------------------------------------------------

(define (csr-read-role target v)
  (define p (csr-pair target v))
  (list 'csr-read (car p) (cdr p)))

(define (csr-read-fixed-role target name)
  (list 'csr-read-fixed name (csr-value target name)))

(define (csr-read-roles target name tokens)
  (cond
    [(or (memq name csr-always-names)
         (memq name csr-rs1-nonzero-names)
         (memq name csr-zimm-nonzero-names)
         (memq name csr-zimm-always-names)
         (memq name '(csrr)))
     (list (csr-read-role target (value-of tokens "csr")))]

    [(hash-ref csr-fixed-table name #f) =>
     (lambda (fixed) (list (csr-read-fixed-role target fixed)))]

    [(memq name '(frcsr frrm frflags))
     (list (csr-read-fixed-role target
                                (case name
                                  [(frcsr) 'fcsr]
                                  [(frrm) 'frm]
                                  [(frflags) 'fflags])))]
    [(memq name '(rdcycle rdcycleh))
     (list (csr-read-fixed-role target 'cycle))]
    [(memq name '(rdtime rdtimeh))
     (list (csr-read-fixed-role target 'time))]
    [(memq name '(rdinstret rdinstreth))
     (list (csr-read-fixed-role target 'instret))]
    [(or (memq name csr-ssp-names) (eq? name 'ssrdp))
     (list (csr-read-fixed-role target 'ssp))]
    [else '()]))

;; ---------------------------------------------------------------------------
;; 编译器显式伪形式
;; ---------------------------------------------------------------------------

(define (pseudo-roles name ops)
  (define (arity n)
    (unless (= (length ops) n)
      (error 'roles-of "~a expects ~a operand(s), got ~a: ~e"
             name n (length ops) ops)))
  (case name
    [(li la-pcrel)
     (arity 2)
     (list (role-gpr (car ops)))]
    [(la-pcrel-li-add)
     (arity 3)
     (list (role-gpr (car ops)) (role-gpr (cadr ops)))]
    [(branch-jal)
     (arity 4)
     '()]
    [(branch-auipc-jalr)
     (arity 5)
     (list (role-gpr (car ops)))]
    [(jump-auipc-jalr)
     (arity 3)
     (list (role-gpr (car ops)) (role-gpr (cadr ops)))]
    [else (error 'roles-of "unknown pseudo form: ~a" name)]))

;; ---------------------------------------------------------------------------
;; 入口
;; ---------------------------------------------------------------------------

(define (roles-of ctx resolved)
  (match resolved
    [(list 'resolved (list 'native name) (list 'extension ext)
           (list 'tokens tokens) (list 'no-write? #t))
     (list 'roles name)]
    [(list 'resolved (list 'native name) (list 'extension ext)
           (list 'tokens tokens) (list 'no-write? #f))
     (list* 'roles name
            (append (implicit-roles name tokens)
                    (token-roles name ext tokens)
                    (csr-roles (context->target ctx) name tokens)
                    (implicit-read-roles name tokens)
                    (token-read-roles name ext tokens)
                    (csr-read-roles (context->target ctx) name tokens)))]
    [(list 'resolved (list 'pseudo name) (list 'operands ops))
     (list* 'roles name (pseudo-roles name ops))]
    [(list 'resolved (list 'non-code name) (list 'operands ops))
     (list 'roles name)]
    [else (error 'roles-of "bad resolved form: ~e" resolved)]))

(define (roles-name roles) (cadr roles))
(define (roles-list roles) (cddr roles))
