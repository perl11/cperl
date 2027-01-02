/*    jit.c
 *
 *    Copyright (C) 2017, 2026 by cPanel Inc. and Reini Urban
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* The core part of perl -j, cperl #220: the counters of the subs
 * waiting for the jit, and the hooks for the jit backend.
 *
 * The LLVM jit itself is the XS extension ext/llvmjit, loaded by the first
 * compile. It registers its compiler with jit_register(). Being an XS
 * extension, libLLVM and its dependencies (libz, libzstd, libstdc++,
 * ...) are loaded locally and only with -j: they cannot interpose the
 * symbols of other XS extensions, as the bundled zlib of
 * Compress::Raw::Zlib, nor slow down the start of perl.
 *
 * The other backend is the basic block versioning jit, the XS extension
 * ext/jit, built on x86-64 and arm64 without any
 * library. -jb or PERL_JIT=bbv selects it, PERL_JIT=llvm the LLVM jit.
 * The default is PERL_JIT_DEFAULT: the bbv jit on x86-64, else the LLVM
 * jit when perl was built with it.
 *
 * Subs are compiled lazily: jit_install() replaces the op_ppaddr of the
 * start op by S_pp_jitcount, which counts the calls, and of the loop
 * back edges (unstack) by S_pp_jitloop, which counts the iterations, one
 * call weighs JIT_CALL_WEIGHT iterations. The sub is compiled when its
 * count reaches PL_jit (perl -jN, N defaults to 1) calls. Since the
 * jitted function can be entered at every op, a hot loop continues in
 * the jitted code right away. The main program is compiled before it
 * runs.
 *
 * The op free hook forgets the counters of freed subs, and lets the
 * backend free the jitted code of a freed optree.
 */

#include "EXTERN.h"
#define PERL_IN_JIT_C
#include "perl.h"

#if defined(USE_JIT) && !defined(PERL_IS_MINIPERL)

/* A loop iteration counts 1, a call JIT_CALL_WEIGHT */
#define JIT_CALL_WEIGHT 16

/* perl -Dt, -Ds and -DP trace the ops in runops_debug, which does not
   see the ops run by the jitted code, nor does a debugger or profiler
   with its own run loop, perl -d */
#ifdef DEBUGGING
#  define JIT_TRACED UNLIKELY(PL_perldb \
        || (PL_debug & (DEBUG_t_FLAG|DEBUG_s_FLAG|DEBUG_P_FLAG)))
#else
#  define JIT_TRACED UNLIKELY(PL_perldb)
#endif

/* The optrees are shared by all threads, so this is process global,
   protected by OP_REFCNT_LOCK. */
static Perl_jit_compile_t jit_compiler;
static Perl_jit_free_t    jit_freer;
static Perl_jit_destroy_t jit_destroyer;
static Perl_jit_ppaddr_t  jit_ppaddrer;
/* the backend was tried to be loaded, with @INC as jit_inc_sig */
static bool jit_loaded;
static bool jit_loading;
static UV jit_inc_sig;
/* perl -j: warn if the backend cannot be loaded. The jit being the
   default does not. */
static bool jit_explicit;
/* jit_infer: types::infer is loaded, or was tried with @INC as
   jit_infer_sig */
static bool jit_infer_done, jit_infer_busy, jit_infer_tried;
static UV jit_infer_sig;
/* 'b' for the bbv jit, 'l' for the LLVM jit, 0 for PERL_JIT or the
   default */
static char jit_backend_name;
/* The op free hook is chained once, the threads clone it. Another
   extension may chain its own hook after ours, so ours is not checked
   to be the current one. */
static bool jit_hooked;
static Perl_ophook_t jit_prev_opfreehook;

/* The start ops of the subs waiting for the jit, and their loop back
   edges, with their original op_ppaddr. An open addressing hash on the
   op address, in shared memory. */
typedef struct {
    OP *op;
    Perl_ppaddr_t orig;
    OP *root;           /* start: the root of the sub */
    OP *start;          /* loop: the start op of its sub */
    OP **loops;         /* start: the unstack ops of the sub */
    U32 nloops;
    U32 count;          /* start: weighted calls and iterations */
    bool once;          /* start: run once, only its loops count */
} jit_entry_t;

static jit_entry_t *jit_tbl;
static Size_t jit_tbl_max;      /* size - 1, a power of 2 minus 1 */
static Size_t jit_tbl_used;

#define JIT_HASH(op) ((PTR2UV(op) >> 4) * (UV)2654435761U)

static jit_entry_t *
S_jit_tbl_find(const OP *o, bool add)
{
    Size_t i;
    if (!jit_tbl) {
        if (!add)
            return NULL;
        jit_tbl_max = 255;
        jit_tbl = (jit_entry_t*)PerlMemShared_calloc(jit_tbl_max + 1,
                                                     sizeof(jit_entry_t));
    }
    else if (add && jit_tbl_used * 2 > jit_tbl_max) {
        jit_entry_t * const old = jit_tbl;
        const Size_t oldmax = jit_tbl_max;
        Size_t j;
        jit_tbl_max = jit_tbl_max * 2 + 1;
        jit_tbl = (jit_entry_t*)PerlMemShared_calloc(jit_tbl_max + 1,
                                                     sizeof(jit_entry_t));
        for (j = 0; j <= oldmax; j++) {
            if (old[j].op) {
                i = JIT_HASH(old[j].op) & jit_tbl_max;
                while (jit_tbl[i].op)
                    i = (i + 1) & jit_tbl_max;
                jit_tbl[i] = old[j];
            }
        }
        PerlMemShared_free(old);
    }
    i = JIT_HASH(o) & jit_tbl_max;
    while (jit_tbl[i].op) {
        if (jit_tbl[i].op == o)
            return &jit_tbl[i];
        i = (i + 1) & jit_tbl_max;
    }
    if (!add)
        return NULL;
    jit_tbl_used++;
    Zero(&jit_tbl[i], 1, jit_entry_t);
    jit_tbl[i].op = (OP*)o;
    return &jit_tbl[i];
}

/* Deletion by backward shift, keeping the probe sequences intact */
static void
S_jit_tbl_delete(jit_entry_t *e)
{
    Size_t i = e - jit_tbl;
    Size_t j = i;
    if (e->loops)
        PerlMemShared_free(e->loops);
    jit_tbl[i].op = NULL;
    jit_tbl_used--;
    for (;;) {
        Size_t k;
        j = (j + 1) & jit_tbl_max;
        if (!jit_tbl[j].op)
            return;
        k = JIT_HASH(jit_tbl[j].op) & jit_tbl_max;
        /* keep j if its home k is cyclically in (i, j] */
        if (i <= j ? (i < k && k <= j) : (i < k || k <= j))
            continue;
        jit_tbl[i] = jit_tbl[j];
        jit_tbl[j].op = NULL;
        i = j;
    }
}

/* Restores the original op_ppaddr of the counted ops of the sub at
   this start entry and forgets them, before the compile, as the jit
   calls the op_ppaddr of the ops. Returns the root. Locked. */
static OP *
S_jit_uninstall(jit_entry_t *e)
{
    OP * const start = e->op;
    OP * const root  = e->root;
    OP ** const loops = e->loops;
    const U32 nloops = e->nloops;
    U32 i;
    start->op_ppaddr = e->orig;
    e->loops = NULL;
    S_jit_tbl_delete(e);
    for (i = 0; i < nloops; i++) {
        jit_entry_t * const l = S_jit_tbl_find(loops[i], FALSE);
        if (l) {
            l->op->op_ppaddr = l->orig;
            S_jit_tbl_delete(l);
        }
    }
    if (loops)
        PerlMemShared_free(loops);
    return root;
}

/*
=for apidoc jit_register

Registers the jit backend, called by the boot code of the C<jit> or C<llvmjit>
extension: C<compile> compiles the ops of the optree at C<root>,
reachable from the C<start> op, and installs the jitted code as their
C<op_ppaddr>. C<freeop> is called for every freed op, to free the jitted
code of the freed optrees. C<destroy> frees the jit at the end of
C<perl_destruct>. C<ppaddr> returns the C<op_ppaddr> an op had before
C<compile> replaced it, for L</jit_op_ppaddr>.

=cut
*/
void
Perl_jit_register(pTHX_ Perl_jit_compile_t compile, Perl_jit_free_t freeop,
                  Perl_jit_destroy_t destroy, Perl_jit_ppaddr_t ppaddr)
{
    PERL_ARGS_ASSERT_JIT_REGISTER;
    PERL_UNUSED_CONTEXT;
    OP_REFCNT_LOCK;
    jit_compiler  = compile;
    jit_freer     = freeop;
    jit_destroyer = destroy;
    jit_ppaddrer  = ppaddr;
    OP_REFCNT_UNLOCK;
}

/*
=for apidoc jit_op_ppaddr

Returns the pp function of the op itself: its C<op_ppaddr>, unless the
jit replaced that by a call counter or by the entry into the jitted code
of its optree, which runs more than this op. Needed to run a single op,
as C<goto> into a construct does, and to copy an op into another
optree.

=cut
*/
Perl_ppaddr_t
Perl_jit_op_ppaddr(pTHX_ const OP *o)
{
    Perl_ppaddr_t pp = o->op_ppaddr;
    PERL_ARGS_ASSERT_JIT_OP_PPADDR;
    if (pp == S_pp_jitcount || pp == S_pp_jitloop) {
        const jit_entry_t *e;
        OP_REFCNT_LOCK;
        e = S_jit_tbl_find(o, FALSE);
        if (e)
            pp = e->orig;
        OP_REFCNT_UNLOCK;
    }
    else if (jit_ppaddrer)
        pp = jit_ppaddrer(aTHX_ o);
    return pp;
}

/*
=for apidoc jit_backend

Selects the jit backend which C<jit_compile> loads, for C<perl -jb>:
C<'b'> for the basic block versioning jit C<jit>, C<'l'> for the
LLVM jit C<llvmjit>, 0 for the default one. Called by C<perl -j>: then
C<jit_compile> warns if the backend cannot be loaded.

=cut
*/
void
Perl_jit_backend(pTHX_ int backend)
{
    PERL_UNUSED_CONTEXT;
    OP_REFCNT_LOCK;
    if (backend)
        jit_backend_name = (char)backend;
    jit_explicit = TRUE;
    OP_REFCNT_UNLOCK;
}

/* A checksum of @INC. A perl which is not installed finds its library
   only after the program set @INC, as the core tests do: then the
   extensions of the jit are loaded. */
static UV
S_jit_inc_sig(pTHX)
{
    AV * const inc = GvAV(PL_incgv);
    UV sig = 1;
    if (inc && !SvRMAGICAL(inc)) {
        SSize_t i;
        for (i = 0; i <= AvFILLp(inc); i++) {
            const SV * const sv = AvARRAY(inc)[i];
            sig = sig * 33 + PTR2UV(sv);
            if (sv && SvPOK(sv))
                sig += SvCUR(sv);
        }
    }
    return sig;
}

/* Evals the code which loads an extension of the jit, as the program
   itself would not: with its $@ and the number of its next eval kept.
   Returns the error or NULL. */
static SV *
S_jit_require(pTHX_ const char *code)
{
    dSP;
    const U32 evalseq = PL_evalseq;
    SV *err;
    ENTER;
    SAVETMPS;
    save_scalar(PL_errgv);
    PUSHSTACKi(PERLSI_REQUIRE);
    eval_pv(code, FALSE);
    POPSTACK;
    PL_evalseq = evalseq;
    err = ERRSV;
    err = SvTRUE(err) ? newSVsv(err) : NULL;
    FREETMPS;
    LEAVE;
    return err ? sv_2mortal(err) : NULL;
}

/*
=for apidoc jit_infer

Loads C<types::infer> for the jit and turns it on for all code which is
compiled from now on, with the options of the environment variable
C<PERL_JIT_INFER>, default 3, so that the jit compiles the native ops.
Called before the program is compiled and by each C<use>, until the
extension is found in C<@INC>.

=cut
*/
void
Perl_jit_infer(pTHX)
{
    static int bits = -1;
    UV sig;

    if (jit_infer_done || jit_infer_busy
        || (PL_parser && PL_parser->error_count))
        return;
    if (bits < 0) {
        const char * const opt = PerlEnv_getenv("PERL_JIT_INFER");
        UV uv;
        bits = !opt ? 3 : grok_atoUV(opt, &uv, NULL) ? (int)(uv & 15) : 0;
    }
    if (!bits) {
        jit_infer_done = TRUE;
        return;
    }
    sig = S_jit_inc_sig(aTHX);
    if (jit_infer_tried && sig == jit_infer_sig)
        return;
    jit_infer_tried = TRUE;
    jit_infer_sig = sig;
    jit_infer_busy = TRUE;
    jit_infer_done = !S_jit_require(aTHX_
                         Perl_form(aTHX_ "require types::infer;"
                                         " types::infer::_all(%d)", bits));
    jit_infer_busy = FALSE;
}

/*
=for apidoc jit_compile

Compiles the ops of the optree at C<root>, reachable from the C<start>
op, with the registered jit backend, see L</jit_register>. Loads the
backend on the first call: the extension C<llvmjit> with the LLVM jit, or
C<jit> with the basic block versioning jit, as selected by
C<jit_backend> or the environment variable C<PERL_JIT>. Returns FALSE
without a backend or if it failed.

=cut
*/
bool
Perl_jit_compile(pTHX_ OP *root, OP *start)
{
    PERL_ARGS_ASSERT_JIT_COMPILE;
    if (JIT_TRACED)
        return FALSE;
    if (UNLIKELY(!jit_compiler)) {
        const UV sig = S_jit_inc_sig(aTHX);
        /* not by the subs of the extension being loaded, and again
           only with another @INC */
        if (jit_loading || (jit_loaded && sig == jit_inc_sig))
            return FALSE;
        {
            SV *err;
            char backend = jit_backend_name;
            if (!backend) {
                const char * const env = PerlEnv_getenv("PERL_JIT");
                if (env && strEQc(env, "bbv"))
                    backend = 'b';
                else if (env && strEQc(env, "llvm"))
                    backend = 'l';
            }
#  if defined(USE_LLVMJIT) && defined(USE_BBVJIT)
            if (!backend)
#  endif
                backend = PERL_JIT_DEFAULT;
            jit_loading = TRUE;
            err = S_jit_require(aTHX_ backend == 'b' ? "require jit"
                                                     : "require llvmjit");
            jit_loading = FALSE;
            if (err && jit_explicit && !jit_loaded)
                Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
                                 "Cannot load the %s jit: %" SVf,
                                 backend == 'b' ? "bbv" : "LLVM",
                                 SVfARG(err));
            jit_loaded = TRUE;
            jit_inc_sig = sig;
        }
    }
    return jit_compiler ? jit_compiler(aTHX_ root, start) : FALSE;
}

/*
=for apidoc jit_destroy

Frees the jit backend and the call counters. No jitted code may run
anymore.

=cut
*/
void
Perl_jit_destroy(pTHX)
{
    if (jit_destroyer)
        jit_destroyer(aTHX);
    jit_compiler  = NULL;
    jit_freer     = NULL;
    jit_destroyer = NULL;
    jit_ppaddrer  = NULL;
    jit_loaded    = FALSE;
    /* the next interpreter loads its own */
    jit_infer_done = jit_infer_tried = FALSE;
    if (jit_tbl) {
        Size_t i;
        for (i = 0; i <= jit_tbl_max; i++)
            if (jit_tbl[i].op && jit_tbl[i].loops)
                PerlMemShared_free(jit_tbl[i].loops);
        PerlMemShared_free(jit_tbl);
        jit_tbl = NULL;
        jit_tbl_used = 0;
    }
}

/* Counts for the start entry e, and compiles its sub at the threshold.
   Returns the root to compile, or NULL. Locked. */
static OP *
S_jit_count(pTHX_ jit_entry_t *e, U32 weight)
{
    e->count += weight;
    /* also with -j0 in the #! line, after the counters were installed */
    if (e->count >= (U32)PL_jit * JIT_CALL_WEIGHT)
        return S_jit_uninstall(e);
    return NULL;
}

/* The pp function of the start op of a sub waiting for the jit */
STATIC OP *
S_pp_jitcount(pTHX)
{
    OP * const start = PL_op;
    jit_entry_t *e;
    Perl_ppaddr_t orig;
    OP *root;

    OP_REFCNT_LOCK;
    e = S_jit_tbl_find(start, FALSE);
    if (UNLIKELY(!e)) {
        OP_REFCNT_UNLOCK;
        Perl_croak(aTHX_ "panic: jit counter missing for op %p",
                   (void*)start);
    }
    orig = e->orig;
    root = S_jit_count(aTHX_ e, e->once ? 0 : JIT_CALL_WEIGHT);
    OP_REFCNT_UNLOCK;
    if (root && PL_jit && jit_compile(root, start))
        /* the jitted function, entered at start */
        return start->op_ppaddr(aTHX);
    return orig(aTHX);
}

/* The pp function of a loop back edge of a sub waiting for the jit */
STATIC OP *
S_pp_jitloop(pTHX)
{
    OP * const o = PL_op;
    jit_entry_t *e, *s;
    Perl_ppaddr_t orig;
    OP *root = NULL, *start;

    OP_REFCNT_LOCK;
    e = S_jit_tbl_find(o, FALSE);
    if (UNLIKELY(!e)) {
        OP_REFCNT_UNLOCK;
        Perl_croak(aTHX_ "panic: jit counter missing for op %p", (void*)o);
    }
    orig  = e->orig;
    start = e->start;
    s = S_jit_tbl_find(start, FALSE);
    if (s)
        root = S_jit_count(aTHX_ s, 1);
    else { /* cannot happen, the start is uninstalled with its loops */
        o->op_ppaddr = orig;
        S_jit_tbl_delete(e);
    }
    OP_REFCNT_UNLOCK;
    if (root && PL_jit && jit_compile(root, start))
        /* on-stack replacement: continue jitted at the loop */
        return o->op_ppaddr(aTHX);
    return orig(aTHX);
}

/* Forgets the counters of freed ops, and frees the jitted code of a
   freed optree */
static void
S_jit_opfree(pTHX_ OP *o)
{
    if (o->op_ppaddr == S_pp_jitcount || o->op_ppaddr == S_pp_jitloop) {
        jit_entry_t *e;
        OP_REFCNT_LOCK;
        e = S_jit_tbl_find(o, FALSE);
        if (e)
            S_jit_tbl_delete(e);
        OP_REFCNT_UNLOCK;
    }
    else if (jit_freer)
        jit_freer(aTHX_ o);
    if (jit_prev_opfreehook)
        jit_prev_opfreehook(aTHX_ o);
}

/* The unstack ops of the optree at root, the loop back edges */
static void
S_jit_find_loops(pTHX_ OP *root, OP ***loops, U32 *nloops)
{
    OP **stack;
    Size_t sp = 0, salloc = 64, lalloc = 0;
    Newx(stack, salloc, OP*);
    stack[sp++] = root;
    while (sp) {
        OP * const o = stack[--sp];
        OP *kid;
        if (o->op_type == OP_UNSTACK && o->op_next) {
            if (*nloops == lalloc) {
                lalloc = lalloc ? lalloc * 2 : 4;
                *loops = (OP**)(*loops
                    ? PerlMemShared_realloc(*loops, lalloc * sizeof(OP*))
                    : PerlMemShared_malloc(lalloc * sizeof(OP*)));
            }
            (*loops)[(*nloops)++] = o;
        }
        if (!(o->op_flags & OPf_KIDS))
            continue;
        for (kid = cUNOPo->op_first; kid; kid = OpSIBLING(kid)) {
            if (sp == salloc) {
                salloc *= 2;
                Renew(stack, salloc, OP*);
            }
            stack[sp++] = kid;
        }
    }
    Safefree(stack);
}

/*
=for apidoc jit_install

Prepares the sub with this optree for perl -j: replaces the op_ppaddr
of its C<start> op and of its loop back edges by counters, which compile
the sub with C<jit_compile> after C<PL_jit> calls or an equivalent
number of loop iterations. With C<once> only the loop iterations count:
the optree of a string eval or a required file is run once, and only
compiled with a hot loop.

=cut
*/
void
Perl_jit_install(pTHX_ OP *root, OP *start, bool once)
{
    jit_entry_t *e;
    OP **loops = NULL;
    U32 nloops = 0, i;
    PERL_ARGS_ASSERT_JIT_INSTALL;
    if (start->op_ppaddr == S_pp_jitcount || JIT_TRACED)
        return;
    S_jit_find_loops(aTHX_ root, &loops, &nloops);
    if (once && !nloops)
        return;
    OP_REFCNT_LOCK;
    if (!jit_hooked) {
        jit_prev_opfreehook = PL_opfreehook;
        PL_opfreehook = S_jit_opfree;
        jit_hooked = TRUE;
    }
    e = S_jit_tbl_find(start, TRUE);
    e->orig   = start->op_ppaddr;
    e->root   = root;
    e->once   = once;
    e->count  = 0;
    start->op_ppaddr = S_pp_jitcount;
    for (i = 0; i < nloops; i++) {
        OP * const o = loops[i];
        jit_entry_t *l;
        if (o == start || o->op_ppaddr == S_pp_jitloop)
            continue;
        l = S_jit_tbl_find(o, TRUE);
        l->orig  = o->op_ppaddr;
        l->start = start;
        o->op_ppaddr = S_pp_jitloop;
    }
    /* the table may have been resized */
    e = S_jit_tbl_find(start, FALSE);
    e->loops  = loops;
    e->nloops = nloops;
    OP_REFCNT_UNLOCK;
}

#else /* USE_JIT */

/* ISO C forbids an empty translation unit */
typedef int perl_jit_dummy;

#endif /* USE_JIT */

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
