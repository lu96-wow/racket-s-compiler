#lang racket
;;; instruction-effects-test.rkt -- 指令写集工具

(require rackunit
         racket/list
         racket/string
         "helpers.rkt"
         (only-in "../riscv-compiler/tools/instruction-effects/main.rkt"
                  instruction-effect
                  instruction-write-registers
                  instruction-read-registers
                  instruction-csr-writes
                  instruction-csr-reads
                  physical-register?
                  opaque-register?
                  effect-write-register-list
                  effect-csr-write-list
                  effect-read-register-list
                  effect-csr-read-list
                  recognized-destination-token?
                  recognized-source-token?
                  insn->form
                  form->resolved
                  resolved->roles
                  roles->effect
                  resolved-name
                  resolved-extension
                  resolved-tokens
                  resolved-operands-bound?
                  roles-instruction-name
                  roles-items
                  make-context
                  context-xlen
                  context-extensions)
         (only-in "../riscv-asm/generated/lib/info/lookup.rkt"
                  instruction-info-extensions
                  extension-instruction-info)
         (only-in "../riscv-asm/generated/lib/info/struct.rkt"
                  instruction-info-name
                  instruction-info-operands))

;; xlen 决定可见的 rv32_* / rv64_* 扩展；'all 表示“该 xlen 下的全部扩展”。
(define (writes xlen insn [lmul 1])
  (instruction-write-registers insn
                               #:extensions 'all
                               #:xlen xlen
                               #:lmul lmul))

(define (csrs xlen insn)
  (instruction-csr-writes insn
                          #:extensions 'all
                          #:xlen xlen))

(define (reads xlen insn [lmul 1])
  (instruction-read-registers insn
                              #:extensions 'all
                              #:xlen xlen
                              #:lmul lmul))

(define (read-csrs xlen insn)
  (instruction-csr-reads insn
                         #:extensions 'all
                         #:xlen xlen))

(define ctx64 (make-context #:extensions 'all #:xlen 'rv64))
(define ctx32 (make-context #:extensions 'all #:xlen 'rv32))

;; ---------------------------------------------------------------------------
;; 基础 GPR
;; ---------------------------------------------------------------------------

(check-equal? (writes 'rv64 '(add a0 a1 a2)) '(x10))
(check-equal? (writes 'rv64 '(addi a0 a0 1)) '(x10))
(check-equal? (writes 'rv64 '(lw t0 sp 8)) '(x5))
(check-equal? (writes 'rv64 '(jal ra (L))) '(x1))
(check-equal? (writes 'rv64 '(jal x0 (L))) '())
(check-equal? (writes 'rv64 '(jalr x0 ra 0)) '())
(check-equal? (writes 'rv64 '(addi x0 x0 0)) '())

;; 存储 / 分支 / fence 不改 GPR
(check-equal? (writes 'rv64 '(sw 8 sp t0)) '())
(check-equal? (writes 'rv64 '(beq (L) a0 a1)) '())
(check-equal? (writes 'rv64 '(fence rw rw)) '())
(check-equal? (writes 'rv64 '(fence.tso)) '())
(check-equal? (writes 'rv64 '(fence.i)) '())

;; 压缩指令的隐式写
(check-equal? (writes 'rv64 '(c.addi16sp 16)) '(x2))
(check-equal? (writes 'rv64 '(c.jalr a0)) '(x1))
(check-equal? (writes 'rv64 '(c.j 8)) '())
(check-equal? (writes 'rv64 '(c.lwsp a0 8)) '(x10))
(check-equal? (writes 'rv32 '(c.jal 8)) '(x1))

;; ---------------------------------------------------------------------------
;; 任意命名：不认识的符号按“不透明身份”原样透传
;; ---------------------------------------------------------------------------

(check-equal? (writes 'rv64 '(add myout mya myb)) '(myout))
(check-equal? (reads 'rv64 '(add myout mya myb)) '(mya myb))
(check-equal? (writes 'rv64 '(lw mytmp mybase 8)) '(mytmp))
(check-equal? (reads 'rv64 '(lw mytmp mybase 8)) '(mybase))

;; 物理名照常规范化，可以和虚拟名混用
(check-equal? (writes 'rv64 '(add myout a0 x11)) '(myout))
(check-equal? (reads 'rv64 '(add myout a0 x11)) '(x10 x11))

;; x0 仍然从读写集里删除；虚拟名不删
(check-equal? (writes 'rv64 '(add x0 mya myb)) '())
(check-equal? (reads 'rv64 '(add myout zero myb)) '(myb))

;; 伪形式 / CSR 走同一套
(check-equal? (writes 'rv64 '(li myreg 42)) '(myreg))
(check-equal? (writes 'rv64 '(csrrw myreg myrs mstatus)) '(myreg))
(check-equal? (reads 'rv64 '(csrrw myreg myrs mstatus)) '(myrs))

;; 隐式读写仍然是物理名
(check-equal? (writes 'rv64 '(c.jalr myt)) '(x1))
(check-equal? (writes 'rv64 '(c.addi16sp 16)) '(x2))

;; 寄存器对 / 向量组推不出组内其它寄存器，只回答基名
(check-equal? (writes 'rv64 '(amocas.q my0 my1 my2)) '(my0))
(check-equal? (reads 'rv64 '(amocas.q my0 my1 my2)) '(my1 my2))
(check-equal? (writes 'rv64 '(vadd.vv 1 myvs2 myvs1 myvd) 4) '(myvd))
(check-equal? (reads 'rv64 '(vadd.vv 1 myvs2 myvs1 myvd) 4) '(myvs2 myvs1))
(check-equal? (writes 'rv64 '(vl4re8.v myptr myvd)) '(myvd))
(check-equal? (reads 'rv64 '(vl4re8.v myptr myvd)) '(myptr))

;; 分类谓词
(check-false (physical-register? 'myreg))
(check-true (opaque-register? 'myreg))
(check-true (physical-register? 'a0))
(check-false (opaque-register? 'a0))

;; ---------------------------------------------------------------------------
;; 公开输出是纯数据（列表/点对），不含 struct
;; ---------------------------------------------------------------------------

(check-equal? (instruction-effect '(add a0 a1 a2))
              '((reads  (gpr x11 x12) (fpr) (vector) (csr))
                (writes (gpr x10) (fpr) (vector) (csr))))

(check-equal? (instruction-effect '(csrrw a0 a1 mstatus))
              '((reads  (gpr x11) (fpr) (vector) (csr (mstatus . 768)))
                (writes (gpr x10) (fpr) (vector) (csr (mstatus . 768)))))

(check-equal? (instruction-effect '(vadd.vv 1 v2 v3 v4) #:lmul 4)
              '((reads  (gpr) (fpr) (vector (v2 4 lmul) (v3 4 lmul))
                        (csr (vl . 3104) (vtype . 3105)))
                (writes (gpr) (fpr) (vector (v4 4 lmul)) (csr))))

(check-equal? (instruction-effect '(add myout mya myb))
              '((reads  (gpr mya myb) (fpr) (vector) (csr))
                (writes (gpr myout) (fpr) (vector) (csr))))

(define (plain-data? v)
  (cond
    [(struct? v) #f]
    [(pair? v) (and (plain-data? (car v)) (plain-data? (cdr v)))]
    [else #t]))

(for ([insn (in-list '((add a0 a1 a2)
                       (csrrw a0 a1 mstatus)
                       (amocas.q a0 a1 a2)
                       (cm.pop 4 0)))])
  (check-true (plain-data? (instruction-effect insn)) (format "~s" insn))
  (check-true (plain-data? (instruction-effect insn #:extensions 'all #:xlen 'rv64))
              (format "~s" insn)))

(check-true (plain-data? (instruction-effect '(vadd.vv 1 v2 v3 v4) #:lmul 4)))

;; ---------------------------------------------------------------------------
;; 输出只使用 raw 名 xN/fN/vN，不吐 ABI 别名
;; ---------------------------------------------------------------------------

(define (canonical-register? r)
  (regexp-match? #rx"^(x|f|v)([0-9]|[12][0-9]|3[01])$"
                 (symbol->string r)))

(for ([insn (in-list '((add a0 a1 a2)
                       (addi a0 a0 1)
                       (c.addi16sp 16)
                       (c.addi4spn a0 16)
                       (c.jalr a0)
                       (c.add a0 a1)
                       (c.slli a0 1)
                       (cm.pop 15 0)
                       (cm.mvsa01 s0 a0)
                       (cm.mva01s s0 a0)
                       (fadd.s ft0 fa1 fa2 rne)
                       (fcvt.w.s a0 ft1 rtz)
                       (fcvt.s.w ft0 a0 rtz)
                       (fmv.x.w a0 ft1)
                       (fmv.w.x ft0 a0)
                       (flw ft0 a0 0)
                       (vadd.vv 1 v2 v3 v4)
                       (vse8.v 0 1 a0 v4)
                       (vmv.x.s v2 a0)
                       (vfmv.f.s v2 ft0)
                       (csrrw a0 a1 mstatus)))])
  (for ([r (in-list (append (instruction-write-registers insn)
                            (instruction-read-registers insn)))])
    (check-true (canonical-register? r)
                (format "~s emitted non-canonical register ~a" insn r))))

;; ---------------------------------------------------------------------------
;; 读集
;; ---------------------------------------------------------------------------

(check-equal? (reads 'rv64 '(add a0 a1 a2)) '(x11 x12))
(check-equal? (reads 'rv64 '(addi a0 a0 1)) '(x10))
(check-equal? (reads 'rv64 '(lw t0 sp 8)) '(x2))
(check-equal? (reads 'rv64 '(sw 8 sp t0)) '(x2 x5))
(check-equal? (reads 'rv64 '(beq (L) a0 a1)) '(x10 x11))
(check-equal? (reads 'rv64 '(jal ra (L))) '())
(check-equal? (reads 'rv64 '(jalr x0 ra 0)) '(x1))
(check-equal? (reads 'rv64 '(ret)) '(x1))

(check-equal? (reads 'rv64 '(c.addi16sp 16)) '(x2))
(check-equal? (reads 'rv64 '(c.addi4spn a0 16)) '(x2))
(check-equal? (reads 'rv64 '(c.lwsp a0 8)) '(x2))
(check-equal? (reads 'rv64 '(c.swsp a0 8)) '(x2 x10))
(check-equal? (reads 'rv64 '(c.jalr a0)) '(x10))
(check-equal? (reads 'rv64 '(c.add a0 a1)) '(x10 x11))
(check-equal? (reads 'rv64 '(c.slli a0 1)) '(x10))
(check-equal? (reads 'rv64 '(c.li a0 1)) '())
(check-equal? (reads 'rv64 '(c.lui a0 1)) '())

(check-equal? (reads 'rv64 '(fadd.s f0 f1 f2 rne)) '(f1 f2))
(check-equal? (reads 'rv64 '(fcvt.w.s a0 f1 rtz)) '(f1))
(check-equal? (reads 'rv64 '(fcvt.s.w f0 a0 rtz)) '(x10))
(check-equal? (reads 'rv64 '(fmv.x.w a0 f1)) '(f1))
(check-equal? (reads 'rv64 '(fmv.w.x f0 a0)) '(x10))
(check-equal? (reads 'rv64 '(flw f0 a0 0)) '(x10))
(check-equal? (reads 'rv64 '(fsw 0 a0 f0)) '(x10 f0))
(check-equal? (reads 'rv64 '(c.fldsp f0 8)) '(x2))
(check-equal? (reads 'rv64 '(c.fsdsp f0 8)) '(x2 f0))
(check-equal? (reads 'rv64 '(fli.s f0 1)) '())

(check-equal? (reads 'rv64 '(vadd.vv 1 v2 v3 v4)) '(v2 v3))
(check-equal? (reads 'rv64 '(vadd.vv 0 v2 v3 v4)) '(v0 v2 v3))
(check-equal? (reads 'rv64 '(vadd.vv 0 v2 v3 v4) 4) '(v0 v2 v3 v4 v5 v6))
(check-equal? (reads 'rv64 '(vse8.v 0 1 a0 v4)) '(x10 v4))
(check-equal? (reads 'rv64 '(vs2r.v a0 v4)) '(x10 v4 v5))
(check-equal? (reads 'rv64 '(vmv2r.v v2 v4)) '(v2 v3))
(check-equal? (reads 'rv64 '(vfmv.f.s v2 f0)) '(v2))
(check-equal? (reads 'rv64 '(vfmv.s.f f0 v4)) '(f0))

(check-equal? (read-csrs 'rv64 '(csrrw a0 a1 mstatus)) '(mstatus))
(check-equal? (read-csrs 'rv64 '(csrr a0 mstatus)) '(mstatus))
(check-equal? (read-csrs 'rv64 '(csrw a1 mstatus)) '(mstatus))
(check-equal? (read-csrs 'rv64 '(fscsr a0 a1)) '(fcsr))
(check-equal? (read-csrs 'rv64 '(frrm a0)) '(frm))
(check-equal? (read-csrs 'rv64 '(rdcycle a0)) '(cycle))
(check-equal? (read-csrs 'rv32 '(rdcycleh a0)) '(cycleh))
(check-equal? (read-csrs 'rv32 '(rdtimeh a0)) '(timeh))
(check-equal? (read-csrs 'rv64 '(ssrdp a0)) '(ssp))
(check-equal? (reads 'rv64 '(sspush.x1)) '(x1))
(check-equal? (reads 'rv64 '(c.mop.1)) '(x1))
(check-equal? (reads 'rv64 '(c.mop.5)) '(x5))
(check-equal? (read-csrs 'rv64 '(c.mop.1)) '(ssp))
(check-equal? (csrs 'rv64 '(c.mop.5)) '(ssp))

(check-equal? (reads 'rv64 '(amocas.q a0 a1 a2)) '(x11 x12 x13))
(check-equal? (reads 'rv32 '(amocas.d a0 a1 a2)) '(x11 x12 x13))
(check-equal? (reads 'rv32 '(c.sd a0 a2 0)) '(x10 x12 x13))

(check-equal? (read-csrs 'rv64 '(fadd.s f0 f1 f2 rne)) '())
(check-equal? (read-csrs 'rv64 '(fadd.s f0 f1 f2 dyn)) '(frm))
(check-equal? (read-csrs 'rv64 '(vadd.vv 1 v2 v3 v4)) '(vl vtype))
(check-equal? (read-csrs 'rv64 '(vfadd.vv 1 v2 v3 v4)) '(frm vl vtype))
(check-equal? (read-csrs 'rv64 '(vfsqrt.v 1 v2 v3)) '(frm vl vtype))
(check-equal? (read-csrs 'rv64 '(vfmacc.vv 1 v2 v3 v4)) '(frm vl vtype))
(check-equal? (read-csrs 'rv64 '(vfcvt.x.f.v 1 v2 v3)) '(frm vl vtype))
(check-equal? (read-csrs 'rv64 '(vfncvtbf16.f.f.w 1 v2 v3)) '(frm vl vtype))
(check-equal? (read-csrs 'rv64 '(vfwmaccbf16.vv 1 v2 v3 v4)) '(frm vl vtype))
(check-equal? (read-csrs 'rv64 '(vfmin.vv 1 v2 v3 v4)) '(vl vtype))
(check-equal? (read-csrs 'rv64 '(vfsgnj.vv 1 v2 v3 v4)) '(vl vtype))
(check-equal? (read-csrs 'rv64 '(vfcvt.rtz.x.f.v 1 v2 v3)) '(vl vtype))
(check-equal? (read-csrs 'rv64 '(vfncvt.rod.f.f.w 1 v2 v3)) '(vl vtype))
(check-equal? (read-csrs 'rv64 '(vfwcvtbf16.f.f.v 1 v2 v3)) '(vl vtype))
(check-equal? (read-csrs 'rv64 '(vfmerge.vfm v2 f0 v3)) '(vl vtype))
(check-equal? (read-csrs 'rv64 '(vle8.v 0 1 a0 v4)) '(vl vtype))
(check-equal? (read-csrs 'rv64 '(vsetvli 0 a1 a0)) '())

;; ---------------------------------------------------------------------------
;; 浮点: rd 可能是 GPR 也可能是 FPR
;; ---------------------------------------------------------------------------

(check-equal? (writes 'rv64 '(fadd.s f0 f1 f2 rne)) '(f0))
(check-equal? (writes 'rv64 '(fcvt.w.s a0 f1 rtz)) '(x10))
(check-equal? (writes 'rv64 '(fcvt.l.s a0 f1 rtz)) '(x10))
(check-equal? (writes 'rv64 '(fcvt.s.l f0 a0 rtz)) '(f0))
(check-equal? (writes 'rv64 '(fmv.x.w a0 f1)) '(x10))
(check-equal? (writes 'rv64 '(fmv.w.x f0 a0)) '(f0))
(check-equal? (writes 'rv64 '(flw f0 a0 0)) '(f0))
(check-equal? (writes 'rv64 '(c.fldsp f0 8)) '(f0))
(check-equal? (writes 'rv32 '(c.flw f0 a0 0)) '(f0))
(check-equal? (writes 'rv32 '(fmvp.d.x f0 a0 a1)) '(f0))
(check-equal? (writes 'rv32 '(fmvh.x.d a0 f0)) '(x10))

;; ---------------------------------------------------------------------------
;; 向量: LMUL / 整寄存器 / mask
;; ---------------------------------------------------------------------------

(check-equal? (writes 'rv64 '(vadd.vv 1 v2 v3 v4)) '(v4))
(check-equal? (writes 'rv64 '(vadd.vv 1 v2 v3 v4) 4) '(v4 v5 v6 v7))
(check-equal? (writes 'rv64 '(vl2re8.v a0 v4)) '(v4 v5))
(check-equal? (writes 'rv64 '(vmv8r.v v2 v4) 1) '(v4 v5 v6 v7 v8 v9 v10 v11))
(check-equal? (writes 'rv64 '(vlm.v a0 v0) 4) '(v0))
(check-equal? (writes 'rv64 '(vse8.v 0 1 a0 v4)) '())
(check-equal? (writes 'rv64 '(vmv.x.s v2 a0)) '(x10))
(check-equal? (writes 'rv64 '(vfmv.f.s v2 f0)) '(f0))

;; ---------------------------------------------------------------------------
;; CSR
;; ---------------------------------------------------------------------------

(check-equal? (writes 'rv64 '(csrrw a0 a1 mstatus)) '(x10))
(check-equal? (csrs 'rv64 '(csrrw a0 a1 mstatus)) '(mstatus))
(check-equal? (csrs 'rv64 '(csrrs a0 x0 mstatus)) '())
(check-equal? (csrs 'rv64 '(csrw a1 mstatus)) '(mstatus))
(check-equal? (csrs 'rv64 '(csrrsi a0 mstatus 0)) '())
(check-equal? (csrs 'rv64 '(csrrsi a0 mstatus 1)) '(mstatus))
(check-equal? (csrs 'rv64 '(fscsr a0 a1)) '(fcsr))
(check-equal? (csrs 'rv64 '(fsrm a0 a1)) '(frm))
(check-equal? (csrs 'rv64 '(frrm a0)) '())
(check-equal? (csrs 'rv64 '(vsetvli 0 a1 a0)) '(vl vtype))
(check-equal? (writes 'rv64 '(vsetvli 0 a1 a0)) '(x10))

;; 特权返回的隐式 CSR/状态修改不建模：
;; 这些行为依赖当前特权模式、CSR 当前值和实现配置。
(for ([insn (in-list '((mret) (sret) (dret) (mnret)))])
  (check-equal? (writes 'rv64 insn) '() (format "~s GPR writes" insn))
  (check-equal? (csrs 'rv64 insn) '() (format "~s CSR writes" insn)))

;; ---------------------------------------------------------------------------
;; Zcmp / Zcmt / Zclsd / Zilsd / Zacas / Zicfiss
;; ---------------------------------------------------------------------------

(check-equal? (writes 'rv64 '(cm.push 4 0)) '(x2))
(check-equal? (writes 'rv64 '(cm.pop 4 0)) '(x1 x2))
(check-equal? (writes 'rv64 '(cm.popret 15 0))
              '(x1 x8 x9 x18 x19 x20 x21 x22 x23 x24 x25 x26 x27 x2))
(check-equal? (writes 'rv64 '(cm.popretz 4 0)) '(x1 x2 x10))
(check-equal? (writes 'rv64 '(cm.mvsa01 x8 x9)) '(x8 x9))
(check-equal? (writes 'rv64 '(cm.mva01s x8 x9)) '(x10 x11))
(check-equal? (writes 'rv64 '(cm.jalt 1)) '(x1))

(check-equal? (writes 'rv32 '(c.ld a0 a1 0)) '(x10 x11))
(check-equal? (writes 'rv32 '(c.ldsp a0 0)) '(x10 x11))
(check-equal? (writes 'rv32 '(c.sd a0 a2 0)) '())
(check-equal? (writes 'rv32 '(ld a0 a1 0)) '(x10 x11))
(check-equal? (writes 'rv64 '(amocas.q a0 a1 a2)) '(x10 x11))
(check-equal? (writes 'rv64 '(amocas.d a0 a1 a2)) '(x10))
(check-equal? (writes 'rv32 '(amocas.d a0 a1 a2)) '(x10 x11))

(check-equal? (writes 'rv64 '(lb.aq a0 a1)) '(x10))
(check-equal? (writes 'rv64 '(sb.rl a0 a1)) '())
(check-equal? (writes 'rv64 '(amoadd.d.aqrl a0 a1 a2)) '(x10))

(check-equal? (writes 'rv64 '(ssrdp a0)) '(x10))
(check-equal? (writes 'rv64 '(sspush.x1)) '())
(check-equal? (csrs 'rv64 '(sspush.x1)) '(ssp))

;; ---------------------------------------------------------------------------
;; 编译器显式伪形式
;; ---------------------------------------------------------------------------

(check-equal? (writes 'rv64 '(li a0 42)) '(x10))
(check-equal? (writes 'rv64 '(la-pcrel a0 (d))) '(x10))
(check-equal? (writes 'rv64 '(la-pcrel-li-add a0 t0 (d))) '(x10 x5))
(check-equal? (writes 'rv64 '(branch-jal beq a0 a1 (L))) '())
(check-equal? (writes 'rv64 '(branch-auipc-jalr t0 beq a0 a1 (L))) '(x5))
(check-equal? (writes 'rv64 '(jump-auipc-jalr ra t0 (L))) '(x1 x5))

;; ---------------------------------------------------------------------------
;; 错误
;; ---------------------------------------------------------------------------

(check-error "unknown instruction"
             (lambda () (writes 'rv64 '(definitely-not-an-instruction))))
(check-error "suffix on a non-atomic instruction"
             (lambda () (writes 'rv64 '(add.aq a0 a1 a2))))
(check-error "odd amocas.q pair"
             (lambda () (writes 'rv64 '(amocas.q a1 a2 a3))))
(check-error "bad LMUL"
             (lambda () (writes 'rv64 '(vadd.vv 1 v2 v3 v4) 3)))
(check-error "vector group wraps"
             (lambda () (writes 'rv64 '(vadd.vv 1 v2 v3 v31) 4)))

;; ---------------------------------------------------------------------------
;; 扩展选择: 'all 或显式列表；不再用 target-rv64-base 这种 profile
;; ---------------------------------------------------------------------------

(check-equal? (context-xlen ctx64) 'rv64)
(check-equal? (context-xlen ctx32) 'rv32)
(check-not-false (memq 'rv64_c (context-extensions ctx64)))
(check-false (memq 'rv32_c (context-extensions ctx64)))
(check-not-false (memq 'rv32_c (context-extensions ctx32)))
(check-false (memq 'rv64_c (context-extensions ctx32)))

(check-equal? (context-xlen (make-context #:extensions '(rv_i rv32_c))) 'rv32)
(check-equal? (context-xlen (make-context #:extensions '(rv_i rv64_c))) 'rv64)
(check-equal? (context-xlen (make-context #:extensions '(rv_i))) 'rv64)
(check-error "xlen conflicts with explicit extensions"
             (lambda () (make-context #:extensions '(rv_i rv32_c) #:xlen 'rv64)))
(check-error "mixed rv32/rv64 extension list"
             (lambda () (make-context #:extensions '(rv32_c rv64_c))))
(check-equal? (instruction-write-registers '(add a0 a1 a2)
                                           #:extensions '(rv_i rv_m rv_a))
              '(x10))

;; ---------------------------------------------------------------------------
;; 分层: form -> resolve -> roles -> effect
;; ---------------------------------------------------------------------------

(check-equal? (insn->form '(add a0 a1 a2)) '(native add (a0 a1 a2)))
(check-equal? (insn->form '(li a0 42)) '(pseudo li (a0 42)))
(check-equal? (insn->form '(label main)) '(non-code label (main)))

(define resolved-add
  (form->resolved ctx64 (insn->form '(add a0 a1 a2))))
(check-equal? (resolved-name resolved-add) 'add)
(check-equal? (resolved-extension resolved-add) 'rv_i)
(check-equal? (resolved-tokens resolved-add)
              '(("rd" . a0) ("rs1" . a1) ("rs2" . a2)))
(check-true (resolved-operands-bound? resolved-add))

(define roles-add (resolved->roles ctx64 resolved-add))
(check-equal? (roles-instruction-name roles-add) 'add)
(check-equal? (roles-items roles-add)
              '((write-gpr x10)
                (read-gpr x11)
                (read-gpr x12)))

(check-equal? (effect-write-register-list (roles->effect roles-add 1)) '(x10))

(define resolved-fence
  (form->resolved ctx64 (insn->form '(fence rw rw))))
(check-false (resolved-operands-bound? resolved-fence))
(check-equal? (roles-items (resolved->roles ctx64 resolved-fence)) '())

(define resolved-csr
  (form->resolved ctx64 (insn->form '(csrrs a0 x0 mstatus))))
(check-equal? (roles-items (resolved->roles ctx64 resolved-csr))
              '((write-gpr x10)
                (write-csr-if-rs1-nonzero mstatus 768 x0)
                (read-gpr x0)
                (read-csr mstatus 768)))
(check-equal? (effect-csr-write-list (roles->effect (resolved->roles ctx64 resolved-csr) 1))
              '())

(define resolved-vec
  (form->resolved ctx64 (insn->form '(vadd.vv 1 v2 v3 v4))))
(check-equal? (roles-items (resolved->roles ctx64 resolved-vec))
              '((write-vector v4)
                (read-vector "vs2" v2)
                (read-vector "vs1" v3)
                (read-csr-fixed vl 3104)
                (read-csr-fixed vtype 3105)))
(check-equal? (effect-write-register-list
               (roles->effect (resolved->roles ctx64 resolved-vec) 4))
              '(v4 v5 v6 v7))

;; ---------------------------------------------------------------------------
;; 覆盖: 所有 extension info 里的 rd*/vd token 都必须被认识
;; ---------------------------------------------------------------------------

(for ([ext (in-list (instruction-info-extensions))])
  (for ([info (in-list (extension-instruction-info ext))])
    (for ([token (in-list (instruction-info-operands info))])
      (when (or (equal? token "vd")
                (and (>= (string-length token) 2)
                     (string=? (substring token 0 2) "rd")))
        (check-true (recognized-destination-token? token)
                    (format "~a ~a token ~a"
                            ext (instruction-info-name info) token)))
      (when (or (and (>= (string-length token) 2)
                     (or (string=? (substring token 0 2) "rs")
                         (string=? (substring token 0 2) "vs")))
                (member token '("rd_rs1_n0" "rd_rs1_p")))
        (check-true (recognized-source-token? token)
                    (format "~a ~a source token ~a"
                            ext (instruction-info-name info) token))))))

(finish-tests "instruction-effects")
