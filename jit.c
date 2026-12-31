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
 * The LLVM jit itself is the XS extension ext/jit, loaded by the first
 * compile. It registers its compiler with jit_register(). Being an XS
 * extension, libLLVM and its dependencies (libz, libzstd, libstdc++,
 * ...) are loaded locally and only with -j: they cannot interpose the
 * symbols of other XS extensions, as the bundled zlib of
 * Compress::Raw::Zlib, nor slow down the start of perl.
 *
 * The other backend is the basic block versioning jit, the XS extension
 * ext/jit-bbv (jit::bbv), built on x86-64 and arm64 without any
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

/* The optrees are shared by all threads, so this is process global,
   protected by OP_REFCNT_LOCK. */
static Perl_jit_compile_t jit_compiler;
static Perl_jit_free_t    jit_freer;
static Perl_jit_destroy_t jit_destroyer;
static bool jit_loaded;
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

Registers the jit backend, called by the boot code of the C<jit>
extension: C<compile> compiles the ops of the optree at C<root>,
reachable from the C<start> op, and installs the jitted code as their
C<op_ppaddr>. C<freeop> is called for every freed op, to free the jitted
code of the freed optrees. C<destroy> frees the jit at the end of
C<perl_destruct>.

=cut
*/
void
Perl_jit_register(pTHX_ Perl_jit_compile_t compile, Perl_jit_free_t freeop,
                  Perl_jit_destroy_t destroy)
{
    PERL_ARGS_ASSERT_JIT_REGISTER;
    PERL_UNUSED_CONTEXT;
    OP_REFCNT_LOCK;
    jit_compiler  = compile;
    jit_freer     = freeop;
    jit_destroyer = destroy;
    OP_REFCNT_UNLOCK;
}

/*
=for apidoc jit_backend

Selects the jit backend which C<jit_compile> loads, for C<perl -jb>:
C<'b'> for the basic block versioning jit C<jit::bbv>, C<'l'> for the
LLVM jit C<jit>.

=cut
*/
void
Perl_jit_backend(pTHX_ int backend)
{
    PERL_UNUSED_CONTEXT;
    OP_REFCNT_LOCK;
    jit_backend_name = (char)backend;
    OP_REFCNT_UNLOCK;
}

/*
=for apidoc jit_compile

Compiles the ops of the optree at C<root>, reachable from the C<start>
op, with the registered jit backend, see L</jit_register>. Loads the
backend on the first call: the extension C<jit> with the LLVM jit, or
C<jit::bbv> with the basic block versioning jit, as selected by
C<jit_backend> or the environment variable C<PERL_JIT>. Returns FALSE
without a backend or if it failed.

=cut
*/
bool
Perl_jit_compile(pTHX_ OP *root, OP *start)
{
    PERL_ARGS_ASSERT_JIT_COMPILE;
    if (UNLIKELY(!jit_loaded)) {
        /* also with #!perl -j, which is too late for a preamble */
        jit_loaded = TRUE;
        if (!jit_compiler) {
            dSP;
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
            ENTER;
            /* keep the program's $@ */
            save_scalar(PL_errgv);
            PUSHSTACKi(PERLSI_REQUIRE);
            eval_pv(backend == 'b' ? "require jit::bbv" : "require jit",
                    FALSE);
            POPSTACK;
            err = ERRSV;
            if (SvTRUE(err))
                Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
                                 "Cannot load the %s jit: %" SVf,
                                 backend == 'b' ? "bbv" : "LLVM",
                                 SVfARG(err));
            LEAVE;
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
    jit_loaded    = FALSE;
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
    root = S_jit_count(aTHX_ e, JIT_CALL_WEIGHT);
    OP_REFCNT_UNLOCK;
    if (root && jit_compile(root, start))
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
    if (root && jit_compile(root, start))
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
number of loop iterations.

=cut
*/
void
Perl_jit_install(pTHX_ OP *root, OP *start)
{
    jit_entry_t *e;
    OP **loops = NULL;
    U32 nloops = 0, i;
    PERL_ARGS_ASSERT_JIT_INSTALL;
    if (start->op_ppaddr == S_pp_jitcount)
        return;
    S_jit_find_loops(aTHX_ root, &loops, &nloops);
    OP_REFCNT_LOCK;
    if (!jit_hooked) {
        jit_prev_opfreehook = PL_opfreehook;
        PL_opfreehook = S_jit_opfree;
        jit_hooked = TRUE;
    }
    e = S_jit_tbl_find(start, TRUE);
    e->orig   = start->op_ppaddr;
    e->root   = root;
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
