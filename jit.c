/*    jit.c
 *
 *    Copyright (C) 2017, 2026 by cPanel Inc. and Reini Urban
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* The core part of perl -j, cperl #220: the call counters of the subs
 * waiting for the jit, and the hook for the jit backend.
 *
 * The LLVM jit itself is the XS extension ext/jit, loaded by perl -j
 * with "use jit ()" as first preamble. It registers its compiler with
 * jit_register(). Being an XS extension, libLLVM and its dependencies
 * (libz, libzstd, libstdc++, ...) are loaded locally and only with -j:
 * they cannot interpose the symbols of other XS extensions, as the
 * bundled zlib of Compress::Raw::Zlib, nor slow down the start of perl.
 *
 * Subs are compiled lazily: jit_install() replaces the op_ppaddr of the
 * start op by S_pp_jitcount, which counts the calls and compiles the
 * sub at the PL_jit threshold (perl -jN, N defaults to 1). The main
 * program is compiled before it runs.
 */

#include "EXTERN.h"
#define PERL_IN_JIT_C
#include "perl.h"

#if defined(USE_LLVMJIT) && !defined(PERL_IS_MINIPERL)

/* The optrees are shared by all threads, so this is process global,
   protected by OP_REFCNT_LOCK. */
static Perl_jit_compile_t jit_compiler;
static Perl_jit_destroy_t jit_destroyer;
static bool jit_loaded;

/* The start ops of the subs waiting for the jit, with their original
   op_ppaddr and their call count. An open addressing hash on the op
   address, in shared memory. */
typedef struct {
    OP *op;
    Perl_ppaddr_t orig;
    U32 count;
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
    jit_tbl[i].op = (OP*)o;
    jit_tbl[i].orig = NULL;
    jit_tbl[i].count = 0;
    return &jit_tbl[i];
}

/* Deletion by backward shift, keeping the probe sequences intact */
static void
S_jit_tbl_delete(jit_entry_t *e)
{
    Size_t i = e - jit_tbl;
    Size_t j = i;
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

/*
=for apidoc jit_register

Registers the jit backend, called by the boot code of the C<jit>
extension: C<compile> compiles the ops reachable from a start op and
installs the jitted code as their C<op_ppaddr>, C<destroy> frees the
jit at the end of C<perl_destruct>.

=cut
*/
void
Perl_jit_register(pTHX_ Perl_jit_compile_t compile, Perl_jit_destroy_t destroy)
{
    PERL_ARGS_ASSERT_JIT_REGISTER;
    PERL_UNUSED_CONTEXT;
    OP_REFCNT_LOCK;
    jit_compiler  = compile;
    jit_destroyer = destroy;
    OP_REFCNT_UNLOCK;
}

/*
=for apidoc jit_compile

Compiles the ops reachable from this start op with the registered jit
backend, see L</jit_register>. Loads the backend, the C<jit> extension,
on the first call. Returns FALSE without a backend or if it failed.

=cut
*/
bool
Perl_jit_compile(pTHX_ OP *start)
{
    PERL_ARGS_ASSERT_JIT_COMPILE;
    if (UNLIKELY(!jit_loaded)) {
        /* also with #!perl -j, which is too late for a preamble */
        jit_loaded = TRUE;
        if (!jit_compiler) {
            dSP;
            SV *err;
            ENTER;
            /* keep the program's $@ */
            save_scalar(PL_errgv);
            PUSHSTACKi(PERLSI_REQUIRE);
            eval_pv("require jit", FALSE);
            POPSTACK;
            err = ERRSV;
            if (SvTRUE(err))
                Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
                                 "Cannot load the LLVM jit: %" SVf, SVfARG(err));
            LEAVE;
        }
    }
    return jit_compiler ? jit_compiler(aTHX_ start) : FALSE;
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
    jit_destroyer = NULL;
    jit_loaded    = FALSE;
    if (jit_tbl) {
        PerlMemShared_free(jit_tbl);
        jit_tbl = NULL;
        jit_tbl_used = 0;
    }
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
    e = S_jit_tbl_find(start, FALSE);
    if (UNLIKELY(!e)) {
        OP_REFCNT_UNLOCK;
        Perl_croak(aTHX_ "panic: jit counter missing for op %p",
                   (void*)start);
    }
    orig = e->orig;
    if (++e->count >= PL_jit) {
        start->op_ppaddr = orig;
        S_jit_tbl_delete(e);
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
    e = S_jit_tbl_find(start, TRUE);
    e->orig  = start->op_ppaddr;
    e->count = 0;
    start->op_ppaddr = S_pp_jitcount;
    OP_REFCNT_UNLOCK;
}

#else /* USE_LLVMJIT */

/* ISO C forbids an empty translation unit */
typedef int perl_jit_dummy;

#endif /* USE_LLVMJIT */

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
