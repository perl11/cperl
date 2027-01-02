/*    llvmjit.xs
 *
 *    Copyright (C) 2017, 2026 by cPanel Inc. and Reini Urban
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* The LLVM jit for perl -j, cperl #220. Loaded by perl -j, it registers
 * its compiler with jit_register(), see jit.c in the core for the call
 * counters.
 *
 * A method jit with call-threaded code: for the optree of a sub (or the
 * main program) it emits one LLVM function with one basic block per
 * reachable op, which calls the op's pp function, stores the result to
 * PL_op, and branches to the block of op_next or op_other when the pp
 * function returned one of them. Any other next op is returned to the
 * run loop. This removes the indirect call and the loop dispatch of
 * runops_standard, and lets the CPU predict the branches per op.
 *
 * The jitted function has the signature of a pp function, OP* fn(pTHX).
 * It is installed as op_ppaddr of all its ops, and starts with a switch
 * on PL_op, so the run loop can enter it at every op, e.g. after a sub
 * call returned, a die, last, next or redo, or in a hot loop. The blocks
 * call the original op_ppaddr, saved at compile-time.
 *
 * The ops run by a nested run loop, sort blocks and regex code blocks,
 * are compiled with their optree. The code is freed with the optree.
 *
 * With the bitcode of pp_hot.c, pp.c and pp_type.c, auto/llvmjit/pp.bc built
 * by clang, the pp functions are called by name and LLVM inlines the
 * small ones.
 * The bitcode functions are available_externally: the ones not inlined
 * are the ones of perl, found by the process symbol generator. For each
 * pp function a module with it and its static callees is cached, and
 * linked into the module of an optree when one of its ops calls it.
 *
 * The emitted code embeds the addresses of the ops and pp functions as
 * constants. With PERL_JIT_CACHE the code of the optrees of a file is
 * also cached as object files, with the ops and perl's symbols as
 * relocations, resolved to immediates when loaded. See llvmjit.pm.
 *
 * -Dk traces the compiled optrees, -Dkv also dumps the optimized IR.
 */

#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

#include <dlfcn.h>
#include <llvm/Config/llvm-config.h>
#include <llvm-c/BitReader.h>
#include <llvm-c/Core.h>
#include <llvm-c/Error.h>
#include <llvm-c/LLJIT.h>
#include <llvm-c/Orc.h>
#include <llvm-c/Linker.h>
#include <llvm-c/Target.h>
#include <llvm-c/TargetMachine.h>
#include <llvm-c/Transforms/PassBuilder.h>
#ifdef DEBUGGING
#  include <llvm-c/Analysis.h>
#endif

/* The optrees are shared by all threads, so the jit is process global,
   protected by OP_REFCNT_LOCK. All modules are in one context, to link
   the pp functions into them. */
static LLVMOrcLLJITRef jit_lljit;
static LLVMOrcThreadSafeContextRef jit_tsc;
static LLVMContextRef jit_ctx;
static LLVMModuleRef jit_pp;    /* the pp functions, to inline them */
static LLVMTargetMachineRef jit_tm; /* for the optimizer */
static char *jit_bitcode;       /* its file, set by llvmjit::_bitcode() */
static bool jit_pp_tried;       /* jit_bitcode was loaded, lazily */
static U32 jit_serial;
static char *jit_cache;         /* the cache dir, "" next to the source */
static U64 jit_tag;             /* the hash of the build, for the cache */
static LLVMTargetMachineRef jit_objtm; /* emits the cached objects */

/* An open addressing hash of ops: of the optree while compiling, and of
   the entries of the compiled optrees with their original op_ppaddr,
   the start op with the ResourceTracker of their code */
typedef struct {
    OP *op;
    Perl_ppaddr_t orig;         /* the original op_ppaddr */
    Perl_ppaddr_t jitted;       /* of an entry: its jitted function */
    U32 count;                  /* the block index */
    LLVMOrcResourceTrackerRef rt;
    LLVMModuleRef mod;          /* of a pp function: it with its callees */
    const char *name;           /* the name of the pp function */
} jit_entry_t;

typedef struct {
    jit_entry_t *ary;
    Size_t max;                 /* size - 1, a power of 2 minus 1 */
    Size_t used;
} jit_tbl_t;

#define JIT_HASH(op) ((PTR2UV(op) >> 4) * (UV)2654435761U)

static jit_tbl_t jit_compiled;  /* the start ops of the jitted optrees */
static jit_tbl_t jit_inline;    /* the pp functions, by address */

/* The ops which change their type and op_ppaddr at run-time */
#define JIT_RETYPED(o) ((o)->op_type == OP_ENTERSUB             \
    || (o)->op_type == OP_ENTERXSSUB || (o)->op_type == OP_ENTERFFI \
    || OP_IS_ITER((o)->op_type))

/* The ops which may leave or free the optree of their code, e.g. the
   last reference to a running sub in leavesub or goto &sub, or the
   optree of an eval in leaveeval: the jitted code ends with their call,
   a tail call, so nothing of it runs afterwards. */
#define JIT_TAIL(o) ((o)->op_type == OP_LEAVESUB                    \
    || (o)->op_type == OP_LEAVESUBLV || (o)->op_type == OP_LEAVEEVAL \
    || (o)->op_type == OP_LEAVEWRITE || (o)->op_type == OP_RETURN   \
    || (o)->op_type == OP_GOTO || (o)->op_type == OP_EXIT           \
    || (o)->op_type == OP_LAST || (o)->op_type == OP_NEXT           \
    || (o)->op_type == OP_REDO || (o)->op_type == OP_DUMP           \
    || (o)->op_type == OP_DIE || !(o)->op_next)

/* The pp function as key of the hash */
#define JIT_PPKEY(pp) ((const OP *)FPTR2DPTR(void *, pp))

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
    Zero(&t->ary[i], 1, jit_entry_t);
    t->ary[i].op = (OP*)o;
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

/* The pp functions with at most this many LLVM instructions are inlined,
   set by llvmjit::_bitcode() */
static UV jit_inline_max;

static UV
S_jit_ninsns(LLVMValueRef f)
{
    UV n = 0;
    LLVMBasicBlockRef bb;
    for (bb = LLVMGetFirstBasicBlock(f); bb; bb = LLVMGetNextBasicBlock(bb)) {
        LLVMValueRef in;
        for (in = LLVMGetFirstInstruction(bb); in;
             in = LLVMGetNextInstruction(in))
            n++;
    }
    return n;
}

/* Is v the address of PL_op in f: the global, or with threads the
   field of the interpreter of its first argument */
static bool
S_jit_is_plop(LLVMValueRef f, LLVMValueRef v)
{
#ifdef MULTIPLICITY
    LLVMValueRef idx;
    if (!(LLVMIsAGetElementPtrInst(v) || LLVMIsAConstantExpr(v))
        || LLVMGetNumOperands(v) != 2
        || LLVMGetOperand(v, 0) != LLVMGetParam(f, 0))
        return FALSE;
    idx = LLVMGetOperand(v, 1);
    return LLVMIsAConstantInt(idx)
        && LLVMGetGEPSourceElementType(v)
           == LLVMInt8TypeInContext(LLVMGetTypeContext(LLVMTypeOf(v)))
        && LLVMConstIntGetZExtValue(idx)
           == STRUCT_OFFSET(PerlInterpreter, Iop);
#else
    size_t len;
    const char *nm;
    PERL_UNUSED_ARG(f);
    if (!LLVMIsAGlobalVariable(v))
        return FALSE;
    nm = LLVMGetValueName2(v, &len);
    return len == 5 && memEQ(nm, "PL_op", 5);
#endif
}

/* The pp functions run with PL_op set to their op, and the functions
   they call restore it, as call_sv(). So all loads of PL_op in a pp
   function, which does not set it, read the PL_op of its entry: one
   load at the entry, which the jit forwards from its store of the op
   to PL_op, to fold the fields of the op. */
static void
S_jit_pp_entry_op(LLVMValueRef f, LLVMBuilderRef b)
{
    LLVMBasicBlockRef bb;
    LLVMValueRef in, first = NULL, ptr = NULL;
    for (bb = LLVMGetFirstBasicBlock(f); bb; bb = LLVMGetNextBasicBlock(bb))
        for (in = LLVMGetFirstInstruction(bb); in;
             in = LLVMGetNextInstruction(in))
            if (LLVMIsAStoreInst(in)
                && S_jit_is_plop(f, LLVMGetOperand(in, 1)))
                return;
    for (bb = LLVMGetFirstBasicBlock(f); bb; bb = LLVMGetNextBasicBlock(bb)) {
        LLVMValueRef next;
        for (in = LLVMGetFirstInstruction(bb); in; in = next) {
            next = LLVMGetNextInstruction(in);
            if (!LLVMIsALoadInst(in) || LLVMGetVolatile(in)
                || !S_jit_is_plop(f, LLVMGetOperand(in, 0)))
                continue;
            if (!first) {
                LLVMValueRef entry
                    = LLVMGetFirstInstruction(LLVMGetEntryBasicBlock(f));
                ptr = LLVMGetOperand(in, 0);
                /* the GEP of the argument, or the global */
                if (LLVMIsAInstruction(ptr)) {
                    LLVMPositionBuilderBefore(b, entry);
                    ptr = LLVMBuildGEP2(b, LLVMGetGEPSourceElementType(ptr),
                              LLVMGetOperand(ptr, 0),
                              (LLVMValueRef[]){ LLVMGetOperand(ptr, 1) }, 1,
                              "");
                    entry = NULL;
                }
                if (entry)
                    LLVMPositionBuilderBefore(b, entry);
                first = LLVMBuildLoad2(b, LLVMTypeOf(in), ptr, "PL_op");
            }
            LLVMReplaceAllUsesWith(in, first);
            LLVMInstructionEraseFromParent(in);
        }
    }
}

/* Loads the bitcode of the pp functions. The small external functions
   become available_externally and alwaysinline, without the target
   attributes of clang which would prevent inlining, the big ones
   declarations. Under the lock. */
static void
S_jit_load_pp(pTHX)
{
    LLVMMemoryBufferRef buf;
    LLVMValueRef v;
    char *msg = NULL;
    if (LLVMCreateMemoryBufferWithContentsOfFile(jit_bitcode, &buf, &msg)) {
        DEBUG_k(Perl_deb(aTHX_ "jit: cannot read %s: %s\n", jit_bitcode, msg));
        LLVMDisposeMessage(msg);
        return;
    }
    if (LLVMParseBitcodeInContext2(jit_ctx, buf, &jit_pp))
        jit_pp = NULL;
    LLVMDisposeMemoryBuffer(buf);
    if (!jit_pp) {
        DEBUG_k(Perl_deb(aTHX_ "jit: invalid bitcode %s\n", jit_bitcode));
        return;
    }
    for (v = LLVMGetFirstGlobal(jit_pp); v; v = LLVMGetNextGlobal(v)) {
        const LLVMLinkage l = LLVMGetLinkage(v);
        if (LLVMIsDeclaration(v))
            continue;
        if ((l == LLVMInternalLinkage || l == LLVMPrivateLinkage)
            && !LLVMIsGlobalConstant(v)) {
            /* a copy of static data would not be the one of perl */
            DEBUG_k(Perl_deb(aTHX_ "jit: %s has static data, not inlining\n",
                             jit_bitcode));
            LLVMDisposeModule(jit_pp);
            jit_pp = NULL;
            return;
        }
        if (l == LLVMExternalLinkage)
            LLVMSetLinkage(v, LLVMAvailableExternallyLinkage);
    }
    {
        LLVMValueRef *big, *small;
        Size_t nbig = 0, nsmall = 0, nfn = 0, k;
        LLVMPassBuilderOptionsRef pbo;
        LLVMErrorRef err;
        const LLVMAttributeRef always = LLVMCreateEnumAttribute(jit_ctx,
            LLVMGetEnumAttributeKindForName("alwaysinline", 12), 0);
        for (v = LLVMGetFirstFunction(jit_pp); v; v = LLVMGetNextFunction(v))
            nfn++;
        Newx(big, nfn, LLVMValueRef);
        Newx(small, nfn, LLVMValueRef);
        for (v = LLVMGetFirstFunction(jit_pp); v; v = LLVMGetNextFunction(v)) {
            if (LLVMIsDeclaration(v))
                continue;
            LLVMRemoveStringAttributeAtIndex(v, LLVMAttributeFunctionIndex,
                                             "target-cpu", 10);
            LLVMRemoveStringAttributeAtIndex(v, LLVMAttributeFunctionIndex,
                                             "target-features", 15);
            LLVMRemoveStringAttributeAtIndex(v, LLVMAttributeFunctionIndex,
                                             "tune-cpu", 8);
            if (LLVMGetLinkage(v) != LLVMExternalLinkage)
                continue;
            if (S_jit_ninsns(v) > jit_inline_max)
                big[nbig++] = v;
            else {
                LLVMAddAttributeAtIndex(v, LLVMAttributeFunctionIndex, always);
                small[nsmall++] = v;
            }
        }
        /* replace the big functions by declarations */
        for (k = 0; k < nbig; k++) {
            size_t len;
            char * const fname = savepv(LLVMGetValueName2(big[k], &len));
            LLVMValueRef decl;
            LLVMSetValueName2(big[k], "", 0);
            decl = LLVMAddFunction(jit_pp, fname,
                                   LLVMGlobalGetValueType(big[k]));
            LLVMReplaceAllUsesWith(big[k], decl);
            LLVMDeleteFunction(big[k]);
            Safefree(fname);
        }
        /* drop what only they used, the small functions are the roots */
        pbo = LLVMCreatePassBuilderOptions();
        err = LLVMRunPasses(jit_pp, "globaldce", NULL, pbo);
        LLVMDisposePassBuilderOptions(pbo);
        if (err)
            LLVMConsumeError(err);
        {
            LLVMBuilderRef bld = LLVMCreateBuilderInContext(jit_ctx);
            for (k = 0; k < nsmall; k++) {
                size_t len;
                const char * const nm = LLVMGetValueName2(small[k], &len);
                if (len > 8 && memEQ(nm, "Perl_pp_", 8))
                    S_jit_pp_entry_op(small[k], bld);
            }
            LLVMDisposeBuilder(bld);
        }
        for (k = 0; k < nsmall; k++)
            LLVMSetLinkage(small[k], LLVMAvailableExternallyLinkage);
        DEBUG_k(Perl_deb(aTHX_ "jit: inline %" UVuf " of %" UVuf
                         " functions of %s\n", (UV)nsmall,
                         (UV)(nsmall + nbig), jit_bitcode));
        Safefree(big);
        Safefree(small);
    }
    LLVMSetTarget(jit_pp, LLVMOrcLLJITGetTripleString(jit_lljit));
    LLVMSetDataLayout(jit_pp, LLVMOrcLLJITGetDataLayoutStr(jit_lljit));
}

/* The codegen optimization level of the jit, a LLVMCodeGenOptLevel */
#ifndef JIT_CODEGEN_LEVEL
#  define JIT_CODEGEN_LEVEL LLVMCodeGenLevelLess
#endif

/* A target machine for the host CPU, or NULL */
static LLVMTargetMachineRef
S_jit_host_tm(LLVMRelocMode reloc, LLVMCodeModel cm)
{
    char * const triple = LLVMGetDefaultTargetTriple();
    LLVMTargetMachineRef tm = NULL;
    LLVMTargetRef target;
    char *msg = NULL;
    if (!LLVMGetTargetFromTriple(triple, &target, &msg)) {
        char * const cpu = LLVMGetHostCPUName();
        char * const features = LLVMGetHostCPUFeatures();
        tm = LLVMCreateTargetMachine(target, triple, cpu, features,
                 JIT_CODEGEN_LEVEL, reloc, cm);
        LLVMDisposeMessage(cpu);
        LLVMDisposeMessage(features);
    }
    else
        LLVMDisposeMessage(msg);
    LLVMDisposeMessage(triple);
    return tm;
}

/* Creates the LLVM ORC jit. On errors it warns and switches the jit off. */
static void
S_jit_init(pTHX)
{
    char *msg = NULL;
    OP_REFCNT_LOCK;
    if (!jit_lljit) {
        LLVMErrorRef err;
        LLVMOrcDefinitionGeneratorRef gen;
        LLVMOrcLLJITBuilderRef builder = NULL;
        LLVMTargetMachineRef tm;
        LLVMInitializeNativeTarget();
        LLVMInitializeNativeAsmPrinter();
        /* for the host CPU, with the jit codegen level */
        tm = S_jit_host_tm(LLVMRelocDefault, LLVMCodeModelJITDefault);
        if (tm) {
            builder = LLVMOrcCreateLLJITBuilder();
            LLVMOrcLLJITBuilderSetJITTargetMachineBuilder(builder,
                LLVMOrcJITTargetMachineBuilderCreateFromTargetMachine(tm));
            jit_tm = S_jit_host_tm(LLVMRelocDefault, LLVMCodeModelJITDefault);
            /* the cached objects: all addresses are 64-bit immediates,
               the absolute relocations are resolved when loaded */
            jit_objtm = S_jit_host_tm(LLVMRelocStatic, LLVMCodeModelLarge);
        }
        err = LLVMOrcCreateLLJIT(&jit_lljit, builder);
        /* the pp functions which are not inlined are the ones of perl */
        if (!err)
            err = LLVMOrcCreateDynamicLibrarySearchGeneratorForProcess(&gen,
                      LLVMOrcLLJITGetGlobalPrefix(jit_lljit), NULL, NULL);
        if (err) {
            if (jit_lljit) {
                LLVMErrorRef err2 = LLVMOrcDisposeLLJIT(jit_lljit);
                if (err2)
                    LLVMConsumeError(err2);
            }
            jit_lljit = NULL;
            msg = LLVMGetErrorMessage(err);
        }
        else {
            LLVMOrcJITDylibAddGenerator(
                LLVMOrcLLJITGetMainJITDylib(jit_lljit), gen);
#if LLVM_VERSION_MAJOR >= 21
            /* LLVM 21 removed LLVMOrcThreadSafeContextGetContext */
            jit_ctx = LLVMContextCreate();
            jit_tsc = LLVMOrcCreateNewThreadSafeContextFromLLVMContext(jit_ctx);
#else
            jit_tsc = LLVMOrcCreateNewThreadSafeContext();
            jit_ctx = LLVMOrcThreadSafeContextGetContext(jit_tsc);
#endif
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

/* The module of the pp function with its static callees, to inline it,
   or NULL. Cached in jit_inline. Under the lock. */
static const jit_entry_t *
S_jit_pp_module(pTHX_ Perl_ppaddr_t pp)
{
    jit_entry_t *e = S_jit_tbl_find(&jit_inline, JIT_PPKEY(pp), FALSE);
    if (!e) {
        LLVMModuleRef m = NULL;
        const char *name = NULL;
        Dl_info info;
        if (dladdr(FPTR2DPTR(void *, pp), &info) && info.dli_sname
            && info.dli_saddr == FPTR2DPTR(void *, pp)) {
            LLVMValueRef f = LLVMGetNamedFunction(jit_pp, info.dli_sname);
            if (f && !LLVMIsDeclaration(f)) {
                LLVMPassBuilderOptionsRef pbo = LLVMCreatePassBuilderOptions();
                LLVMErrorRef err;
                m = LLVMCloneModule(jit_pp);
                f = LLVMGetNamedFunction(m, info.dli_sname);
                /* drop all but f and its callees */
                LLVMSetLinkage(f, LLVMExternalLinkage);
                err = LLVMRunPasses(m, "globaldce", NULL, pbo);
                LLVMDisposePassBuilderOptions(pbo);
                LLVMSetLinkage(f, LLVMAvailableExternallyLinkage);
                if (err) {
                    LLVMConsumeError(err);
                    LLVMDisposeModule(m);
                    m = NULL;
                }
                else
                    name = info.dli_sname;
            }
        }
        e = S_jit_tbl_find(&jit_inline, JIT_PPKEY(pp), TRUE);
        e->mod  = m;
        e->name = name;
    }
    return e->mod ? e : NULL;
}

/* Frees the jitted code of a freed optree, called for every freed op */
static void
S_jit_llvm_freeop(pTHX_ OP *o)
{
    LLVMOrcResourceTrackerRef rt = NULL;
    PERL_UNUSED_CONTEXT;
    if (!jit_compiled.used)
        return;
    OP_REFCNT_LOCK;
    {
        jit_entry_t * const e = S_jit_tbl_find(&jit_compiled, o, FALSE);
        if (e) {
            rt = e->rt;
            S_jit_tbl_delete(&jit_compiled, e);
        }
    }
    if (rt) {
        LLVMErrorRef err;
        DEBUG_k(Perl_deb(aTHX_ "jit: free the code of the optree at %s %p\n",
                         OP_NAME(o), (void*)o));
        err = LLVMOrcResourceTrackerRemove(rt);
        if (err)
            LLVMConsumeError(err);
        LLVMOrcReleaseResourceTracker(rt);
    }
    OP_REFCNT_UNLOCK;
}

/* The op_ppaddr of an op before it became an entry of the jitted code,
   for jit_op_ppaddr. The ops which change their type at run-time have
   the one of their current type. */
static Perl_ppaddr_t
S_jit_llvm_ppaddr(pTHX_ const OP *o)
{
    Perl_ppaddr_t pp = o->op_ppaddr;
    PERL_UNUSED_CONTEXT;
    if (!jit_compiled.used)
        return pp;
    OP_REFCNT_LOCK;
    {
        const jit_entry_t * const e
            = S_jit_tbl_find(&jit_compiled, o, FALSE);
        if (e && e->orig && pp == e->jitted)
            pp = JIT_RETYPED(o) ? PL_ppaddr[o->op_type] : e->orig;
    }
    OP_REFCNT_UNLOCK;
    return pp;
}

/* Frees all jitted code, at the end of perl_destruct */
static void
S_jit_llvm_destroy(pTHX)
{
    PERL_UNUSED_CONTEXT;
    if (jit_compiled.ary) {
        Size_t i;
        for (i = 0; i <= jit_compiled.max; i++)
            if (jit_compiled.ary[i].op && jit_compiled.ary[i].rt)
                LLVMOrcReleaseResourceTracker(jit_compiled.ary[i].rt);
        PerlMemShared_free(jit_compiled.ary);
        Zero(&jit_compiled, 1, jit_tbl_t);
    }
    if (jit_inline.ary) {
        Size_t i;
        for (i = 0; i <= jit_inline.max; i++)
            if (jit_inline.ary[i].mod)
                LLVMDisposeModule(jit_inline.ary[i].mod);
        PerlMemShared_free(jit_inline.ary);
        Zero(&jit_inline, 1, jit_tbl_t);
    }
    if (jit_pp) {
        LLVMDisposeModule(jit_pp);
        jit_pp = NULL;
    }
    if (jit_lljit) {
        LLVMErrorRef err = LLVMOrcDisposeLLJIT(jit_lljit);
        if (err)
            LLVMConsumeError(err);
        jit_lljit = NULL;
    }
    if (jit_tm) {
        LLVMDisposeTargetMachine(jit_tm);
        jit_tm = NULL;
    }
    if (jit_objtm) {
        LLVMDisposeTargetMachine(jit_objtm);
        jit_objtm = NULL;
    }
    PerlMemShared_free(jit_cache);
    jit_cache = NULL;
    jit_pp_tried = FALSE;
    if (jit_tsc) {
        /* with the context */
        LLVMOrcDisposeThreadSafeContext(jit_tsc);
        jit_tsc = NULL;
        jit_ctx = NULL;
    }
    PerlMemShared_free(jit_bitcode);
    jit_bitcode = NULL;
}

/* Called by the jitted function when it is entered at a foreign op.
   jit.panic for the cached code. */
static OP *
S_jit_entry_panic(const OP *o)
{
    dTHX;
    Perl_croak(aTHX_ "panic: jit entry at unknown op %p", (const void*)o);
    NORETURN_FUNCTION_END;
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

/* The start ops of the ops run by nested run loops: sort blocks and
   regex code blocks. Walks the optree at root, but not into the original
   loop kept by the unroller. */
static void
S_jit_nested_starts(pTHX_ OP *root, OP ***seeds, Size_t *nseeds,
                    Size_t *seedalloc)
{
    OP **stack;
    bool *all;                  /* seed all ops of a regex code block */
    Size_t sp = 0, salloc = 64;
#define JIT_SEED(op) STMT_START {                               \
        if (*nseeds == *seedalloc) {                            \
            *seedalloc *= 2;                                    \
            Renew(*seeds, *seedalloc, OP*);                     \
        }                                                       \
        (*seeds)[(*nseeds)++] = (op);                           \
    } STMT_END
#define JIT_PUSH(op, a) STMT_START {                            \
        if (sp == salloc) {                                     \
            salloc *= 2;                                        \
            Renew(stack, salloc, OP*);                          \
            Renew(all, salloc, bool);                           \
        }                                                       \
        all[sp] = (a);                                          \
        stack[sp++] = (op);                                     \
    } STMT_END
    Newx(stack, salloc, OP*);
    Newx(all, salloc, bool);
    JIT_PUSH(root, FALSE);
    while (sp) {
        OP * const o = stack[--sp];
        const bool a = all[sp];
        OP *kid;
        if (a && o->op_next)
            JIT_SEED(o->op_next);
        if (o->op_type == OP_SORT
            && (o->op_flags & (OPf_STACKED|OPf_SPECIAL))
                           == (OPf_STACKED|OPf_SPECIAL)) {
            /* the sort block, as PL_sortcop in pp_sort */
            OP * const nullop = OpSIBLING(cLISTOPo->op_first);
            if (nullop && nullop->op_next)
                JIT_SEED(nullop->op_next);
        }
        else if (OP_CLASS(o) == OA_PMOP && cPMOPo->op_code_list)
            /* the (?{...}) blocks, run by the regex engine */
            JIT_PUSH(cPMOPo->op_code_list, TRUE);
        if (!(o->op_flags & OPf_KIDS))
            continue;
        for (kid = cUNOPo->op_first; kid; kid = OpSIBLING(kid)) {
            /* the last kid of an unrolled loop is the original loop,
               never executed, see S_unroll_loop in op.c */
            if (!OpHAS_SIBLING(kid) && o->op_type == OP_NULL
                && o->op_targ == OP_LEAVELOOP
                && (o->op_flags & OPf_SPECIAL))
                break;
            JIT_PUSH(kid, a);
        }
    }
#undef JIT_SEED
#undef JIT_PUSH
    Safefree(stack);
    Safefree(all);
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

/* The ops of the region are the external globals op.N, the index in its
   list, of the size of the op, while optimizing: distinct objects, so
   LLVM knows that the stores to the ops, PL_op and the other globals of
   perl do not alias, and forwards them. The live code resolves them and
   perl's globals to constants at the end, the cached code keeps them as
   relocations. */
typedef struct {
    LLVMModuleRef mod;
    LLVMTypeRef ptrty;
    OP **list;
    Size_t nops;
    bool cached;
} jit_reloc_t;

/* The size of the struct of an op */
static size_t
S_jit_opsize(pTHX_ const OP *o)
{
    switch (OP_CLASS(o)) {
    case OA_UNOP:       return sizeof(UNOP);
    case OA_BINOP:      return sizeof(BINOP);
    case OA_LOGOP:      return sizeof(LOGOP);
    case OA_LISTOP:     return sizeof(LISTOP);
    case OA_PMOP:       return sizeof(PMOP);
    case OA_SVOP:       return sizeof(SVOP);
    case OA_PVOP_OR_SVOP: return sizeof(PVOP) > sizeof(SVOP)
                                 ? sizeof(PVOP) : sizeof(SVOP);
    case OA_LOOP:       return sizeof(LOOP);
    case OA_COP:        return sizeof(COP);
    case OA_METHOP:     return sizeof(METHOP);
    case OA_UNOP_AUX:   return sizeof(UNOP_AUX);
    case OA_BASEOP_OR_UNOP:
    case OA_FILESTATOP:
    case OA_LOOPEXOP:   return o->op_flags & OPf_KIDS ? sizeof(UNOP)
                                                      : sizeof(OP);
    default:            return sizeof(OP);
    }
}

/* The global op.idx of the op with this index of the region */
static LLVMValueRef
S_jit_opptr(pTHX_ const jit_reloc_t *r, const OP *o, Size_t idx)
{
    char sym[32];
    LLVMValueRef g;
    my_snprintf(sym, sizeof(sym), "op.%" UVuf, (UV)idx);
    g = LLVMGetNamedGlobal(r->mod, sym);
    if (!g)
        g = LLVMAddGlobal(r->mod, LLVMArrayType2(LLVMInt8TypeInContext(
                              LLVMGetModuleContext(r->mod)),
                              S_jit_opsize(aTHX_ o)), sym);
    return g;
}

/* A function or global of perl: for the cached code by name, else its
   address */
static LLVMValueRef
S_jit_symptr(const jit_reloc_t *r, LLVMTypeRef intptrty, LLVMTypeRef fnty,
             const char *sym, UV addr)
{
    LLVMValueRef v;
    if (!r->cached || !sym)
        return LLVMConstIntToPtr(LLVMConstInt(intptrty, addr, 0), r->ptrty);
    if (fnty) {
        v = LLVMGetNamedFunction(r->mod, sym);
        if (!v)
            v = LLVMAddFunction(r->mod, sym, fnty);
    }
    else {
        v = LLVMGetNamedGlobal(r->mod, sym);
        if (!v)
            v = LLVMAddGlobal(r->mod, r->ptrty, sym);
    }
    return v;
}

/* Replaces the op.N globals and the declarations of perl's globals and
   functions by their addresses, for the live code. The pp bitcode is
   -fPIC, without it the inlined code would reach them through the
   GOT. */
static void
S_jit_resolve_globals(const jit_reloc_t *r, LLVMTypeRef intptrty)
{
    LLVMValueRef v, nextv;
    int pass;
    for (pass = 0; pass < 2; pass++) {
        for (v = pass ? LLVMGetFirstFunction(r->mod)
                      : LLVMGetFirstGlobal(r->mod);
             v; v = nextv) {
            size_t len;
            const char *nm;
            void *addr;
            nextv = pass ? LLVMGetNextFunction(v) : LLVMGetNextGlobal(v);
            if (!LLVMIsDeclaration(v) || !LLVMGetFirstUse(v))
                continue;
            nm = LLVMGetValueName2(v, &len);
            if (!len || strnEQ(nm, "llvm.", 5))
                continue;
            if (!pass && len > 3 && strnEQ(nm, "op.", 3)) {
                const UV idx = (UV)strtoul(nm + 3, NULL, 10);
                addr = idx < r->nops ? (void *)r->list[idx] : NULL;
            }
            else
                addr = dlsym(RTLD_DEFAULT, nm);
            if (addr)
                LLVMReplaceAllUsesWith(v, LLVMConstIntToPtr(
                    LLVMConstInt(intptrty, PTR2UV(addr), 0), r->ptrty));
        }
    }
}

/* The name of a function of perl, or NULL */
static const char *
S_jit_fnname(Perl_ppaddr_t pp)
{
    Dl_info info;
    if (dladdr(FPTR2DPTR(void *, pp), &info) && info.dli_sname
        && info.dli_saddr == FPTR2DPTR(void *, pp))
        return info.dli_sname;
    return NULL;
}

/* A branch on the pointer v to one of the n blocks of the ops, else to
   def: a switch on their addresses, for the cached code a chain of
   compares with their relocated symbols. Leaves the builder at the end
   of the last compare. */
static void
S_jit_branch(LLVMBuilderRef b, const jit_reloc_t *r, LLVMTypeRef intptrty,
             LLVMValueRef fn, LLVMValueRef v, const OP **ops,
             LLVMValueRef *syms, LLVMBasicBlockRef *bbs, unsigned n,
             LLVMBasicBlockRef def)
{
    unsigned k;
    if (!r->cached) {
        LLVMValueRef sw = LLVMBuildSwitch(b, LLVMBuildPtrToInt(b, v,
                              intptrty, ""), def, n);
        for (k = 0; k < n; k++)
            LLVMAddCase(sw, LLVMConstInt(intptrty, PTR2UV(ops[k]), 0),
                        bbs[k]);
        return;
    }
    for (k = 0; k < n; k++) {
        LLVMBasicBlockRef no = k + 1 < n
            ? LLVMAppendBasicBlockInContext(LLVMGetTypeContext(intptrty),
                                            fn, "cmp")
            : def;
        LLVMBuildCondBr(b, LLVMBuildICmp(b, LLVMIntEQ, v, syms[k], ""),
                        bbs[k], no);
        if (k + 1 < n)
            LLVMPositionBuilderAtEnd(b, no);
    }
    if (!n)
        LLVMBuildBr(b, def);
}


/* The constant address of a pointer value: inttoptr of a constant, and
   constant offsets from it, or with r the op.N symbols */
static bool
S_jit_const_addr(const jit_reloc_t *r, LLVMTargetDataRef td, LLVMValueRef v,
                 UV *addr)
{
    LLVMOpcode opc;
    if (r && LLVMIsAGlobalVariable(v)) {
        size_t len;
        const char * const nm = LLVMGetValueName2(v, &len);
        UV idx;
        if (len < 4 || !strnEQ(nm, "op.", 3))
            return FALSE;
        idx = (UV)strtoul(nm + 3, NULL, 10);
        if (idx >= r->nops)
            return FALSE;
        *addr = PTR2UV(r->list[idx]);
        return TRUE;
    }
    if (LLVMIsAConstantExpr(v))
        opc = LLVMGetConstOpcode(v);
    else if (LLVMIsAInstruction(v))
        opc = LLVMGetInstructionOpcode(v);
    else
        return FALSE;
    if (opc == LLVMIntToPtr) {
        LLVMValueRef i = LLVMGetOperand(v, 0);
        if (!LLVMIsAConstantInt(i))
            return FALSE;
        *addr = (UV)LLVMConstIntGetZExtValue(i);
        return TRUE;
    }
    if (opc == LLVMGetElementPtr && LLVMGetNumOperands(v) == 2) {
        LLVMValueRef idx = LLVMGetOperand(v, 1);
        UV base;
        if (!LLVMIsAConstantInt(idx)
            || !S_jit_const_addr(r, td, LLVMGetOperand(v, 0), &base))
            return FALSE;
        *addr = base + (UV)(LLVMConstIntGetSExtValue(idx)
                   * (IV)LLVMABISizeOfType(td, LLVMGetGEPSourceElementType(v)));
        return TRUE;
    }
    return FALSE;
}

/* The op of the region with a field at addr of size bytes, which does
   not change at run-time, or NULL: op_next, op_sibparent, op_targ, the
   op_type bits, op_flags, op_first, op_last and op_other. Not
   op_ppaddr, the jit sets it, nor op_private, aassign changes it. */
static const OP *
S_jit_const_field(pTHX_ jit_tbl_t *ops, UV addr, unsigned size)
{
    static const size_t offs[] = {
        STRUCT_OFFSET(OP, op_next), STRUCT_OFFSET(OP, op_sibparent),
        STRUCT_OFFSET(OP, op_targ), STRUCT_OFFSET(OP, op_flags),
        STRUCT_OFFSET(UNOP, op_first), STRUCT_OFFSET(BINOP, op_last),
        STRUCT_OFFSET(LOGOP, op_other)
    };
    const size_t typeoff = STRUCT_OFFSET(OP, op_targ) + sizeof(PADOFFSET);
    unsigned k;
    /* the op_type bits are between op_targ and op_flags */
    for (k = 0; k <= C_ARRAY_LENGTH(offs); k++) {
        const size_t off = k < C_ARRAY_LENGTH(offs) ? offs[k] : typeoff;
        const OP * const o = (const OP *)INT2PTR(char *, addr - off);
        size_t end;
        if (addr < off || !S_jit_tbl_find(ops, o, FALSE))
            continue;
        switch (k) {
        case 0: case 1: case 2:
            end = off + (k == 2 ? sizeof(PADOFFSET) : sizeof(OP*));
            break;
        case 3: /* the debugger sets breakpoints in op_flags */
            if (o->op_type == OP_DBSTATE)
                continue;
            end = off + 1;
            break;
        case 4:
            if (!(o->op_flags & OPf_KIDS))
                continue;
            end = off + sizeof(OP*);
            break;
        case 5:
            switch (OP_CLASS(o)) {
            case OA_BINOP: case OA_LISTOP: case OA_LOOP: case OA_PMOP:
                break;
            default:
                continue;
            }
            end = off + sizeof(OP*);
            break;
        case 6:
            if (OP_CLASS(o) != OA_LOGOP)
                continue;
            end = off + sizeof(OP*);
            break;
        default: /* the type changes for entersub and the iters */
            if (o->op_type == OP_ENTERSUB || o->op_type == OP_ENTERXSSUB
                || o->op_type == OP_ENTERFFI || OP_IS_ITER(o->op_type))
                continue;
            end = STRUCT_OFFSET(OP, op_flags);
            break;
        }
        if (off + size <= end)
            return o;
    }
    return NULL;
}

/* The value of a load of ty from ptr, if it is a constant op field of
   the region */
static bool
S_jit_fold_load(pTHX_ const jit_reloc_t *r, jit_tbl_t *ops,
                LLVMTargetDataRef td, LLVMTypeRef intptrty, LLVMValueRef ptr,
                LLVMTypeRef ty, LLVMValueRef *c)
{
    const LLVMTypeKind kind = LLVMGetTypeKind(ty);
    unsigned size;
    UV addr, val;
    if (!S_jit_const_addr(r, td, ptr, &addr))
        return FALSE;
    if (kind == LLVMIntegerTypeKind)
        size = LLVMGetIntTypeWidth(ty) / 8;
    else if (kind == LLVMPointerTypeKind)
        size = PTRSIZE;
    else
        return FALSE;
    if (!size || size > sizeof(UV)
        || size * 8 != LLVMSizeOfTypeInBits(td, ty)
        || !S_jit_const_field(aTHX_ ops, addr, size))
        return FALSE;
    switch (size) {
    case 1: val = *INT2PTR(U8 *, addr); break;
    case 2: val = *INT2PTR(U16 *, addr); break;
    case 4: val = *INT2PTR(U32 *, addr); break;
    case 8: val = (UV)*INT2PTR(U64 *, addr); break;
    default: return FALSE;
    }
    if (kind != LLVMPointerTypeKind)
        *c = LLVMConstInt(ty, val, 0);
    else if (!val)
        *c = LLVMConstNull(ty);
    else {
        const jit_entry_t * const t
            = S_jit_tbl_find(ops, INT2PTR(OP *, val), FALSE);
        if (t)
            *c = S_jit_opptr(aTHX_ r, t->op, t->count);
        else if (!r->cached)
            *c = LLVMConstIntToPtr(LLVMConstInt(intptrty, val, 0), ty);
        else /* not relocatable */
            return FALSE;
    }
    return TRUE;
}

/* Has an instruction between the phis of its block and in side
   effects? */
static bool
S_jit_side_effects_before(LLVMValueRef in)
{
    LLVMValueRef i;
    for (i = LLVMGetFirstInstruction(LLVMGetInstructionParent(in));
         i && i != in; i = LLVMGetNextInstruction(i)) {
        switch (LLVMGetInstructionOpcode(i)) {
        case LLVMStore: case LLVMCall: case LLVMInvoke: case LLVMFence:
        case LLVMAtomicRMW: case LLVMAtomicCmpXchg: case LLVMVAArg:
        case LLVMCallBr:
            return TRUE;
        default:
            break;
        }
    }
    return FALSE;
}

/* Replaces the loads of the constant op fields of the region by their
   values. The load of a phi of ops after a reload of PL_op, as at the
   end of an inlined pp function which called a function on a path,
   becomes a phi of the values, and of loads in the other predecessors.
   Returns the number of folded loads. */
static UV
S_jit_fold_ops(pTHX_ LLVMModuleRef mod, jit_tbl_t *ops, LLVMTypeRef intptrty,
               const jit_reloc_t *r)
{
    LLVMTargetDataRef td = LLVMGetModuleDataLayout(mod);
    LLVMBuilderRef b = LLVMCreateBuilderInContext(LLVMGetModuleContext(mod));
    LLVMValueRef f;
    UV n = 0;
    for (f = LLVMGetFirstFunction(mod); f; f = LLVMGetNextFunction(f)) {
        LLVMBasicBlockRef bb;
        for (bb = LLVMGetFirstBasicBlock(f); bb; bb = LLVMGetNextBasicBlock(bb)) {
            LLVMValueRef in, nextin;
            for (in = LLVMGetFirstInstruction(bb); in; in = nextin) {
                LLVMValueRef c, ptr;
                LLVMTypeRef ty;
                nextin = LLVMGetNextInstruction(in);
                if (!LLVMIsALoadInst(in) || LLVMGetVolatile(in)
                    || LLVMGetOrdering(in) != LLVMAtomicOrderingNotAtomic)
                    continue;
                ptr = LLVMGetOperand(in, 0);
                ty = LLVMTypeOf(in);
                if (S_jit_fold_load(aTHX_ r, ops, td, intptrty, ptr, ty, &c)) {
                    LLVMReplaceAllUsesWith(in, c);
                    LLVMInstructionEraseFromParent(in);
                    n++;
                }
                else if (LLVMIsAPHINode(ptr)
                         && LLVMGetInstructionParent(ptr) == bb
                         && !S_jit_side_effects_before(in)) {
                    const unsigned np = LLVMCountIncoming(ptr);
                    LLVMValueRef *vals;
                    unsigned k, nconst = 0;
                    bool ok = TRUE;
                    Newx(vals, np, LLVMValueRef);
                    for (k = 0; k < np && ok; k++) {
                        if (S_jit_fold_load(aTHX_ r, ops, td, intptrty,
                                LLVMGetIncomingValue(ptr, k), ty, &vals[k]))
                            nconst++;
                        else {
                            /* a load at the end of a predecessor which
                               only continues here */
                            vals[k] = NULL;
                            ok = LLVMGetNumSuccessors(LLVMGetBasicBlockTerminator(
                                     LLVMGetIncomingBlock(ptr, k))) == 1;
                        }
                    }
                    if (ok && nconst) {
                        LLVMValueRef phi;
                        LLVMBasicBlockRef *from;
                        Newx(from, np, LLVMBasicBlockRef);
                        for (k = 0; k < np; k++) {
                            from[k] = LLVMGetIncomingBlock(ptr, k);
                            if (!vals[k]) {
                                LLVMPositionBuilderBefore(b,
                                    LLVMGetBasicBlockTerminator(from[k]));
                                vals[k] = LLVMBuildLoad2(b, ty,
                                    LLVMGetIncomingValue(ptr, k), "");
                                LLVMSetAlignment(vals[k], LLVMGetAlignment(in));
                            }
                        }
                        LLVMPositionBuilderBefore(b, ptr);
                        phi = LLVMBuildPhi(b, ty, "");
                        LLVMAddIncoming(phi, vals, from, np);
                        LLVMReplaceAllUsesWith(in, phi);
                        LLVMInstructionEraseFromParent(in);
                        Safefree(from);
                        n++;
                    }
                    Safefree(vals);
                }
            }
        }
    }
    LLVMDisposeBuilder(b);
    return n;
}

/* The code cache, PERL_JIT_CACHE. The file of an optree is named by the
   hash of the build and of the ops of the region, which also checks
   them: their types, flags, targets, pp functions and links. */

#define JIT_FNV(h, p, n) S_jit_fnv((h), (const void *)(p), (n))
static U64
S_jit_fnv(U64 h, const void *p, size_t n)
{
    const U8 *s = (const U8 *)p;
    while (n--) {
        h ^= *s++;
        h *= UINT64_C(0x100000001b3);
    }
    return h;
}

static U64
S_jit_file_id(U64 h, const char *path)
{
    Stat_t st;
    if (path && PerlLIO_stat(path, &st) == 0) {
        h = JIT_FNV(h, &st.st_size, sizeof(st.st_size));
        h = JIT_FNV(h, &st.st_mtime, sizeof(st.st_mtime));
        h = JIT_FNV(h, &st.st_ino, sizeof(st.st_ino));
    }
    return h;
}

/* The hash of the build: perl, this jit, LLVM, the CPU and the inlining */
static U64
S_jit_build_tag(void)
{
    static const char magic[] = "cperl jit cache 1 " LLVM_VERSION_STRING;
    U64 h = UINT64_C(0xcbf29ce484222325);
    Dl_info info;
    char *s;
    const int level = JIT_CODEGEN_LEVEL;
    h = JIT_FNV(h, magic, sizeof(magic));
    h = JIT_FNV(h, &level, sizeof(level));
    h = JIT_FNV(h, &jit_inline_max, sizeof(jit_inline_max));
    h = S_jit_file_id(h, jit_bitcode);
    if (dladdr(FPTR2DPTR(void *, Perl_newSV), &info))
        h = S_jit_file_id(h, info.dli_fname);
    if (dladdr(FPTR2DPTR(void *, S_jit_fnname), &info))
        h = S_jit_file_id(h, info.dli_fname);
    s = LLVMGetHostCPUName();
    h = JIT_FNV(h, s, strlen(s));
    LLVMDisposeMessage(s);
    s = LLVMGetHostCPUFeatures();
    h = JIT_FNV(h, s, strlen(s));
    LLVMDisposeMessage(s);
    return h;
}

/* A directory owned by us, not writable by others, created if missing */
static bool
S_jit_cache_dir(const char *dir)
{
    Stat_t st;
    if (PerlLIO_stat(dir, &st) < 0) {
        if (PerlDir_mkdir(dir, 0755) < 0 || PerlLIO_stat(dir, &st) < 0)
            return FALSE;
    }
    return S_ISDIR(st.st_mode) && st.st_uid == geteuid()
        && !(st.st_mode & 022);
}

/* The cache file of the region, or NULL if it cannot be cached: no
   source file, a pp function without a name. Newx'ed. */
static char *
S_jit_cache_path(pTHX_ OP **list, Size_t nops, const bool *isentry,
                 jit_tbl_t *ops)
{
    const char *file = NULL, *base;
    Stat_t st;
    U64 h;
    Size_t i;
    char *path;
    STRLEN dirlen, plen;
    for (i = 0; i < nops && !file; i++)
        if (list[i]->op_type == OP_NEXTSTATE || list[i]->op_type == OP_DBSTATE)
            file = CopFILE((COP *)list[i]);
    if (!file || PerlLIO_stat(file, &st) < 0 || !S_ISREG(st.st_mode))
        return NULL;
    if (!jit_tag)
        jit_tag = S_jit_build_tag();
    h = JIT_FNV(jit_tag, &nops, sizeof(nops));
    for (i = 0; i < nops; i++) {
        const OP * const o = list[i];
        const jit_entry_t * const e = S_jit_tbl_find(ops, o, FALSE);
        const char * const pp = S_jit_fnname(e->orig);
        OP *succ[4], *links[4];
        int n, k;
        U8 typebits[2];
        if (!pp)
            return NULL;
        h = JIT_FNV(h, pp, strlen(pp) + 1);
        Copy((const char *)o + STRUCT_OFFSET(OP, op_targ) + sizeof(PADOFFSET),
             typebits, 2, U8);
        h = JIT_FNV(h, typebits, 2);
        h = JIT_FNV(h, &o->op_flags, 1);
        h = JIT_FNV(h, &o->op_targ, sizeof(o->op_targ));
        h = JIT_FNV(h, &isentry[i], 1);
        n = S_jit_successors(aTHX_ o, succ);
        links[0] = o->op_sibparent;
        links[1] = o->op_flags & OPf_KIDS ? cUNOPo->op_first : NULL;
        links[2] = OP_CLASS(o) == OA_BINOP || OP_CLASS(o) == OA_LISTOP
            || OP_CLASS(o) == OA_LOOP || OP_CLASS(o) == OA_PMOP
            ? cBINOPo->op_last : NULL;
        links[3] = OP_CLASS(o) == OA_LOGOP ? cLOGOPo->op_other : NULL;
        h = JIT_FNV(h, &n, sizeof(n));
        for (k = 0; k < n + 4; k++) {
            const OP * const l = k < n ? succ[k] : links[k - n];
            const jit_entry_t * const t
                = l ? S_jit_tbl_find(ops, l, FALSE) : NULL;
            const U32 idx = !l ? 0xffffffff : t ? t->count : 0xfffffffe;
            h = JIT_FNV(h, &idx, sizeof(idx));
        }
    }
    base = strrchr(file, '/');
    base = base ? base + 1 : file;
    if (*jit_cache) {
        dirlen = strlen(jit_cache);
        plen = dirlen + strlen(base) + 32;
        Newx(path, plen, char);
        my_snprintf(path, plen, "%s", jit_cache);
    }
    else {
        /* .jitcache next to the source */
        dirlen = base - file;
        plen = dirlen + strlen(base) + 48;
        Newx(path, plen, char);
        my_snprintf(path, plen, "%.*s.jitcache", (int)dirlen, file);
        dirlen += 9;
    }
    if (!S_jit_cache_dir(path)) {
        Safefree(path);
        return NULL;
    }
    my_snprintf(path + dirlen, plen - dirlen, "/%s.%016" UVxf ".o", base,
                (UV)h);
    return path;
}

/* The object file at path, if it is ours, else NULL */
static LLVMMemoryBufferRef
S_jit_cache_read(const char *path)
{
    Stat_t st;
    LLVMMemoryBufferRef buf = NULL;
    char *msg = NULL;
    if (PerlLIO_stat(path, &st) < 0 || !S_ISREG(st.st_mode)
        || st.st_uid != geteuid() || (st.st_mode & 022))
        return NULL;
    if (LLVMCreateMemoryBufferWithContentsOfFile(path, &buf, &msg)) {
        LLVMDisposeMessage(msg);
        return NULL;
    }
    return buf;
}

/* Writes the object to path, atomically */
static void
S_jit_cache_write(pTHX_ const char *path, LLVMMemoryBufferRef buf)
{
    const STRLEN plen = strlen(path) + 32;
    char *tmp;
    int fd;
    Newx(tmp, plen, char);
    my_snprintf(tmp, plen, "%s.%ld.tmp", path, (long)getpid());
    fd = PerlLIO_open3(tmp, O_WRONLY|O_CREAT|O_EXCL, 0644);
    if (fd >= 0) {
        const char * const p = LLVMGetBufferStart(buf);
        const size_t size = LLVMGetBufferSize(buf);
        const bool ok = PerlLIO_write(fd, p, size) == (SSize_t)size;
        if (PerlLIO_close(fd) < 0 || !ok || PerlLIO_rename(tmp, path) < 0)
            PerlLIO_unlink(tmp);
        else {
            DEBUG_k(Perl_deb(aTHX_ "jit: cached %s\n", path));
        }
    }
    Safefree(tmp);
}

typedef struct {
    bool done;
    LLVMOrcExecutorAddress addr;
    LLVMErrorRef err;
} jit_lookup_t;

static void
S_jit_lookup_done(LLVMErrorRef err, LLVMOrcCSymbolMapPairs res, size_t n,
                  void *ctx)
{
    jit_lookup_t * const l = (jit_lookup_t *)ctx;
    l->done = TRUE;
    l->err = err;
    if (!err && n)
        l->addr = res[0].Sym.Address;
}

/* Links the object of a region in its own JITDylib, with its ops as the
   absolute symbols op.N and jit.panic, and perl's symbols. Takes buf.
   Returns the error message or NULL. */
static char *
S_jit_add_object(pTHX_ const char *name, LLVMMemoryBufferRef buf,
                 OP **list, Size_t nops, LLVMOrcResourceTrackerRef *rtp,
                 LLVMOrcExecutorAddress *addrp)
{
    const LLVMOrcExecutionSessionRef es
        = LLVMOrcLLJITGetExecutionSession(jit_lljit);
    const LLVMOrcJITDylibRef jd
        = LLVMOrcExecutionSessionCreateBareJITDylib(es, name);
    LLVMOrcDefinitionGeneratorRef gen;
    LLVMOrcCSymbolMapPair *syms;
    LLVMOrcMaterializationUnitRef mu;
    LLVMOrcResourceTrackerRef rt;
    LLVMErrorRef err;
    LLVMOrcCJITDylibSearchOrderElement order;
    LLVMOrcCLookupSetElement want;
    jit_lookup_t l = { FALSE, 0, NULL };
    Size_t i;
    char sym[32];

    err = LLVMOrcCreateDynamicLibrarySearchGeneratorForProcess(&gen,
              LLVMOrcLLJITGetGlobalPrefix(jit_lljit), NULL, NULL);
    if (err) {
        LLVMDisposeMemoryBuffer(buf);
        return S_jit_errmsg(aTHX_ err);
    }
    LLVMOrcJITDylibAddGenerator(jd, gen);
    Newx(syms, nops + 1, LLVMOrcCSymbolMapPair);
    for (i = 0; i <= nops; i++) {
        if (i < nops)
            my_snprintf(sym, sizeof(sym), "op.%" UVuf, (UV)i);
        syms[i].Name = LLVMOrcLLJITMangleAndIntern(jit_lljit,
                           i < nops ? sym : "jit.panic");
        syms[i].Sym.Address = i < nops ? PTR2UV(list[i])
            : PTR2UV(FPTR2DPTR(void *, S_jit_entry_panic));
        syms[i].Sym.Flags.GenericFlags = LLVMJITSymbolGenericFlagsExported;
        syms[i].Sym.Flags.TargetFlags = 0;
    }
    mu = LLVMOrcAbsoluteSymbols(syms, nops + 1);
    Safefree(syms);
    err = LLVMOrcJITDylibDefine(jd, mu);
    if (err) {
        LLVMOrcDisposeMaterializationUnit(mu);
        LLVMDisposeMemoryBuffer(buf);
        return S_jit_errmsg(aTHX_ err);
    }
    rt = LLVMOrcJITDylibCreateResourceTracker(jd);
    err = LLVMOrcLLJITAddObjectFileWithRT(jit_lljit, rt, buf);
    if (!err) {
        order.JD = jd;
        order.JDLookupFlags = LLVMOrcJITDylibLookupFlagsMatchAllSymbols;
        want.Name = LLVMOrcLLJITMangleAndIntern(jit_lljit, "perl_jit");
        want.LookupFlags = LLVMOrcSymbolLookupFlagsRequiredSymbol;
        /* the default dispatcher of LLJIT materializes in place */
        LLVMOrcExecutionSessionLookup(es, LLVMOrcLookupKindStatic, &order, 1,
                                      &want, 1, S_jit_lookup_done, &l);
        LLVMOrcReleaseSymbolStringPoolEntry(want.Name);
        if (l.done)
            err = l.err;
    }
    if (err || !l.done || !l.addr) {
        LLVMErrorRef err2 = LLVMOrcResourceTrackerRemove(rt);
        if (err2)
            LLVMConsumeError(err2);
        LLVMOrcReleaseResourceTracker(rt);
        return err ? S_jit_errmsg(aTHX_ err)
                   : savepv("the lookup of perl_jit did not complete");
    }
    *rtp = rt;
    *addrp = l.addr;
    return NULL;
}

/* Runs the passes, returns the error message or NULL */
static char *
S_jit_passes(pTHX_ LLVMModuleRef mod, const char *passes)
{
    LLVMPassBuilderOptionsRef pbo = LLVMCreatePassBuilderOptions();
    LLVMErrorRef err = LLVMRunPasses(mod, passes, jit_tm, pbo);
    LLVMDisposePassBuilderOptions(pbo);
    return err ? S_jit_errmsg(aTHX_ err) : NULL;
}

/* Compiles the ops of the optree at root, reachable from this start op,
   with the LLVM jit, and installs the jitted function as their
   op_ppaddr. Returns FALSE if the jit is not available or failed.
   Registered with jit_register(). */
static bool
S_jit_llvm_compile(pTHX_ OP *root, OP *start)
{
    jit_tbl_t ops = { NULL, 0, 0 };
    const char *failed = NULL;  /* the failed step */
    char *errmsg = NULL;
    OP **list;                  /* the ops in order of discovery */
    OP **seeds;                 /* the start ops */
    bool *isentry;              /* the ops the run loop may continue with */
    Size_t nops = 0, alloc = 64, nseeds = 0, nseeds_alloc = 8, i;
    char name[32];
    LLVMContextRef ctx;
    LLVMModuleRef mod;
    LLVMModuleRef *links;       /* the modules of the inlined pp functions */
    Size_t nlinks = 0;
    LLVMBuilderRef b;
    LLVMTypeRef ptrty, intptrty, fnty, panicty;
    LLVMValueRef fn, plop, cur, nextphi, thxarg = NULL, *eaddrs;
    LLVMBasicBlockRef entry, panic, dispatch, leave, *bbs, *ebbs;
    const OP **eops;
    unsigned nent = 0;
    char *cpath = NULL;         /* the cache file */
    jit_reloc_t reloc;
    jit_reloc_t * const r = &reloc;
    LLVMOrcThreadSafeModuleRef tsm;
    LLVMOrcExecutorAddress addr;
    LLVMOrcResourceTrackerRef rt;
    LLVMErrorRef err;
    Perl_ppaddr_t jitted;

#ifdef PERL_DEBUG_READONLY_OPS
    /* cannot patch op_ppaddr in the read-only slabs */
    return FALSE;
#endif
    if (!jit_lljit)
        S_jit_init(aTHX);
    if (!jit_lljit)
        return FALSE;
    OP_REFCNT_LOCK;

    /* collect the reachable ops, depth-first */
    Newx(list, alloc, OP*);
    Newx(seeds, nseeds_alloc, OP*);
    seeds[nseeds++] = start;
    S_jit_nested_starts(aTHX_ root, &seeds, &nseeds, &nseeds_alloc);
    {
        OP **stack;
        Size_t sp = nseeds, salloc = nseeds + 64;
        Newx(stack, salloc, OP*);
        /* start last, to visit it first */
        for (i = 0; i < nseeds; i++)
            stack[i] = seeds[nseeds - 1 - i];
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

    /* The entries: the ops the run loop may continue with, the targets
       of returns from subs, of next, last and redo, and the loop heads.
       Only they get the jitted function as op_ppaddr. The others keep
       theirs, entered by the run loop, e.g. after a die or goto, they
       run interpreted up to the next entry. */
    Newxz(isentry, nops, bool);
#define JIT_ENTRY(op) STMT_START {                                      \
        const jit_entry_t * const x = S_jit_tbl_find(&ops, (op), FALSE);\
        if (x)                                                          \
            isentry[x->count] = TRUE;                                   \
    } STMT_END
    for (i = 0; i < nseeds; i++)
        JIT_ENTRY(seeds[i]);
    Safefree(seeds);
    for (i = 0; i < nops; i++) {
        const OP * const o = list[i];
        OP *succ[4];
        const int n = S_jit_successors(aTHX_ o, succ);
        int k;
        if (OP_CLASS(o) == OA_LOOP)
            for (k = 1; k < n; k++)
                JIT_ENTRY(succ[k]);
        switch (o->op_type) {
        case OP_ENTERSUB: case OP_ENTERXSSUB: case OP_ENTERFFI:
        case OP_ENTEREVAL: case OP_REQUIRE: case OP_DOFILE:
        case OP_ENTERTRY: case OP_UNSTACK:
            if (o->op_next)
                JIT_ENTRY(o->op_next);
            break;
        default:
            break;
        }
    }
#undef JIT_ENTRY

    my_snprintf(name, sizeof(name), "perl_jit_%" UVuf, (UV)++jit_serial);
    DEBUG_k(Perl_deb(aTHX_ "jit: compile %s with %" UVuf " ops from %s %p\n",
                     name, (UV)nops, OP_NAME(start), (void*)start));

    /* the cached code, relocated to the ops by the linker */
    if (jit_cache && jit_objtm) {
        cpath = S_jit_cache_path(aTHX_ list, nops, isentry, &ops);
        if (cpath) {
            LLVMMemoryBufferRef obj = S_jit_cache_read(cpath);
            if (obj) {
                char * const m = S_jit_add_object(aTHX_ name, obj, list, nops,
                                                  &rt, &addr);
                if (!m) {
                    DEBUG_k(Perl_deb(aTHX_ "jit: %s loaded %s\n", name, cpath));
                    goto install;
                }
                DEBUG_k(Perl_deb(aTHX_ "jit: %s cannot load %s: %s\n", name,
                                 cpath, m));
                Safefree(m);
            }
        }
    }
    if (jit_bitcode && !jit_pp_tried) {
        jit_pp_tried = TRUE;
        S_jit_load_pp(aTHX);
    }

    ctx = jit_ctx;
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
    reloc.mod = mod;
    reloc.ptrty = ptrty;
    reloc.list = list;
    reloc.nops = nops;
    reloc.cached = cpath != NULL;
    /* one per JITDylib for the cached code */
    fn = LLVMAddFunction(mod, r->cached ? "perl_jit" : name, fnty);
    b  = LLVMCreateBuilderInContext(ctx);
    entry = LLVMAppendBasicBlockInContext(ctx, fn, "entry");
    panic = LLVMAppendBasicBlockInContext(ctx, fn, "panic");
    dispatch = LLVMAppendBasicBlockInContext(ctx, fn, "dispatch");
    leave = LLVMAppendBasicBlockInContext(ctx, fn, "leave");
    Newx(bbs, nops, LLVMBasicBlockRef);
    Newx(links, nops, LLVMModuleRef);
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
    /* by name, for the optimizer, resolved at the end */
    plop = LLVMGetNamedGlobal(mod, "PL_op");
    if (!plop)
        plop = LLVMAddGlobal(mod, ptrty, "PL_op");
#endif
    cur = LLVMBuildLoad2(b, ptrty, plop, "op");
    Newx(eaddrs, nops, LLVMValueRef);
    Newx(eops, nops, const OP *);
    Newx(ebbs, nops, LLVMBasicBlockRef);
    for (i = 0; i < nops; i++)
        if (isentry[i]) {
            eaddrs[nent] = S_jit_opptr(aTHX_ r, list[i], i);
            eops[nent] = list[i];
            ebbs[nent++] = bbs[i];
        }
    S_jit_branch(b, r, intptrty, fn, cur, eops, eaddrs, ebbs, nent, panic);

    /* the next op is not a direct successor: continue at an entry, else
       return it to the run loop */
    LLVMPositionBuilderAtEnd(b, dispatch);
    nextphi = LLVMBuildPhi(b, ptrty, "next");
    S_jit_branch(b, r, intptrty, fn, nextphi, eops, eaddrs, ebbs, nent,
                 leave);
    Safefree(eaddrs);
    Safefree(eops);
    Safefree(ebbs);
    LLVMPositionBuilderAtEnd(b, leave);
    LLVMBuildRet(b, nextphi);

    LLVMPositionBuilderAtEnd(b, panic);
    {
        LLVMValueRef args[1];
        args[0] = cur;
        LLVMBuildCall2(b, panicty,
            S_jit_symptr(r, intptrty, panicty, "jit.panic",
                         PTR2UV(FPTR2DPTR(void *, S_jit_entry_panic))),
            args, 1, "");
        LLVMBuildUnreachable(b);
    }

    /* One block per op: PL_op = pp(aTHX); then branch to the next op.
       Some ops change their type at run-time, iter to iter_lazyiv or
       iter_ary by enteriter, and entersub to enterxssub or enterffi and
       back, which sets op_ppaddr. These ops call their current op_ppaddr,
       which an entry adopts in a slot, and sets the jitted function
       back. The other ops call the original op_ppaddr directly, saved at
       compile-time. */
    for (i = 0; i < nops; i++) {
        const OP * const o = list[i];
        const jit_entry_t * const e = S_jit_tbl_find(&ops, o, FALSE);
        const bool retyped = JIT_RETYPED(o);
        const bool tail = JIT_TAIL(o);
        LLVMValueRef next, pp, args[1];
        OP *succ[4];
        int n, k, ncases = 0;
        LLVMBasicBlockRef targets[4];
        LLVMValueRef caddrs[4];
        const OP *cases[4];
        const jit_entry_t * const inl
            = jit_pp && !retyped && !tail
            ? S_jit_pp_module(aTHX_ e->orig) : NULL;

        LLVMPositionBuilderAtEnd(b, bbs[i]);
        if (inl)
            /* PL_op is this op here, for the inlined code to know it */
            LLVMBuildStore(b, S_jit_opptr(aTHX_ r, o, i), plop);
        args[0] = thxarg;  /* the my_perl argument */
#ifdef MULTIPLICITY
#  define JIT_NARGS 1
#else
#  define JIT_NARGS 0
#endif
        if (retyped) {
            LLVMValueRef ppaddr = S_jit_opptr(aTHX_ r, o, i);
            LLVMValueRef off = LLVMConstInt(intptrty,
                                   STRUCT_OFFSET(OP, op_ppaddr), 0);
            ppaddr = LLVMBuildGEP2(b, LLVMInt8TypeInContext(ctx), ppaddr,
                                   &off, 1, "");
            pp = LLVMBuildLoad2(b, ptrty, ppaddr, "ppaddr");
            if (isentry[i]) {
                LLVMValueRef slot = LLVMAddGlobal(mod, ptrty, "pp");
                LLVMBasicBlockRef adopt
                    = LLVMAppendBasicBlockInContext(ctx, fn, "adopt");
                LLVMBasicBlockRef call
                    = LLVMAppendBasicBlockInContext(ctx, fn, "call");
                LLVMSetLinkage(slot, LLVMInternalLinkage);
                LLVMSetInitializer(slot, S_jit_symptr(r, intptrty, fnty,
                    r->cached ? S_jit_fnname(e->orig) : NULL,
                    PTR2UV(FPTR2DPTR(void *, e->orig))));
                LLVMBuildCondBr(b, LLVMBuildICmp(b, LLVMIntNE, pp, fn, ""),
                                adopt, call);
                LLVMPositionBuilderAtEnd(b, adopt);
                LLVMBuildStore(b, pp, slot);
                LLVMBuildStore(b, fn, ppaddr);
                LLVMBuildBr(b, call);
                LLVMPositionBuilderAtEnd(b, call);
                pp = LLVMBuildLoad2(b, ptrty, slot, "pp");
            }
        }
        else if (inl) {
            /* a direct call by name, to be inlined */
            pp = LLVMGetNamedFunction(mod, inl->name);
            if (!pp) {
                pp = LLVMAddFunction(mod, inl->name, fnty);
                links[nlinks++] = inl->mod;
            }
        }
        else
            pp = S_jit_symptr(r, intptrty, fnty,
                              r->cached ? S_jit_fnname(e->orig) : NULL,
                              PTR2UV(FPTR2DPTR(void *, e->orig)));
        next = LLVMBuildCall2(b, fnty, pp, args, JIT_NARGS, "next");
#undef JIT_NARGS
        if (tail) {
            /* the run loop sets PL_op */
#if LLVM_VERSION_MAJOR >= 18
            LLVMSetTailCallKind(next, LLVMTailCallKindMustTail);
#else
            LLVMSetTailCall(next, 1);
#endif
            LLVMBuildRet(b, next);
            continue;
        }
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
                caddrs[ncases] = S_jit_opptr(aTHX_ r, succ[k], s->count);
                targets[ncases++] = bbs[s->count];
            }
        }
        if (ncases) {
            LLVMBasicBlockRef other
                = LLVMAppendBasicBlockInContext(ctx, fn, "other");
            S_jit_branch(b, r, intptrty, fn, next, cases, caddrs, targets,
                         (unsigned)ncases, other);
            LLVMPositionBuilderAtEnd(b, other);
        }
        {
            LLVMBasicBlockRef from = LLVMGetInsertBlock(b);
            LLVMAddIncoming(nextphi, &next, &from, 1);
            LLVMBuildBr(b, dispatch);
        }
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
            Safefree(links);
            goto fail;
        }
        LLVMDisposeMessage(msg);
    }
#endif
    /* link the pp functions to inline */
    for (i = 0; i < nlinks; i++) {
        if (LLVMLinkModules2(mod, LLVMCloneModule(links[i]))) {
            failed = "link";
            errmsg = savepv("cannot link the pp functions");
            LLVMDisposeModule(mod);
            Safefree(links);
            goto fail;
        }
    }
    Safefree(links);
    /* Inline the pp functions, drop their copies, and resolve perl's
       globals. Then forward the stores to PL_op and fold the loads of
       the constant fields of the now known ops, twice for op_next->...,
       and optimize. */
    if (nlinks) {
        UV folded = 0;
        int round;
        errmsg = S_jit_passes(aTHX_ mod,
                     "always-inline,elim-avail-extern,globaldce");
        if (!errmsg) {
            for (round = 0; round < 2 && !errmsg; round++) {
                errmsg = S_jit_passes(aTHX_ mod,
                             "function(instcombine<no-verify-fixpoint>,early-cse<memssa>,gvn)");
                if (!errmsg)
                    folded += S_jit_fold_ops(aTHX_ mod, &ops, intptrty, r);
            }
        }
        DEBUG_k(if (!errmsg) Perl_deb(aTHX_ "jit: %s folded %" UVuf
                                      " op field loads\n", name, folded));
        PERL_UNUSED_VAR(folded);
    }
    if (!errmsg)
        errmsg = S_jit_passes(aTHX_ mod, nlinks ? "default<O2>" : "default<O1>");
    if (errmsg) {
        failed = "optimize";
        LLVMDisposeModule(mod);
        goto fail;
    }
    /* the cached code keeps the symbols, for the relocations */
    if (!r->cached)
        S_jit_resolve_globals(r, intptrty);
#ifdef DEBUGGING
    if (DEBUG_v_TEST && DEBUG_k_TEST) {
        char * const ir = LLVMPrintModuleToString(mod);
        PerlIO_printf(Perl_debug_log, "%s", ir);
        LLVMDisposeMessage(ir);
    }
#endif
    if (r->cached) {
        /* emit the object, cache it, and link it as when loaded */
        LLVMMemoryBufferRef obj = NULL;
        char *msg = NULL;
        const LLVMBool bad = LLVMTargetMachineEmitToMemoryBuffer(jit_objtm,
                                 mod, LLVMObjectFile, &msg, &obj);
        LLVMDisposeModule(mod);
        if (bad) {
            failed = "emit";
            errmsg = savepv(msg);
            LLVMDisposeMessage(msg);
            goto fail;
        }
        S_jit_cache_write(aTHX_ cpath, obj);
        errmsg = S_jit_add_object(aTHX_ name, obj, list, nops, &rt, &addr);
        if (errmsg) {
            failed = "link";
            goto fail;
        }
        goto install;
    }
    tsm = LLVMOrcCreateNewThreadSafeModule(mod, jit_tsc);
    rt = LLVMOrcJITDylibCreateResourceTracker(
             LLVMOrcLLJITGetMainJITDylib(jit_lljit));
    err = LLVMOrcLLJITAddLLVMIRModuleWithRT(jit_lljit, rt, tsm);
    if (err) {
        LLVMOrcReleaseResourceTracker(rt);
        failed = "add module";
        errmsg = S_jit_errmsg(aTHX_ err);
        goto fail;
    }
    err = LLVMOrcLLJITLookup(jit_lljit, &addr, name);
    if (err) {
        LLVMErrorRef err2 = LLVMOrcResourceTrackerRemove(rt);
        if (err2)
            LLVMConsumeError(err2);
        LLVMOrcReleaseResourceTracker(rt);
        failed = "lookup";
        errmsg = S_jit_errmsg(aTHX_ err);
        goto fail;
    }

  install:
    jitted = INT2PTR(Perl_ppaddr_t, addr);
    for (i = 0; i < nops; i++)
        if (isentry[i]) {
            /* keep the original op_ppaddr, for jit_op_ppaddr */
            const Perl_ppaddr_t orig
                = S_jit_tbl_find(&ops, list[i], FALSE)->orig;
            jit_entry_t * const c
                = S_jit_tbl_find(&jit_compiled, list[i], TRUE);
            if (!c->orig)
                c->orig = orig;
            c->jitted = jitted;
            list[i]->op_ppaddr = jitted;
        }
    /* free the code with the optree */
    S_jit_tbl_find(&jit_compiled, start, TRUE)->rt = rt;
    OP_REFCNT_UNLOCK;
    Safefree(cpath);
    Safefree(list);
    Safefree(isentry);
    PerlMemShared_free(ops.ary);
    return TRUE;

  fail:
    OP_REFCNT_UNLOCK;
    Safefree(cpath);
    Safefree(list);
    Safefree(isentry);
    PerlMemShared_free(ops.ary);
    /* warn outside the lock, a __WARN__ handler may run jitted code */
    DEBUG_k(Perl_deb(aTHX_ "jit: %s %s failed: %s\n", name, failed, errmsg));
    Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
                     "LLVM jit %s failed: %s", failed, errmsg);
    Safefree(errmsg);
    return FALSE;
}

MODULE = llvmjit		PACKAGE = llvmjit

PROTOTYPES: DISABLE

BOOT:
    jit_register(S_jit_llvm_compile, S_jit_llvm_freeop, S_jit_llvm_destroy,
                 S_jit_llvm_ppaddr);

void
_bitcode(path, max)
    const char *path
    UV max
  CODE:
    /* the bitcode of the pp functions, loaded with the jit */
    OP_REFCNT_LOCK;
    if (!jit_bitcode) {
        jit_bitcode = savesharedpv(path);
        jit_inline_max = max;
    }
    OP_REFCNT_UNLOCK;

void
_cache(dir)
    const char *dir
  CODE:
    /* the directory of the code cache, "" next to the sources */
    OP_REFCNT_LOCK;
    if (!jit_cache)
        jit_cache = savesharedpv(dir);
    OP_REFCNT_UNLOCK;
