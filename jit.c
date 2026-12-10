/*    jit.c
 *
 *    Copyright (C) 2017, 2026 by cPanel Inc. and Reini Urban
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* The LLVM jit for perl -j, cperl #220.
 *
 * A method jit with call-threaded code: for the optree of a sub (or the
 * main program) it emits one LLVM function with one basic block per
 * reachable op, which calls the op's pp function directly (its address
 * as constant), stores the result to PL_op, and branches to the block of
 * op_next or op_other when the pp function returned one of them. Any
 * other next op is returned to the run loop. This removes the indirect
 * call and the loop dispatch of runops_standard, and lets the CPU
 * predict the branches per op.
 *
 * The jitted function has the signature of a pp function, OP* fn(pTHX).
 * It is installed as op_ppaddr of all its ops, and starts with a switch
 * on PL_op, so the run loop can enter it at every op, e.g. after a sub
 * call returned, a die, last, next or redo. The blocks call the original
 * op_ppaddr, saved at compile-time.
 *
 * Subs are compiled lazily: jit_install() replaces the op_ppaddr of the
 * start op by S_pp_jitcount, which counts the calls and compiles the
 * sub at the PL_jit threshold (perl -jN, N defaults to 1). The main
 * program is compiled before it runs.
 *
 * Ops run by a nested run loop, as sort blocks or regex code blocks,
 * are not jitted. The emitted code embeds the addresses of the ops and
 * pp functions, so it cannot be cached across processes.
 *
 * -Dk traces the compiled optrees, -Dkv also dumps the optimized IR.
 */

#include "EXTERN.h"
#define PERL_IN_JIT_C
#include "perl.h"

#if defined(USE_LLVMJIT) && !defined(PERL_IS_MINIPERL)

#include <llvm/Config/llvm-config.h>
#include <llvm-c/Core.h>
#include <llvm-c/Error.h>
#include <llvm-c/LLJIT.h>
#include <llvm-c/Orc.h>
#include <llvm-c/Target.h>
#include <llvm-c/Transforms/PassBuilder.h>
#ifdef DEBUGGING
#  include <llvm-c/Analysis.h>
#endif

/* The optrees are shared by all threads, so the jit is process global,
   protected by OP_REFCNT_LOCK. */
static LLVMOrcLLJITRef jit_lljit;
static U32 jit_serial;

/* LLVM 21 removed LLVMOrcThreadSafeContextGetContext */
#if LLVM_VERSION_MAJOR >= 21
#  define JIT_NEW_CONTEXT(tsc, ctx) (ctx = LLVMContextCreate())
#  define JIT_DISPOSE_CONTEXT(tsc, ctx) LLVMContextDispose(ctx)
#  define JIT_TS_CONTEXT(tsc, ctx) \
    (tsc = LLVMOrcCreateNewThreadSafeContextFromLLVMContext(ctx))
#else
#  define JIT_NEW_CONTEXT(tsc, ctx) \
    (tsc = LLVMOrcCreateNewThreadSafeContext(), \
     ctx = LLVMOrcThreadSafeContextGetContext(tsc))
#  define JIT_DISPOSE_CONTEXT(tsc, ctx) LLVMOrcDisposeThreadSafeContext(tsc)
#  define JIT_TS_CONTEXT(tsc, ctx) NOOP
#endif

/* An open addressing hash of ops, in shared memory. Used for the start
   ops of the subs waiting for the jit, and while compiling for the ops
   of the optree. */
typedef struct {
    OP *op;
    Perl_ppaddr_t orig;         /* the original op_ppaddr */
    U32 count;                  /* calls or block index */
} jit_entry_t;

typedef struct {
    jit_entry_t *ary;
    Size_t max;                 /* size - 1, a power of 2 minus 1 */
    Size_t used;
} jit_tbl_t;

static jit_tbl_t jit_waiting;   /* the start ops counting their calls */

#define JIT_HASH(op) ((PTR2UV(op) >> 4) * (UV)2654435761U)

static jit_entry_t *
S_jit_tbl_find(jit_tbl_t *t, const OP *o, bool add)
{
    Size_t i;
    if (!t->ary) {
        if (!add)
            return NULL;
        t->max = 63;
        t->ary = (jit_entry_t*)PerlMemShared_calloc(t->max + 1,
                                                    sizeof(jit_entry_t));
    }
    else if (add && t->used * 2 > t->max) {
        jit_entry_t * const old = t->ary;
        const Size_t oldmax = t->max;
        Size_t j;
        t->max = t->max * 2 + 1;
        t->ary = (jit_entry_t*)PerlMemShared_calloc(t->max + 1,
                                                    sizeof(jit_entry_t));
        for (j = 0; j <= oldmax; j++) {
            if (old[j].op) {
                i = JIT_HASH(old[j].op) & t->max;
                while (t->ary[i].op)
                    i = (i + 1) & t->max;
                t->ary[i] = old[j];
            }
        }
        PerlMemShared_free(old);
    }
    i = JIT_HASH(o) & t->max;
    while (t->ary[i].op) {
        if (t->ary[i].op == o)
            return &t->ary[i];
        i = (i + 1) & t->max;
    }
    if (!add)
        return NULL;
    t->used++;
    t->ary[i].op = (OP*)o;
    t->ary[i].orig = NULL;
    t->ary[i].count = 0;
    return &t->ary[i];
}

/* Deletion by backward shift, keeping the probe sequences intact */
static void
S_jit_tbl_delete(jit_tbl_t *t, jit_entry_t *e)
{
    Size_t i = e - t->ary;
    Size_t j = i;
    t->ary[i].op = NULL;
    t->used--;
    for (;;) {
        Size_t k;
        j = (j + 1) & t->max;
        if (!t->ary[j].op)
            return;
        k = JIT_HASH(t->ary[j].op) & t->max;
        /* keep j if its home k is cyclically in (i, j] */
        if (i <= j ? (i < k && k <= j) : (i < k || k <= j))
            continue;
        t->ary[i] = t->ary[j];
        t->ary[j].op = NULL;
        i = j;
    }
}

/*
=for apidoc jit_init

Creates the LLVM ORC jit for perl -j. Called by the first C<jit_compile>.
On errors it warns and switches the jit off.

=cut
*/
void
Perl_jit_init(pTHX)
{
    char *msg = NULL;
    OP_REFCNT_LOCK;
    if (!jit_lljit) {
        LLVMErrorRef err;
        LLVMInitializeNativeTarget();
        LLVMInitializeNativeAsmPrinter();
        err = LLVMOrcCreateLLJIT(&jit_lljit, NULL);
        if (err) {
            jit_lljit = NULL;
            msg = LLVMGetErrorMessage(err);
        }
    }
    OP_REFCNT_UNLOCK;
    /* warn outside the lock, a __WARN__ handler may run jitted code */
    if (msg) {
        PL_jit = 0;
        Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
                         "Cannot create the LLVM jit: %s", msg);
        LLVMDisposeErrorMessage(msg);
    }
}

/*
=for apidoc jit_destroy

Frees the jitted code and the call counters. No jitted code may run
anymore.

=cut
*/
void
Perl_jit_destroy(pTHX)
{
    PERL_UNUSED_CONTEXT;
    if (jit_lljit) {
        LLVMErrorRef err = LLVMOrcDisposeLLJIT(jit_lljit);
        if (err)
            LLVMConsumeError(err);
        jit_lljit = NULL;
    }
    if (jit_waiting.ary) {
        PerlMemShared_free(jit_waiting.ary);
        jit_waiting.ary = NULL;
        jit_waiting.used = 0;
    }
}

/* Called by the jitted function when it is entered at a foreign op */
static OP *
S_jit_entry_panic(const OP *o)
{
    dTHX;
    Perl_croak(aTHX_ "panic: jit entry at unknown op %p", (const void*)o);
    NORETURN_FUNCTION_END;
}

/* The pp function of the start op of a sub waiting for the jit */
STATIC OP *
S_pp_jitcount(pTHX)
{
    OP * const start = PL_op;
    jit_entry_t *e;
    Perl_ppaddr_t orig;
    bool compile = FALSE;

    OP_REFCNT_LOCK;
    e = S_jit_tbl_find(&jit_waiting, start, FALSE);
    if (UNLIKELY(!e)) {
        OP_REFCNT_UNLOCK;
        Perl_croak(aTHX_ "panic: jit counter missing for op %p",
                   (void*)start);
    }
    orig = e->orig;
    if (++e->count >= PL_jit) {
        start->op_ppaddr = orig;
        S_jit_tbl_delete(&jit_waiting, e);
        compile = TRUE;
    }
    OP_REFCNT_UNLOCK;
    if (compile && jit_compile(start))
        /* the jitted function, entered at start */
        return start->op_ppaddr(aTHX);
    return orig(aTHX);
}

/*
=for apidoc jit_install

Prepares the sub with this start op for perl -j: replaces its op_ppaddr
by a counter, which compiles the sub with C<jit_compile> after
C<PL_jit> calls.

=cut
*/
void
Perl_jit_install(pTHX_ OP *start)
{
    jit_entry_t *e;
    PERL_ARGS_ASSERT_JIT_INSTALL;
    if (start->op_ppaddr == S_pp_jitcount)
        return;
    OP_REFCNT_LOCK;
    e = S_jit_tbl_find(&jit_waiting, start, TRUE);
    e->orig  = start->op_ppaddr;
    e->count = 0;
    start->op_ppaddr = S_pp_jitcount;
    OP_REFCNT_UNLOCK;
}

/* The ops the run loop may continue with after o, in this optree */
static int
S_jit_successors(pTHX_ const OP *o, OP **succ)
{
    int n = 0;
    if (o->op_next)
        succ[n++] = o->op_next;
    switch (OP_CLASS(o)) {
    case OA_LOGOP:
        if (cLOGOPx(o)->op_other)
            succ[n++] = cLOGOPx(o)->op_other;
        break;
    case OA_LOOP:
        /* the targets of next, redo and last */
        if (cLOOPx(o)->op_nextop)
            succ[n++] = cLOOPx(o)->op_nextop;
        if (cLOOPx(o)->op_redoop)
            succ[n++] = cLOOPx(o)->op_redoop;
        if (cLOOPx(o)->op_lastop && cLOOPx(o)->op_lastop->op_next)
            succ[n++] = cLOOPx(o)->op_lastop->op_next;
        break;
    case OA_PMOP:
        if (o->op_type == OP_SUBST
            && cPMOPx(o)->op_pmstashstartu.op_pmreplstart)
            succ[n++] = cPMOPx(o)->op_pmstashstartu.op_pmreplstart;
        break;
    }
    return n;
}

/* A copy of the LLVM error message, which is consumed */
static char *
S_jit_errmsg(pTHX_ LLVMErrorRef err)
{
    char * const msg = LLVMGetErrorMessage(err);
    char * const copy = savepv(msg);
    LLVMDisposeErrorMessage(msg);
    return copy;
}

/*
=for apidoc jit_compile

Compiles the ops reachable from this start op with the LLVM jit, and
installs the jitted function as their op_ppaddr. Returns FALSE if the
jit is not available or failed.

=cut
*/
bool
Perl_jit_compile(pTHX_ OP *start)
{
    jit_tbl_t ops = { NULL, 0, 0 };
    const char *failed = NULL;  /* the failed step */
    char *errmsg = NULL;
    OP **list;                  /* the ops in order of discovery */
    Size_t nops = 0, alloc = 64, i;
    char name[32];
    LLVMContextRef ctx;
    LLVMModuleRef mod;
    LLVMBuilderRef b;
    LLVMTypeRef ptrty, intptrty, fnty, panicty;
    LLVMValueRef fn, plop, cur, sw, thxarg = NULL;
    LLVMBasicBlockRef entry, panic, *bbs;
    LLVMPassBuilderOptionsRef pbo;
    LLVMOrcThreadSafeContextRef tsc;
    LLVMOrcThreadSafeModuleRef tsm;
    LLVMOrcExecutorAddress addr;
    LLVMErrorRef err;
    Perl_ppaddr_t jitted;
    PERL_ARGS_ASSERT_JIT_COMPILE;

#ifdef PERL_DEBUG_READONLY_OPS
    /* cannot patch op_ppaddr in the read-only slabs */
    return FALSE;
#endif
    if (!jit_lljit)
        jit_init();
    if (!jit_lljit)
        return FALSE;
    OP_REFCNT_LOCK;

    /* collect the reachable ops, depth-first */
    Newx(list, alloc, OP*);
    {
        OP **stack;
        Size_t sp = 0, salloc = 64;
        Newx(stack, salloc, OP*);
        stack[sp++] = start;
        while (sp) {
            OP * const o = stack[--sp];
            OP *succ[4];
            int n, k;
            jit_entry_t *e;
            if (S_jit_tbl_find(&ops, o, FALSE))
                continue;
            e = S_jit_tbl_find(&ops, o, TRUE);
            e->orig  = o->op_ppaddr;
            e->count = (U32)nops;
            if (nops == alloc) {
                alloc *= 2;
                Renew(list, alloc, OP*);
            }
            list[nops++] = o;
            n = S_jit_successors(aTHX_ o, succ);
            if (sp + n > salloc) {
                salloc = (sp + n) * 2;
                Renew(stack, salloc, OP*);
            }
            /* push in reverse, to visit op_next first */
            for (k = n - 1; k >= 0; k--)
                stack[sp++] = succ[k];
        }
        Safefree(stack);
    }

    my_snprintf(name, sizeof(name), "perl_jit_%" UVuf, (UV)++jit_serial);
    DEBUG_k(Perl_deb(aTHX_ "jit: compile %s with %" UVuf " ops from %s %p\n",
                     name, (UV)nops, OP_NAME(start), (void*)start));

    JIT_NEW_CONTEXT(tsc, ctx);
    mod = LLVMModuleCreateWithNameInContext(name, ctx);
    LLVMSetTarget(mod, LLVMOrcLLJITGetTripleString(jit_lljit));
    LLVMSetDataLayout(mod, LLVMOrcLLJITGetDataLayoutStr(jit_lljit));
    ptrty    = LLVMPointerTypeInContext(ctx, 0);
    intptrty = LLVMIntTypeInContext(ctx, PTRSIZE * 8);
    {
        LLVMTypeRef params[1];
        params[0] = ptrty;
#ifdef MULTIPLICITY
        fnty = LLVMFunctionType(ptrty, params, 1, 0);
#else
        fnty = LLVMFunctionType(ptrty, NULL, 0, 0);
#endif
        panicty = LLVMFunctionType(ptrty, params, 1, 0);
    }
    fn = LLVMAddFunction(mod, name, fnty);
    b  = LLVMCreateBuilderInContext(ctx);
    entry = LLVMAppendBasicBlockInContext(ctx, fn, "entry");
    panic = LLVMAppendBasicBlockInContext(ctx, fn, "panic");
    Newx(bbs, nops, LLVMBasicBlockRef);
    for (i = 0; i < nops; i++)
        bbs[i] = LLVMAppendBasicBlockInContext(ctx, fn, OP_NAME(list[i]));

    /* entry: dispatch on PL_op */
    LLVMPositionBuilderAtEnd(b, entry);
#ifdef MULTIPLICITY
    {
        LLVMValueRef off = LLVMConstInt(intptrty,
                               STRUCT_OFFSET(PerlInterpreter, Iop), 0);
        thxarg = LLVMGetParam(fn, 0);
        plop = LLVMBuildGEP2(b, LLVMInt8TypeInContext(ctx), thxarg,
                             &off, 1, "PL_op");
    }
#else
    plop = LLVMConstIntToPtr(LLVMConstInt(intptrty, PTR2UV(&PL_op), 0),
                             ptrty);
#endif
    cur = LLVMBuildLoad2(b, ptrty, plop, "op");
    sw  = LLVMBuildSwitch(b, LLVMBuildPtrToInt(b, cur, intptrty, ""),
                          panic, (unsigned)nops);
    for (i = 0; i < nops; i++)
        LLVMAddCase(sw, LLVMConstInt(intptrty, PTR2UV(list[i]), 0), bbs[i]);

    LLVMPositionBuilderAtEnd(b, panic);
    {
        LLVMValueRef args[1];
        args[0] = cur;
        LLVMBuildCall2(b, panicty,
            LLVMConstIntToPtr(LLVMConstInt(intptrty,
                                  PTR2UV(S_jit_entry_panic), 0), ptrty),
            args, 1, "");
        LLVMBuildUnreachable(b);
    }

    /* one block per op: PL_op = pp(aTHX); then branch to the next op.
       Some ops change their type at run-time, as iter to iter_lazyiv or
       entersub to enterxssub, which resets op_ppaddr. So call the saved
       original only while op_ppaddr is still the jitted function. */
    for (i = 0; i < nops; i++) {
        const OP * const o = list[i];
        const jit_entry_t * const e = S_jit_tbl_find(&ops, o, FALSE);
        LLVMValueRef next, pp, args[1];
        OP *succ[4];
        int n, k, ncases = 0;
        LLVMBasicBlockRef targets[4];
        OP *cases[4];

        LLVMPositionBuilderAtEnd(b, bbs[i]);
        pp = LLVMBuildLoad2(b, ptrty,
                 LLVMConstIntToPtr(LLVMConstInt(intptrty,
                                       PTR2UV(&o->op_ppaddr), 0), ptrty),
                 "ppaddr");
        pp = LLVMBuildSelect(b, LLVMBuildICmp(b, LLVMIntEQ, pp, fn, ""),
                 LLVMConstIntToPtr(LLVMConstInt(intptrty, PTR2UV(e->orig), 0),
                                   ptrty),
                 pp, "pp");
        args[0] = thxarg;  /* the my_perl argument */
        next = LLVMBuildCall2(b, fnty, pp, args,
#ifdef MULTIPLICITY
            1,
#else
            0,
#endif
            "next");
        LLVMBuildStore(b, next, plop);
        /* the direct branches, for op_next and op_other */
        n = S_jit_successors(aTHX_ o, succ);
        for (k = 0; k < n && k < 2; k++) {
            int c;
            for (c = 0; c < ncases; c++)
                if (cases[c] == succ[k])
                    break;
            if (c == ncases) {
                const jit_entry_t * const s
                    = S_jit_tbl_find(&ops, succ[k], FALSE);
                cases[ncases] = succ[k];
                targets[ncases++] = bbs[s->count];
            }
        }
        if (ncases) {
            LLVMBasicBlockRef ret
                = LLVMAppendBasicBlockInContext(ctx, fn, "ret");
            LLVMValueRef sw2 = LLVMBuildSwitch(b,
                LLVMBuildPtrToInt(b, next, intptrty, ""), ret,
                (unsigned)ncases);
            for (k = 0; k < ncases; k++)
                LLVMAddCase(sw2, LLVMConstInt(intptrty, PTR2UV(cases[k]), 0),
                            targets[k]);
            LLVMPositionBuilderAtEnd(b, ret);
        }
        LLVMBuildRet(b, next);
    }
    LLVMDisposeBuilder(b);
    Safefree(bbs);

#ifdef DEBUGGING
    {
        char *msg = NULL;
        if (LLVMVerifyModule(mod, LLVMReturnStatusAction, &msg)) {
            failed = "verify";
            errmsg = savepv(msg);
            LLVMDisposeMessage(msg);
            LLVMDisposeModule(mod);
            JIT_DISPOSE_CONTEXT(tsc, ctx);
            goto fail;
        }
        LLVMDisposeMessage(msg);
    }
#endif
    pbo = LLVMCreatePassBuilderOptions();
    err = LLVMRunPasses(mod, "default<O1>", NULL, pbo);
    LLVMDisposePassBuilderOptions(pbo);
    if (err) {
        failed = "optimize";
        errmsg = S_jit_errmsg(aTHX_ err);
        LLVMDisposeModule(mod);
        JIT_DISPOSE_CONTEXT(tsc, ctx);
        goto fail;
    }
#ifdef DEBUGGING
    if (DEBUG_v_TEST && DEBUG_k_TEST) {
        char * const ir = LLVMPrintModuleToString(mod);
        PerlIO_printf(Perl_debug_log, "%s", ir);
        LLVMDisposeMessage(ir);
    }
#endif
    JIT_TS_CONTEXT(tsc, ctx);
    tsm = LLVMOrcCreateNewThreadSafeModule(mod, tsc);
    LLVMOrcDisposeThreadSafeContext(tsc);
    err = LLVMOrcLLJITAddLLVMIRModule(jit_lljit,
              LLVMOrcLLJITGetMainJITDylib(jit_lljit), tsm);
    if (err) {
        failed = "add module";
        errmsg = S_jit_errmsg(aTHX_ err);
        goto fail;
    }
    err = LLVMOrcLLJITLookup(jit_lljit, &addr, name);
    if (err) {
        failed = "lookup";
        errmsg = S_jit_errmsg(aTHX_ err);
        goto fail;
    }

    /* install it */
    jitted = INT2PTR(Perl_ppaddr_t, addr);
    for (i = 0; i < nops; i++)
        list[i]->op_ppaddr = jitted;
    OP_REFCNT_UNLOCK;
    Safefree(list);
    PerlMemShared_free(ops.ary);
    return TRUE;

  fail:
    OP_REFCNT_UNLOCK;
    Safefree(list);
    PerlMemShared_free(ops.ary);
    /* warn outside the lock, a __WARN__ handler may run jitted code */
    DEBUG_k(Perl_deb(aTHX_ "jit: %s %s failed: %s\n", name, failed, errmsg));
    Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
                     "LLVM jit %s failed: %s", failed, errmsg);
    Safefree(errmsg);
    return FALSE;
}

#else /* USE_LLVMJIT */

/* ISO C forbids an empty translation unit */
typedef int perl_jit_dummy;

#endif /* USE_LLVMJIT */

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
