/*    hv.c
 *
 *    Copyright (C) 1991, 1992, 1993, 1994, 1995, 1996, 1997, 1998, 1999, 2000,
 *    2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008 by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/*
 *      I sit beside the fire and think
 *          of all that I have seen.
 *                         --Bilbo
 *
 *     [p.278 of _The Lord of the Rings_, II/iii: "The Ring Goes South"]
 */

/* 
=head1 Hash Manipulation Functions
A HV structure represents a Perl hash.  It consists mainly of an array
of pointers, each of which points to a linked list of HE structures.  The
array is indexed by the hash function of the key, so each linked list
represents all the hash entries with the same hash value.  Each HE contains
a pointer to the actual value, plus a pointer to a HEK structure which
holds the key and hash value.

=cut

*/

#include "EXTERN.h"
#define PERL_IN_HV_C
#define PERL_HASH_INTERNAL_ACCESS
#include "perl.h"

/* New 90% fill rate ("load factor"). Was 100 before */
#ifndef HV_FILL_RATE
# define HV_FILL_RATE 90
#endif
#ifndef HV_FILL_THRESHOLD
# define HV_FILL_THRESHOLD 31
#endif

#if HV_FILL_RATE == 100
# define DO_HSPLIT(xhv) ((xhv)->xhv_keys >= (xhv)->xhv_max)
#else
# define DO_HSPLIT_slow(xhv) !(xhv)->xhv_max || \
    ((U32)(((xhv)->xhv_keys * 100) / (xhv)->xhv_max) >= HV_FILL_RATE)
/* x/128 == x>>7, x>>ctz(n) */
# define DO_HSPLIT_fast(xhv) !(xhv)->xhv_max || \
    ((U32)(((xhv)->xhv_keys * 100) >> CTZ(1+((xhv)->xhv_max))) >= HV_FILL_RATE)
# if 0
#  define DO_HSPLIT(xhv) DO_HSPLIT_slow(xhv)
# else
#  define DO_HSPLIT(xhv) DO_HSPLIT_fast(xhv)
# endif
#endif

static const char S_strtab_error[]
    = "Cannot modify shared string table in hv_%s";

/* We slow down single attackers (as with login), but die on DDOS.
   Note that those attacks are difficult to perform, as first the
   seed needs to be detected [cperl #199].
   Not as in a trivial Slow DOS. [cperl #246] */
#define CHECK_HASH_FLOOD(collisions)            \
    if (UNLIKELY(++collisions > 127)) {         \
        if (!(collisions % 8)) {                \
            Perl_warn_security(aTHX_ "Hash flood");\
            if (++PL_hash_slowdos > 127)        \
                Perl_croak(aTHX_ "panic: distributed hash flood\n"); \
            else                                \
                PerlProc_sleep(2);              \
        }                                       \
    }

#if defined(PERL_HASH_SWISS) || defined(PERL_FLAT_SYMTAB)
/* SwissTable open addressing, cperl #378. See "SwissTable hashes" in hv.h.
   The group primitives are also used by the flat symbol table PL_symtab.
   A group of HV_SWISS_GROUP control bytes is compared at once, giving a
   bitmask with one bit per slot: bit i is the slot (pos + i) & HvMAX. */
#  ifdef HV_SWISS_SSE2
#    include <emmintrin.h>
typedef __m128i swiss_group_t;
#    define SWISS_LOAD(p)        _mm_loadu_si128((const __m128i *)(p))
#    define SWISS_MATCH(g, h2)   ((U32)_mm_movemask_epi8(                \
                                     _mm_cmpeq_epi8(_mm_set1_epi8((char)(h2)), (g))))
#    define SWISS_MATCH_EMPTY(g) ((U32)_mm_movemask_epi8(                \
                                     _mm_cmpeq_epi8(_mm_setzero_si128(), (g))))
/* empty or deleted */
#    define SWISS_MATCH_FREE(g)  (~(U32)_mm_movemask_epi8(g) & 0xffff)
#  else
/* portable SWAR on a little-endian U64, for 32-bit and non-x86 */
typedef U64 swiss_group_t;
#    define SWAR_LSB  UINT64_C(0x0101010101010101)
#    define SWAR_MSB  UINT64_C(0x8080808080808080)
#    define SWAR_LO7  UINT64_C(0x7f7f7f7f7f7f7f7f)
/* the msb of each zero byte, exact: no borrows into the other bytes */
#    define SWAR_ZERO(x)  (~((((x) & SWAR_LO7) + SWAR_LO7) | (x) | SWAR_LO7))
/* gather the msbs into one bit per byte, byte i => bit i */
#    define SWAR_BITS(m)  ((U32)((((m) >> 7) * UINT64_C(0x0102040810204080)) >> 56))
PERL_STATIC_INLINE swiss_group_t
S_swiss_load(const U8 *p)
{
    U64 g;
    memcpy(&g, p, sizeof(g));
#    if BYTEORDER == 0x4321 || BYTEORDER == 0x87654321
    g = _swab_64_(g);
#    endif
    return g;
}
#    define SWISS_LOAD(p)        S_swiss_load(p)
#    define SWISS_MATCH(g, h2)   SWAR_BITS(SWAR_ZERO((g) ^ (SWAR_LSB * (U8)(h2))))
#    define SWISS_MATCH_EMPTY(g) SWAR_BITS(SWAR_ZERO(g))
#    define SWISS_MATCH_FREE(g)  SWAR_BITS(~(g) & SWAR_MSB)
#  endif
#  ifdef HAS_BUILTIN_CTZ
#    define SWISS_CTZ(m)  ((U32)__builtin_ctz(m))
#  else
PERL_STATIC_INLINE U32
S_swiss_ctz(U32 m)
{
    U32 i = 0;
    while (!(m & 1)) { m >>= 1; i++; }
    return i;
}
#    define SWISS_CTZ(m)  S_swiss_ctz(m)
#  endif
/* number of leading zero slots in a non-empty group mask */
#  ifdef HAS_BUILTIN_CLZ
#    define SWISS_CLZ(m)  ((U32)__builtin_clz(m) - (32 - HV_SWISS_GROUP))
#  else
PERL_STATIC_INLINE U32
S_swiss_clz(U32 m)
{
    U32 i = 0;
    while (!(m & (1U << (HV_SWISS_GROUP - 1)))) { m <<= 1; i++; }
    return i;
}
#    define SWISS_CLZ(m)  S_swiss_clz(m)
#  endif

#  define HV_SWISS_NOSLOT  U32_MAX
/* how many slots a resize prefetches the entries ahead */
#  define HV_SWISS_AHEAD   8
/* make room for one more key, the check inlined */
#  define HV_SWISS_RESERVE(hv)                                            \
    if (UNLIKELY(HvTOTALKEYS(hv) + HvDELETED(hv)                          \
                 >= HV_SWISS_MAXLOAD(HvMAX(hv) + 1)))                     \
        hv_swiss_reserve(hv)
/* the same, a rebuild forgets the free slot found by the lookup */
#  define HV_SWISS_RESERVE_FREE(hv, freeslot)                             \
    if (UNLIKELY(HvTOTALKEYS(hv) + HvDELETED(hv)                          \
                 >= HV_SWISS_MAXLOAD(HvMAX(hv) + 1))) {                   \
        hv_swiss_reserve(hv);                                             \
        freeslot = HV_SWISS_NOSLOT;                                       \
    }
#  define HvSWISS_INIT_MAX(hv)                       \
    if (HvMAX(hv) < PERL_HASH_DEFAULT_HvMAX)         \
        HvMAX(hv) = PERL_HASH_DEFAULT_HvMAX

/* The HE of PL_strtab is in a new slot, see unshare_hek */
#  define HE_SHARED_SLOT(he) \
    (((struct shared_he *)(he))->shared_he_slot)

/* What S_swiss_find compares */
enum swiss_find_mode {
    SWISS_FIND_KEY,     /* the key, the hek or the UTF8 flag, as hv_common */
    SWISS_FIND_STRTAB,  /* the key and the exact flags, as share_hek */
    SWISS_FIND_HE       /* the HE pointer */
};

/* Set a control byte, and its mirrors after the last slot */
PERL_STATIC_INLINE void
S_swiss_set_ctrl(U8 *ctrl, const U32 i, const U32 mask, const U8 c)
{
    U32 j;
    ctrl[i] = c;
    for (j = i; j < HV_SWISS_GROUP - 1; j += mask + 1)
        ctrl[mask + 1 + j] = c;
}

/* The first empty or deleted slot on the probe sequence of the hash.
   There is always one, the load is kept below 7/8. */
PERL_STATIC_INLINE U32
S_swiss_find_free(const U8 *ctrl, const U32 hash, const U32 mask)
{
    U32 pos = HV_SWISS_H1(hash) & mask;
    U32 step = 0;
    for (;;) {
        const U32 m = SWISS_MATCH_FREE(SWISS_LOAD(ctrl + pos));
        if (m)
            return (pos + SWISS_CTZ(m)) & mask;
        step += HV_SWISS_GROUP;
        pos = (pos + step) & mask;
    }
}

/* A probed group without an empty slot counts as 4 (SSE2) or 2 (SWAR)
   collisions for CHECK_HASH_FLOOD, so it warns after 32 or 64 full
   groups, 512 keys with the same probe start. Simulated with 4e6 keys
   at the max. load of 7/8, the longest probes of random keys are 19
   groups with SSE2 and 25 with SWAR. */
#  define HV_SWISS_FLOOD_WEIGHT (HV_SWISS_GROUP / 4)
#endif /* PERL_HASH_SWISS || PERL_FLAT_SYMTAB */

#ifdef PERL_HASH_SWISS
/* Returns the slot of the entry for the key, or HV_SWISS_NOSLOT.
   Counts the probed groups and the full hash collisions for the hash
   flood check. */
#  if defined(__GNUC__) || defined(__clang__)
__attribute__((always_inline))
#  endif
PERL_STATIC_INLINE U32
S_swiss_find(pTHX_ const HV *hv, const U32 hash, const HEK *keyhek,
             const char *key, const I32 klen, const int flags,
             const enum swiss_find_mode mode, const HE *he, int *collisions,
             U32 *freep)
{
    HE * const * const slots = HvARRAY(hv);
    const U8 * const ctrl = (const U8 *)(slots + HvMAX(hv) + 1)
                            + sizeof(struct xpvhv_swiss);
    const U32 mask = HvMAX(hv);
    const U8 h2 = HV_SWISS_H2(hash);
    U32 pos = HV_SWISS_H1(hash) & mask;
    U32 step = 0;
    /* the slots are another cache line than the control bytes: load
       both at once, a hit is mostly at the probe start */
    CACHE_PREFETCH(slots + pos, 0, 3);
    for (;;) {
        const swiss_group_t g = SWISS_LOAD(ctrl + pos);
        U32 m = SWISS_MATCH(g, h2);
        for (; m; m &= m - 1) {
            const U32 i = (pos + SWISS_CTZ(m)) & mask;
            const HE * const entry = slots[i];
            if (mode == SWISS_FIND_HE) {
                if (entry == he)
                    return i;
                continue;
            }
            if (mode == SWISS_FIND_KEY && keyhek && HeKEY_hek(entry) == keyhek)
                return i;
            if (HeHASH(entry) != hash)
                continue;
            if (HeKLEN(entry) == klen
                && (HeKEY(entry) == key || memEQ(HeKEY(entry), key, klen))
                && (mode == SWISS_FIND_STRTAB
                    ? HeKFLAGS(entry) == flags
                    : !((HeKFLAGS(entry) ^ flags) & HVhek_UTF8)))
                return i;
            CHECK_HASH_FLOOD(*collisions)
        }
        if (freep && *freep == HV_SWISS_NOSLOT) {
            /* the first free slot on the probe sequence, for an insert */
            const U32 f = SWISS_MATCH_FREE(g);
            if (f)
                *freep = (pos + SWISS_CTZ(f)) & mask;
        }
        if (SWISS_MATCH_EMPTY(g))
            return HV_SWISS_NOSLOT;
        {
            int w;
            for (w = 0; w < HV_SWISS_FLOOD_WEIGHT; w++)
                CHECK_HASH_FLOOD(*collisions)
        }
        step += HV_SWISS_GROUP;
        pos = (pos + step) & mask;
    }
}

/* Puts a new entry into a free slot, without checking the load. The
   free slot freeslot was found by the lookup, else HV_SWISS_NOSLOT. */
PERL_STATIC_INLINE U32
S_swiss_insert(HV *hv, HE *entry, const U32 hash, const U32 freeslot)
{
    const U32 mask = HvMAX(hv);
    U8 * const ctrl = HvCTRL(hv);
    const U32 i = freeslot != HV_SWISS_NOSLOT
        ? freeslot : S_swiss_find_free(ctrl, hash, mask);
    if (ctrl[i] == HV_SWISS_DELETED)
        HvDELETED(hv)--;
    S_swiss_set_ctrl(ctrl, i, mask, HV_SWISS_H2(hash));
    HvARRAY(hv)[i] = entry;
    return i;
}

/* Removes the entry in slot i. If no probe could have passed this slot,
   i.e. if there was no full group around it, it becomes empty,
   else a tombstone. */
PERL_STATIC_INLINE void
S_swiss_erase(HV *hv, const U32 i)
{
    const U32 mask = HvMAX(hv);
    U8 * const ctrl = HvCTRL(hv);
#  ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv))
        HvISLOTS(hv)[i].val = NULL;
    else
#  endif
    HvARRAY(hv)[i] = NULL;
    if (mask >= HV_SWISS_GROUP) {
        const U32 after = SWISS_MATCH_EMPTY(SWISS_LOAD(ctrl + i));
        const U32 before
            = SWISS_MATCH_EMPTY(SWISS_LOAD(ctrl + ((i - HV_SWISS_GROUP) & mask)));
        if (!after || !before
            || SWISS_CTZ(after) + SWISS_CLZ(before) >= HV_SWISS_GROUP) {
            S_swiss_set_ctrl(ctrl, i, mask, HV_SWISS_DELETED);
            HvDELETED(hv)++;
            return;
        }
    }
    /* small tables are probed as one group */
    S_swiss_set_ctrl(ctrl, i, mask, HV_SWISS_EMPTY);
}

#  ifdef PERL_HASH_SWISS_INLINE
/* Inline slots, see "SwissTable hashes" in hv.h. */

#    define HvISLOT_USED(ctrl, i)  ((ctrl)[i] & HV_SWISS_FULL)

/* the zero padded word of a short key */
PERL_STATIC_INLINE PTRV
S_islot_kword(const char *key, const I32 klen)
{
    PTRV w = 0;
    memcpy(&w, key, klen);
    return w;
}

/* Returns the slot of the key in an inline hash, or HV_SWISS_NOSLOT.
   As S_swiss_find with SWISS_FIND_KEY. A short key is compared as one
   word in the slot, a long key via its HEK. */
#    if defined(__GNUC__) || defined(__clang__)
__attribute__((always_inline))
#    endif
PERL_STATIC_INLINE U32
S_islot_find(pTHX_ const HV *hv, const U32 hash, const HEK *keyhek,
             const char *key, const I32 klen, const int flags,
             int *collisions,
             U32 *freep)
{
    const struct hv_islot * const slots = HvISLOTS(hv);
    const U32 mask = HvMAX(hv);
    const U8 * const ctrl = (const U8 *)(slots + mask + 1)
                            + sizeof(struct xpvhv_swiss);
    const U8 h2 = HV_SWISS_H2(hash);
    const bool is_short = klen <= HV_INLINE_KEYMAX;
    const PTRV kw = is_short ? S_islot_kword(key, klen) : 0;
    U32 pos = HV_SWISS_H1(hash) & mask;
    U32 step = 0;
    /* as in S_swiss_find, a slot may cross a cache line */
    CACHE_PREFETCH(slots + pos, 0, 3);
    CACHE_PREFETCH((const char *)(slots + pos) + 64, 0, 3);
    for (;;) {
        const swiss_group_t g = SWISS_LOAD(ctrl + pos);
        U32 m = SWISS_MATCH(g, h2);
        for (; m; m &= m - 1) {
            const U32 i = (pos + SWISS_CTZ(m)) & mask;
            const struct hv_islot * const s = &slots[i];
            if (s->hash != hash)
                continue;
            if (is_short) {
                if (s->k.w == kw && s->klen == klen
                    && !((s->kflags ^ flags) & HVhek_UTF8))
                    return i;
            }
            else if (s->klen == HV_ISLOT_HEK) {
                const HEK * const hek = s->k.hek;
                if (hek == keyhek)
                    return i;
                if (HEK_LEN(hek) == klen
                    && (HEK_KEY(hek) == key || memEQ(HEK_KEY(hek), key, klen))
                    && !((s->kflags ^ flags) & HVhek_UTF8))
                    return i;
            }
            CHECK_HASH_FLOOD(*collisions)
        }
        if (freep && *freep == HV_SWISS_NOSLOT) {
            /* the first free slot on the probe sequence, for an insert */
            const U32 f = SWISS_MATCH_FREE(g);
            if (f)
                *freep = (pos + SWISS_CTZ(f)) & mask;
        }
        if (SWISS_MATCH_EMPTY(g))
            return HV_SWISS_NOSLOT;
        {
            int w;
            for (w = 0; w < HV_SWISS_FLOOD_WEIGHT; w++)
                CHECK_HASH_FLOOD(*collisions)
        }
        step += HV_SWISS_GROUP;
        pos = (pos + step) & mask;
    }
}

/* A free slot for a new key, without checking the load. freeslot as
   for S_swiss_insert. */
PERL_STATIC_INLINE struct hv_islot *
S_islot_insert(HV *hv, const U32 hash, const U32 freeslot)
{
    const U32 mask = HvMAX(hv);
    U8 * const ctrl = HvCTRL(hv);
    const U32 i = freeslot != HV_SWISS_NOSLOT
        ? freeslot : S_swiss_find_free(ctrl, hash, mask);
    if (ctrl[i] == HV_SWISS_DELETED)
        HvDELETED(hv)--;
    S_swiss_set_ctrl(ctrl, i, mask, HV_SWISS_H2(hash));
    return &HvISLOTS(hv)[i];
}

/* Sets the key of a new slot. Frees the key with HVhek_FREEKEY. */
STATIC void
S_islot_setkey(pTHX_ const HV *hv, struct hv_islot *s, const char *key,
               const I32 klen, const U32 hash, const int flags)
{
    s->hash = hash;
    s->kflags = (U8)(flags & HVhek_MASK);
    s->xpad = 0;
    if (klen <= HV_INLINE_KEYMAX) {
        s->k.w = S_islot_kword(key, klen);
        s->klen = (U8)klen;
        if (flags & HVhek_FREEKEY)
            Safefree(key);
    }
    else {
        s->klen = HV_ISLOT_HEK;
        s->k.hek = HvSHAREKEYS(hv)
            ? share_hek_flags(key, klen, hash, flags)
            : save_hek_flags(key, klen, hash, flags);
    }
}

/* Frees a HEK of a long key, shared or not */
STATIC void
S_islot_free_hek(pTHX_ HEK *hek)
{
    if (!HEK_UNSHARED(hek))
        unshare_hek(hek);
    else if (!HEK_STATIC(hek))
        Safefree(hek);
}

#    define ISLOT_FREE_KEY(s)                       \
    if ((s)->klen == HV_ISLOT_HEK)                    \
        S_islot_free_hek(aTHX_ (s)->k.hek)

/* Fills an HE view of the slot s, see struct hv_view */
HE *
Perl_hv_view_set(struct hv_view *v, struct hv_islot *s)
{
    PERL_ARGS_ASSERT_HV_VIEW_SET;
    v->he.hent_next = (HE*)&s->val;
    v->he.he_valu.hent_val = NULL;
    if (s->klen == HV_ISLOT_HEK)
        v->he.hent_hek = s->k.hek;
    else {
        HEK * const hek = (HEK*)v->hek_buf.buf;
        HEK_HASH(hek) = s->hash;
        HEK_LEN(hek) = s->klen;
        Copy(s->k.key, HEK_KEY(hek), HV_INLINE_KEYMAX, char);
        HEK_KEY(hek)[s->klen] = '\0';
        HEK_FLAGS(hek) = s->kflags | HVhek_UNSHARED;
        v->he.hent_hek = hek;
    }
    return &v->he;
}

/* The next one of the HV_VIEWS rotating global views of a slot, for
   hv_fetch_ent, hv_store_ent and hv_common. Valid until the next
   change of the hash, or the HV_VIEWS-1th next call. */
STATIC HE *
S_hv_view_get(pTHX_ struct hv_islot *s)
{
    if (UNLIKELY(!PL_hv_views))
        Newxz(PL_hv_views, HV_VIEWS, struct hv_view);
    return hv_view_set(&PL_hv_views[PL_hv_view_ix++ & (HV_VIEWS-1)], s);
}

#    define HV_VIEW_CLEAR(v) \
    ((v)->he.hent_next = NULL, (v)->he.hent_hek = NULL, \
     (v)->he.he_valu.hent_val = NULL)

/* Is the view in the slots from a with size slots? */
#    define HV_VIEW_IN(v, a, size)                                       \
    ((char*)(v)->he.hent_next >= (char*)(a)                             \
     && (char*)(v)->he.hent_next < (char*)((struct hv_islot*)(a) + (size)))

/* The view of the iterator was deleted: frees the key it owns.
   The view is not live then, hent_next is NULL. */
STATIC void
S_hv_view_lazyfree(pTHX_ struct hv_view *v)
{
    HEK * const hek = v->he.hent_hek;
    if (v->he.hent_next) /* a live view owns nothing */
        return;
    if (hek && hek != (HEK*)v->hek_buf.buf)
        S_islot_free_hek(aTHX_ hek);
    HV_VIEW_CLEAR(v);
}

/* Is the HE a view of the hash, of the iterator or a global one? */
STATIC bool
S_hv_is_view(pTHX_ const HV *hv, const HE *he)
{
    if (SvOOK(hv) && he == &HvAUX(hv)->xhv_view.he)
        return TRUE;
    return PL_hv_views && (const char*)he >= (const char*)PL_hv_views
        && (const char*)he < (const char*)(PL_hv_views + HV_VIEWS);
}

/* The table of the inline hash is freed: the global views into it are
   cleared. */
STATIC void
S_hv_views_forget(pTHX_ const HV *hv)
{
    if (PL_hv_views && HvINLINE(hv) && HvARRAY(hv)) {
        U32 i;
        for (i = 0; i < HV_VIEWS; i++) {
            struct hv_view * const v = &PL_hv_views[i];
            if (HV_VIEW_IN(v, HvARRAY(hv), HvMAX(hv) + 1))
                HV_VIEW_CLEAR(v);
        }
    }
}

/* The view v pointed into the old slots olda with oldsize slots: point it
   to the same key in the new table. Returns the new slot. */
STATIC U32
S_hv_view_moved(pTHX_ const HV *hv, struct hv_view *v, const void *olda,
                const U32 oldsize)
{
    U32 i = HV_SWISS_NOSLOT;
    if (HV_VIEW_IN(v, olda, oldsize)) {
        /* the old slot, val is its first field */
        const struct hv_islot * const os = (const struct hv_islot *)v->he.hent_next;
        const U8 * const octrl = (const U8 *)((const struct hv_islot *)olda + oldsize)
                                 + sizeof(struct xpvhv_swiss);
        if (HvISLOT_USED(octrl, os - (const struct hv_islot *)olda)) {
            /* the key of the slot now, the view may be outdated */
            const bool is_hek = os->klen == HV_ISLOT_HEK;
            int collisions = -1;
            i = S_islot_find(aTHX_ hv, os->hash, is_hek ? os->k.hek : NULL,
                             is_hek ? HEK_KEY(os->k.hek) : os->k.key,
                             is_hek ? HEK_LEN(os->k.hek) : os->klen,
                             os->kflags, &collisions, NULL);
            assert(i != HV_SWISS_NOSLOT);
        }
        if (i == HV_SWISS_NOSLOT)
            HV_VIEW_CLEAR(v);
        else
            (void)hv_view_set(v, &HvISLOTS(hv)[i]);
    }
    return i;
}

/* The aux struct with the iterator view was moved from oaux to aux. */
STATIC void
S_hv_aux_moved(struct xpvhv_aux *aux, const struct xpvhv_aux *oaux)
{
    if (aux->xhv_eiter == &oaux->xhv_view.he)
        aux->xhv_eiter = &aux->xhv_view.he;
    if (aux->xhv_view.he.hent_hek == (const HEK*)oaux->xhv_view.hek_buf.buf)
        aux->xhv_view.he.hent_hek = (HEK*)aux->xhv_view.hek_buf.buf;
}

/* Removes the key in the inline slot i, the caller handles the value.
   If it is the current entry of the iterator, its view keeps the key
   until the next hv_iternext, see hv_iternext. */
STATIC void
S_islot_remove(pTHX_ HV *hv, const U32 i)
{
    struct hv_islot * const s = &HvISLOTS(hv)[i];
    if (SvOOK(hv)) {
        struct xpvhv_aux * const aux = HvAUX(hv);
        struct hv_view * const v = &aux->xhv_view;
        if (aux->xhv_eiter == &v->he && v->he.hent_next == (HE*)&s->val) {
            HvLAZYDEL_on(hv);
            v->he.hent_next = NULL;
            v->he.he_valu.hent_val = PLACEHOLDER;
            S_swiss_erase(hv, i);
            return;
        }
    }
    ISLOT_FREE_KEY(s);
    S_swiss_erase(hv, i);
}

/* The key of the slot as a new SV, as newSVhek */
STATIC SV *
S_islot_newsvkey(pTHX_ struct hv_islot *s)
{
    struct hv_view v;
    return newSVhek(HeKEY_hek(hv_view_set(&v, s)));
}

#  endif /* PERL_HASH_SWISS_INLINE */

#  define HvIS_SWISS 1
/* the slot of the found entry in hv_common, for -DH */
#  define HV_FOUND_INDEX(hash) hindex
#else
#  define HvIS_SWISS 0
#  define HV_FOUND_INDEX(hash) HvHASH_INDEX(hash, HvMAX(hv))
#endif /* PERL_HASH_SWISS */

#ifdef PERL_FLAT_SYMTAB
/* The flat symbol table PL_symtab, cperl #127, see hv.h and "The flat
   symbol table" in perlguts.

   One SwissTable for the entries of all the virtual stashes, with the
   same control bytes and probing as the -DPERL_HASH_SWISS hashes. The
   slots hold the HE, its stash and the symtab hash of the prefix of the
   stash and the key. A virtual stash keeps its entries in one list
   starting at HvARRAY(stash)[0], it is never split.  All lookups by
   key go through PL_symtab, the list is only walked by the iterators,
   when freeing all entries, and when unlinking a deleted entry. */

#  define SYMTAB_MINMAX	255	/* initial number of slots - 1 */

/* the symtab hash of the key in the virtual stash */
PERL_STATIC_INLINE U32
S_symtab_hash(const HV *stash, const U32 khash)
{
    return SYMTAB_MIX(HvAUX(stash)->xhv_symtab->phash, khash);
}

/* Rehash into newmax+1 slots, dropping the tombstones */
STATIC void
S_symtab_resize(pTHX_ const U32 newmax)
{
    struct symtab * const t = PL_symtab;
    struct symtab_slot * const oslots = t->slots;
    U8 * const octrl = t->ctrl;
    const U32 omax = t->max;

    DEBUG_H(PerlIO_printf(Perl_debug_log, "SYMTAB resize %u => %u, %u keys\n",
                          (unsigned)(oslots ? omax + 1 : 0),
                          (unsigned)newmax + 1, (unsigned)t->keys));
    Newxz(t->slots, newmax + 1, struct symtab_slot);
    Newxz(t->ctrl, newmax + 1 + HV_SWISS_GROUP, U8);
    t->max = newmax;
    t->deleted = 0;
    if (oslots) {
        U32 i;
        for (i = 0; i <= omax; i++) {
            if (octrl[i] & HV_SWISS_FULL) {
                const U32 hash = oslots[i].hash;
                const U32 j = S_swiss_find_free(t->ctrl, hash, newmax);
                S_swiss_set_ctrl(t->ctrl, j, newmax, HV_SWISS_H2(hash));
                t->slots[j] = oslots[i];
            }
        }
        Safefree(oslots);
        Safefree(octrl);
    }
}

STATIC void
S_symtab_init(pTHX)
{
    Newxz(PL_symtab, 1, struct symtab);
    S_symtab_resize(aTHX_ SYMTAB_MINMAX);
}

/* The entry of key in the virtual stash, or NULL. A probed group without
   an empty slot counts for the hash flood check, as in S_swiss_find. */
STATIC HE *
S_symtab_fetch(pTHX_ const HV *stash, const U32 hash, const HEK *keyhek,
               const char *key, const I32 klen, const int flags)
{
    const struct symtab * const t = PL_symtab;
    U32 mask, pos, step = 0;
    const U8 h2 = HV_SWISS_H2(hash);
    int collisions = -1;

    if (UNLIKELY(!t)) /* after perl_destruct */
        return NULL;
    mask = t->max;
    pos = HV_SWISS_H1(hash) & mask;
    CACHE_PREFETCH(t->slots + pos, 0, 3); /* as in S_swiss_find */
    for (;;) {
        const swiss_group_t g = SWISS_LOAD(t->ctrl + pos);
        U32 m = SWISS_MATCH(g, h2);
        for (; m; m &= m - 1) {
            const struct symtab_slot * const s
                = &t->slots[(pos + SWISS_CTZ(m)) & mask];
            HE * const entry = s->he;
            if (s->hash == hash && s->stash == stash
                && ((keyhek && HeKEY_hek(entry) == keyhek)
                    || (HeKLEN(entry) == klen
                        && memEQ(HeKEY(entry), key, klen)
                        && !((HeKFLAGS(entry) ^ flags) & HVhek_UTF8))))
                return entry;
            CHECK_HASH_FLOOD(collisions)
        }
        if (SWISS_MATCH_EMPTY(g))
            return NULL;
        {
            int w;
            for (w = 0; w < HV_SWISS_FLOOD_WEIGHT; w++)
                CHECK_HASH_FLOOD(collisions)
        }
        step += HV_SWISS_GROUP;
        pos = (pos + step) & mask;
    }
}

/* Add a new entry of the virtual stash to PL_symtab */
STATIC void
S_symtab_insert(pTHX_ HV *stash, HE *entry, const U32 hash)
{
    struct symtab *t;
    U32 i;
    if (UNLIKELY(!PL_symtab))
        S_symtab_init(aTHX);
    t = PL_symtab;
    if (UNLIKELY(t->keys + t->deleted >= HV_SWISS_MAXLOAD(t->max + 1)))
        /* grow, or only drop the tombstones */
        S_symtab_resize(aTHX_ t->keys >= (t->max + 1) / 2
                              ? t->max * 2 + 1 : t->max);
    i = S_swiss_find_free(t->ctrl, hash, t->max);
    if (t->ctrl[i] == HV_SWISS_DELETED)
        t->deleted--;
    S_swiss_set_ctrl(t->ctrl, i, t->max, HV_SWISS_H2(hash));
    t->slots[i].he = entry;
    t->slots[i].stash = stash;
    t->slots[i].hash = hash;
    t->keys++;
}

/* Remove the entry of the virtual stash from PL_symtab, if it is in it.
   As S_swiss_erase. */
STATIC void
S_symtab_unindex(pTHX_ const HV *stash, const HE *entry)
{
    struct symtab * const t = PL_symtab;
    U32 hash, mask, pos, step = 0;
    U8 h2;

    if (!t || HeKLEN(entry) == HEf_SVKEY)
        return;
    hash = S_symtab_hash(stash, HeHASH(entry));
    mask = t->max;
    h2 = HV_SWISS_H2(hash);
    pos = HV_SWISS_H1(hash) & mask;
    for (;;) {
        const swiss_group_t g = SWISS_LOAD(t->ctrl + pos);
        U32 m = SWISS_MATCH(g, h2);
        for (; m; m &= m - 1) {
            const U32 i = (pos + SWISS_CTZ(m)) & mask;
            if (t->slots[i].he == entry) {
                const U32 after = SWISS_MATCH_EMPTY(SWISS_LOAD(t->ctrl + i));
                const U32 before = SWISS_MATCH_EMPTY(
                    SWISS_LOAD(t->ctrl + ((i - HV_SWISS_GROUP) & mask)));
                t->slots[i].he = NULL;
                t->slots[i].stash = NULL;
                if (!after || !before
                    || SWISS_CTZ(after) + SWISS_CLZ(before) >= HV_SWISS_GROUP) {
                    S_swiss_set_ctrl(t->ctrl, i, mask, HV_SWISS_DELETED);
                    t->deleted++;
                }
                else
                    S_swiss_set_ctrl(t->ctrl, i, mask, HV_SWISS_EMPTY);
                t->keys--;
                return;
            }
        }
        if (SWISS_MATCH_EMPTY(g))
            return;
        step += HV_SWISS_GROUP;
        pos = (pos + step) & mask;
    }
}

/* Mark slot 0 of a virtual stash as used or empty for the -DPERL_HASH_SWISS
   walkers, HvSLOT_USED */
#  ifdef PERL_HASH_SWISS
#    define SYMTAB_SLOT0_CTRL(hv)					\
    S_swiss_set_ctrl(HvCTRL(hv), 0, HvMAX(hv),				\
                     HvARRAY(hv)[0] ? HV_SWISS_FULL : HV_SWISS_EMPTY)
#  else
#    define SYMTAB_SLOT0_CTRL(hv) NOOP
#  endif

/* Unlink a deleted entry from the list of its virtual stash and from
   PL_symtab, but do not free it. */
STATIC void
S_symtab_unlink(pTHX_ HV *hv, HE *entry)
{
    HE **oentry = &HvARRAY(hv)[0];
    while (*oentry != entry) {
        assert(*oentry);
        oentry = &HeNEXT(*oentry);
    }
    *oentry = HeNEXT(entry);
    SYMTAB_SLOT0_CTRL(hv);
    S_symtab_unindex(aTHX_ hv, entry);
}

/* The canonical prefix of the stash name: without leading "::" and
   "main::", and with "::" appended, downgraded from UTF-8 if possible.
   Sets the prefix of the stash and its PERL_HASH. */
STATIC struct symtab_stash *
S_symtab_prefix(pTHX_ const char *name, U32 len, bool utf8)
{
    struct symtab_stash *ss;
    U8 *down = NULL;
    for (;;) {
        if (len > 2 && name[0] == ':' && name[1] == ':')
            name += 2, len -= 2;
        else if (len > 6 && memBEGINs(name, len, "main::"))
            name += 6, len -= 6;
        else
            break;
    }
    if (!len || (len == 2 && memEQs(name, len, "::")))
        name = "main", len = 4;
    if (utf8 && !is_utf8_invariant_string((const U8*)name, len)) {
        STRLEN dlen = len;
        bool is_utf8 = TRUE;
        down = bytes_from_utf8((const U8*)name, &dlen, &is_utf8);
        if (!is_utf8) {
            name = (const char *)down;
            len = (U32)dlen;
        }
        else /* not downgraded, not allocated */
            down = NULL;
        utf8 = is_utf8;
    }
    else
        utf8 = FALSE;
    ss = (struct symtab_stash *)safemalloc(
        STRUCT_OFFSET(struct symtab_stash, prefix) + len + 3);
    Copy(name, ss->prefix, len, char);
    ss->prefix[len] = ':';
    ss->prefix[len+1] = ':';
    ss->prefix[len+2] = '\0';
    ss->len = len + 2;
    ss->utf8 = utf8;
    ss->canon = FALSE;
    ss->canon_gen = 0;
    ss->canon_root = NULL;
    PERL_HASH(ss->phash, ss->prefix, ss->len);
    Safefree(down);
    return ss;
}

/* Turn a named hash into a virtual stash: all its entries go into one
   list in slot 0, and into PL_symtab. Called from hv_name_set, with the
   first name. */
STATIC void
S_symtab_virtualize(pTHX_ HV *hv, const char *name, U32 len, U32 flags)
{
    struct xpvhv_aux * const aux = HvAUX(hv);
    struct symtab_stash * const ss
        = S_symtab_prefix(aTHX_ name, len, cBOOL(flags & SVf_UTF8));
    HE **array = HvARRAY(hv);
    HE *list = NULL;
    U32 i;

    if (!PL_symtab)
        S_symtab_init(aTHX);
    aux->xhv_symtab = ss;
    DEBUG_H(PerlIO_printf(Perl_debug_log, "SYMTAB stash %s\t%u keys\n",
                          ss->prefix, (unsigned)HvTOTALKEYS(hv)));
    if (!array)
        return;
    for (i = 0; i <= HvMAX(hv); i++) {
        HE *entry = array[i];
        array[i] = NULL;
        while (entry) {
            HE * const next = HeNEXT(entry);
            HeNEXT(entry) = list;
            list = entry;
            S_symtab_insert(aTHX_ hv, entry,
                S_symtab_hash(hv, HeHASH(entry)));
            entry = next;
        }
    }
    array[0] = list;
#  ifdef PERL_HASH_SWISS
    Zero(HvSWISS(hv), HV_SWISS_CTRL_BYTES(HvMAX(hv)), char);
#  endif
    SYMTAB_SLOT0_CTRL(hv);
    /* an active iterator continues in the list */
    if (aux->xhv_eiter)
        aux->xhv_riter = 0;
}

/* Is the prefix of the virtual stash looked up from PL_defstash this
   stash? Cached per PL_symtab_gen and PL_defstash. */
STATIC bool
S_symtab_canonical(pTHX_ HV *stash)
{
    struct symtab_stash * const ss = HvAUX(stash)->xhv_symtab;
    const char *p, *seg;
    const char * const end = ss->prefix + ss->len;
    HV *hv = PL_defstash;

    if (ss->canon_root == PL_defstash && ss->canon_gen == PL_symtab_gen)
        return ss->canon;
    for (p = seg = ss->prefix; hv && p < end - 1; p++) {
        if (p[0] == ':' && p[1] == ':') {
            const I32 klen = p + 2 - seg;
            SV ** const svp = hv_fetch(hv, seg, ss->utf8 ? -klen : klen, 0);
            hv = svp && isGV_with_GP(*svp) ? GvHV((GV*)*svp) : NULL;
            /* the walk would name it */
            if (hv && !HvNAME_HEK(hv))
                hv = NULL;
            p++;
            seg = p + 1;
        }
    }
    ss->canon = hv == stash;
    ss->canon_gen = PL_symtab_gen;
    ss->canon_root = PL_defstash;
    DEBUG_H(PerlIO_printf(Perl_debug_log, "SYMTAB canonical %s\t%d\n",
                          ss->prefix, (int)ss->canon));
    return ss->canon;
}

/*
=for apidoc symtab_fetch_name

Looks up a fully qualified name, as C<"Foo::Bar::baz"> or C<"Foo::Bar::">,
in the flat symbol table C<PL_symtab> with one probe.  Returns the entry
and sets C<*stashp> to its stash, or returns C<NULL> when it cannot be
found directly: the name is not qualified, not in the table, the
prefix of the stash does not resolve to it (after C<*Foo:: = *Bar::> or
the deletion of a package), or the name needs a conversion (a stringified glob, a leading
C<::>, UTF-8 downgradable to Latin-1).
Then the stashes need to be walked, as in C<gv_fetchpvn_flags>.

Only with C<-DPERL_FLAT_SYMTAB>.

=cut
*/
HE *
Perl_symtab_fetch_name(pTHX_ const char *name, STRLEN len, const U32 is_utf8,
                       HV **stashp)
{
    const struct symtab * t = PL_symtab;
    const char *cur, *last;
    const char * const name_end = name + len;
    U32 hash, mask, pos, step = 0, plen;
    U8 h2;
    bool utf8 = FALSE;
    bool main_stripped = FALSE;
    int collisions = -1;

    PERL_ARGS_ASSERT_SYMTAB_FETCH_NAME;
    if (!t || len < 3 || len >= I32_MAX || *name == '*' || *name == ':')
        return NULL;
    if (is_utf8 && !is_utf8_invariant_string((const U8*)name, len)) {
        /* only names which cannot be downgraded have the same bytes */
        const U8 *s;
        for (s = (const U8*)name; s < (const U8*)name_end; s++)
            if (*s >= 0xC4)
                break;
        if (s == (const U8*)name_end)
            return NULL;
        utf8 = TRUE;
    }
    /* the start of the last component, as parse_gv_stash_name splits */
    last = NULL;
    for (cur = name; cur < name_end; cur++) {
        if (cur < name_end - 1 && cur[0] == ':' && cur[1] == ':') {
            cur++;
            if (cur + 1 == name_end) /* "Foo::Bar::": the glob Bar:: in Foo */
                break;
            last = cur + 1;
        }
    }
    if (!last)
        return NULL;
    plen = last - name;
    /* "main::Foo::x" is "Foo::x", when main:: is in main:: */
    if (plen > 6 && memBEGINs(name, len, "main::")) {
        name += 6;
        len -= 6;
        plen -= 6;
        main_stripped = TRUE;
    }

    {
        U32 phash, khash;
        PERL_HASH(phash, name, plen);
        PERL_HASH(khash, name + plen, len - plen);
        hash = SYMTAB_MIX(phash, khash);
    }
    mask = t->max;
    h2 = HV_SWISS_H2(hash);
    pos = HV_SWISS_H1(hash) & mask;
    for (;;) {
        const swiss_group_t g = SWISS_LOAD(t->ctrl + pos);
        U32 m = SWISS_MATCH(g, h2);
        for (; m; m &= m - 1) {
            const struct symtab_slot * const s
                = &t->slots[(pos + SWISS_CTZ(m)) & mask];
            if (s->hash == hash) {
                HE * const entry = s->he;
                const struct symtab_stash * const ss
                    = HvAUX(s->stash)->xhv_symtab;
                if (ss->len == plen
                    && (U32)HeKLEN(entry) == len - plen
                    && memEQ(ss->prefix, name, plen)
                    && memEQ(HeKEY(entry), name + plen, len - plen)
                    && cBOOL(ss->utf8 || HeKUTF8(entry)) == utf8
                    && HeVAL(entry) != PLACEHOLDER
                    && S_symtab_canonical(aTHX_ s->stash)
                    && (!main_stripped
                        || S_symtab_canonical(aTHX_ PL_defstash)))
                {
                    *stashp = s->stash;
                    return entry;
                }
            }
            CHECK_HASH_FLOOD(collisions)
        }
        if (SWISS_MATCH_EMPTY(g))
            return NULL;
        step += HV_SWISS_GROUP;
        pos = (pos + step) & mask;
    }
}

/*
=for apidoc symtab_rewind

Resets the canonical checks of all virtual stashes, when C<PL_symtab_gen>
wraps around.  Only with C<-DPERL_FLAT_SYMTAB>.

=cut
*/
void
Perl_symtab_rewind(pTHX)
{
    struct symtab * const t = PL_symtab;
    U32 i;
    if (!t)
        return;
    for (i = 0; i <= t->max; i++)
        if (t->ctrl[i] & HV_SWISS_FULL)
            HvAUX(t->slots[i].stash)->xhv_symtab->canon_root = NULL;
}

/*
=for apidoc symtab_free

Frees the flat symbol table C<PL_symtab>, at the end of C<perl_destruct>.
Only with C<-DPERL_FLAT_SYMTAB>.

=cut
*/
void
Perl_symtab_free(pTHX)
{
    struct symtab * const t = PL_symtab;
    if (!t)
        return;
    Safefree(t->slots);
    Safefree(t->ctrl);
    Safefree(t);
    PL_symtab = NULL;
}

#  ifdef USE_ITHREADS
/*
=for apidoc symtab_dup

Makes the cloned hash C<dhv> a virtual stash, as C<shv> of the parent
interpreter, and adds its entries to C<PL_symtab> of the new thread.
Only with C<-DPERL_FLAT_SYMTAB>.

=cut
*/
void
Perl_symtab_dup(pTHX_ HV *dhv, const HV *shv)
{
    const struct symtab_stash * const sss = HvAUX(shv)->xhv_symtab;
    const Size_t size = STRUCT_OFFSET(struct symtab_stash, prefix)
                        + sss->len + 1;
    struct symtab_stash *ss;
    HE *entry;

    PERL_ARGS_ASSERT_SYMTAB_DUP;
    ss = (struct symtab_stash *)safemalloc(size);
    Copy(sss, ss, size, char);
    ss->canon_root = NULL;
    HvAUX(dhv)->xhv_symtab = ss;
    if (!PL_symtab)
        S_symtab_init(aTHX);
    for (entry = HvARRAY(dhv)[0]; entry; entry = HeNEXT(entry))
        S_symtab_insert(aTHX_ dhv, entry,
            S_symtab_hash(dhv, HeHASH(entry)));
}
#  endif

#endif /* PERL_FLAT_SYMTAB */

#ifdef TEST_POWER2
static void test_power2();
#endif

#ifdef PURIFY

#define new_HE()   (HE*)safecalloc(1, sizeof(HE))
#define del_HE(p)  \
    DEBUG_m(PerlIO_printf(Perl_debug_log, "0x%" UVxf ": del_HE (from %s:%u [%s])\n", \
                          PTR2UV(p), __FILE__, __LINE__, FUNCTION__));  \
    safefree((char*)p)

#else

STATIC HE*
S_new_he(pTHX)
{
#ifdef DEBUGGING
    dVAR;
#endif
    HE* he;
    void ** const root = &PL_body_roots[HE_SVSLOT];

    if (!*root)
	Perl_more_bodies(aTHX_ HE_SVSLOT, sizeof(HE), PERL_ARENA_SIZE);
    he = (HE*)*root;
    assert(he);
    DEBUG_m(PerlIO_printf(Perl_debug_log, "0x%" UVxf ": new_HE\n", PTR2UV(he)));
    *root = HeNEXT(he);
#ifdef PERL_HASH_SWISS_INLINE
    /* else HeVAL would write through it, as for a view */
    HeNEXT(he) = NULL;
#endif
    return he;
}

#define new_HE() new_he()
/* push to the front of the freelist */
#define del_HE(p) \
    STMT_START { \
        dVAR; \
	HeNEXT(p) = (HE*)(PL_body_roots[HE_SVSLOT]);	\
        DEBUG_m(PerlIO_printf(Perl_debug_log, "0x%" UVxf ": del_HE (from %s:%u [%s])\n",  \
                              PTR2UV(p), __FILE__, __LINE__, FUNCTION__)); \
	PL_body_roots[HE_SVSLOT] = p; \
    } STMT_END



#endif

STATIC HEK *
S_save_hek_flags(const char *str, I32 len, U32 hash, int flags)
{
    const int flags_masked = flags & HVhek_MASK;
    char *k;
    HEK *hek;

    PERL_ARGS_ASSERT_SAVE_HEK_FLAGS;

    Newx(k, HEK_BASESIZE + len + 2, char);
    hek = (HEK*)k;
    Copy(str, HEK_KEY(hek), len, char);
    HEK_KEY(hek)[len] = 0;
    HEK_LEN(hek) = len;
    HEK_HASH(hek) = hash;
    HEK_FLAGS(hek) = (unsigned char)flags_masked | HVhek_UNSHARED;

    if (flags & HVhek_FREEKEY)
	Safefree(str);
    return hek;
}

/* free the pool of temporary HE/HEK pairs returned by hv_fetch_ent
 * for tied hashes */

void
Perl_free_tied_hv_pool(pTHX)
{
    HE *he = PL_hv_fetch_ent_mh;
    while (he) {
	HE * const ohe = he;
	Safefree(HeKEY_hek(he));
	he = HeNEXT(he);
	del_HE(ohe);
    }
    PL_hv_fetch_ent_mh = NULL;
}

#if defined(USE_ITHREADS)
HEK *
Perl_hek_dup(pTHX_ HEK *source, CLONE_PARAMS* param)
{
    HEK *shared;

    PERL_ARGS_ASSERT_HEK_DUP;
    PERL_UNUSED_ARG(param);

    if (!source)
	return NULL;

    shared = (HEK*)ptr_table_fetch(PL_ptr_table, source);
    if (shared) {
	/* We already shared this hash key.  */
	(void)share_hek_hek(shared);
    }
    else {
	shared = share_hek_flags(HEK_KEY(source), HEK_LEN(source),
                                 HEK_HASH(source), HEK_FLAGS(source));
	ptr_table_store(PL_ptr_table, source, shared);
    }
    return shared;
}

HE *
Perl_he_dup(pTHX_ const HE *e, bool shared, CLONE_PARAMS* param)
{
    HE *ret, *first = NULL;
    HE **nextp = &first;

    PERL_ARGS_ASSERT_HE_DUP;

    /* iterative over the chain, as the list of a virtual stash can be long */
    for (; e; e = HeNEXT(e), nextp = &HeNEXT(ret)) {
    /* look for it in the table first */
    ret = (HE*)ptr_table_fetch(PL_ptr_table, e);
    if (ret) {
	*nextp = ret; /* the rest of the chain is also duplicated */
	return first;
    }

    /* create anew and remember what it is */
    ret = new_HE();
    ptr_table_store(PL_ptr_table, e, ret);
    *nextp = ret;
    HeNEXT(ret) = NULL;

    if (HeKLEN(e) == HEf_SVKEY) {
	char *k;
	Newx(k, HEK_BASESIZE + sizeof(const SV *), char);
	HeKEY_hek(ret) = (HEK*)k;
	HeKEY_sv(ret) = sv_dup_inc(HeKEY_sv(e), param);
    }
    else if (shared) {
	/* This is hek_dup inlined, which seems to be important for speed
	   reasons.  */
	HEK * const source = HeKEY_hek(e);
	HEK *shared = (HEK*)ptr_table_fetch(PL_ptr_table, source);

	if (shared) {
	    /* We already shared this hash key.  */
	    (void)share_hek_hek(shared);
	}
	else {
	    shared = share_hek_flags(HEK_KEY(source), HEK_LEN(source),
                                     HEK_HASH(source), HEK_FLAGS(source));
	    ptr_table_store(PL_ptr_table, source, shared);
	}
	HeKEY_hek(ret) = shared;
    }
    else
	HeKEY_hek(ret) = save_hek_flags(HeKEY(e), HeKLEN(e), HeHASH(e),
                                        HeKFLAGS(e));
    HeVAL(ret) = sv_dup_inc(HeVAL(e), param);
    }
    return first;
}
#endif	/* USE_ITHREADS */

static void
S_hv_notallowed(pTHX_ int flags, const char *key, I32 klen,
		const char *msg)
{
    SV * const sv = sv_newmortal();

    PERL_ARGS_ASSERT_HV_NOTALLOWED;

    /* XXX HEK_STATIC? */
    if (!(flags & HVhek_FREEKEY)) {
	sv_setpvn(sv, key, klen);
    }
    else {
	/* Need to free saved eventually assign to mortal SV */
	/* XXX is this line an error ???:  SV *sv = sv_newmortal(); */
	sv_usepvn(sv, (char *) key, klen);
    }
    if (flags & HVhek_UTF8) {
	SvUTF8_on(sv);
    }
    Perl_croak(aTHX_ msg, SVfARG(sv));
}

/* (klen == HEf_SVKEY) is special for MAGICAL hv entries, meaning key slot
 * contains an SV* */

/*
=for apidoc hv_store

Stores an SV in a hash.  The hash key is specified as C<key> and the
absolute value of C<klen> is the length of the key.  If C<klen> is
negative the key is assumed to be in UTF-8-encoded Unicode.  The
C<hash> parameter is the precomputed hash value; if it is zero then
Perl will compute it.

The return value will be
C<NULL> if the operation failed or if the value did not need to be actually
stored within the hash (as in the case of tied hashes).  Otherwise it can
be dereferenced to get the original C<SV*>.  Note that the caller is
responsible for suitably incrementing the reference count of C<val> before
the call, and decrementing it if the function returned C<NULL>.  Effectively
a successful C<hv_store> takes ownership of one reference to C<val>.  This is
usually what you want; a newly created SV has a reference count of one, so
if all your code does is create SVs then store them in a hash, C<hv_store>
will own the only reference to the new SV, and your code doesn't need to do
anything further to tidy up.  C<hv_store> is not implemented as a call to
C<hv_store_ent>, and does not create a temporary SV for the key, so if your
key data is not already in SV form then use C<hv_store> in preference to
C<hv_store_ent>.

See L<perlguts/"Understanding the Magic of Tied Hashes and Arrays"> for more
information on how to use this function on tied hashes.

=for apidoc hv_store_ent

Stores C<val> in a hash.  The hash key is specified as C<key>.  The C<hash>
parameter is the precomputed hash value; if it is zero then Perl will
compute it.  The return value is the new hash entry so created.  It will be
C<NULL> if the operation failed or if the value did not need to be actually
stored within the hash (as in the case of tied hashes).  Otherwise the
contents of the return value can be accessed using the C<He?> macros
described here.  Note that the caller is responsible for suitably
incrementing the reference count of C<val> before the call, and
decrementing it if the function returned NULL.  Effectively a successful
C<hv_store_ent> takes ownership of one reference to C<val>.  This is
usually what you want; a newly created SV has a reference count of one, so
if all your code does is create SVs then store them in a hash, C<hv_store>
will own the only reference to the new SV, and your code doesn't need to do
anything further to tidy up.  Note that C<hv_store_ent> only reads the C<key>;
unlike C<val> it does not take ownership of it, so maintaining the correct
reference count on C<key> is entirely the caller's responsibility.  The reason
it does not take ownership, is that C<key> is not used after this function
returns, and so can be freed immediately.  C<hv_store>
is not implemented as a call to C<hv_store_ent>, and does not create a temporary
SV for the key, so if your key data is not already in SV form then use
C<hv_store> in preference to C<hv_store_ent>.

See L<perlguts/"Understanding the Magic of Tied Hashes and Arrays"> for more
information on how to use this function on tied hashes.

=for apidoc hv_exists

Returns a boolean indicating whether the specified hash key exists.  The
absolute value of C<klen> is the length of the key.  If C<klen> is
negative the key is assumed to be in UTF-8-encoded Unicode.

=for apidoc hv_fetch

Returns the SV which corresponds to the specified key in the hash.
The absolute value of C<klen> is the length of the key.  If C<klen> is
negative the key is assumed to be in UTF-8-encoded Unicode.  If
C<lval> is set then the fetch will be part of a store.  This means that if
there is no value in the hash associated with the given key, then one is
created and a pointer to it is returned.  The C<SV*> it points to can be
assigned to.  But always check that the
return value is non-null before dereferencing it to an C<SV*>.

See L<perlguts/"Understanding the Magic of Tied Hashes and Arrays"> for more
information on how to use this function on tied hashes.

=for apidoc hv_exists_ent

Returns a boolean indicating whether
the specified hash key exists.  C<hash>
can be a valid precomputed hash value, or 0 to ask for it to be
computed.

=cut
*/

/* returns an HE * structure with the all fields set */
/* note that hent_val will be a mortal sv for MAGICAL hashes */
/*
=for apidoc hv_fetch_ent

Returns the hash entry which corresponds to the specified key in the hash.
C<hash> must be a valid precomputed hash number for the given C<key>, or 0
if you want the function to compute it.  IF C<lval> is set then the fetch
will be part of a store.  Make sure the return value is non-null before
accessing it.  The return value when C<hv> is a tied hash is a pointer to a
static location, so be sure to make a copy of the structure if you need to
store it somewhere.

See L<perlguts/"Understanding the Magic of Tied Hashes and Arrays"> for more
information on how to use this function on tied hashes.

=cut
*/

/* Common code for hv_delete()/hv_exists()/hv_fetch()/hv_store().
   klen may be negative, denoting UTF8 then. */
void *
Perl_hv_common_key_len(pTHX_ HV *hv, const char *key, I32 klen,
		       const int action, SV *val, const U32 hash)
{
    PERL_ARGS_ASSERT_HV_COMMON_KEY_LEN;

    if (klen < 0)
        return hv_common(hv, NULL, key, -klen, HVhek_UTF8,
                         action, val, hash);
    else
        return hv_common(hv, NULL, key, klen, 0,
                         action, val, hash);
}

#ifdef DEBUGGING
/* return a temp. string for the hv actions */

STATIC const char*
S_action_name(pTHX_ const int action)
{
    static const char* names[] = {
        "DISABLE_UVAR_XKEY","DISCARD",
        "STORE","EXISTS","LVALUE","JUST_SV",
        "DELETE","EMPTY_HE" /* 0x80 */
    };
    SV* tmp = newSVpvn_flags("", 0, SVs_TEMP);
    int i;

    for (i=0; i<8; i++) {
        int j = 1<<i;
        if (action & j) {
            sv_catpvn(tmp, names[i], strlen(names[i]));
            sv_catpvs(tmp, ",");
        }
    }
    if (SvCUR(tmp)) {
        STRLEN cur = ((XPV*)SvANY(tmp))->xpv_cur--;
        SvPVX_mutable(tmp)[cur-1] = '\0';
    }
    return SvPVX_const(tmp);
}

static void
S_assert_hechain(pTHX_ HE* entry)
{
    if (!entry) return;
    for (; entry; entry = entry->hent_next) {
        assert(entry->hent_hek);
    }
}

#endif

/* here klen must be positive */
void *
Perl_hv_common(pTHX_ HV *hv, SV *keysv, const char *key, I32 klen,
	       int flags, int action, SV *val, U32 hash)
{
    dVAR;
    XPVHV* xhv;
    HE *entry;
    HE **oentry;
    HEK *keysv_hek = NULL;
    int masked_flags;
    const int return_svp = action & HV_FETCH_JUST_SV;
    int collisions = -1;
#if defined(USE_DTRACE)
    int dtrace_mode = PERL_DTRACE_HASH_MODE_FETCH;
#endif
    U32 hindex;
#ifdef PERL_HASH_SWISS
    /* the free slot for an insert, found by the lookup */
    U32 freeslot = HV_SWISS_NOSLOT;
    U32 * const freep = action & (HV_FETCH_LVALUE|HV_FETCH_ISSTORE)
                        ? &freeslot : NULL;
#endif
    bool is_utf8;
#ifdef DEBUGGING
    assert(klen >= 0);
#endif

    if (!hv)
	return NULL;
    if (SvTYPE(hv) == (svtype)SVTYPEMASK)
	return NULL;

    assert(SvTYPE(hv) == SVt_PVHV);
#if defined(USE_DTRACE)
    if (PERL_HASH_ENTRY_ENABLED()) {
        if (action & (HV_FETCH_JUST_SV | HV_FETCH_LVALUE)) {
            Perl_dtrace_probe_hash(aTHX_ PERL_DTRACE_HASH_MODE_FETCH,  key, TRUE);
        } else if (action & HV_FETCH_ISEXISTS) {
            dtrace_mode = PERL_DTRACE_HASH_MODE_EXISTS;
            Perl_dtrace_probe_hash(aTHX_ PERL_DTRACE_HASH_MODE_EXISTS, key, TRUE);
        } else if (action & HV_FETCH_ISSTORE) {
            dtrace_mode = PERL_DTRACE_HASH_MODE_STORE;
            Perl_dtrace_probe_hash(aTHX_ PERL_DTRACE_HASH_MODE_STORE,  key, TRUE);
        } else if (action & HV_DELETE) {
            dtrace_mode = PERL_DTRACE_HASH_MODE_DELETE;
            Perl_dtrace_probe_hash(aTHX_ PERL_DTRACE_HASH_MODE_DELETE, key, TRUE);
        } else {
            Perl_dtrace_probe_hash(aTHX_ PERL_DTRACE_HASH_MODE_FETCH,  key, TRUE);
        }
    }
#endif
    if (SvSMAGICAL(hv) && SvGMAGICAL(hv) && !(action & HV_DISABLE_UVAR_XKEY)) {
	MAGIC* mg;
	if ((mg = mg_find((const SV *)hv, PERL_MAGIC_uvar))) {
	    struct ufuncs * const uf = (struct ufuncs *)mg->mg_ptr;
	    if (uf->uf_set == NULL) {
		SV* obj = mg->mg_obj;

		if (!keysv)
		    keysv = newSVpvn_flags(key, klen, SVs_TEMP |
					   ((flags & HVhek_UTF8)
					    ? SVf_UTF8 : 0));
		
		mg->mg_obj = keysv;         /* pass key */
		uf->uf_index = action;      /* pass action */
		magic_getuvar(MUTABLE_SV(hv), mg);
		keysv = mg->mg_obj;         /* may have changed */
		mg->mg_obj = obj;

		/* If the key may have changed, then we need to invalidate
		   any passed-in computed hash value.  */
		hash = 0;
	    }
	}
    }
    if (keysv) {
        STRLEN len;
	if (flags & HVhek_FREEKEY)
	    Safefree(key);
	key = SvPV_const(keysv, len);
        if (UNLIKELY(len > I32_MAX))
            Perl_croak(aTHX_ "panic: hash key too long (%" UVuf ")", (UV) len);
        assert(len <= I32_MAX);
        klen = (I32)len; /* no silent truncation anymore */
	is_utf8 = (SvUTF8(keysv) != 0);
	if (SvIsCOW_shared_hash(keysv)) {
	    flags = HVhek_KEYCANONICAL | (is_utf8 ? HVhek_UTF8 : 0);
	} else {
	    flags = is_utf8 ? HVhek_UTF8 : 0;
	}
    } else {
	is_utf8 = cBOOL(flags & HVhek_UTF8);
    }

    if (action & HV_DELETE) {
	return (void *) hv_delete_common(hv, keysv, key, klen,
					 flags, action, hash);
    }

    if (UNLIKELY(SvMAGICAL(hv))) {
        int return_action = 0;
        const void *retval = hv_common_magical(hv, &keysv, key, klen,
                                 flags, action, val, hash, &return_action);
        if (!return_action) {
            PERL_DTRACE_PROBE_HASH_RETURN(dtrace_mode, key);
            return (void*)retval;
        }
#ifdef ENV_IS_CASELESS
        else /* windows env !fetch: exists|store */
        if (UNLIKELY(return_action == HV_COMMON_MAGICAL_ENV_IS_CASELESS))
        {
            const char* keysave = key;
            key = (const char*)strupr(savepvn(key, klen));
            if (flags & HVhek_FREEKEY)
                Safefree(keysave);
            hash = 0;
            is_utf8 = FALSE;
            /*flags |= HVhek_FREEKEY;*/
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH caseless fixup\t\tENV{%.*s}\n", klen, key));
        }
#endif
    }

    xhv = (XPVHV*)SvANY(hv);
    if (!HvARRAY(hv)) {
	if ((action & (HV_FETCH_LVALUE | HV_FETCH_ISSTORE))
#ifdef DYNAMIC_ENV_FETCH  /* if it's an %ENV lookup, we may get it on the fly */
		 || (SvRMAGICAL((const SV *)hv)
		     && mg_find((const SV *)hv, PERL_MAGIC_env))
#endif
								  ) {
	    char *array;
#ifdef PERL_HASH_SWISS
	    HvSWISS_INIT_MAX(hv);
#endif
	    Newxz(array,
		 HV_ARRAY_ALLOC_BYTES(hv, xhv->xhv_max+1),
		 char);
	    HvARRAY(hv) = (HE**)array;
	}
#ifdef DYNAMIC_ENV_FETCH
	else if (action & HV_FETCH_ISEXISTS) {
	    /* for an %ENV exists, if we do an insert it's by a recursive
	       store call, so avoid creating HvARRAY(hv) right now.  */
	}
#endif
	else {
	    /* XXX remove at some point? */
            if (flags & HVhek_FREEKEY)
                Safefree(key);

            PERL_DTRACE_PROBE_HASH_RETURN(dtrace_mode, key);
	    return NULL;
	}
    }

    if (is_utf8 && !(flags & HVhek_KEYCANONICAL)) {
	char * const keysave = (char *)key;
        STRLEN len = klen;
	key = (char*)bytes_from_utf8((U8*)key, &len, &is_utf8);
        assert(len <= I32_MAX);
        klen = (I32)len;
        if (is_utf8)
	    flags |= HVhek_UTF8;
	else
	    flags &= ~HVhek_UTF8;
        if (key != keysave) {
	    if (flags & HVhek_FREEKEY)
		Safefree(keysave);
            flags |= HVhek_WASUTF8 | HVhek_FREEKEY;
	    /* If the caller calculated a hash, it was on the sequence of
	       octets that are the UTF-8 form. We've now changed the sequence
	       of octets stored to that of the equivalent byte representation,
	       so the hash we need is different.  */
	    hash = 0;
	}
    }

    if (keysv && (SvIsCOW_shared_hash(keysv))) {
        if (HvSHAREKEYS(hv)) {
            keysv_hek = SvSHARED_HEK_FROM_PV(SvPVX_const(keysv));
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH SHAREKEYS \t%s{%.*s SV}\n",
                         HvNAME_get(hv)?HvNAME_get(hv):"",
                         (int)HEK_LEN(keysv_hek), HEK_KEY(keysv_hek)));
        } else {
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH \t\t%s{%.*s SV 0x%x}\n",
                         HvNAME_get(hv)?HvNAME_get(hv):"",
                         (int)SvCUR(keysv), SvPVX_const(keysv),
                         HEK_FLAGS(SvSHARED_HEK_FROM_PV(SvPVX_const(keysv)))));
        }
        hash = SvSHARED_HASH(keysv);
    }
    else if (!hash)
        PERL_HASH(hash, key, klen);

    masked_flags = (flags & HVhek_MASK);

#ifdef PERL_FLAT_SYMTAB
    if (HvSYMTAB(hv)) {
        /* a virtual stash: look it up in PL_symtab */
        oentry = &HvARRAY(hv)[0];
        hindex = 0;
        entry = S_symtab_fetch(aTHX_ hv, S_symtab_hash(hv, hash),
                               keysv_hek, key, klen, masked_flags);
        if (!entry)
            goto not_found;
        goto symtab_found;
    }
#endif
#ifdef DYNAMIC_ENV_FETCH
    if (!HvARRAY(hv)) {
        entry = NULL;
        oentry = NULL;
    } else
#endif
#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv)) {
        struct hv_islot *s;
        entry = NULL;
        hindex = S_islot_find(aTHX_ hv, hash, keysv_hek, key, klen,
                              masked_flags, &collisions, freep);
        if (hindex == HV_SWISS_NOSLOT)
            goto not_found;
        s = &HvISLOTS(hv)[hindex];
        if (action & (HV_FETCH_LVALUE|HV_FETCH_ISSTORE)) {
            if (s->kflags != masked_flags) {
                /* as below: the WASUTF8 flag of the key changes */
                if (s->klen == HV_ISLOT_HEK) {
                    if (!HEK_UNSHARED(s->k.hek)) {
                        HEK * const new_hek = share_hek_flags(key, klen, hash,
                                                              masked_flags);
                        unshare_hek(s->k.hek);
                        s->k.hek = new_hek;
                    }
                    else
                        HEK_FLAGS(s->k.hek) = masked_flags
                            | (HEK_FLAGS(s->k.hek) & ~HVhek_MASK);
                }
                s->kflags = (U8)masked_flags;
                if (masked_flags)
                    HvHASKFLAGS_on(hv);
            }
            if (s->val == PLACEHOLDER) {
                if (action & HV_FETCH_LVALUE) {
                    if (SvMAGICAL(hv)) {
                        /* as below, a store via the magic */
                        entry = (HE*)s; /* not NULL: no restricted error */
                        goto not_found;
                    }
                    val = newSV(0);
                    HvPLACEHOLDERS(hv)--;
                }
                else if (val != PLACEHOLDER)
                    HvPLACEHOLDERS(hv)--;
                s->val = val;
            }
            else if (action & HV_FETCH_ISSTORE) {
                /* set it first, the DESTROY of the old value might
                   change the hash */
                SV * const old = s->val;
                s->val = val;
                if (!(action & HV_FETCH_NO_SV) && old) {
                    const void * const table = HvARRAY(hv);
                    SvREFCNT_dec_NN(old);
                    if (UNLIKELY(HvARRAY(hv) != table)) {
                        /* resized or freed, a new lookup */
                        collisions = -1;
                        hindex = HvARRAY(hv)
                            ? S_islot_find(aTHX_ hv, hash, keysv_hek, key, klen,
                                           masked_flags, &collisions, NULL)
                            : HV_SWISS_NOSLOT;
                        s = hindex == HV_SWISS_NOSLOT
                            ? NULL : &HvISLOTS(hv)[hindex];
                    }
                }
            }
        }
        else if (s->val == PLACEHOLDER) {
            /* A deleted key, pretend we haven't found anything */
            entry = (HE*)s; /* not NULL: no restricted error */
            goto not_found;
        }
        DEBUG_H(PerlIO_printf(Perl_debug_log,
                    "HASH %6u\t%6u\t%d [%u] * %s(0x%x)\t%s{%.*s}\n",
                    (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv), collisions,
                    (unsigned)hindex, action_name(action), action,
                    HvSHAREKEYS(hv)?"SHARE ":"", (int)klen, key));
        PERL_DTRACE_PROBE_HASH_RETURN(dtrace_mode, key);
        if (flags & HVhek_FREEKEY)
            Safefree(key);
        if (UNLIKELY(!s))
            return NULL;
        if (return_svp)
            return (void *) &s->val;
        return S_hv_view_get(aTHX_ s);
    } else
#endif
#ifdef PERL_HASH_SWISS
    {
        hindex = S_swiss_find(aTHX_ hv, hash, keysv_hek, key, klen, masked_flags,
                              SWISS_FIND_KEY, NULL, &collisions, freep);
        if (hindex == HV_SWISS_NOSLOT)
            entry = NULL, oentry = NULL;
        else {
            oentry = &HvARRAY(hv)[hindex];
            entry = *oentry;
        }
    }
    if (!entry)
        goto not_found;

    /* once. break: a placeholder was found */
    for (; entry; entry = NULL) {
#else
    {
        hindex = HvHASH_INDEX(hash, HvMAX(hv));
#ifdef PERL_PERTURB_KEYS_TOP
	oentry = &(HvARRAY(hv)[ hindex ]);
        entry = *oentry;
#else
	entry = HvARRAY(hv)[ hindex ];
#endif
    }

    if (!entry)
        goto not_found;

    if (keysv_hek) {
        /* keysv is actually a HEK in disguise, so we can match just by
         * comparing the HEK pointers in the HE chain. There is a slight
         * caveat: on something like "\x80", which has both plain and utf8
         * representations, perl's hashes do encoding-insensitive lookups,
         * but preserve the encoding of the stored key. Thus a particular
         * key could map to two different HEKs in PL_strtab. We only
         * conclude 'not found' if all the flags are the same; otherwise
         * we fall back to a full search (this should only happen in rare
         * cases).
         */
        int keysv_flags = HEK_FLAGS(keysv_hek);
        HE  *orig_entry = entry;

        for (; entry; entry = HeNEXT(entry)) {
            HEK *hek = HeKEY_hek(entry);
            CHECK_HASH_FLOOD(collisions)
            if (hek == keysv_hek)
                goto found;
            if (HEK_FLAGS(hek) != keysv_flags) {
                collisions = -1;
                break; /* need to do full match */
            }
        }
        if (!entry)
            goto not_found;
        /* failed on shortcut - do full search loop */
        entry = orig_entry;
    }

    for (; entry; entry = HeNEXT(entry)) {
        CHECK_HASH_FLOOD(collisions)
	if (HeHASH(entry) != hash)		/* strings can't be equal */
	    continue;
	if (HeKLEN(entry) != klen)
	    continue;
	if (memNE(HeKEY(entry),key,klen))	/* is this it? */
	    continue;
	if ((HeKFLAGS(entry) ^ masked_flags) & HVhek_UTF8)
	    continue;

      found:
#endif /* PERL_HASH_SWISS */
#ifdef PERL_FLAT_SYMTAB
      symtab_found:
#endif
        if (action & (HV_FETCH_LVALUE|HV_FETCH_ISSTORE)) {
	    if ((HeKFLAGS(entry) & HVhek_MASK) != masked_flags) {
		/* We match if HVhek_UTF8 bit in our flags and hash key's
		   match.  But if entry was set previously with HVhek_WASUTF8
		   and key now doesn't (or vice versa) then we should change
		   the key's flag, as this is assignment.  */
                if (HvSHAREKEYS(hv)
#ifdef NODEFAULT_SHAREKEYS
                    || !HEK_UNSHARED(HeKEY_hek(entry))
#endif
                    ) {
		    /* Need to swap the key we have for a key with the flags we
		       need. As keys are shared we can't just write to the
		       flag, so we share the new one, unshare the old one.  */
		    HEK * const new_hek = share_hek_flags(key, klen, hash,
                                                          masked_flags);
		    unshare_hek(HeKEY_hek(entry));
		    HeKEY_hek(entry) = new_hek;
		}
		else if (hv == PL_strtab) {
		    /* PL_strtab is usually the only hash without HvSHAREKEYS,
		       so putting this test here is cheap  */
		    if (flags & HVhek_FREEKEY)
			Safefree(key);
		    Perl_croak(aTHX_ S_strtab_error,
			       action & HV_FETCH_LVALUE ? "fetch" : "store");
		}
		else { /* but keep all other flags besides *UTF8 (1+2) */
		    HeKFLAGS(entry) = masked_flags | (HeKFLAGS(entry) & 0xfc);
                }
		if (masked_flags & HVhek_MASK)
		    HvHASKFLAGS_on(hv);
	    }
	    if (HeVAL(entry) == PLACEHOLDER) {
		/* yes, can store into placeholder slot */
		if (action & HV_FETCH_LVALUE) {
		    if (SvMAGICAL(hv)) {
			/* This preserves behaviour with the old hv_fetch
			   implementation which at this point would bail out
			   with a break; (at "if we find a placeholder, we
			   pretend we haven't found anything")

			   That break mean that if a placeholder were found, it
			   caused a call into hv_store, which in turn would
			   check magic, and if there is no magic end up pretty
			   much back at this point (in hv_store's code).  */
			break;
		    }
		    /* LVAL fetch which actually needs a store.  */
		    val = newSV(0);
		    HvPLACEHOLDERS(hv)--;
		} else {
		    /* store */
		    if (val != PLACEHOLDER)
			HvPLACEHOLDERS(hv)--;
		}
		HeVAL(entry) = val;
	    } else if (action & HV_FETCH_ISSTORE) {
#ifdef PERL_FLAT_SYMTAB
                /* replacing a glob of a package */
                if (HvSYMTAB(hv) && klen >= 2 && key[klen-1] == ':'
                    && key[klen-2] == ':')
                    SYMTAB_INVALIDATE;
#endif
                if (!(action & HV_FETCH_NO_SV))
                    SvREFCNT_dec(HeVAL(entry));
		HeVAL(entry) = val;
	    }
	} else if (HeVAL(entry) == PLACEHOLDER) {
	    /* A deleted slot. If we find a placeholder, we pretend we
               haven't found anything */
	    break;
	}
	if (flags & HVhek_FREEKEY)
	    Safefree(key);

#if defined(PERL_PERTURB_KEYS_TOP) && !defined(PERL_HASH_SWISS)
        /* move found bucket to the front
           oe -> e -> A           => e -> oe -> A
           oe -> A .. X -> e -> B => e -> oe -> A .. X -> B
           Not in the lists of the open addressed PL_symtab. */
        if (entry != *oentry && !HvNO_REORDER(hv) && !HvSYMTAB(hv)) {
            if (HeNEXT(*oentry) == entry) {
                DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH move up 1\t%s{%s}\n",
                                      HvNAME_get(hv)?HvNAME_get(hv):"", key));
                HeNEXT(*oentry) = HeNEXT(entry);
            } else {
                HE* x;
                DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH move up 2\t%s{%s}\n",
                                      HvNAME_get(hv)?HvNAME_get(hv):"", key));
                /* find X, the one before e */
                for (x = HeNEXT(*oentry); HeNEXT(x) != entry; x = HeNEXT(x));
                HeNEXT(x) = HeNEXT(entry);
            }
            HeNEXT(entry) = *oentry;
            *oentry = entry;
            /*DEBUG_Hv(HvTOTALKEYS(hv) < 11 ? Perl_hv_dump(hv, 0) : "");*/
        }
#endif
        /* fill, size, found index in collision list */
        DEBUG_H(PerlIO_printf(Perl_debug_log,
                    "HASH %6u\t%6u\t%d [%u] * %s(0x%x)\t%s%s{%.*s}\n",
                    (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv), collisions,
                    (unsigned)HV_FOUND_INDEX(hash),
                    action_name(action), action,
                    HvSHAREKEYS(hv)?"SHARE ":"",
                    HvNAME_get(hv)?HvNAME_get(hv):"", (int)klen, key));
#ifdef DEBUGGING
        if (DEBUG_H_TEST_ && DEBUG_v_TEST_)
            deb_hechain(*oentry);
        DEBUG_H(S_assert_hechain(aTHX_ *oentry));
#endif
        PERL_DTRACE_PROBE_HASH_RETURN(dtrace_mode, key);
	if (return_svp) {
            return (void *) &HeVAL(entry);
	}
	return entry;
    }

  not_found:
    /* fill, size, not found, size of collision list */
    DEBUG_H(PerlIO_printf(Perl_debug_log,
                "HASH %6u\t%6u\t%d [%u] - %s(0x%x)\t%s%s{%.*s}\n",
                (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv), collisions,
                (unsigned)HvHASH_INDEX(hash, HvMAX(hv)),
                action_name(action), action,
                HvSHAREKEYS(hv)?"SHARE ":"",
                HvNAME_get(hv)?HvNAME_get(hv):"", (int)klen, key));
#ifdef DYNAMIC_ENV_FETCH  /* %ENV lookup?  If so, try to fetch the value now */
    if (UNLIKELY(!(action & HV_FETCH_ISSTORE) 
                 && SvRMAGICAL((const SV *)hv)
                 && mg_find((const SV *)hv, PERL_MAGIC_env)))
    {
	unsigned long len;
	const char * const env = PerlEnv_ENVgetenv_len(key,&len);
	if (env) {
	    SV *const sv = newSVpvn(env,len);
	    SvTAINTED_on(sv);
            PERL_DTRACE_PROBE_HASH_RETURN(dtrace_mode, key);
	    return hv_common(hv, keysv, key, klen, flags,
			     HV_FETCH_ISSTORE|HV_DISABLE_UVAR_XKEY|return_svp,
			     (SV*)sv, hash);
	}
    }
#endif

    if (!entry && SvREADONLY(hv) && !(action & HV_FETCH_ISEXISTS)) {
        /* If the hash has a name report it also */
        HEK *const name = HvNAME_HEK(hv);
        if (name) {
            /* But allow DESTROY calls in restricted coretypes */
            if ( strNEc(key, "DESTROY") && strNEc(key, "AUTOLOAD") ) {
                SV *msg = newSVpvs_flags("Attempt to access disallowed key '%" SVf "' in"
                                         " the restricted hash '%%", SVs_TEMP);
                sv_cathek(msg, name);
                sv_catpvs(msg, "::'");
                hv_notallowed(flags, key, klen, SvPVX(msg));
            }
        } else {
            hv_notallowed(flags, key, klen,
			"Attempt to access disallowed key '%" SVf "' in"
			" a restricted hash");
        }
    }
    if (!(action & (HV_FETCH_LVALUE|HV_FETCH_ISSTORE))) {
	/* Not doing some form of store, so return failure.  */
	if (flags & HVhek_FREEKEY)
	    Safefree(key);
        PERL_DTRACE_PROBE_HASH_RETURN(PERL_DTRACE_HASH_MODE_EXISTS, key);
	return NULL;
    }
    if (action & HV_FETCH_LVALUE) {
	bool needs_copy = TRUE;
	val = action & HV_FETCH_EMPTY_HE ? NULL : newSV(0);
	/* A new key allowed in a restricted hash by HV_FETCH_ISEXISTS,
	   as a method cache entry in a closed class with the overload
	   table magic: the store below is the same as the store of the
	   recursion without store magic, which would die as restricted.
	   [cperl #439] */
	if (!entry && SvREADONLY(hv) && (action & HV_FETCH_ISEXISTS)
	    && SvMAGICAL(hv))
	{
	    bool needs_store;
	    hv_magic_check(hv, &needs_copy, &needs_store);
	}
	if (SvMAGICAL(hv) && needs_copy) {
	    /* At this point the old hv_fetch code would call to hv_store,
	       which in turn might do some tied magic. So we need to make that
	       magic check happen.  */
	    /* gonna assign to this, so it better be there */
	    /* If a fetch-as-store fails on the fetch, then the action is to
	       recurse once into "hv_store". If we didn't do this, then that
	       recursive call would call the key conversion routine again.
	       However, as we replace the original key with the converted
	       key, this would result in a double conversion, which would show
	       up as a bug if the conversion routine is not idempotent.
	       Hence the use of HV_DISABLE_UVAR_XKEY.  */
            PERL_DTRACE_PROBE_HASH_RETURN(dtrace_mode, key);
	    return hv_common(hv, keysv, key, klen, flags,
			     HV_FETCH_ISSTORE|HV_DISABLE_UVAR_XKEY|return_svp,
			     val, hash);
	    /* XXX Surely that could leak if the fetch-was-store fails?
	       Just like the hv_fetch.  */
	}
    }

    /* Welcome to hv_store...  */

    assert(HvARRAY(hv));
#if 0
    if (!HvARRAY(hv)) {
	/* Not sure if we can get here.  I think the only case of *oentry being
	   NULL is for %ENV with dynamic env fetch.  But that should disappear
	   with magic in the previous code.  */
	char *array;
	Newxz(array,
	     PERL_HV_ARRAY_ALLOC_BYTES(xhv->xhv_max+1),
	     char);
	HvARRAY(hv) = (HE**)array;
    }
#endif

#ifndef PERL_PERTURB_KEYS_TOP
    oentry = &HvARRAY(hv)[ HvHASH_INDEX(hash, xhv->xhv_max) ];
#endif

#if INTSIZE > 4
    if (xhv->xhv_keys >= U32_MAX-1)
#else
    if (xhv->xhv_keys >= I32_MAX-1)
#endif
	Perl_croak(aTHX_ "Too many elements");

#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv)) {
        struct hv_islot *s;
        /* may resize, so before the iterator timestamp */
        HV_SWISS_RESERVE_FREE(hv, freeslot);
#ifdef USE_SAFE_HASHITER
        if (SvOOK(hv))
            HvAUX(hv)->xhv_timestamp++;
#endif
        s = S_islot_insert(hv, hash, freeslot);
        DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH insert [%u]\t{%.*s}\n",
                              (unsigned)(s - HvISLOTS(hv)), (int)klen, key));
        /* frees the key */
        S_islot_setkey(aTHX_ hv, s, key, klen, hash, flags);
        s->val = val;
        if (val == PLACEHOLDER)
            HvPLACEHOLDERS(hv)++;
        if (masked_flags & HVhek_MASK)
            HvHASKFLAGS_on(hv);
        xhv->xhv_keys++;
        if (return_svp)
            return (void *) &s->val;
        return S_hv_view_get(aTHX_ s);
    }
#endif

#ifdef PERL_FLAT_SYMTAB
    if (HvSYMTAB(hv)) {
        /* a new entry of a virtual stash: into its list and PL_symtab */
        const U32 shash = S_symtab_hash(hv, hash);
        entry = new_HE();
        HeKEY_hek(entry) = HvSHAREKEYS(hv)
            ? share_hek_flags(key, klen, hash, flags)
            : save_hek_flags(key, klen, hash, flags);
        HeVAL(entry) = val;
        HeNEXT(entry) = HvARRAY(hv)[0];
        HvARRAY(hv)[0] = entry;
        SYMTAB_SLOT0_CTRL(hv);
        S_symtab_insert(aTHX_ hv, entry, shash);
#ifdef USE_SAFE_HASHITER
        HvAUX(hv)->xhv_timestamp++;
#endif
        DEBUG_H(PerlIO_printf(Perl_debug_log, "SYMTAB insert\t%s%.*s\n",
                              HvAUX(hv)->xhv_symtab->prefix, (int)klen,
                              HeKEY(entry)));
        if (val == PLACEHOLDER)
            HvPLACEHOLDERS(hv)++;
        if (masked_flags & HVhek_MASK)
            HvHASKFLAGS_on(hv);
        xhv->xhv_keys++;
        if (return_svp)
            return (void *) &HeVAL(entry);
        return (void *) entry;
    }
#endif
    entry = new_HE();
    /* share_hek_flags will do the free for us.  This might be considered
       bad API design.
       Note this entry is not followed by the hek here. This hek has another entry,
       the shared strtab entry with the refcount, in front.  */
    if (HvSHAREKEYS(hv))
	HeKEY_hek(entry) = share_hek_flags(key, klen, hash, flags);
    else if (hv == PL_strtab) {
	/* PL_strtab is usually the only hash without HvSHAREKEYS, so putting
	   this test here is cheap  */
	if (flags & HVhek_FREEKEY)
	    Safefree(key);
	Perl_croak(aTHX_ S_strtab_error,
		   action & HV_FETCH_LVALUE ? "fetch" : "store");
    }
    else                                       /* gotta do the real thing */
	HeKEY_hek(entry) = save_hek_flags(key, klen, hash, flags);
    HeVAL(entry) = val;

#ifdef PERL_HASH_SWISS
    /* may resize, so before the iterator timestamp */
    HV_SWISS_RESERVE_FREE(hv, freeslot);
#endif
    if (SvOOK(hv)) { /* aux struct present */
#ifdef USE_SAFE_HASHITER
        HvAUX(hv)->xhv_timestamp++;
#endif
    }
#ifdef PERL_HASH_SWISS
    HeNEXT(entry) = NULL;
    oentry = &HvARRAY(hv)[ S_swiss_insert(hv, entry, hash, freeslot) ];
    DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH insert [%u]\t%s{%.*s}\n",
                          (unsigned)(oentry - HvARRAY(hv)),
                          HvNAME_get(hv)?HvNAME_get(hv):"", (int)klen, key));
#else
#ifdef PERL_HASH_RANDOMIZE_KEYS
    /* This logic semi-randomizes the insert order in a bucket.
     * Either we insert into the top, or the slot below the top,
     * making it harder to see if there is a collision. We also
     * reset the iterator randomizer if there is one.
     */
    if ( *oentry && PL_HASH_RAND_BITS_ENABLED) {
        PL_hash_rand_bits++;
        PL_hash_rand_bits= ROTL_UV(PL_hash_rand_bits,1);
        if ( PL_hash_rand_bits & 1 ) {
            DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH insert rand1\t%s{%s}\n",
                                  HvNAME_get(hv)?HvNAME_get(hv):"", key));
            HeNEXT(entry) = HeNEXT(*oentry);
            HeNEXT(*oentry) = entry;
        } else { /* insert at the top */
            DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH insert rand0\t%s{%s}\n",
                                  HvNAME_get(hv)?HvNAME_get(hv):"", key));
            HeNEXT(entry) = *oentry;
            *oentry = entry;
        }
    } else
#endif
    {   /* Insert at the top which gives us the best performance */
        DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH insert top\t%s{%.*s}\n",
                              HvNAME_get(hv)?HvNAME_get(hv):"", (int)klen, key));
        HeNEXT(entry) = *oentry; /* oe -> n:   e -> oe -> n */
        *oentry = entry;
    }
#endif /* PERL_HASH_SWISS */
#ifdef DEBUGGING
    if (DEBUG_H_TEST_ && DEBUG_v_TEST_)
        deb_hechain(*oentry);
    DEBUG_H(S_assert_hechain(aTHX_ *oentry));
#endif
#ifdef PERL_HASH_RANDOMIZE_KEYS
    if (SvOOK(hv)) {
        /* Currently this makes various tests warn in annoying ways.
         * So Silenced for now. - Yves | bogus end of comment =>* /
        if (HvAUX(hv)->xhv_riter != HV_NO_RITER) {
            Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
                             "[TESTING] Inserting into a hash during each() traversal results in undefined behavior"
                             pTHX__FORMAT
                             pTHX__VALUE);
        }
        */
        if (PL_HASH_RAND_BITS_ENABLED) {
            if (PL_HASH_RAND_BITS_ENABLED == 1)
                PL_hash_rand_bits += (PTRV)entry + 1;  /* we don't bother to use ptr_hash here */
            PL_hash_rand_bits = ROTL_UV(PL_hash_rand_bits,1);
        }
        HvAUX(hv)->xhv_rand = (U32)PL_hash_rand_bits;
    }
#endif

    if (val == PLACEHOLDER)
	HvPLACEHOLDERS(hv)++;
    if (masked_flags & HVhek_MASK)
	HvHASKFLAGS_on(hv);

    xhv->xhv_keys++;
#ifndef PERL_HASH_SWISS
    if ( DO_HSPLIT(xhv) ) {
        const U32 oldsize = xhv->xhv_max + 1;
        const U32 items = HvPLACEHOLDERS_get(hv);
        DEBUG_H(PerlIO_printf(Perl_debug_log,
                    "HASH split %u\t%6u => %u\t%s\n",
                    (unsigned)XHvTOTALKEYS(xhv), (unsigned)xhv->xhv_max, (unsigned)(oldsize*2)-1,
                    HvNAME_get(hv)?HvNAME_get(hv):""));

        if (items /* hash has placeholders  */
            && !SvREADONLY(hv) /* but is not a restricted hash */) {
            /* If this hash previously was a "restricted hash" and had
               placeholders, but the "restricted" flag has been turned off,
               then the placeholders no longer serve any useful purpose.
               However, they have the downsides of taking up RAM, and adding
               extra steps when finding used values. It's safe to clear them
               at this point, even though Storable rebuilds restricted hashes by
               putting in all the placeholders (first) before turning on the
               readonly flag, because Storable always pre-splits the hash.
               If we're lucky, then we may clear sufficient placeholders to
               avoid needing to split the hash at all.  */
            clear_placeholders(hv, items);
            if (DO_HSPLIT(xhv))
                hsplit(hv, oldsize, (U32)(oldsize * 2));
        } else {
            hsplit(hv, oldsize, (U32)(oldsize * 2));
        }
    }
#endif

    if (return_svp) {
	return entry ? (void *) &HeVAL(entry) : NULL;
    }
    return (void *) entry;
}

STATIC void*
S_hv_common_magical(pTHX_ HV *hv, SV **keyp, const char *key, const I32 klen,
                    int flags, const int action, SV *val, const U32 hash,
                    int *return_action)
{
    SV* keysv = *keyp;
    const bool is_utf8 = keysv ? (SvUTF8(keysv) != 0)
                               : ((flags & HVhek_UTF8) ? TRUE : FALSE);
    PERL_ARGS_ASSERT_HV_COMMON_MAGICAL;
#ifndef ENV_IS_CASELESS
    PERL_UNUSED_ARG(hash);
#endif
    
    *return_action = HV_COMMON_MAGICAL_IGNORE;
    if (UNLIKELY(SvRMAGICAL(hv) && !(action & (HV_FETCH_ISSTORE|HV_FETCH_ISEXISTS)))) {
        if (mg_find((const SV *)hv, PERL_MAGIC_tied)
            || SvGMAGICAL((const SV *)hv))
        {
            SV *sv;
            HE *entry;
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH %6u\t%6u\ttied mg-fetch %s\t%s{%.*s}\n",
                        (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv), action_name(action),
                        HvNAME_get(hv)?HvNAME_get(hv):"", (int)klen, key));
            /* FIXME should be able to skimp on the HE/HEK here when
               HV_FETCH_JUST_SV is true.  */
            if (!keysv) {
                keysv = newSVpvn_utf8(key, klen, is_utf8);
            } else {
                keysv = newSVsv(keysv);
            }
            *keyp = keysv;
            sv = sv_newmortal();
            mg_copy(MUTABLE_SV(hv), sv, (char *)keysv, HEf_SVKEY);

            /* grab a fake HE/HEK pair from the pool or make a new one */
            entry = PL_hv_fetch_ent_mh;
            if (entry)
                PL_hv_fetch_ent_mh = HeNEXT(entry);
            else {
                char *k;
                entry = new_HE();
                Newx(k, HEK_BASESIZE + sizeof(const SV *), char);
                HeKEY_hek(entry) = (HEK*)k;
            }
            HeNEXT(entry) = NULL;
            HeSVKEY_set(entry, keysv);
            HeVAL(entry) = sv;
            sv_upgrade(sv, SVt_PVLV);
            LvTYPE(sv) = 'T';
            /* so we can free entry when freeing sv */
            LvTARG(sv) = MUTABLE_SV(entry);

            /* XXX remove at some point? */
            assert(!(flags & HVhek_FREEKEY));
            if (flags & HVhek_FREEKEY)
                Safefree(key);

            *return_action = HV_COMMON_MAGICAL_RETURNS;
            if (action & HV_FETCH_JUST_SV) {
                return entry ? (void *) &HeVAL(entry) : NULL;
            }
            return (void *) entry;
        } /* tied */
#ifdef ENV_IS_CASELESS
        else if (mg_find((const SV *)hv, PERL_MAGIC_env)) {
            const int return_svp = action & HV_FETCH_JUST_SV;
            I32 i;
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH %6u\t%6u\tcaseless mg-fetch %s\tENV{%.*s}\n",
                        HvTOTALKEYS(hv), HvMAX(hv), action_name(action), klen, key));
            for (i = 0; i < klen; ++i)
                if (isLOWER(key[i])) {
                    /* Would be nice if we had a routine to do the
                       copy and upercase in a single pass through.  */
                    const char * const nkey = strupr(savepvn(key, klen));
                    /* Note that this fetch is for nkey (the uppercased
                       key) whereas the store is for key (the original)  */
                    void *result = hv_common(hv, NULL, nkey, klen,
                                             HVhek_FREEKEY, /* free nkey, dynamic */
                                             0 /* non-LVAL fetch */
                                             | HV_DISABLE_UVAR_XKEY
                                             | return_svp,
                                             NULL /* no value */,
                                             0 /* compute hash */);
                    *return_action = HV_COMMON_MAGICAL_RETURNS;
                    if (!result && (action & HV_FETCH_LVALUE)) {
                        DEBUG_H(PerlIO_printf(Perl_debug_log,
                                "HASH upcase fetch failed\t\tENV{%.*s}\n",
                                klen, key));
                        /* This call will free key if necessary.
                           Do it this way to encourage compiler to tail
                           call optimise.  */
                        return hv_common(hv, keysv, key, klen, flags,
                                           HV_FETCH_ISSTORE
                                           | HV_DISABLE_UVAR_XKEY
                                           | return_svp,
                                           newSV(0), hash);
                    } else {
                        if (flags & HVhek_FREEKEY)
                            Safefree(key);
                    }
                    return result;
                }
        } /* env */
#endif
        else { /* such as %^H or %SIG */
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH %6u\t%6u\tmg-fetch '%c' %s\t%s{%.*s}\n",
                        (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv),
                        SvMAGIC(hv)->mg_type, action_name(action),
                        HvNAME_get(hv)?HvNAME_get(hv):"", (int)klen, key));
        }
    } /* ISFETCH */
    else if (UNLIKELY(SvRMAGICAL(hv) && (action & HV_FETCH_ISEXISTS))) {
        if (mg_find((const SV *)hv, PERL_MAGIC_tied)
            || SvGMAGICAL((const SV *)hv))
        {
            /* I don't understand why hv_exists_ent has svret and sv,
               whereas hv_exists only had one.  */
            SV * const svret = sv_newmortal();
            SV * sv = sv_newmortal();
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH %6u\t%6u\ttied mg-exists %s\t%s{%.*s}\n",
                        (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv), action_name(action),
                        HvNAME_get(hv)?HvNAME_get(hv):"", (int)klen, key));

            if (keysv || is_utf8) {
                if (!keysv) {
                    keysv = newSVpvn_utf8(key, klen, TRUE);
                } else {
                    keysv = newSVsv(keysv);
                }
                *keyp = keysv;
                mg_copy(MUTABLE_SV(hv), sv, (char *)sv_2mortal(keysv), HEf_SVKEY);
            } else {
                mg_copy(MUTABLE_SV(hv), sv, key, klen);
            }
            if (flags & HVhek_FREEKEY)
                Safefree(key);
            {
                MAGIC * const mg = mg_find(sv, PERL_MAGIC_tiedelem);
                if (mg)
                    magic_existspack(svret, mg);
            }
            *return_action = HV_COMMON_MAGICAL_RETURNS;
            /* This cast somewhat evil, but I'm merely using NULL/
               not NULL to return the boolean exists.
               And I know hv is not NULL.  */
            return SvTRUE_NN(svret) ? (void *)hv : NULL;
        }
#ifdef ENV_IS_CASELESS
        else if (mg_find((const SV *)hv, PERL_MAGIC_env)) {
            /* XXX This code isn't UTF8 clean.  */
            char * const keysave = (char * const)key;
            key = (const char*)strupr(savepvn(key,klen));
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH %6u\t%6u\tmg-exists %s\tENV{%.*s}\n",
                        HvTOTALKEYS(hv), HvMAX(hv), action_name(action), klen, key));
            if (!memEQ(keysave, key, klen)) {
                *keyp = NULL;
                *return_action = HV_COMMON_MAGICAL_ENV_IS_CASELESS;
            }
            Safefree(key);
        }
#endif
        else {
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH %6u\t%6u\tmg-exists '%c' %s\t%s{%.*s}\n",
                        (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv),
                        SvMAGIC(hv)->mg_type, action_name(action),
                        HvNAME_get(hv)?HvNAME_get(hv):"", (int)klen, key));
        }
    } /* ISEXISTS */
    else if (action & HV_FETCH_ISSTORE) {
        bool needs_copy;
        bool needs_store;
        hv_magic_check(hv, &needs_copy, &needs_store);
        DEBUG_H(PerlIO_printf(Perl_debug_log,
                    "HASH %6u\t%6u\tmg-store '%c' %s\t%s{%.*s}\tcopy:%s, store:%s\n",
                    (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv),
                    SvMAGIC(hv)->mg_type, action_name(action),
                    HvNAME_get(hv)?HvNAME_get(hv):"", (int)klen, key,
                    needs_copy?"yes":"no", needs_store?"yes":"no"));
        if (needs_copy) {
#ifndef NO_TAINT_SUPPORT
            const bool save_taint = TAINT_get;
#endif
            if (keysv || is_utf8) {
                if (!keysv)
                    keysv = newSVpvn_utf8(key, klen, TRUE);
                if (TAINTING_get)
                    TAINT_set(SvTAINTED(keysv));
                keysv = sv_2mortal(newSVsv(keysv));
                mg_copy(MUTABLE_SV(hv), val, (char*)keysv, HEf_SVKEY);
                *keyp = keysv;
            } else {
                mg_copy(MUTABLE_SV(hv), val, key, klen);
            }

            TAINT_IF(save_taint);
            if (!needs_store) {
                if (flags & HVhek_FREEKEY)
                    Safefree(key);
                *return_action = HV_COMMON_MAGICAL_RETURNS;
                return NULL;
            }
#ifdef ENV_IS_CASELESS
            else if (mg_find((const SV *)hv, PERL_MAGIC_env)) {
                /* XXX This code isn't UTF8 clean.  */
                const char *keysave = key;
                key = (const char*)strupr(savepvn(key, klen));
                DEBUG_H(PerlIO_printf(Perl_debug_log,
                            "HASH %6u\t%6u\t mg-store \tENV{%.*s}\n",
                            HvTOTALKEYS(hv), HvMAX(hv), klen, key));
                if (!memEQ(keysave, key, klen)) {
                    *keyp = NULL;
                    *return_action = HV_COMMON_MAGICAL_ENV_IS_CASELESS;
                }
                Safefree(key);
            }
#endif
        } /* needs_copy */
    } /* ISSTORE */
    return NULL;
}

STATIC void
S_hv_magic_check(HV *hv, bool *needs_copy, bool *needs_store)
{
    const MAGIC *mg = SvMAGIC(hv);

    PERL_ARGS_ASSERT_HV_MAGIC_CHECK;

    *needs_copy = FALSE;
    *needs_store = TRUE;
    while (mg) {
	if (isUPPER(mg->mg_type)) {
	    *needs_copy = TRUE;
	    if (mg->mg_type == PERL_MAGIC_tied) {
		*needs_store = FALSE;
		return; /* We've set all there is to set. */
	    }
	}
	mg = mg->mg_moremagic;
    }
}

/*
=for apidoc hv_scalar

Evaluates the hash in scalar context and returns the result.

When the hash is tied dispatches through to the SCALAR method,
otherwise returns a mortal SV containing the number of keys
in the hash.

Note, prior to 5.25 this function returned what is now
returned by the hv_bucket_ratio() function.

=cut
*/

SV *
Perl_hv_scalar(pTHX_ HV *hv)
{
    SV *sv;

    PERL_ARGS_ASSERT_HV_SCALAR;

    if (UNLIKELY(SvRMAGICAL(hv))) {
	MAGIC * const mg = mg_find((const SV *)hv, PERL_MAGIC_tied);
	if (mg)
	    return magic_scalarpack(hv, mg);
    }

    sv = sv_newmortal();
    sv_setuv(sv, HvUSEDKEYS(hv));

    return sv;
}


/*
hv_pushkv(): push all the keys and/or values of a hash onto the stack.
The rough Perl equivalents:
    () = %hash;
    () = keys %hash;
    () = values %hash;

Resets the hash's iterator.

flags : 1   = push keys
        2   = push values
        1|2 = push keys and values
        XXX use symbolic flag constants at some point?
I might unroll the non-tied hv_iternext() in here at some point - DAPM
*/

void
Perl_hv_pushkv(pTHX_ HV *hv, U32 flags)
{
    HE *entry;
    bool tied = SvRMAGICAL(hv) && (mg_find(MUTABLE_SV(hv), PERL_MAGIC_tied)
#ifdef DYNAMIC_ENV_FETCH  /* might not know number of keys yet */
                                   || mg_find(MUTABLE_SV(hv), PERL_MAGIC_env)
#endif
                                  );
    dSP;

    PERL_ARGS_ASSERT_HV_PUSHKV;
    assert(flags); /* must be pushing at least one of keys and values */

    (void)hv_iterinit(hv);

    if (tied) {
        SSize_t ext = (flags == 3) ? 2 : 1;
        while ((entry = hv_iternext(hv))) {
            EXTEND(SP, ext);
            if (flags & 1)
                PUSHs(hv_iterkeysv(entry));
            if (flags & 2)
                PUSHs(hv_iterval(hv, entry));
        }
    }
    else {
        Size_t nkeys = HvUSEDKEYS(hv);
        SSize_t ext;

        if (!nkeys)
            return;

        /* 2*nkeys() should never be big enough to truncate or wrap */
        assert(nkeys <= (SSize_t_MAX >> 1));
        ext = nkeys * ((flags == 3) ? 2 : 1);

        EXTEND_MORTAL(nkeys);
        EXTEND(SP, ext);

#ifdef PERL_HASH_SWISS_INLINE
        if (HvINLINE(hv)) {
            /* the slots directly, without the HE views */
            const U8 * const ctrl = HvCTRL(hv);
            struct hv_islot * const slots = HvISLOTS(hv);
            U32 i;
            for (i = 0; i <= HvMAX(hv); i++) {
                if (HvISLOT_USED(ctrl, i) && slots[i].val != PLACEHOLDER) {
                    if (flags & 1) {
                        SV * const keysv = S_islot_newsvkey(aTHX_ &slots[i]);
                        SvTEMP_on(keysv);
                        PL_tmps_stack[++PL_tmps_ix] = keysv;
                        PUSHs(keysv);
                    }
                    if (flags & 2)
                        PUSHs(slots[i].val);
                }
            }
            PUTBACK;
            return;
        }
#endif
        while ((entry = hv_iternext(hv))) {
            if (flags & 1) {
                SV *keysv = newSVhek(HeKEY_hek(entry));
                SvTEMP_on(keysv);
                PL_tmps_stack[++PL_tmps_ix] = keysv;
                PUSHs(keysv);
            }
            if (flags & 2) {
                PUSHs(HeVAL(entry));
#if 0
                DEBUG_H(Perl_sv_setpvf(aTHX_ tmpstr, "%lu%%%d=%lu",
			    (unsigned long)HeHASH(entry),
			    (int)HvMAX(hv)+1,
			    (unsigned long)(HeHASH(entry) & HvMAX(hv))));
#endif
            }
        }
    }

    PUTBACK;
}


/*
=for apidoc hv_bucket_ratio

If the hash is tied dispatches through to the SCALAR tied method,
otherwise if the hash contains no keys returns 0, otherwise returns
a mortal sv containing a string specifying the number of used buckets,
followed by a slash, followed by the number of available buckets.

This function is expensive, it must scan all of the buckets
to determine which are used, and the count is NOT cached.
In a large hash this could be a lot of buckets.

=cut
*/

SV *
Perl_hv_bucket_ratio(pTHX_ HV *hv)
{
    SV *sv;

    PERL_ARGS_ASSERT_HV_BUCKET_RATIO;

    if (UNLIKELY(SvRMAGICAL(hv))) {
        MAGIC * const mg = mg_find((const SV *)hv, PERL_MAGIC_tied);
        if (mg)
            return magic_scalarpack(hv, mg);
    }

    if (HvUSEDKEYS((HV *)hv)) {
        sv = sv_newmortal();
        Perl_sv_setpvf(aTHX_ sv, "%ld/%ld",
                (long)HvFILL(hv), (long)HvMAX(hv) + 1);
    }
    else
        sv = SV_ZERO;
    
    return sv;
}

/*
=for apidoc hv_delete

Deletes a key/value pair in the hash.  The value's SV is removed from
the hash, made mortal, and returned to the caller.  The absolute
value of C<klen> is the length of the key.  If C<klen> is negative the
key is assumed to be in UTF-8-encoded Unicode.  The C<flags> value
will normally be zero; if set to C<G_DISCARD> then C<NULL> will be returned.
C<NULL> will also be returned if the key is not found.

=for apidoc hv_delete_ent

Deletes a key/value pair in the hash.  The value SV is removed from the hash,
made mortal, and returned to the caller.  The C<flags> value will normally be
zero; if set to C<G_DISCARD> then C<NULL> will be returned.  C<NULL> will also
be returned if the key is not found.  C<hash> can be a valid precomputed hash
value, or 0 to ask for it to be computed.

=cut
*/

STATIC SV *
S_hv_delete_common(pTHX_ HV *hv, SV *keysv, const char *key, I32 klen,
		   int k_flags, I32 d_flags, U32 hash)
{
    dVAR;
    XPVHV* xhv;
    HE *entry;
#ifdef PERL_HASH_SWISS
    U32 slot;
#else
    HE **oentry;
    HE **first_entry;
#endif
    bool is_utf8 = cBOOL(k_flags & HVhek_UTF8);
    int masked_flags;
    HEK *keysv_hek = NULL;
    U8 mro_changes = 0; /* 1 = isa; 2 = package moved */
    SV *sv;
    GV *gv = NULL;
    HV *stash = NULL;
    int collisions = -1;

    PERL_DTRACE_PROBE_HASH_ENTRY(PERL_DTRACE_HASH_MODE_DELETE, key);
    if (UNLIKELY(SvRMAGICAL(hv))) {
	bool needs_copy;
	bool needs_store;
	hv_magic_check (hv, &needs_copy, &needs_store);

	if (needs_copy) {
	    SV *sv;
	    entry = (HE *) hv_common(hv, keysv, key, klen,
				     k_flags & ~HVhek_FREEKEY,
				     HV_FETCH_LVALUE|HV_DISABLE_UVAR_XKEY,
				     NULL, hash);
	    sv = entry ? HeVAL(entry) : NULL;
	    if (sv) {
		if (SvMAGICAL(sv)) {
		    mg_clear(sv);
		}
		if (!needs_store) {
		    if (mg_find(sv, PERL_MAGIC_tiedelem)) {
			/* No longer an element */
			sv_unmagic(sv, PERL_MAGIC_tiedelem);
			return sv;
		    }
		    return NULL;		/* element cannot be deleted */
		}
#ifdef ENV_IS_CASELESS
		else if (mg_find((const SV *)hv, PERL_MAGIC_env)) {
                    /* XXX This code isn't UTF8 clean. Esp. strupr() */
		    keysv = newSVpvn_flags(key, klen, SVs_TEMP);
		    if (k_flags & HVhek_FREEKEY) {
			Safefree(key);
		    }
		    key = strupr(SvPVX(keysv));
		    is_utf8 = 0;
		    k_flags = 0;
		    hash = 0;
		}
#endif
	    }
	}
    }
    xhv = (XPVHV*)SvANY(hv);
    if (!HvARRAY(hv)) {
        PERL_DTRACE_PROBE_HASH_RETURN(PERL_DTRACE_HASH_MODE_DELETE, key);
	return NULL;
    }

    if (is_utf8 && !(k_flags & HVhek_KEYCANONICAL)) {
	const char * const keysave = key;
        STRLEN len = klen;
	key = (char*)bytes_from_utf8((U8*)key, &len, &is_utf8);
        assert(len <= I32_MAX);
        klen = (I32)len;
        if (is_utf8)
            k_flags |= HVhek_UTF8;
	else
            k_flags &= ~HVhek_UTF8;
        if (key != keysave) {
	    if (k_flags & HVhek_FREEKEY) {
		/* This shouldn't happen if our caller does what we expect,
		   but strictly the API allows it.  */
		Safefree(keysave);
	    }
            k_flags |= HVhek_WASUTF8 | HVhek_FREEKEY;
	}
        HvHASKFLAGS_on(MUTABLE_SV(hv));
    }

    if (keysv && (SvIsCOW_shared_hash(keysv))) {
        if (HvSHAREKEYS(hv)) {
            keysv_hek = SvSHARED_HEK_FROM_PV(SvPVX_const(keysv));
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH SHAREKEYS + shared_hash\tdelete %s{%.*s}\n",
                         HvNAME_get(hv)?HvNAME_get(hv):"",
                         (int)HEK_LEN(keysv_hek), HEK_KEY(keysv_hek)));
        } else {
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH shared_hash\t\tdelete %s{%.*s}\n",
                         HvNAME_get(hv)?HvNAME_get(hv):"",
                         (int)SvCUR(keysv), SvPVX_const(keysv)));
        }
        hash = SvSHARED_HASH(keysv);
    }
    else if (!hash)
        PERL_HASH(hash, key, klen);

    masked_flags = (k_flags & HVhek_MASK);

#ifdef PERL_FLAT_SYMTAB
    if (HvSYMTAB(hv)) {
        entry = S_symtab_fetch(aTHX_ hv, S_symtab_hash(hv, hash),
                               keysv_hek, key, klen, masked_flags);
#  ifdef PERL_HASH_SWISS
        slot = 0;
#  endif
        if (!entry)
            goto not_found;
        goto symtab_found;
    }
#endif
#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv)) {
        /* Inline hashes are no stashes: no mro changes */
        struct hv_islot *s;
        slot = S_islot_find(aTHX_ hv, hash, keysv_hek, key, klen, masked_flags,
                            &collisions, NULL);
        if (slot == HV_SWISS_NOSLOT)
            goto not_found;
        s = &HvISLOTS(hv)[slot];
        if (s->val == PLACEHOLDER) {
            if (k_flags & HVhek_FREEKEY)
                Safefree(key);
            PERL_DTRACE_PROBE_HASH_RETURN(PERL_DTRACE_HASH_MODE_DELETE, key);
            return NULL;
        }
        if (SvREADONLY(hv) && s->val && SvREADONLY(s->val)) {
            hv_notallowed(k_flags, key, klen,
                          "Attempt to delete readonly key '%" SVf "' from"
                          " a restricted hash");
        }
        DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH %6u\t%6u\t%d DEL+ [%u]\t{%.*s}\n",
                              (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv),
                              collisions, (unsigned)slot, (int)klen, key));
        if (k_flags & HVhek_FREEKEY)
            Safefree(key);
        sv = s->val;
        s->val = PLACEHOLDER;
        if (UNLIKELY(SvREADONLY(hv)))
            HvPLACEHOLDERS(hv)++;
        else {
            S_islot_remove(aTHX_ hv, slot);
#ifdef USE_SAFE_HASHITER
            if (SvOOK(hv))
                HvAUX(hv)->xhv_timestamp++;
#endif
            if (--xhv->xhv_keys == 0)
                HvHASKFLAGS_off(hv);
        }
        if (d_flags & G_DISCARD) {
            SvREFCNT_dec(sv);
            sv = NULL;
        }
        else
            sv_2mortal(sv);
        PERL_DTRACE_PROBE_HASH_RETURN(PERL_DTRACE_HASH_MODE_DELETE, key);
        return sv;
    }
#endif
#ifdef PERL_HASH_SWISS
    slot = S_swiss_find(aTHX_ hv, hash, keysv_hek, key, klen, masked_flags,
                        SWISS_FIND_KEY, NULL, &collisions, NULL);
    entry = slot == HV_SWISS_NOSLOT ? NULL : HvARRAY(hv)[slot];
    if (!entry)
        goto not_found;

    for (; entry; entry = NULL) { /* once */
#else
    first_entry = oentry = &HvARRAY(hv)[ HvHASH_INDEX(hash, HvMAX(hv)) ];
    entry = *oentry;

    if (!entry)
        goto not_found;

    if (keysv_hek) {
        /* keysv is actually a HEK in disguise, so we can match just by
         * comparing the HEK pointers in the HE chain. There is a slight
         * caveat: on something like "\x80", which has both plain and utf8
         * representations, perl's hashes do encoding-insensitive lookups,
         * but preserve the encoding of the stored key. Thus a particular
         * key could map to two different HEKs in PL_strtab. We only
         * conclude 'not found' if all the flags are the same; otherwise
         * we fall back to a full search (this should only happen in rare
         * cases).
         */
        int keysv_flags = HEK_FLAGS(keysv_hek);

        for (; entry; oentry = &HeNEXT(entry), entry = *oentry) {
            HEK *hek = HeKEY_hek(entry);
            DEBUG_H(collisions++);
            if (hek == keysv_hek)
                goto found;
            if (HEK_FLAGS(hek) != keysv_flags)
                break; /* need to do full match */
        }
        if (!entry)
            goto not_found;
        /* failed on shortcut - do full search loop */
        oentry = first_entry;
        entry = *oentry;
    }

    for (; entry; oentry = &HeNEXT(entry), entry = *oentry) {
        CHECK_HASH_FLOOD(collisions)
	if (HeHASH(entry) != hash)		/* strings can't be equal */
	    continue;
	if (HeKLEN(entry) != klen)
	    continue;
	if (memNE(HeKEY(entry),key,klen))	/* is this it? */
	    continue;
	if ((HeKFLAGS(entry) ^ masked_flags) & HVhek_UTF8)
	    continue;

      found:
#endif /* PERL_HASH_SWISS */
#ifdef PERL_FLAT_SYMTAB
      symtab_found:
#endif
	if (hv == PL_strtab) {
	    if (k_flags & HVhek_FREEKEY)
		Safefree(key);
	    Perl_croak(aTHX_ S_strtab_error, "delete");
	}

	/* if placeholder is here, it's already been deleted.... */
	if (HeVAL(entry) == PLACEHOLDER) {
	    if (k_flags & HVhek_FREEKEY)
		Safefree(key);
            DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH %6u\t%6u\t%d DELpl\n",
                        (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv), collisions));
            PERL_DTRACE_PROBE_HASH_RETURN(PERL_DTRACE_HASH_MODE_DELETE, key);
	    return NULL;
	}
	if (SvREADONLY(hv) && HeVAL(entry) && SvREADONLY(HeVAL(entry))) {
	    hv_notallowed(k_flags, key, klen,
			    "Attempt to delete readonly key '%" SVf "' from"
			    " a restricted hash");
	}
        if (k_flags & HVhek_FREEKEY)
            Safefree(key);

	/* If this is a stash and the key ends with ::, then someone is 
	 * deleting a package.
	 */
	if (HeVAL(entry) && HvENAME_get(hv)) {
            gv = (GV *)HeVAL(entry);
            if (keysv) {
                STRLEN len;
                key = SvPV(keysv, len);
                klen = len;
            }
            if (((klen > 1 && key[klen-2] == ':' && key[klen-1] == ':')
                 || (klen == 1 && key[0] == ':'))
                && (klen != 6 || hv != PL_defstash || memNEc(key,"main::"))
                && SvTYPE(gv) == SVt_PVGV && (stash = GvHV((GV *)gv))
                && HvENAME_get(stash)) {
                /* A previous version of this code checked that the
                 * GV was still in the symbol table by fetching the
                 * GV with its name. That is not necessary (and
                 * sometimes incorrect), as HvENAME cannot be set
                 * on hv if it is not in the symtab. */
                mro_changes = 2;
                /* Hang on to it for a bit. */
                SvREFCNT_inc_simple_void_NN(sv_2mortal((SV *)gv));
            }
            else if (memEQs(key, klen, "ISA") && GvAV(gv)) {
                AV *isa = GvAV(gv);
                MAGIC *mg = mg_find((SV*)isa, PERL_MAGIC_isa);

                mro_changes = 1;
                if (mg) {
                    if (mg->mg_obj == (SV*)gv) {
                        /* This is the only stash this ISA was used for.
                         * The isaelem magic asserts if there's no
                         * isa magic on the array, so explicitly
                         * remove the magic on both the array and its
                         * elements.  @ISA shouldn't be /too/ large.
                         */
                        SV **svp, **end;
                    strip_magic:
                        svp = AvARRAY(isa);
                        end = svp + (AvFILLp(isa)+1);
                        while (svp < end) {
                            if (*svp)
                                mg_free_type(*svp, PERL_MAGIC_isaelem);
                            ++svp;
                        }
                        mg_free_type((SV*)GvAV(gv), PERL_MAGIC_isa);
                    }
                    else {
                        /* mg_obj is an array of stashes
                           Note that the array doesn't keep a reference
                           count on the stashes.
                        */
                        AV *av = (AV*)mg->mg_obj;
                        SV **svp, **arrayp;
                        SSize_t index;
                        SSize_t items;

                        assert(SvTYPE(mg->mg_obj) == SVt_PVAV);

                        /* remove the stash from the magic array */
                        arrayp = svp = AvARRAY(av);
                        items = AvFILLp(av) + 1;
                        if (items == 1) {
                            assert(*arrayp == (SV *)gv);
                            mg->mg_obj = NULL;
                            /* avoid a double free on the last stash */
                            AvFILLp(av) = -1;
                            /* The magic isn't MGf_REFCOUNTED, so release
                             * the array manually.
                             */
                            SvREFCNT_dec_NN(av);
                            goto strip_magic;
                        }
                        else {
                            while (items--) {
                                if (*svp == (SV*)gv)
                                    break;
                                ++svp;
                            }
                            index = svp - arrayp;
                            assert(index >= 0 && index <= AvFILLp(av));
                            if (index < AvFILLp(av)) {
                                arrayp[index] = arrayp[AvFILLp(av)];
                            }
                            arrayp[AvFILLp(av)] = NULL;
                            --AvFILLp(av);
                        }
                    }
                }
            }
	}

	sv = d_flags & G_DISCARD ? HeVAL(entry) : sv_2mortal(HeVAL(entry));
	HeVAL(entry) = PLACEHOLDER;
#ifdef PERL_FLAT_SYMTAB
        /* deleting a glob of a package */
        if (HvSYMTAB(hv) && HeKLEN(entry) >= 2
            && HeKEY(entry)[HeKLEN(entry)-1] == ':'
            && HeKEY(entry)[HeKLEN(entry)-2] == ':')
            SYMTAB_INVALIDATE;
#endif
	if (sv && isGV_with_GP(sv)) {
	    /* for a static method call bound to it [cperl #458] */
	    if (GvSTASH(sv) == hv)
		GvREMOVED_on(sv);
	    /* deletion of method from stash */
	    if (GvCVu(sv) && HvENAME_get(hv))
		mro_method_changed_in(hv);
	}

	/*
	 * If a restricted hash, rather than really deleting the entry, put
	 * a placeholder there. This marks the key as being "approved", so
	 * we can still access via not-really-existing key without raising
	 * an error.
	 */
	if (UNLIKELY(SvREADONLY(hv)))
	    /* We'll be saving this slot, so the number of allocated keys
	     * doesn't go down, but the number placeholders goes up */
	    HvPLACEHOLDERS(hv)++;
	else {
#ifdef PERL_FLAT_SYMTAB
            if (HvSYMTAB(hv))
                S_symtab_unlink(aTHX_ hv, entry);
            else
#endif
            {
#ifdef PERL_HASH_SWISS
            /* mro_method_changed_in() might have changed the hash */
            if (UNLIKELY(slot > HvMAX(hv) || HvARRAY(hv)[slot] != entry)) {
                collisions = -1; /* a new lookup */
                slot = S_swiss_find(aTHX_ hv, hash, NULL, NULL, 0, 0,
                                    SWISS_FIND_HE, entry, &collisions, NULL);
            }
            assert(slot != HV_SWISS_NOSLOT);
            S_swiss_erase(hv, slot);
#else
	    *oentry = HeNEXT(entry);
#endif
            }
            if (SvOOK(hv)) {
                struct xpvhv_aux *const aux = HvAUX(hv);
#ifdef USE_SAFE_HASHITER
                aux->xhv_timestamp++;
#endif
                if (entry == aux->xhv_eiter)
                    HvLAZYDEL_on(hv);
                else {
                    if (HvLAZYDEL(hv) && entry == HeNEXT(aux->xhv_eiter)) {
                        HeNEXT(aux->xhv_eiter) = HeNEXT(entry);
                    }
                    hv_free_ent(hv, entry);
                }
	    } else {
                hv_free_ent(hv, entry);
	    }
	    xhv->xhv_keys--;
	    if (xhv->xhv_keys == 0)
	        HvHASKFLAGS_off(hv);
	}

	if (d_flags & G_DISCARD) {
	    SvREFCNT_dec(sv);
	    sv = NULL;
	}

	if (mro_changes == 1)
            mro_isa_changed_in(hv);
	else if (mro_changes == 2)
	    mro_package_moved(NULL, stash, gv, 1);

        DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH %6u\t%6u\t%d DEL+\t{%.*s}\n",
                              (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv), collisions,
                              (int)klen, key));
#if defined(DEBUGGING) && !defined(PERL_HASH_SWISS)
        if (DEBUG_H_TEST_ && DEBUG_v_TEST_)
            deb_hechain(*oentry);
        DEBUG_H(S_assert_hechain(aTHX_ *oentry));
#endif
        PERL_DTRACE_PROBE_HASH_RETURN(PERL_DTRACE_HASH_MODE_DELETE, key);
	return sv;
    }

  not_found:
    if (SvREADONLY(hv)) {
	hv_notallowed(k_flags, key, klen,
			"Attempt to delete disallowed key '%" SVf "' from"
			" a restricted hash");
    }

    if (k_flags & HVhek_FREEKEY)
	Safefree(key);
    DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH %6u\t%6u\t%d DEL-\t{%.*s}\n",
                          (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv),
                          collisions, (int)klen, key));
    PERL_DTRACE_PROBE_HASH_RETURN(PERL_DTRACE_HASH_MODE_DELETE, key);
    return NULL;
}


#ifdef PERL_HASH_SWISS

/* Rebuilds the table with newsize slots, a power of 2: reinserts all
   entries by their stored hash, drops the tombstones, and moves the
   aux struct. Allocates the aux struct for large tables as hsplit. */
STATIC void
S_hv_swiss_resize(pTHX_ HV *hv, U32 newsize)
{
    HE ** const olda = HvARRAY(hv);
    const U32 oldmax = HvMAX(hv);
    struct xpvhv_aux * const oaux = SvOOK(hv) ? HvAUX(hv) : NULL;
    const bool do_aux = oaux
        || (hv != PL_strtab && newsize >= PERL_HV_ALLOC_AUX_SIZE);
    const U32 newmax = newsize - 1;
    char *a;
    U8 *ctrl;
    U32 i;

    PERL_ARGS_ASSERT_HV_SWISS_RESIZE;
    assert(newsize >= PERL_HASH_DEFAULT_HvMAX + 1);
    assert(!(newsize & newmax));
    assert(HvTOTALKEYS(hv) <= HV_SWISS_MAXLOAD(newsize));

    PL_nomemok = TRUE;
    Newxz(a, HV_ARRAY_ALLOC_BYTES(hv, newsize)
          + (do_aux ? sizeof(struct xpvhv_aux) : 0), char);
    PL_nomemok = FALSE;
    if (!a)
        return;
    DEBUG_H(PerlIO_printf(Perl_debug_log,
                "HASH resize %u\t%6u => %u (%u deleted)\t%s\n",
                (unsigned)HvTOTALKEYS(hv), (unsigned)oldmax, (unsigned)newmax,
                (unsigned)HvDELETED(hv),
                HvNAME_get(hv) ? HvNAME_get(hv) : ""));
    HvARRAY(hv) = (HE**)a;
    HvMAX(hv) = newmax;
    ctrl = HvCTRL(hv);
#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv)) {
        const struct hv_islot * const os = (const struct hv_islot *)olda;
        struct hv_islot * const ns = (struct hv_islot *)a;
        const U8 * const octrl = (const U8 *)(os + oldmax + 1)
                                 + sizeof(struct xpvhv_swiss);
        for (i = 0; i <= oldmax; i++) {
            if (HvISLOT_USED(octrl, i)) {
                const U32 hash = os[i].hash;
                const U32 j = S_swiss_find_free(ctrl, hash, newmax);
                S_swiss_set_ctrl(ctrl, j, newmax, HV_SWISS_H2(hash));
                ns[j] = os[i];
            }
        }
    }
    else
#endif
    if (HvTOTALKEYS(hv)) {
        HE * const eiter = oaux ? oaux->xhv_eiter : NULL;
        const bool is_strtab = hv == PL_strtab;
        for (i = 0; i <= oldmax; i++) {
            HE * const entry = olda[i];
            /* HeHASH reads the HE and then its HEK, two cache misses
               in a large table: prefetch both ahead */
            if (LIKELY(i + 2 * HV_SWISS_AHEAD <= oldmax)) {
                const HE * const ahead = olda[i + HV_SWISS_AHEAD];
                CACHE_PREFETCH(olda[i + 2 * HV_SWISS_AHEAD], 0, 1);
                if (ahead)
                    CACHE_PREFETCH(HeKEY_hek(ahead), 0, 1);
            }
            if (entry) {
                const U32 hash = HeHASH(entry);
                const U32 j = S_swiss_find_free(ctrl, hash, newmax);
                S_swiss_set_ctrl(ctrl, j, newmax, HV_SWISS_H2(hash));
                ((HE**)a)[j] = entry;
                if (is_strtab)
                    HE_SHARED_SLOT(entry) = j;
                /* continue each() at the new slot */
                if (entry == eiter)
                    oaux->xhv_riter = j;
            }
        }
    }
    if (do_aux) {
        struct xpvhv_aux * const dest = HvAUX(hv);
        if (oaux)
            Copy(oaux, dest, 1, struct xpvhv_aux);
        else {
            (void)hv_auxinit_internal(dest);
            SvOOK_on(hv);
        }
#ifdef PERL_HASH_RANDOMIZE_KEYS
        dest->xhv_rand = (U32)PL_hash_rand_bits;
#endif
#ifdef USE_SAFE_HASHITER
        dest->xhv_timestamp++;
#endif
    }
#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv)) {
        /* move the views to the new slots, each() continues there */
        if (oaux) {
            struct xpvhv_aux * const dest = HvAUX(hv);
            S_hv_aux_moved(dest, oaux);
            if (dest->xhv_eiter == &dest->xhv_view.he) {
                const U32 j = S_hv_view_moved(aTHX_ hv, &dest->xhv_view,
                                              olda, oldmax + 1);
                if (j != HV_SWISS_NOSLOT)
                    dest->xhv_riter = j;
            }
        }
        if (PL_hv_views) {
            for (i = 0; i < HV_VIEWS; i++)
                (void)S_hv_view_moved(aTHX_ hv, &PL_hv_views[i],
                                      olda, oldmax + 1);
        }
    }
#endif
    Safefree(olda);
}

/* Drops the tombstones in place, without a new table, as
   DropDeletesWithoutResize of abseil: all used slots are marked as
   deleted, i.e. to be rehashed, all others as empty. Then each marked
   entry stays if the first free slot on its probe sequence is in the
   same probed group, moves to it if that is empty, or is swapped with
   the marked entry there, which is rehashed next. */
STATIC void
S_hv_swiss_rehash(pTHX_ HV *hv)
{
    const U32 mask = HvMAX(hv);
    U8 * const ctrl = HvCTRL(hv);
    struct xpvhv_aux * const aux = SvOOK(hv) ? HvAUX(hv) : NULL;
    U32 i;
#ifdef PERL_HASH_SWISS_INLINE
    /* the slots of the views into this table: the iterator, the global ones */
    const bool is_inline = HvINLINE(hv);
    struct hv_islot * const islots = HvISLOTS(hv);
    struct hv_view *views[HV_VIEWS + 1];
    U32 vslot[HV_VIEWS + 1], vold[HV_VIEWS + 1];
    U32 nviews = 0;
#endif
    HE ** const slots = HvARRAY(hv);

    PERL_ARGS_ASSERT_HV_SWISS_REHASH;
    DEBUG_H(PerlIO_printf(Perl_debug_log,
                "HASH rehash %u\t%6u (%u deleted)\t%s\n",
                (unsigned)HvTOTALKEYS(hv), (unsigned)mask,
                (unsigned)HvDELETED(hv),
                HvNAME_get(hv) ? HvNAME_get(hv) : ""));
#ifdef PERL_HASH_SWISS_INLINE
    if (is_inline) {
        for (i = 0; i <= HV_VIEWS; i++) {
            struct hv_view * const v = i < HV_VIEWS
                ? (PL_hv_views ? &PL_hv_views[i] : NULL)
                : (aux ? &aux->xhv_view : NULL);
            if (v && HV_VIEW_IN(v, islots, mask + 1)) {
                const U32 s = (U32)((const struct hv_islot *)v->he.hent_next
                                    - islots);
                if (HvISLOT_USED(ctrl, s)) {
                    views[nviews] = v;
                    vold[nviews] = vslot[nviews] = s;
                    nviews++;
                }
                else
                    HV_VIEW_CLEAR(v);
            }
        }
    }
#endif
    for (i = 0; i <= mask; i++)
        ctrl[i] = (ctrl[i] & HV_SWISS_FULL) ? HV_SWISS_DELETED : HV_SWISS_EMPTY;
    for (i = 0; i < HV_SWISS_GROUP - 1; i++)
        ctrl[mask + 1 + i] = ctrl[i & mask];
    for (i = 0; i <= mask; i++) {
#ifdef PERL_HASH_SWISS_INLINE
        if (!is_inline)
#endif
        if (LIKELY(i + 2 * HV_SWISS_AHEAD <= mask)) {
            /* the HE and its HEK for HeHASH, as in hv_swiss_resize */
            const HE * const ahead = slots[i + HV_SWISS_AHEAD];
            CACHE_PREFETCH(slots[i + 2 * HV_SWISS_AHEAD], 0, 1);
            if (ahead)
                CACHE_PREFETCH(HeKEY_hek(ahead), 0, 1);
        }
        while (ctrl[i] == HV_SWISS_DELETED) {
#ifdef PERL_HASH_SWISS_INLINE
            const U32 hash = is_inline ? islots[i].hash : HeHASH(slots[i]);
#else
            const U32 hash = HeHASH(slots[i]);
#endif
            const U32 pos = HV_SWISS_H1(hash) & mask;
            const U32 j = S_swiss_find_free(ctrl, hash, mask);
            const U8 cj = ctrl[j];
            if (((j - pos) & mask) / HV_SWISS_GROUP
                == ((i - pos) & mask) / HV_SWISS_GROUP) {
                S_swiss_set_ctrl(ctrl, i, mask, HV_SWISS_H2(hash));
                break;
            }
            S_swiss_set_ctrl(ctrl, j, mask, HV_SWISS_H2(hash));
            if (cj == HV_SWISS_EMPTY)
                S_swiss_set_ctrl(ctrl, i, mask, HV_SWISS_EMPTY);
#ifdef PERL_HASH_SWISS_INLINE
            if (is_inline) {
                const struct hv_islot tmp = islots[j];
                U32 v;
                islots[j] = islots[i];
                if (cj == HV_SWISS_EMPTY)
                    islots[i].val = NULL;
                else
                    islots[i] = tmp;
                for (v = 0; v < nviews; v++) {
                    if (vslot[v] == i)
                        vslot[v] = j;
                    else if (vslot[v] == j)
                        vslot[v] = i;
                }
            }
            else
#endif
            {
                HE * const tmp = slots[j]; /* NULL if empty */
                slots[j] = slots[i];
                slots[i] = tmp;
                if (hv == PL_strtab) {
                    HE_SHARED_SLOT(slots[j]) = j;
                    if (tmp)
                        HE_SHARED_SLOT(tmp) = i;
                }
            }
        }
    }
    HvDELETED(hv) = 0;
    if (aux) {
#ifdef PERL_HASH_SWISS_INLINE
        if (!is_inline)
#endif
        if (aux->xhv_eiter && !HvLAZYDEL(hv)) {
            /* continue each() at the new slot */
            int collisions = -1;
            const U32 j = S_swiss_find(aTHX_ hv, HeHASH(aux->xhv_eiter), NULL,
                                       NULL, 0, 0, SWISS_FIND_HE,
                                       aux->xhv_eiter, &collisions, NULL);
            if (j != HV_SWISS_NOSLOT)
                aux->xhv_riter = j;
        }
#ifdef PERL_HASH_RANDOMIZE_KEYS
        aux->xhv_rand = (U32)PL_hash_rand_bits;
#endif
#ifdef USE_SAFE_HASHITER
        aux->xhv_timestamp++;
#endif
    }
#ifdef PERL_HASH_SWISS_INLINE
    for (i = 0; i < nviews; i++) {
        if (vslot[i] != vold[i]) {
            (void)hv_view_set(views[i], &islots[vslot[i]]);
            if (aux && aux->xhv_eiter == &views[i]->he)
                aux->xhv_riter = vslot[i];
        }
    }
#endif
}

/* Makes room for one more key: if the used slots would exceed the max.
   load, first clears the placeholders of an unrestricted hash, then
   drops the tombstones in place when the table has many, else rebuilds
   it at the double size. */
STATIC void
S_hv_swiss_reserve(pTHX_ HV *hv)
{
    const U32 size = HvMAX(hv) + 1;
    U32 items;

    PERL_ARGS_ASSERT_HV_SWISS_RESERVE;

    if (LIKELY(HvTOTALKEYS(hv) + HvDELETED(hv) < HV_SWISS_MAXLOAD(size)))
        return;
    items = HvPLACEHOLDERS_get(hv);
    if (items && !SvREADONLY(hv)) {
        /* see the comment in the DO_HSPLIT case of the chained hv_common */
        clear_placeholders(hv, items);
        if (HvTOTALKEYS(hv) + HvDELETED(hv) < HV_SWISS_MAXLOAD(size))
            return;
    }
    if ((U64)HvTOTALKEYS(hv) * 32 <= (U64)size * 25)
        hv_swiss_rehash(hv);
    else {
        if (UNLIKELY(size > (U32_MAX >> 2) + 1))
            Perl_croak(aTHX_ "Too many elements");
        hv_swiss_resize(hv, size * 2);
    }
}

/* The number of groups probed before the group with the entry in
   this slot was reached, 0 for the first group. For Devel::Peek. */
U32
Perl_hv_swiss_dist(pTHX_ const HV *hv, U32 slot)
{
    const U32 mask = HvMAX(hv);
    U32 hash, pos, step = 0, dist = 0;

    PERL_ARGS_ASSERT_HV_SWISS_DIST;
    PERL_UNUSED_CONTEXT;
    assert(HvCTRL(hv)[slot] & HV_SWISS_FULL);

#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv))
        hash = HvISLOTS(hv)[slot].hash;
    else
#endif
        hash = HeHASH(HvARRAY(hv)[slot]);
    pos = HV_SWISS_H1(hash) & mask;
    /* the first group with the slot, as the slot is in a group
       probed by S_swiss_find, there is no empty slot before it. */
    while (((slot - pos) & mask) >= HV_SWISS_GROUP) {
        step += HV_SWISS_GROUP;
        pos = (pos + step) & mask;
        dist++;
    }
    return dist;
}

#else /* !PERL_HASH_SWISS */

STATIC void
S_hsplit_move_aux(pTHX_ HV *hv, U32 const oldsize, U32 newsize)
{
    const HE** a = (const HE**)HvARRAY(hv);
    struct xpvhv_aux *const dest = (struct xpvhv_aux*) &a[newsize];
    PERL_ARGS_ASSERT_HSPLIT_MOVE_AUX;

    if (SvOOK(hv)) {
        /* copy the old one over. */
        Move(&a[oldsize], dest, 1, struct xpvhv_aux);
        /* we reset the iterator's xhv_rand as well, so they get a totally new ordering */
#ifdef PERL_HASH_RANDOMIZE_KEYS
        dest->xhv_rand = (U32)PL_hash_rand_bits;
#endif
#ifdef USE_SAFE_HASHITER
            dest->xhv_timestamp++;
#endif
    } else {
        /* no existing aux structure, but we allocated space for one
         * so initialize it properly. This unrolls hv_auxinit() a bit,
         * since we have to do the realloc anyway. */
        /* first we set the iterator's xhv_rand so it can be copied into lastrand below */
#ifdef PERL_HASH_RANDOMIZE_KEYS
        dest->xhv_rand = (U32)PL_hash_rand_bits;
#endif
        /* this is the "non realloc" part of the hv_auxinit() */
        (void)hv_auxinit_internal(dest);
#ifdef USE_SAFE_HASHITER
            dest->xhv_timestamp++;
#endif
        /* Turn on the OOK flag */
        SvOOK_on(hv);
    }
}
#endif /* PERL_HASH_SWISS */


STATIC void
S_hsplit(pTHX_ HV *hv, U32 const oldsize, U32 newsize)
{
#ifdef PERL_HASH_SWISS
    PERL_ARGS_ASSERT_HSPLIT;
    PERL_UNUSED_ARG(oldsize);
    hv_swiss_resize(hv, newsize);
}
#else
    U32 i, newmax;
    char *a = (char*) HvARRAY(hv);
    HE **aep;

    bool do_aux= (
        /* already have an HvAUX(hv) so we have to move it */
        SvOOK(hv) ||
        /* no HvAUX() but array we are going to allocate is large enough
         * there is no point in saving the space for the iterator, and
         * speeds up later traversals. */
        ( ( hv != PL_strtab ) && ( newsize >= PERL_HV_ALLOC_AUX_SIZE ) )
    );

    PERL_ARGS_ASSERT_HSPLIT;

    if (LIKELY(newsize > oldsize)) {
        PL_nomemok = TRUE;
        Renew(a, PERL_HV_ARRAY_ALLOC_BYTES(newsize)
              + (do_aux ? sizeof(struct xpvhv_aux) : 0), char);
        PL_nomemok = FALSE;
    }
    if (!a) {
      return;
    }

#ifdef PERL_HASH_RANDOMIZE_KEYS
    /* the idea of this is that we create a "random" value by hashing the address of
     * the array, we then use the low bit to decide if we insert at the top, or insert
     * second from top. After each such insert we rotate the hashed value. So we can
     * use the same hashed value over and over, and in normal build environments use
     * very few ops to do so. ROTL32() should produce a single machine operation. */
    if (PL_HASH_RAND_BITS_ENABLED) {
        if (PL_HASH_RAND_BITS_ENABLED == 1)
            PL_hash_rand_bits += ptr_hash((PTRV)a);
        PL_hash_rand_bits = ROTL_UV(PL_hash_rand_bits,1);
    }
#endif
    newmax = newsize == U32_MAX ? newsize : newsize - 1;
    HvARRAY(hv) = (HE**) a;
    HvMAX(hv) = newmax;
    if (LIKELY(newsize > oldsize)) {
        /* on grow before we zero the newly added memory, we
         * need to deal with the aux struct that may be there
         * or have been allocated by us */
        if (do_aux) /* move to realloced right */
            hsplit_move_aux(hv, oldsize, newsize);
        /* now we can safely clear the second half */
        Zero(&a[oldsize * sizeof(HE*)], (newsize-oldsize) * sizeof(HE*), char);
    }

    if (!HvTOTALKEYS(hv))       /* skip rest if no entries */
        return;

    aep = (HE**)a;
    for (i=0; i < oldsize; i++) {
	HE **oentry = aep + i;
	HE *entry = aep[i];

	while (entry) {				/* non-existent */
            U32 j = (HeHASH(entry) & newmax);
#ifdef DEBUGGING
            if (DEBUG_H_TEST_ && DEBUG_v_TEST_) {
                PerlIO_printf(Perl_debug_log, "HASH split %u->%u\n",(unsigned)i,(unsigned)j);
                deb_hechain(aep[i]);
            }
#endif
	    if (j != i) {
		*oentry = HeNEXT(entry);
#ifdef PERL_HASH_RANDOMIZE_KEYS
                /* if the target cell is empty or PL_HASH_RAND_BITS_ENABLED is false
                 * insert to top, otherwise rotate the bucket rand 1 bit,
                 * and use the new low bit to decide if we insert at top,
                 * or next from top. IOW, we only rotate on a collision.*/
                if (aep[j] && PL_HASH_RAND_BITS_ENABLED) {
                    PL_hash_rand_bits+= ROTL32(HeHASH(entry), 17);
                    PL_hash_rand_bits= ROTL_UV(PL_hash_rand_bits,1);
                    if (PL_hash_rand_bits & 1) {
                        HeNEXT(entry)= HeNEXT(aep[j]);
                        HeNEXT(aep[j])= entry;
                    } else {
                        /* Note, this is structured in such a way as the optimizer
                        * should eliminate the duplicated code here and below without
                        * us needing to explicitly use a goto. */
                        HeNEXT(entry) = aep[j];
                        aep[j] = entry;
                    }
                } else
#endif
                {
                    /* see comment above about duplicated code */
                    HeNEXT(entry) = aep[j];
                    aep[j] = entry;
                }
	    }
	    else {
		oentry = &HeNEXT(entry);
	    }
#ifdef DEBUGGING
            if (DEBUG_H_TEST_ && DEBUG_v_TEST_) {
                if (*oentry)
                    deb_hechain(*oentry);
                if (i!=j)
                    deb_hechain(aep[j]);
            }
#endif
	    entry = *oentry;
	}
    }
    if (UNLIKELY(newsize < oldsize)) { /* shrinked */
        if (do_aux) /* move to left */
            hsplit_move_aux(hv, oldsize, newsize);
        /* make it smaller */
        Renew(a, PERL_HV_ARRAY_ALLOC_BYTES(newsize)
              + (do_aux ? sizeof(struct xpvhv_aux) : 0), char);
        HvARRAY(hv) = (HE**) a;
    }
}
#endif /* PERL_HASH_SWISS */

/*
=for apidoc hv_study

Optimizes the internal structure of a hash.
Clears placeholders, shrinks it, and later for a readonly hash possibly
re-arrange to a perfect hash.

=cut
*/
void
Perl_hv_study(pTHX_ HV *hv)
{
    U32 oldsize, oldkeys, deleted;
    PERL_ARGS_ASSERT_HV_STUDY;

    oldsize = HvMAX(hv) + 1;
    oldkeys = HvTOTALKEYS(hv);
    deleted = HvPLACEHOLDERS_get(hv);
    DEBUG_H(PerlIO_printf(Perl_debug_log,
                          "HASH study %u\t%6u\t%6u\t%6u \t%s\n",
                          (unsigned)oldkeys,
                          (unsigned)oldsize-1,
                          (unsigned)HvFILL(hv),
                          (unsigned)deleted,
                          HvNAME_get(hv)?HvNAME_get(hv):""));
    if (UNLIKELY(deleted)) { /* clear */
	clear_placeholders(hv, deleted);
    }
#ifdef TEST_POWER2
    test_power2();
#endif
#ifdef PERL_HASH_SWISS
    /* shrink, and drop the tombstones */
    if (HvARRAY(hv)) {
        U32 newsize = oldsize;
        oldkeys = HvTOTALKEYS(hv);
        if (oldsize >= 16 && oldkeys < (oldsize >> 1)) {
            newsize = oldkeys > PERL_HASH_DEFAULT_HvMAX + 1
                ? S_ceil_to_power2(oldkeys) : PERL_HASH_DEFAULT_HvMAX + 1;
            if (oldkeys > HV_SWISS_MAXLOAD(newsize))
                newsize <<= 1;
        }
        if (newsize < oldsize || HvDELETED(hv))
            hsplit(hv, oldsize, newsize);
        DEBUG_H(PerlIO_printf(Perl_debug_log,
                          "HASH study %u\t%6u\t%6u\t%6u \t%s\n",
                          (unsigned)oldkeys,
                          (unsigned)HvMAX(hv),
                          (unsigned)HvFILL(hv),
                          0,
                          HvNAME_get(hv)?HvNAME_get(hv):""));
    }
#else
    if (oldsize >= 16 && oldkeys < (oldsize >> 1)) { /* shrink */
        U32 newsize = S_ceil_to_power2(oldkeys);
#if HV_FILL_RATE < 100
        if (((U32)(oldkeys * 100) >> CTZ(newsize)) >= HV_FILL_RATE)
            newsize = newsize << 1;
#endif
        if (LIKELY(oldsize > newsize))
            hsplit(hv, oldsize, newsize);
        DEBUG_H(PerlIO_printf(Perl_debug_log,
                          "HASH study %u\t%6u\t%6u\t%6u \t%s\n",
                          (unsigned)oldkeys,
                          (unsigned)HvMAX(hv),
                          (unsigned)HvFILL(hv),
                          0,
                          HvNAME_get(hv)?HvNAME_get(hv):""));
    }
#endif
    /* for a readonly hash possibly re-arrange to perfect hash */
}

void
Perl_hv_ksplit(pTHX_ HV *hv, U32 newmax)
{
    XPVHV* xhv = (XPVHV*)SvANY(hv);
    const U32 oldsize = xhv->xhv_max + 1;
    U32 newsize;
    char *a;

    PERL_ARGS_ASSERT_HV_KSPLIT;

    newsize = newmax;
    if (newmax <= oldsize || HvSYMTAB(hv)) /* a virtual stash has a list */
	return;
#ifdef PERL_HASH_SWISS
    /* newmax slots, as documented for keys(%hash) = n */
    if (UNLIKELY(newmax > (U32_MAX >> 1) + 1))
        Perl_croak(aTHX_ "Too many elements");
    newsize = S_ceil_to_power2(newsize);
#else
    newsize = S_ceil_to_power2(newsize);
    if (newsize < newmax)
	newsize = U32_MAX;	/* overflow detection */
#endif

    a = (char *) HvARRAY(hv);
    if (a) {
        DEBUG_H(PerlIO_printf(Perl_debug_log,
                    "HASH ksplit %u\t%6u => %u(%u)\t%s\n",
                    (unsigned)XHvTOTALKEYS(xhv), (unsigned)xhv->xhv_max,
                    (unsigned)newsize-1, (unsigned)newmax,
                    HvNAME_get(hv)?HvNAME_get(hv):""));
        hsplit(hv, oldsize, newsize);
    } else {
        Newxz(a, HV_ARRAY_ALLOC_BYTES(hv, newsize), char);
        xhv->xhv_max = (newsize == U32_MAX) ? newsize : newsize-1;
        HvARRAY(hv) = (HE **) a;
    }
}

/* IMO this should also handle cases where hv_max is smaller than hv_keys
 * as tied hashes could play silly buggers and mess us around. We will
 * do the right thing during hv_store() afterwards, but still - Yves */
#define HV_SET_MAX_ADJUSTED_FOR_KEYS(hv,hv_max,hv_keys) STMT_START {\
    /* Can we use fewer buckets? (hv_max is always 2^n-1) */        \
    if (hv_max < PERL_HASH_DEFAULT_HvMAX) {                         \
        hv_max = PERL_HASH_DEFAULT_HvMAX;                           \
    } else {                                                        \
        while (hv_max > PERL_HASH_DEFAULT_HvMAX && hv_max + 1 >= hv_keys * 2) \
            hv_max = hv_max / 2;                                    \
    }                                                               \
    HvMAX(hv) = hv_max;                                             \
} STMT_END


HV *
Perl_newHVhv(pTHX_ HV *ohv)
{
    dVAR;
    HV * const hv = newHV();
    U32 hv_max;

    if (!ohv || (!HvTOTALKEYS(ohv) && !SvMAGICAL((const SV *)ohv)))
	return hv;
    hv_max = HvMAX(ohv);

#ifdef PERL_HASH_SWISS_INLINE
    if (!SvMAGICAL((const SV *)ohv) && HvINLINE(ohv) && HvINLINE(hv)) {
	/* copy the slots and the control bytes */
	U32 i;
	const bool shared = !!HvSHAREKEYS(ohv);
	const struct hv_islot * const os = HvISLOTS(ohv);
	const U8 * const octrl = HvCTRL(ohv);
	struct hv_islot *ns;
	char *a;
	Newx(a, HV_ARRAY_ALLOC_BYTES(ohv, hv_max+1), char);
	ns = (struct hv_islot *)a;
	Copy(HvSWISS(ohv), (char*)(ns + hv_max + 1),
	     HV_SWISS_CTRL_BYTES(hv_max), char);
	for (i = 0; i <= hv_max; i++) {
	    if (HvISLOT_USED(octrl, i)) {
		SV * const val = os[i].val;
		ns[i] = os[i];
		ns[i].val = !val || SvIMMORTAL(val) ? val : newSVsv(val);
		if (os[i].klen == HV_ISLOT_HEK) {
		    const HEK * const hek = os[i].k.hek;
		    ns[i].k.hek = shared
			? share_hek_flags(HEK_KEY(hek), HEK_LEN(hek),
					  HEK_HASH(hek), HEK_FLAGS(hek))
			: save_hek_flags(HEK_KEY(hek), HEK_LEN(hek),
					 HEK_HASH(hek), HEK_FLAGS(hek));
		}
	    }
	}
	HvMAX(hv) = hv_max;
	HvTOTALKEYS(hv) = HvTOTALKEYS(ohv);
	HvARRAY(hv) = (HE**)a;
    } else
#endif
    if (!SvMAGICAL((const SV *)ohv) && !HvINLINE(ohv) && !HvINLINE(hv)
        && !HvSYMTAB(ohv)) {
	/* It's an ordinary hash, so copy it fast. AMS 20010804 */
	U32 i;
	const bool shared = !!HvSHAREKEYS(ohv);
	HE **ents, ** const oents = (HE **)HvARRAY(ohv);
	char *a;
	Newx(a, PERL_HV_ARRAY_ALLOC_BYTES(hv_max+1), char);
	ents = (HE**)a;
#ifdef PERL_HASH_SWISS
	/* same slots, so the same control bytes and tombstones */
	Copy(&oents[hv_max+1], &ents[hv_max+1], HV_SWISS_CTRL_BYTES(hv_max), char);
#endif

	/* In each bucket... */
	for (i = 0; i <= hv_max; i++) {
	    HE *prev = NULL;
	    HE *oent = oents[i];

	    if (!oent) {
		ents[i] = NULL;
		continue;
	    }

	    /* Copy the linked list of entries. */
	    for (; oent; oent = HeNEXT(oent)) {
		const HEK *hek = HeKEY_hek(oent);
		HE * const ent = new_HE();
		SV * const val = HeVAL(oent);

		HeVAL(ent) = SvIMMORTAL(val) ? val : newSVsv(val);
		HeKEY_hek(ent) = shared
                    ? share_hek_flags(HEK_KEY(hek), HEK_LEN(hek), HEK_HASH(hek), HEK_FLAGS(hek))
                    :  save_hek_flags(HEK_KEY(hek), HEK_LEN(hek), HEK_HASH(hek), HEK_FLAGS(hek));
		if (prev)
		    HeNEXT(prev) = ent;
		else
		    ents[i] = ent;
		prev = ent;
		HeNEXT(ent) = NULL;
	    }
	}

	HvMAX(hv)   = hv_max;
	HvTOTALKEYS(hv)  = HvTOTALKEYS(ohv);
	HvARRAY(hv) = ents;
    } /* not magical */
    else {
	/* Iterate over ohv, copying keys and values one at a time. */
	HE *entry;
	const U32 riter = HvRITER_get(ohv);
	HE * const eiter = HvEITER_get(ohv);
        U32 hv_keys = HvTOTALKEYS(ohv);

        HV_SET_MAX_ADJUSTED_FOR_KEYS(hv,hv_max,hv_keys);

	(void)hv_iterinit(ohv);
	while ((entry = hv_iternext_flags(ohv, 0))) {
	    SV *val = hv_iterval(ohv, entry);
	    SV * const keysv = HeSVKEY(entry);
	    val = SvIMMORTAL(val) ? val : newSVsv(val);
	    if (keysv)
		(void)hv_store_ent(hv, keysv, val, 0);
	    else
	        (void)hv_store_flags(hv, HeKEY(entry), HeKLEN(entry), val,
				 HeHASH(entry), HeKFLAGS(entry));
	}
	HvRITER_set(ohv, riter);
	HvEITER_set(ohv, eiter);
    }

    return hv;
}

/*
=for apidoc Am|HV *|hv_copy_hints_hv|HV *ohv

A specialised version of L</newHVhv> for copying C<%^H>.  C<ohv> must be
a pointer to a hash (which may have C<%^H> magic, but should be generally
non-magical), or C<NULL> (interpreted as an empty hash).  The content
of C<ohv> is copied to a new hash, which has the C<%^H>-specific magic
added to it.  A pointer to the new hash is returned.

=cut
*/

HV *
Perl_hv_copy_hints_hv(pTHX_ HV *const ohv)
{
    HV * const hv = newHV();

    if (ohv) {
	U32 hv_max = HvMAX(ohv);
        U32 hv_keys = HvTOTALKEYS(ohv);
	HE *entry;
	const U32 riter = HvRITER_get(ohv);
	HE * const eiter = HvEITER_get(ohv);

	ENTER;
	SAVEFREESV(hv);

        HV_SET_MAX_ADJUSTED_FOR_KEYS(hv,hv_max,hv_keys);

	(void)hv_iterinit(ohv);
	while ((entry = hv_iternext_flags(ohv, 0))) {
	    SV *const sv = newSVsv(hv_iterval(ohv,entry));
	    SV *heksv = HeSVKEY(entry);
	    if (!heksv && sv) heksv = newSVhek(HeKEY_hek(entry));
	    if (sv) sv_magic(sv, NULL, PERL_MAGIC_hintselem,
		     (char *)heksv, HEf_SVKEY);
	    if (heksv == HeSVKEY(entry))
		(void)hv_store_ent(hv, heksv, sv, 0);
	    else {
		(void)hv_common(hv, heksv, HeKEY(entry), HeKLEN(entry),
				 HeKFLAGS(entry), HV_FETCH_ISSTORE|HV_FETCH_JUST_SV, sv, HeHASH(entry));
		SvREFCNT_dec_NN(heksv);
	    }
	}
	HvRITER_set(ohv, riter);
	HvEITER_set(ohv, eiter);

	SvREFCNT_inc_simple_void_NN(hv);
	LEAVE;
    }
    hv_magic(hv, NULL, PERL_MAGIC_hints);
    return hv;
}
#undef HV_SET_MAX_ADJUSTED_FOR_KEYS

/* like hv_free_ent, but returns the SV rather than freeing it */
STATIC SV*
S_hv_free_ent_ret(pTHX_ HV *hv, HE *entry)
{
    SV *val;
    const HEK* hek = HeKEY_hek(entry);

    PERL_ARGS_ASSERT_HV_FREE_ENT_RET;

#ifdef PERL_FLAT_SYMTAB
    /* mostly already unlinked and removed */
    if (HvSYMTAB(hv))
        S_symtab_unindex(aTHX_ hv, entry);
#endif
    val = HeVAL(entry);
    if (HeKLEN(entry) == HEf_SVKEY) {
	SvREFCNT_dec(*(SV**)HEK_KEY(hek));
	Safefree(hek);
    }
    else if (HvSHAREKEYS(hv)
#ifdef NODEFAULT_SHAREKEYS
             || !HEK_UNSHARED(hek)
#endif
             ) {
        unshare_hek(hek);
    }
    else if (!HEK_STATIC(hek))
	Safefree(hek);

    del_HE(entry);
    return val;
}


void
Perl_hv_free_ent(pTHX_ HV *hv, HE *entry)
{
    SV *val;

    PERL_ARGS_ASSERT_HV_FREE_ENT;

    if (!entry)
	return;
#ifdef PERL_HASH_SWISS_INLINE
    /* An HE view of an inline slot: frees the key of a deleted
       current entry of the iterator, see hv_iternext */
    if (S_hv_is_view(aTHX_ hv, entry)) {
        if (SvOOK(hv) && entry == &HvAUX(hv)->xhv_view.he)
            S_hv_view_lazyfree(aTHX_ &HvAUX(hv)->xhv_view);
        return;
    }
#endif
    val = hv_free_ent_ret(hv, entry);
    SvREFCNT_dec(val);
}


void
Perl_hv_delayfree_ent(pTHX_ HV *hv, HE *entry)
{
    PERL_ARGS_ASSERT_HV_DELAYFREE_ENT;

    if (!entry)
	return;
#ifdef PERL_HASH_SWISS_INLINE
    if (S_hv_is_view(aTHX_ hv, entry)) {
        hv_free_ent(hv, entry);
        return;
    }
#endif
    /* SvREFCNT_inc to counter the SvREFCNT_dec in hv_free_ent  */
    sv_2mortal(SvREFCNT_inc(HeVAL(entry)));	/* free between statements */
    if (HeKLEN(entry) == HEf_SVKEY) {
	sv_2mortal(SvREFCNT_inc(HeKEY_sv(entry)));
    }
    hv_free_ent(hv, entry);
}

/*
=for apidoc hv_clear

Frees the all the elements of a hash, leaving it empty.
The XS equivalent of C<%hash = ()>.  See also L</hv_undef>.

See L</av_clear> for a note about the hash possibly being invalid on
return.

=cut
*/

void
Perl_hv_clear(pTHX_ HV *hv)
{
    dVAR;
    SSize_t orig_ix;

    XPVHV* xhv;
    if (!hv)
	return;

    DEBUG_A(Perl_hv_assert(aTHX_ hv));

    xhv = (XPVHV*)SvANY(hv);

    /* avoid hv being freed when calling destructors below */
    EXTEND_MORTAL(1);
    PL_tmps_stack[++PL_tmps_ix] = SvREFCNT_inc_simple_NN(hv);
    orig_ix = PL_tmps_ix;
#ifdef PERL_HASH_SWISS_INLINE
    if (SvREADONLY(hv) && HvARRAY(hv) != NULL && HvINLINE(hv)) {
	/* restricted hash: convert all keys to placeholders */
	U32 i;
	for (i = 0; i <= xhv->xhv_max; i++) {
	    struct hv_islot * const s = &HvISLOTS(hv)[i];
	    SV * const val = s->val;
	    if (HvISLOT_USED(HvCTRL(hv), i) && val != PLACEHOLDER) {
		if (val && SvREADONLY(val)) {
		    SV * const keysv = sv_2mortal(S_islot_newsvkey(aTHX_ s));
		    Perl_croak_nocontext(
			"Attempt to delete readonly key '%" SVf "' from a restricted hash",
			(void*)keysv);
		}
		s->val = PLACEHOLDER;
		HvPLACEHOLDERS(hv)++;
		SvREFCNT_dec(val);
	    }
	}
    }
    else
#endif
    if (SvREADONLY(hv) && HvARRAY(hv) != NULL) {
	/* restricted hash: convert all keys to placeholders */
	U32 i;
	for (i = 0; i <= xhv->xhv_max; i++) {
	    HE *entry = (HvARRAY(hv))[i];
	    for (; entry; entry = HeNEXT(entry)) {
		/* not already placeholder */
		if (HeVAL(entry) != PLACEHOLDER) {
		    if (HeVAL(entry)) {
			if (SvREADONLY(HeVAL(entry))) {
			    SV* const keysv = hv_iterkeysv(entry);
			    Perl_croak_nocontext(
				"Attempt to delete readonly key '%" SVf "' from a restricted hash",
				(void*)keysv);
			}
			SvREFCNT_dec_NN(HeVAL(entry));
		    }
		    HeVAL(entry) = PLACEHOLDER;
		    HvPLACEHOLDERS(hv)++;
		}
	    }
	}
    }
    else {
	hv_free_entries(hv);
	HvPLACEHOLDERS_set(hv, 0);

	if (SvRMAGICAL(hv))
	    mg_clear(MUTABLE_SV(hv));

	HvHASKFLAGS_off(hv);
    }
    if (SvOOK(hv)) {
        if(HvENAME_get(hv))
            mro_isa_changed_in(hv);
	HvEITER_set(hv, NULL);
    }
    /* disarm hv's premature free guard */
    if (LIKELY(PL_tmps_ix == orig_ix))
        PL_tmps_ix--;
    else
        PL_tmps_stack[orig_ix] = UNDEF;
    SvREFCNT_dec_NN(hv);
}

/*
=for apidoc hv_clear_placeholders

Clears any placeholders from a hash.  If a restricted hash has any of its keys
marked as readonly and the key is subsequently deleted, the key is not actually
deleted but is marked by assigning it a value of C<PLACEHOLDER>.  This tags
it so it will be ignored by future operations such as iterating over the hash,
but will still allow the hash to have a value reassigned to the key at some
future point.  This function clears any such placeholder keys from the hash.
See C<L<Hash::Util::lock_keys()|Hash::Util/lock_keys>> for an example of its
use.

=cut
*/

void
Perl_hv_clear_placeholders(pTHX_ HV *hv)
{
    const U32 items = HvPLACEHOLDERS_get(hv);

    PERL_ARGS_ASSERT_HV_CLEAR_PLACEHOLDERS;

    if (items)
	clear_placeholders(hv, items);
}

static void
S_clear_placeholders(pTHX_ HV *hv, U32 items)
{
    dVAR;
    U32 i;

    PERL_ARGS_ASSERT_CLEAR_PLACEHOLDERS;

    if (items == 0)
	return;

#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv)) {
	for (i = 0; i <= HvMAX(hv); i++) {
	    if (HvISLOT_USED(HvCTRL(hv), i)
		&& HvISLOTS(hv)[i].val == PLACEHOLDER) {
		S_islot_remove(aTHX_ hv, i);
		if (--items == 0)
		    goto finished;
	    }
	}
    }
    else
#endif
#ifdef PERL_HASH_SWISS
#  ifdef PERL_FLAT_SYMTAB
    if (!HvSYMTAB(hv))
#  endif
    for (i = 0; i <= HvMAX(hv); i++) {
	HE * const entry = HvARRAY(hv)[i];
	if (entry && HeVAL(entry) == PLACEHOLDER) {
	    S_swiss_erase(hv, i);
	    if (entry == HvEITER_get(hv))
		HvLAZYDEL_on(hv);
	    else
		hv_free_ent(hv, entry);
	    if (--items == 0)
		goto finished;
	}
    }
#  ifdef PERL_FLAT_SYMTAB
    else /* the list of a virtual stash */
#  endif
#endif
#if !defined(PERL_HASH_SWISS) || defined(PERL_FLAT_SYMTAB)
    for (i = 0; i <= HvMAX(hv); i++) {
	/* Loop down the linked list heads  */
	HE **oentry = &(HvARRAY(hv)[i]);
	HE *entry;

	while ((entry = *oentry)) {
	    if (HeVAL(entry) == PLACEHOLDER) {
		*oentry = HeNEXT(entry);
#ifdef PERL_FLAT_SYMTAB
		if (HvSYMTAB(hv)) {
		    S_symtab_unindex(aTHX_ hv, entry);
		    SYMTAB_SLOT0_CTRL(hv);
		}
#endif
		if (entry == HvEITER_get(hv))
		    HvLAZYDEL_on(hv);
		else {
		    if (SvOOK(hv) && HvLAZYDEL(hv) &&
			entry == HeNEXT(HvAUX(hv)->xhv_eiter))
			HeNEXT(HvAUX(hv)->xhv_eiter) = HeNEXT(entry);
		    hv_free_ent(hv, entry);
		}

		if (--items == 0)
		    goto finished;
	    } else {
		oentry = &HeNEXT(entry);
	    }
	}
    }
#endif
    /* You can't get here, hence assertion should always fail.  */
    assert (items == 0);
    NOT_REACHED; /* NOTREACHED */

  finished:
    {
	U32 placeholders = HvPLACEHOLDERS_get(hv);
	HvTOTALKEYS(hv) -= (IV)placeholders;
	/* HvUSEDKEYS expanded */
	if ((HvTOTALKEYS(hv) - placeholders) == 0)
	    HvHASKFLAGS_off(hv);
	HvPLACEHOLDERS_set(hv, 0);
    }
}

STATIC void
S_hv_free_entries(pTHX_ HV *hv)
{
    U32 index = 0;
    XPVHV * const xhv = (XPVHV*)SvANY(hv);
    SV *sv;

    PERL_ARGS_ASSERT_HV_FREE_ENTRIES;

    while ((sv = Perl_hfree_next_entry(aTHX_ hv, &index)) || xhv->xhv_keys) {
	SvREFCNT_dec(sv);
    }
}


/* hfree_next_entry()
 * For use only by S_hv_free_entries() and sv_clear().
 * Delete the next available HE from hv and return the associated SV.
 * Returns null on empty hash. Nevertheless null is not a reliable
 * indicator that the hash is empty, as the deleted entry may have a
 * null value.
 * indexp is a pointer to the current index into HvARRAY. The index should
 * initially be set to 0. hfree_next_entry() may update it.  */

SV*
Perl_hfree_next_entry(pTHX_ HV *hv, U32 *indexp)
{
    struct xpvhv_aux *iter;
    HE *entry;
    HE ** array;
    U32 orig_index = *indexp;

    PERL_ARGS_ASSERT_HFREE_NEXT_ENTRY;

    if (SvOOK(hv) && ((iter = HvAUX(hv)))) {
	if ((entry = iter->xhv_eiter)) {
            DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH hfree iter [%u]\t%u %u DEL\t%s\n",
                                  (unsigned)*indexp, (unsigned)HvTOTALKEYS(hv),
                                  (unsigned)HvMAX(hv), HeKEY(entry)));
            /* the iterator may get resurrected after each
             * destructor call, so check each time */
            if (entry && HvLAZYDEL(hv)) {	/* was deleted earlier? */
                HvLAZYDEL_off(hv);
                hv_free_ent(hv, entry);
                /* warning: at this point HvARRAY may have been
                 * re-allocated, HvMAX changed etc */
            }
            iter = HvAUX(hv); /* may have been realloced */
            iter->xhv_riter = HV_NO_RITER;
            iter->xhv_eiter = NULL;
#ifdef PERL_HASH_RANDOMIZE_KEYS
            iter->xhv_last_rand = iter->xhv_rand;
#endif
        }
    }

    if (!((XPVHV*)SvANY(hv))->xhv_keys)
	return NULL;

#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv)) {
        U8 * const ctrl = HvCTRL(hv);
        struct hv_islot *s;
        SV *val;
        while (!HvISLOT_USED(ctrl, *indexp)) {
            if (++(*indexp) > HvMAX(hv))
                *indexp = 0;
            if (*indexp == orig_index) {
                ((XPVHV*)SvANY(hv))->xhv_keys--;
                return NULL;
            }
        }
        s = &HvISLOTS(hv)[*indexp];
        val = s->val;
        DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH hfree [%u] / %u\t%u %u clear\n",
                              (unsigned)*indexp,  (unsigned)orig_index,
                              (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv)));
        ISLOT_FREE_KEY(s);
        s->val = NULL;
        /* keep the table consistent for destructors accessing it */
        if (--((XPVHV*) SvANY(hv))->xhv_keys) {
            S_swiss_set_ctrl(ctrl, *indexp, HvMAX(hv), HV_SWISS_DELETED);
            HvDELETED(hv)++;
        }
        else /* all empty again */
            Zero(HvSWISS(hv), HV_SWISS_CTRL_BYTES(HvMAX(hv)), char);
        return val;
    }
#endif
    array = HvARRAY(hv);
    assert(array);
    while ( ! ((entry = array[*indexp])) ) {
	if (++(*indexp) > HvMAX(hv))
            *indexp = 0;
#ifdef PERL_PERTURB_KEYS_TOP
	if (*indexp == orig_index) {
            DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH hfree leaked key [%u] == %u\t%u %u\n",
                          (unsigned)*indexp,  (unsigned)orig_index,
                          (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv)));
            ((XPVHV*)SvANY(hv))->xhv_keys--;
            return NULL;
        }
#else
	assert(*indexp != orig_index);
#endif
    }
    array[*indexp] = HeNEXT(entry);
    ((XPVHV*) SvANY(hv))->xhv_keys--;
#ifdef PERL_FLAT_SYMTAB
    if (HvSYMTAB(hv)) {
        /* keep PL_symtab consistent for destructors accessing it */
        S_symtab_unindex(aTHX_ hv, entry);
        SYMTAB_SLOT0_CTRL(hv);
        if (HeKLEN(entry) >= 2 && HeKEY(entry)[HeKLEN(entry)-1] == ':'
            && HeKEY(entry)[HeKLEN(entry)-2] == ':')
            SYMTAB_INVALIDATE; /* a package glob */
    }
#  ifdef PERL_HASH_SWISS
    else
#  endif
#endif
#ifdef PERL_HASH_SWISS
    /* keep the table consistent for destructors accessing it */
    if (((XPVHV*) SvANY(hv))->xhv_keys) {
        S_swiss_set_ctrl(HvCTRL(hv), *indexp, HvMAX(hv), HV_SWISS_DELETED);
        HvDELETED(hv)++;
    }
    else /* all empty again */
        Zero(HvSWISS(hv), HV_SWISS_CTRL_BYTES(HvMAX(hv)), char);
#endif

    if (   PL_phase != PERL_PHASE_DESTRUCT && HvENAME(hv)
	&& HeVAL(entry) && isGV_with_GP(HeVAL(entry))
    ) {
        GV * const gv = (GV *)HeVAL(entry);
        /* removed from its stash, for a static method call bound to it
           [cperl #458]. A freed stash marks them in sv_kill_backrefs. */
        if (GvSTASH(gv) == hv)
            GvREMOVED_on(gv);
        if (GvHV(gv) && HvENAME(GvHV(gv))) {
            STRLEN klen;
            const char * const key = HePV(entry,klen);
            if ((klen > 1 && key[klen-1]==':' && key[klen-2]==':')
             || (klen == 1 && key[0] == ':')) {
                DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH mro_package_moved %s\n", key));
                mro_package_moved(NULL, GvHV(gv), gv, 0);
            }
        }
    }
    /* HvKEYS crashes with invalid mg for hv_placeholders_get on a HvREFCNT==0. */
    /* If we're freeing the HV, the SvMAGIC field has been reused for
     * other purposes, and so there can't be any placeholder magic */
    DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH hfree [%u] / %u\t%u %u clear\t{%s}\n",
                          (unsigned)*indexp,  (unsigned)orig_index,
                          (unsigned)HvTOTALKEYS(hv), (unsigned)HvMAX(hv), HeKEY(entry)));
    return hv_free_ent_ret(hv, entry);
}


/* Frees the field infos of a class: the names, default values,
   initializers and parameter names of the fields, and the ADJUST blocks
   in the ending entry. The hash has a HvAUX. */
void
Perl_class_fieldinfo_free(pTHX_ HV *stash)
{
    struct class_field * const info = HvAUX(stash)->xhv_aux_fieldinfo;
    struct class_field *f;
    PERL_ARGS_ASSERT_CLASS_FIELDINFO_FREE;

    if (!info)
        return;
    HvAUX(stash)->xhv_aux_fieldinfo = NULL;
    for (f = info; f->pn; f++) {
        PadnameREFCNT_dec(f->pn);
        SvREFCNT_dec(f->sv);
        SvREFCNT_dec(f->init);
        SvREFCNT_dec(f->param);
    }
    SvREFCNT_dec(f->sv); /* the ADJUST blocks */
    Safefree(info);
}

/*
=for apidoc hv_undef

Undefines the hash.  The XS equivalent of C<undef(%hash)>.

As well as freeing all the elements of the hash (like L</hv_clear>), this
also frees any auxiliary data and storage associated with the hash.

See L</av_clear> for a note about the hash possibly being invalid on
return.

=for apidoc hv_undef_flags

Adds the C<HV_NAME_SETALL> flag optionally to L</hv_undef>, which
is needed when being called from L</sv_clear>. Then we must check for
effective names that need freeing, as well as the usual name.

=cut
*/

void
Perl_hv_undef_flags(pTHX_ HV *hv, U32 flags)
{
    XPVHV* xhv;
    SSize_t orig_ix = PL_tmps_ix; /* silence compiler warning about unitialized vars */
    bool save;

    if (!hv)
	return;
    save = cBOOL(SvREFCNT(hv));
    DEBUG_A(Perl_hv_assert(aTHX_ hv));
    xhv = (XPVHV*)SvANY(hv);

    /* The name must be deleted before the call to hv_free_entries so that
       CVs are anonymised properly. But the effective name must be pre-
       served until after that call (and only deleted afterwards if the
       call originated from sv_clear). For stashes with one name that is
       both the canonical name and the effective name, hv_name_set has to
       allocate an array for storing the effective name. We can skip that
       during global destruction, as it does not matter where the CVs point
       if they will be freed anyway. */
    /* note that the code following prior to hv_free_entries is duplicated
     * in sv_clear(), and changes here should be done there too */
    if (PL_phase != PERL_PHASE_DESTRUCT && HvNAME(hv)) {
        if (PL_stashcache) {
            DEBUG_o(Perl_deb(aTHX_ "hv_undef_flags clearing PL_stashcache for '%"
                             HEKf "'\n", HEKfARG(HvNAME_HEK(hv))));
	    (void)hv_deletehek(PL_stashcache, HvNAME_HEK(hv), G_DISCARD);
        }
	hv_name_set(hv, NULL, 0, 0);
    }
    if (HvSTATIC_get(hv))
        return;

    if (save) {
        /* avoid hv being freed when calling destructors below */
        EXTEND_MORTAL(1);
        PL_tmps_stack[++PL_tmps_ix] = SvREFCNT_inc_simple_NN(hv);
        orig_ix = PL_tmps_ix;
    }
    hv_free_entries(hv);
    if (SvOOK(hv)) {
        struct mro_meta *meta;
        const char *name;

        if (HvENAME_get(hv)) {
            if (PL_phase != PERL_PHASE_DESTRUCT)
                mro_isa_changed_in(hv);
            if (PL_stashcache) {
                DEBUG_o(Perl_deb(aTHX_
                    "hv_undef_flags clearing PL_stashcache for effective name '%"
                    HEKf "'\n", HEKfARG(HvENAME_HEK(hv))));
                (void)hv_deletehek(PL_stashcache, HvENAME_HEK(hv), G_DISCARD);
            }
        }

        /* If this call originated from sv_clear, then we must check for
         * effective names that need freeing, as well as the usual name. */
        name = HvNAME(hv);
        if (flags & HV_NAME_SETALL ? !!HvAUX(hv)->xhv_name_u.xhvnameu_name : !!name) {
            if (name && PL_stashcache) {
                DEBUG_o(Perl_deb(aTHX_
                    "hv_undef_flags clearing PL_stashcache for name '%"
                    HEKf "'\n", HEKfARG(HvNAME_HEK(hv))));
                (void)hv_deletehek(PL_stashcache, HvNAME_HEK(hv), G_DISCARD);
            }
            hv_name_set(hv, NULL, 0, flags);
        }
        if ((meta = HvAUX(hv)->xhv_mro_meta)) {
            if (meta->mro_linear_all) {
                SvREFCNT_dec_NN(meta->mro_linear_all);
                /* mro_linear_current is just acting as a shortcut pointer,
                   hence the else.  */
            }
            else
                /* Only the current MRO is stored, so this owns the data.
                 */
                SvREFCNT_dec(meta->mro_linear_current);
            SvREFCNT_dec(meta->mro_nextmethod);
            SvREFCNT_dec(meta->isa);
            SvREFCNT_dec(meta->super);
            Safefree(meta);
            HvAUX(hv)->xhv_mro_meta = NULL;
        }
        if (!HvAUX(hv)->xhv_name_u.xhvnameu_name && ! HvAUX(hv)->xhv_backreferences) {
#ifdef PERL_FLAT_SYMTAB
            /* no stash anymore, all its entries are freed */
            if (HvAUX(hv)->xhv_symtab) {
                Safefree(HvAUX(hv)->xhv_symtab);
                HvAUX(hv)->xhv_symtab = NULL;
            }
#endif
            SvFLAGS(hv) &= ~SVf_OOK;
        }
#if defined(HvFIELDS_get)
        if (HvFIELDS_get(hv))
            PerlMemShared_free(HvFIELDS(hv));
#endif
        if (HvAUX(hv)->xhv_aux_native) {
            PerlMemShared_free(HvAUX(hv)->xhv_aux_native);
            HvAUX(hv)->xhv_aux_native = NULL;
        }
        if (HvAUX(hv)->xhv_aux_fieldinfo)
            class_fieldinfo_free(hv);
    }
    if (!SvOOK(hv)) {
#ifdef PERL_HASH_SWISS_INLINE
        S_hv_views_forget(aTHX_ hv);
#endif
	Safefree(HvARRAY(hv));
        xhv->xhv_max = PERL_HASH_DEFAULT_HvMAX; /* 7 (it's a normal hash) */
	HvARRAY(hv) = 0;
    }
    /* if we're freeing the HV, the SvMAGIC field has been reused for
     * other purposes, and so there can't be any placeholder magic */
    if (SvREFCNT(hv))
	HvPLACEHOLDERS_set(hv, 0);

    if (SvRMAGICAL(hv))
	mg_clear(MUTABLE_SV(hv));

    if (save) {
        /* disarm hv's premature free guard */
        if (LIKELY(PL_tmps_ix == orig_ix))
            PL_tmps_ix--;
        else
            PL_tmps_stack[orig_ix] = UNDEF;
        SvREFCNT_dec_NN(hv);
    }
}

/*
=for apidoc hv_fill

Returns the number of hash buckets that happen to be in use.
With C<PERL_HASH_SWISS> the number of used slots, the number of keys
including placeholders.

This function is wrapped by the macro C<HvFILL>.

Since perl 5.25 this function is used only for debugging
purposes, and the number of used hash buckets is not
in any way cached, thus this function can be costly
to execute as it must iterate over all the buckets in the
hash.

=cut
*/

U32
Perl_hv_fill(pTHX_ HV *const hv)
{
    U32 count = 0;
    HE **ents = HvARRAY(hv);

    PERL_UNUSED_CONTEXT;
    PERL_ARGS_ASSERT_HV_FILL;

    /* No keys implies no buckets used.
       One key can only possibly mean one bucket used.
       With PERL_HASH_SWISS every key uses its own slot. */
    if (HvIS_SWISS || HvTOTALKEYS(hv) < 2)
        return HvTOTALKEYS(hv);

    if (ents) {
        /* I wonder why we count down here...
         * Is it some micro-optimisation?
         * I would have thought counting up was better.
         * - Yves
         */
	HE *const *const last = ents + HvMAX(hv);
	count = last + 1 - ents;

	do {
	    if (!*ents)
		--count;
	} while (++ents <= last);
    }
    return count;
}

/* hash a pointer to a U32 - Used in the hash traversal randomization
 * and bucket order randomization code
 *
 * this code was derived from Sereal, which was derived from autobox.
 */
#ifdef PERL_HASH_RANDOMIZE_KEYS

PERL_STATIC_INLINE U32 S_ptr_hash(PTRV u) {
#if PTRSIZE == 8
    /*
     * This is one of Thomas Wang's hash functions for 64-bit integers from:
     * http://www.concentric.net/~Ttwang/tech/inthash.htm
     */
    u = (~u) + (u << 18);
    u = u ^ (u >> 31);
    u = u * 21;
    u = u ^ (u >> 11);
    u = u + (u << 6);
    u = u ^ (u >> 22);
#else
    /*
     * This is one of Bob Jenkins' hash functions for 32-bit integers
     * from: http://burtleburtle.net/bob/hash/integer.html
     */
    u = (u + 0x7ed55d16) + (u << 12);
    u = (u ^ 0xc761c23c) ^ (u >> 19);
    u = (u + 0x165667b1) + (u << 5);
    u = (u + 0xd3a2646c) ^ (u << 9);
    u = (u + 0xfd7046c5) + (u << 3);
    u = (u ^ 0xb55a4f09) ^ (u >> 16);
#endif
    return (U32)u;
}

#endif

static struct xpvhv_aux*
S_hv_auxinit_internal(struct xpvhv_aux *iter) {
    PERL_ARGS_ASSERT_HV_AUXINIT_INTERNAL;
#ifdef PERL_HASH_RANDOMIZE_KEYS
    U32 last_rand = iter->xhv_rand;
#endif
    ZeroNN(iter, sizeof(struct xpvhv_aux), char);
    iter->xhv_riter = HV_NO_RITER;
#ifdef PERL_HASH_RANDOMIZE_KEYS
    iter->xhv_last_rand = iter->xhv_rand = last_rand;
#endif
    return iter;
}


static struct xpvhv_aux*
S_hv_auxinit(pTHX_ HV *hv) {
    struct xpvhv_aux *iter;
    char *array;

    PERL_ARGS_ASSERT_HV_AUXINIT;

    if (!SvOOK(hv)) {
        if (!HvARRAY(hv)) {
#ifdef PERL_HASH_SWISS
            HvSWISS_INIT_MAX(hv);
#endif
            Newxz(array, HV_ARRAY_ALLOC_BYTES(hv, HvMAX(hv) + 1)
                + sizeof(struct xpvhv_aux), char);
        } else {
            array = (char *) HvARRAY(hv);
            Renew(array, HV_ARRAY_ALLOC_BYTES(hv, HvMAX(hv) + 1)
                  + sizeof(struct xpvhv_aux), char);
#ifdef PERL_HASH_SWISS_INLINE
            if (PL_hv_views && HvINLINE(hv)
                && array != (char *) HvARRAY(hv)) {
                U32 i;
                for (i = 0; i < HV_VIEWS; i++) {
                    struct hv_view * const v = &PL_hv_views[i];
                    if (HV_VIEW_IN(v, HvARRAY(hv), HvMAX(hv) + 1))
                        v->he.hent_next = (HE*)(array +
                            ((char*)v->he.hent_next - (char*)HvARRAY(hv)));
                }
            }
#endif
        }
        HvARRAY(hv) = (HE**)array;
        SvOOK_on(hv);
        iter = HvAUX(hv);
#ifdef PERL_HASH_RANDOMIZE_KEYS
        if (PL_HASH_RAND_BITS_ENABLED) {
            /* mix in some new state to PL_hash_rand_bits to "randomize" the traversal order*/
            if (PL_HASH_RAND_BITS_ENABLED == 1)
                PL_hash_rand_bits += ptr_hash((PTRV)array);
            PL_hash_rand_bits = ROTL_UV(PL_hash_rand_bits,1);
        }
        iter->xhv_rand = (U32)PL_hash_rand_bits;
#endif
    } else {
        iter = HvAUX(hv);
    }

    return hv_auxinit_internal(iter);
}

/*
=for apidoc hv_iterinit

Prepares a starting point to traverse a hash table.  Returns the number of
keys in the hash, including placeholders (i.e. the same as C<HvTOTALKEYS(hv)>).
The return value is currently only meaningful for hashes without tie magic.

NOTE: Before version 5.004_65, C<hv_iterinit> used to return the number of
hash buckets that happen to be in use.  If you still need that esoteric
value, you can get it through the macro C<HvFILL(hv)>.


=cut
*/

U32
Perl_hv_iterinit(pTHX_ HV *hv)
{
    PERL_ARGS_ASSERT_HV_ITERINIT;

    if (SvOOK(hv)) {
	struct xpvhv_aux * iter = HvAUX(hv);
	HE * const entry = iter->xhv_eiter;
	if (entry && HvLAZYDEL(hv)) {	/* was deleted earlier? */
	    HvLAZYDEL_off(hv);
	    hv_free_ent(hv, entry); /* perform the deferred delete */
	}
	iter = HvAUX(hv); /* may have been reallocated */
	iter->xhv_riter = HV_NO_RITER;
	iter->xhv_eiter = NULL;
#ifdef PERL_HASH_RANDOMIZE_KEYS
        iter->xhv_last_rand = iter->xhv_rand;
#endif
#ifdef USE_SAFE_HASHITER
        iter->xhv_savedstamp = iter->xhv_timestamp;
#endif
    } else {
	hv_auxinit(hv);
    }

    /* note this includes placeholders! */
    return HvTOTALKEYS(hv);
}

U32 *
Perl_hv_riter_p(pTHX_ HV *hv) {
    struct xpvhv_aux *iter;

    PERL_ARGS_ASSERT_HV_RITER_P;

    iter = SvOOK(hv) ? HvAUX(hv) : hv_auxinit(hv);
    return &(iter->xhv_riter);
}

HE **
Perl_hv_eiter_p(pTHX_ HV *hv) {
    struct xpvhv_aux *iter;

    PERL_ARGS_ASSERT_HV_EITER_P;

    iter = SvOOK(hv) ? HvAUX(hv) : hv_auxinit(hv);
    return &(iter->xhv_eiter);
}

void
Perl_hv_riter_set(pTHX_ HV *hv, U32 riter) {
    struct xpvhv_aux *iter;

    PERL_ARGS_ASSERT_HV_RITER_SET;

    if (SvOOK(hv)) {
	iter = HvAUX(hv);
    } else {
        if (riter == HV_NO_RITER)
            return;
	iter = hv_auxinit(hv);
    }
    iter->xhv_riter = riter;
}

void
Perl_hv_rand_set(pTHX_ HV *hv, U32 new_xhv_rand) {
#ifdef PERL_HASH_RANDOMIZE_KEYS
    struct xpvhv_aux *iter;
#endif
    PERL_ARGS_ASSERT_HV_RAND_SET;

#ifdef PERL_HASH_RANDOMIZE_KEYS
    if (SvOOK(hv)) {
        iter = HvAUX(hv);
    } else {
        iter = hv_auxinit(hv);
    }
    iter->xhv_rand = new_xhv_rand;
#else
    PERL_UNUSED_ARG(hv);
    PERL_UNUSED_ARG(new_xhv_rand);
    Perl_croak_nocontext("This Perl has not been built with support for randomized hash key traversal but something called Perl_hv_rand_set().");
#endif
}

void
Perl_hv_eiter_set(pTHX_ HV *hv, HE *eiter) {
    struct xpvhv_aux *iter;

    PERL_ARGS_ASSERT_HV_EITER_SET;

    if (SvOOK(hv)) {
	iter = HvAUX(hv);
    } else {
	/* 0 is the default so don't go malloc()ing a new structure just to
	   hold 0.  */
	if (!eiter)
	    return;

	iter = hv_auxinit(hv);
    }
    iter->xhv_eiter = eiter;
}

#ifdef PERL_HASH_SWISS_INLINE
/* A hash becomes a stash: converts it from inline slots to HE* slots,
   as the stash code walks the HEs of the stashes. */
void
Perl_hv_to_hearray(pTHX_ HV *hv)
{
    const char * const olda = (const char *)HvARRAY(hv);
    const U32 max = HvMAX(hv);
    struct xpvhv_aux * const oaux = SvOOK(hv) ? HvAUX(hv) : NULL;
    const struct hv_islot * const os = (const struct hv_islot *)olda;
    const U8 *octrl;
    HE *eiter = NULL;
    char *a;
    U32 i;

    PERL_ARGS_ASSERT_HV_TO_HEARRAY;
    assert(HvINLINE(hv));
    if (!olda) {
        HvHEARRAY_on(hv);
        return;
    }
    octrl = HvCTRL(hv);
    S_hv_views_forget(aTHX_ hv);
    if (oaux && HvLAZYDEL(hv) && oaux->xhv_eiter == &oaux->xhv_view.he) {
        HvLAZYDEL_off(hv);
        S_hv_view_lazyfree(aTHX_ &oaux->xhv_view);
        oaux->xhv_eiter = NULL;
    }
    DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH to HE slots %u\t%6u\n",
                          (unsigned)HvTOTALKEYS(hv), (unsigned)max));
    HvHEARRAY_on(hv);
    Newxz(a, PERL_HV_ARRAY_ALLOC_BYTES(max + 1)
          + (oaux ? sizeof(struct xpvhv_aux) : 0), char);
    /* the same slots, so the same control bytes */
    Copy(octrl - sizeof(struct xpvhv_swiss), a + (max + 1) * sizeof(HE*),
         HV_SWISS_CTRL_BYTES(max), char);
    for (i = 0; i <= max; i++) {
        if (HvISLOT_USED(octrl, i)) {
            const struct hv_islot * const s = &os[i];
            HE * const he = new_HE();
            HeNEXT(he) = NULL;
            HeVAL(he) = s->val;
            if (s->klen == HV_ISLOT_HEK)
                HeKEY_hek(he) = s->k.hek;
            else
                HeKEY_hek(he) = HvSHAREKEYS(hv)
                    ? share_hek_flags(s->k.key, s->klen, s->hash, s->kflags)
                    : save_hek_flags(s->k.key, s->klen, s->hash, s->kflags);
            ((HE**)a)[i] = he;
            if (oaux && oaux->xhv_eiter == &oaux->xhv_view.he
                && i == oaux->xhv_riter)
                eiter = he;
        }
    }
    HvARRAY(hv) = (HE**)a;
    if (oaux) {
        struct xpvhv_aux * const dest = HvAUX(hv);
        Copy(oaux, dest, 1, struct xpvhv_aux);
        if (oaux->xhv_eiter == &oaux->xhv_view.he)
            dest->xhv_eiter = eiter;
        HV_VIEW_CLEAR(&dest->xhv_view);
    }
    Safefree(olda);
}
#endif

void
Perl_hv_name_set(pTHX_ HV *hv, const char *name, U32 len, U32 flags)
{
    dVAR;
    struct xpvhv_aux *iter;
    U32 hash;
    HEK **spot;

    PERL_ARGS_ASSERT_HV_NAME_SET;

    if (UNLIKELY(len > I32_MAX))
	Perl_croak(aTHX_ "panic: hv name too long (%" UVuf ")", (UV) len);
#ifdef PERL_HASH_SWISS_INLINE
    if (name && HvINLINE(hv))
        hv_to_hearray(hv);
#endif

    if (SvOOK(hv)) {
	iter = HvAUX(hv);
	if (iter->xhv_name_u.xhvnameu_name) {
	    if (iter->xhv_name_count) {
	      if (flags & HV_NAME_SETALL) {
                HEK ** const this_name = HvAUX(hv)->xhv_name_u.xhvnameu_names;
                HEK **hekp = this_name + (
		    iter->xhv_name_count < 0
		     ? -iter->xhv_name_count
		     :  iter->xhv_name_count
		   );
                while(hekp-- > this_name+1)
		    unshare_hek_or_pvn(*hekp, 0, 0, 0);
		/* The first elem may be null. */
                if(*this_name) unshare_hek_or_pvn(*this_name, 0, 0, 0);
                Safefree(this_name);
                iter = HvAUX(hv); /* may been realloced */
		spot = &iter->xhv_name_u.xhvnameu_name;
		iter->xhv_name_count = 0;
	      }
	      else {
		if(iter->xhv_name_count > 0) {
		    /* shift some things over */
		    Renew(
		     iter->xhv_name_u.xhvnameu_names, iter->xhv_name_count + 1, HEK *
		    );
		    spot = iter->xhv_name_u.xhvnameu_names;
		    spot[iter->xhv_name_count] = spot[1];
		    spot[1] = spot[0];
		    iter->xhv_name_count = -(iter->xhv_name_count + 1);
		}
		else if (*(spot = iter->xhv_name_u.xhvnameu_names)) {
		    unshare_hek_or_pvn(*spot, 0, 0, 0);
		}
	      }
	    }
	    else if (flags & HV_NAME_SETALL) {
		unshare_hek_or_pvn(iter->xhv_name_u.xhvnameu_name, 0, 0, 0);
                iter = HvAUX(hv); /* may been realloced */
		spot = &iter->xhv_name_u.xhvnameu_name;
	    }
	    else {
		HEK * const existing_name = iter->xhv_name_u.xhvnameu_name;
		Newx(iter->xhv_name_u.xhvnameu_names, 2, HEK *);
		iter->xhv_name_count = -2;
		spot = iter->xhv_name_u.xhvnameu_names;
		spot[1] = existing_name;
	    }
	}
	else { spot = &iter->xhv_name_u.xhvnameu_name; iter->xhv_name_count = 0; }
    } else {
	if (name == 0)
	    return;

	iter = hv_auxinit(hv);
	spot = &iter->xhv_name_u.xhvnameu_name;
    }
    PERL_HASH(hash, name, len);
    *spot = name ? share_hek(name, flags & SVf_UTF8 ? -(I32)len : (I32)len, hash) : NULL;
#ifdef PERL_FLAT_SYMTAB
    /* a stash: its entries go into PL_symtab */
    if (name && !HvAUX(hv)->xhv_symtab)
        S_symtab_virtualize(aTHX_ hv, name, len, flags);
#endif
}

/*
This is basically sv_eq_flags() in sv.c, but we avoid the magic
and bytes checking.
*/

STATIC I32
hek_eq_pvn_flags(pTHX_ const HEK *hek, const char* pv, const I32 pvlen, const U32 flags) {
    if ( (HEK_UTF8(hek) ? 1 : 0) != (flags & SVf_UTF8 ? 1 : 0) ) {
        if (flags & SVf_UTF8)
            return (bytes_cmp_utf8(
                        (const U8*)HEK_KEY(hek), HEK_LEN(hek),
		        (const U8*)pv, pvlen) == 0);
        else
            return (bytes_cmp_utf8(
                        (const U8*)pv, pvlen,
		        (const U8*)HEK_KEY(hek), HEK_LEN(hek)) == 0);
    }
    else
        return HEK_LEN(hek) == pvlen && ((HEK_KEY(hek) == pv)
                    || memEQ(HEK_KEY(hek), pv, pvlen));
}

/*
=for apidoc hv_ename_add

Adds a name to a stash's internal list of effective names.  See
C<L</hv_ename_delete>>.

This is called when a stash is assigned to a new location in the symbol
table.

=cut
*/

void
Perl_hv_ename_add(pTHX_ HV *hv, const char *name, U32 len, U32 flags)
{
    dVAR;
    struct xpvhv_aux *aux;
    U32 hash;

    PERL_ARGS_ASSERT_HV_ENAME_ADD;
#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv))
        hv_to_hearray(hv);
#endif
    aux = SvOOK(hv) ? HvAUX(hv) : hv_auxinit(hv);

    if (UNLIKELY(len > I32_MAX))
	Perl_croak(aTHX_ "panic: hv name too long (%" UVuf ")", (UV) len);

    PERL_HASH(hash, name, len);

    if (aux->xhv_name_count) {
	I32 count = aux->xhv_name_count;
	HEK ** const xhv_name = aux->xhv_name_u.xhvnameu_names + (count<0);
	HEK **hekp = xhv_name + (count < 0 ? -count - 1 : count);
	while (hekp-- > xhv_name)
	{
	    assert(*hekp);
	    if (
                 (HEK_UTF8(*hekp) || (flags & SVf_UTF8)) 
                    ? hek_eq_pvn_flags(aTHX_ *hekp, name, (I32)len, flags)
	            : (HEK_LEN(*hekp) == (I32)len && memEQ(HEK_KEY(*hekp), name, len))
               ) {
		if (hekp == xhv_name && count < 0)
		    aux->xhv_name_count = -count;
		return;
	    }
	}
	if (count < 0) aux->xhv_name_count--, count = -count;
	else aux->xhv_name_count++;
	Renew(aux->xhv_name_u.xhvnameu_names, count + 1, HEK *);
	(aux->xhv_name_u.xhvnameu_names)[count] = share_hek(name, (flags & SVf_UTF8 ? -(I32)len : (I32)len), hash);
    }
    else {
	HEK *existing_name = aux->xhv_name_u.xhvnameu_name;
	if (
	    existing_name && (
             (HEK_UTF8(existing_name) || (flags & SVf_UTF8))
                ? hek_eq_pvn_flags(aTHX_ existing_name, name, (I32)len, flags)
	        : (HEK_LEN(existing_name) == (I32)len && memEQ(HEK_KEY(existing_name), name, len))
	    )
	) return;
	Newx(aux->xhv_name_u.xhvnameu_names, 2, HEK *);
	aux->xhv_name_count = existing_name ? 2 : -2;
	*aux->xhv_name_u.xhvnameu_names = existing_name;
	(aux->xhv_name_u.xhvnameu_names)[1] = share_hek(name, (flags & SVf_UTF8 ? -(I32)len : (I32)len), hash);
    }
}

/*
=for apidoc hv_ename_delete

Removes a name from a stash's internal list of effective names.  If this is
the name returned by C<HvENAME>, then another name in the list will take
its place (C<HvENAME> will use it).

This is called when a stash is deleted from the symbol table.

=cut
*/

void
Perl_hv_ename_delete(pTHX_ HV *hv, const char *name, U32 len, U32 flags)
{
    struct xpvhv_aux *aux;

    PERL_ARGS_ASSERT_HV_ENAME_DELETE;

    if (UNLIKELY(len > I32_MAX))
	Perl_croak(aTHX_ "panic: hv name too long (%" UVuf ")", (UV) len);

    if (!SvOOK(hv)) return;

    aux = HvAUX(hv);
    if (!aux->xhv_name_u.xhvnameu_name) return;

    if (aux->xhv_name_count) {
	HEK ** const namep = aux->xhv_name_u.xhvnameu_names;
	I32 const count = aux->xhv_name_count;
	HEK **victim = namep + (count < 0 ? -count : count);
	while (victim-- > namep + 1)
	    if (
             (HEK_UTF8(*victim) || (flags & SVf_UTF8)) 
                ? hek_eq_pvn_flags(aTHX_ *victim, name, (I32)len, flags)
	        : (HEK_LEN(*victim) == (I32)len && memEQ(HEK_KEY(*victim), name, len))
	    ) {
		unshare_hek_or_pvn(*victim, 0, 0, 0);
                aux = HvAUX(hv); /* may been realloced */
		if (count < 0) ++aux->xhv_name_count;
		else --aux->xhv_name_count;
		if (
		    (aux->xhv_name_count == 1 || aux->xhv_name_count == -1)
		 && !*namep
		) {  /* if there are none left */
		    Safefree(namep);
		    aux->xhv_name_u.xhvnameu_names = NULL;
		    aux->xhv_name_count = 0;
		}
		else {
		    /* Move the last one back to fill the empty slot. It
		       does not matter what order they are in. */
		    *victim = *(namep + (count < 0 ? -count : count) - 1);
		}
		return;
	    }
	if (
	    count > 0 && ((HEK_UTF8(*namep) || (flags & SVf_UTF8)) 
                ? hek_eq_pvn_flags(aTHX_ *namep, name, (I32)len, flags)
	        : (HEK_LEN(*namep) == (I32)len && memEQ(HEK_KEY(*namep), name, len))
            )
	) {
	    aux->xhv_name_count = -count;
	}
    }
    else if(
        (HEK_UTF8(aux->xhv_name_u.xhvnameu_name) || (flags & SVf_UTF8)) 
                ? hek_eq_pvn_flags(aTHX_ aux->xhv_name_u.xhvnameu_name, name, (I32)len, flags)
	        : (HEK_LEN(aux->xhv_name_u.xhvnameu_name) == (I32)len &&
                            memEQ(HEK_KEY(aux->xhv_name_u.xhvnameu_name), name, len))
    ) {
	HEK * const namehek = aux->xhv_name_u.xhvnameu_name;
	Newx(aux->xhv_name_u.xhvnameu_names, 1, HEK *);
	*aux->xhv_name_u.xhvnameu_names = namehek;
	aux->xhv_name_count = -1;
    }
}

/*
=for apidoc hv_backreferences_p

Returns the modifiable pointer to the field holding the AV* of backreferences.
See also L<perlapi/sv_get_backrefs>.

=cut
*/

AV **
Perl_hv_backreferences_p(pTHX_ HV *hv) {
    PERL_ARGS_ASSERT_HV_BACKREFERENCES_P;
    /* See also Perl_sv_get_backrefs in sv.c where this logic is unrolled */
    {
        struct xpvhv_aux * const iter = SvOOK(hv) ? HvAUX(hv) : hv_auxinit(hv);
        return &(iter->xhv_backreferences);
    }
}

/*
=for apidoc hv_kill_backrefs

Calls L</sv_kill_backrefs> on the hash backreferences, and
frees it.

=cut
*/

void
Perl_hv_kill_backrefs(pTHX_ HV *hv) {
    AV *av;

    PERL_ARGS_ASSERT_HV_KILL_BACKREFS;

    if (!SvOOK(hv))
	return;

    av = HvAUX(hv)->xhv_backreferences;

    if (av) {
	HvAUX(hv)->xhv_backreferences = 0;
	Perl_sv_kill_backrefs(aTHX_ MUTABLE_SV(hv), av);
	if (SvTYPE(av) == SVt_PVAV)
	    SvREFCNT_dec_NN(av);
    }
}

/*
hv_iternext is implemented as a macro in hv.h

=for apidoc hv_iternext

Returns entries from a hash iterator.  See C<L</hv_iterinit>>.

You may call C<hv_delete> or C<hv_delete_ent> on the hash entry that the
iterator currently points to, without losing your place or invalidating your
iterator.  Note that in this case the current entry is deleted from the hash
with your iterator holding the last reference to it.  Your iterator is flagged
to free the entry on the next call to C<hv_iternext>, so you must not discard
your iterator immediately else the entry will leak - call C<hv_iternext> to
trigger the resource deallocation.

=for apidoc hv_iternext_flags

Returns entries from a hash iterator.  See C<L</hv_iterinit>> and
C<L</hv_iternext>>.
The C<flags> value will normally be zero; if C<HV_ITERNEXT_WANTPLACEHOLDERS> is
set the placeholders keys (for restricted hashes) will be returned in addition
to normal keys.  By default placeholders are automatically skipped over.
Currently a placeholder is implemented with a value that is
C<PLACEHOLDER>.  Note that the implementation of placeholders and
restricted hashes may change, and the implementation currently is
insufficiently abstracted for any change to be tidy.

=for apidoc Amnh||HV_ITERNEXT_WANTPLACEHOLDERS

=cut
*/

HE *
Perl_hv_iternext_flags(pTHX_ HV *hv, I32 flags)
{
    dVAR;
    XPVHV* xhv;
    HE *entry;
    HE *oldentry;
    MAGIC* mg;
    struct xpvhv_aux *iter;

    PERL_ARGS_ASSERT_HV_ITERNEXT_FLAGS;

    xhv = (XPVHV*)SvANY(hv);

    if (!SvOOK(hv)) {
	/* Too many things (well, pp_each at least) merrily assume that you can
	   call hv_iternext without calling hv_iterinit, so we'll have to deal
	   with it.  */
	(void)hv_iterinit(hv);
    }
    iter = HvAUX(hv);

    oldentry = entry = iter->xhv_eiter;
    if (UNLIKELY(SvMAGICAL(hv) && SvRMAGICAL(hv))) {
	if ( ( mg = mg_find((const SV *)hv, PERL_MAGIC_tied) ) ) {
            SV * const key = sv_newmortal();
            if (entry) {
                sv_setsv(key, HeSVKEY_force(entry));
                SvREFCNT_dec(HeSVKEY(entry));       /* get rid of previous key */
		HeSVKEY_set(entry, NULL);
            }
            else {
                char *k;
                HEK *hek;

                /* one HE per MAGICAL hash */
                iter->xhv_eiter = entry = new_HE();
#ifdef USE_SAFE_HASHITER
                iter->xhv_savedstamp = iter->xhv_timestamp;
#endif
		HvLAZYDEL_on(hv); /* make sure entry gets freed */
                Zero(entry, 1, HE);
                Newxz(k, HEK_BASESIZE + sizeof(const SV *), char);
                hek = (HEK*)k;
                HeKEY_hek(entry) = hek;
                HeKLEN(entry) = HEf_SVKEY;
            }
            magic_nextpack(MUTABLE_SV(hv),mg,key);
            if (SvOK(key)) {
                /* force key to stay around until next time */
                HeSVKEY_set(entry, SvREFCNT_inc_simple_NN(key));
                return entry;               /* beware, hent_val is not set */
            }
            SvREFCNT_dec(HeVAL(entry));
            Safefree(HeKEY_hek(entry));
            del_HE(entry);
            iter = HvAUX(hv); /* may been realloced */
            iter->xhv_eiter = NULL;
#ifdef USE_SAFE_HASHITER
            if (iter->xhv_timestamp != iter->xhv_savedstamp) {
                DEBUG_H(PerlIO_printf(Perl_debug_log, "HASH hashiter %" UVuf "\t%" UVuf "\n",
                                      (UV)iter->xhv_timestamp, (UV)iter->xhv_savedstamp));
                if (!cophh_fetch_pvs(CopHINTHASH_get(PL_curcop), "unsafe_hashiter",
                                     REFCOUNTED_HE_EXISTS))
                    Perl_croak(aTHX_ "Attempt to change hash while iterating over it");
            }
#endif
	    HvLAZYDEL_off(hv);
            return NULL;
        }
    }
#if defined(DYNAMIC_ENV_FETCH) && !defined(__riscos__)  /* set up %ENV for iteration */
    if (!entry && SvRMAGICAL((const SV *)hv)
	&& mg_find((const SV *)hv, PERL_MAGIC_env))
    {
	prime_env_iter();
#ifdef VMS
	/* The prime_env_iter() on VMS just loaded up new hash values
	 * so the iteration count needs to be reset back to the beginning
	 */
	(void)hv_iterinit(hv);
	iter = HvAUX(hv);
	oldentry = entry = iter->xhv_eiter;
#endif
#ifdef USE_SAFE_HASHITER
        iter->xhv_savedstamp = iter->xhv_timestamp;
#endif
    }
#endif

    /* hv_iterinit now ensures this.  */
    assert (HvARRAY(hv));

#ifdef PERL_HASH_SWISS_INLINE
    if (HvINLINE(hv)) {
        /* The slots in order, the current one is xhv_riter. The view in
           the aux struct is the returned HE. A deleted current entry
           (HvLAZYDEL) is not in the table anymore, its view still owns
           the key until now. */
        const bool want_ph = cBOOL(flags & HV_ITERNEXT_WANTPLACEHOLDERS);
        entry = NULL;
        if (oldentry && HvLAZYDEL(hv)) {
            HvLAZYDEL_off(hv);
            hv_free_ent(hv, oldentry);
        }
#ifdef USE_SAFE_HASHITER
        if (!oldentry)
            iter->xhv_savedstamp = iter->xhv_timestamp;
#endif
        if (want_ph ? HvTOTALKEYS(hv) : HvUSEDKEYS(hv)) {
            const U8 * const ctrl = HvCTRL(hv);
            struct hv_islot * const slots = HvISLOTS(hv);
            U32 i = iter->xhv_riter;
            /* from HV_NO_RITER to 0 */
            while (++i <= xhv->xhv_max) {
                if (HvISLOT_USED(ctrl, i)
                    && (want_ph || slots[i].val != PLACEHOLDER)) {
                    entry = hv_view_set(&iter->xhv_view, &slots[i]);
                    break;
                }
            }
            iter->xhv_riter = entry ? i : HV_NO_RITER;
        }
        else
            iter->xhv_riter = HV_NO_RITER;
#ifdef USE_SAFE_HASHITER
        if (iter->xhv_timestamp != iter->xhv_savedstamp) {
            if (!cophh_fetch_pvs(CopHINTHASH_get(PL_curcop), "unsafe_hashiter",
                                 REFCOUNTED_HE_EXISTS))
                Perl_croak(aTHX_ "Attempt to change hash while iterating over it");
        }
#endif
        iter->xhv_eiter = entry;
        return entry;
    }
#endif

    /* At start of hash, entry is NULL.  */
    if (entry) {
	entry = HeNEXT(entry);
        if (!(flags & HV_ITERNEXT_WANTPLACEHOLDERS)) {
            /*
             * Skip past any placeholders -- don't want to include them in
             * any iteration.
             */
            while (entry && HeVAL(entry) == PLACEHOLDER) {
                entry = HeNEXT(entry);
            }
	}
    }
#ifdef USE_SAFE_HASHITER
    else {
        iter->xhv_savedstamp = iter->xhv_timestamp;
    }
#endif

#ifdef PERL_HASH_RANDOMIZE_KEYS
    if (iter->xhv_last_rand != iter->xhv_rand) {
        if (iter->xhv_riter != HV_NO_RITER) {
            Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
                             "Use of each() on hash after insertion without resetting hash iterator results in undefined behavior"
                             pTHX__FORMAT
                             pTHX__VALUE);
        }
        iter = HvAUX(hv); /* may been realloced */
        iter->xhv_last_rand = iter->xhv_rand;
#ifdef USE_SAFE_HASHITER
        iter->xhv_savedstamp = iter->xhv_timestamp;
#endif
    }
#endif

    /* Skip the entire loop if the hash is empty.   */
    if ((flags & HV_ITERNEXT_WANTPLACEHOLDERS)
	? HvTOTALKEYS(hv) : HvUSEDKEYS(hv))
    {
	while (!entry) {
	    /* OK. Come to the end of the current list.  Grab the next one.  */
            U32 hash;
	    iter->xhv_riter++;
	    if (iter->xhv_riter > xhv->xhv_max) {
		/* There is no next one.  End of the hash.  */
		iter->xhv_riter = HV_NO_RITER;
#ifdef PERL_HASH_RANDOMIZE_KEYS
                iter->xhv_last_rand = iter->xhv_rand; /* reset xhv_last_rand so we can detect inserts during traversal */
#endif
		break;
	    }
            hash = PERL_HASH_ITER_BUCKET(iter);
            entry = HvARRAY(hv)[ HvHASH_INDEX(hash, xhv->xhv_max) ];

	    if (!(flags & HV_ITERNEXT_WANTPLACEHOLDERS)) {
		/* If we have an entry, but it's a placeholder, don't count it.
		   Try the next.  */
		while (entry && HeVAL(entry) == PLACEHOLDER)
		    entry = HeNEXT(entry);
	    }
	    /* Will loop again if this linked list starts NULL
	       (for HV_ITERNEXT_WANTPLACEHOLDERS)
	       or if we run through it and find only placeholders.  */
	}
    }
    else {
        iter->xhv_riter = HV_NO_RITER;
#ifdef PERL_HASH_RANDOMIZE_KEYS
        iter->xhv_last_rand = iter->xhv_rand;
#endif
    }

    if (oldentry && HvLAZYDEL(hv)) { /* was deleted earlier? */
	HvLAZYDEL_off(hv);
	hv_free_ent(hv, oldentry);
    }

    iter = HvAUX(hv); /* may been realloced */
#ifdef USE_SAFE_HASHITER
    if (iter->xhv_timestamp != iter->xhv_savedstamp) {
        if (!cophh_fetch_pvs(CopHINTHASH_get(PL_curcop), "unsafe_hashiter",
                             REFCOUNTED_HE_EXISTS))
            Perl_croak(aTHX_ "Attempt to change hash while iterating over it");
    }
#endif
    iter->xhv_eiter = entry;
    return entry;
}

/*
=for apidoc hv_iterkey

Returns the key from the current position of the hash iterator.  See
C<L</hv_iterinit>>.

=cut
*/

char *
Perl_hv_iterkey(pTHX_ HE *entry, I32 *retlen)
{
    PERL_ARGS_ASSERT_HV_ITERKEY;

    if (UNLIKELY(HeKLEN(entry) == HEf_SVKEY)) {
	STRLEN len;
	char * const p = SvPV(HeKEY_sv(entry), len);
	*retlen = len;
	return p;
    }
    else {
	*retlen = HeKLEN(entry);
	return HeKEY(entry);
    }
}

/* unlike hv_iterval(), this always returns a mortal copy of the key */
/*
=for apidoc hv_iterkeysv

Returns the key as an C<SV*> from the current position of the hash
iterator.  The return value will always be a mortal copy of the key.  Also
see C<L</hv_iterinit>>.

=cut
*/

SV *
Perl_hv_iterkeysv(pTHX_ HE *entry)
{
    PERL_ARGS_ASSERT_HV_ITERKEYSV;

    return sv_2mortal(newSVhek(HeKEY_hek(entry)));
}

/*
=for apidoc hv_iterval

Returns the value from the current position of the hash iterator.  See
C<L</hv_iterkey>>.

=cut
*/

SV *
Perl_hv_iterval(pTHX_ HV *hv, HE *entry)
{
    PERL_ARGS_ASSERT_HV_ITERVAL;

    if (UNLIKELY(SvRMAGICAL(hv))) {
	if (mg_find((const SV *)hv, PERL_MAGIC_tied)) {
	    SV* const sv = sv_newmortal();
	    if (HeKLEN(entry) == HEf_SVKEY)
		mg_copy(MUTABLE_SV(hv), sv, (char*)HeKEY_sv(entry), HEf_SVKEY);
	    else
		mg_copy(MUTABLE_SV(hv), sv, HeKEY(entry), HeKLEN(entry));
	    return sv;
	}
    }
    return HeVAL(entry);
}

/*
=for apidoc hv_iternextsv

Performs an C<hv_iternext>, C<hv_iterkey>, and C<hv_iterval> in one
operation.

=cut
*/

SV *
Perl_hv_iternextsv(pTHX_ HV *hv, char **key, I32 *retlen)
{
    HE * const he = hv_iternext_flags(hv, 0);

    PERL_ARGS_ASSERT_HV_ITERNEXTSV;

    if (!he)
	return NULL;
    *key = hv_iterkey(he, retlen);
    return hv_iterval(hv, he);
}

/*

Now a macro in hv.h

=for apidoc hv_magic

Adds magic to a hash.  See L</sv_magic>.

=for apidoc unsharepvn

possibly free a shared string if no one has access to it.
len and hash must both be valid for str.

=for apidoc unshare_hek

possibly free a shared hek if no one has access to it.

=cut
*/

void
Perl_unsharepvn(pTHX_ const char *str, I32 len, U32 hash)
{
    unshare_hek_or_pvn (NULL, str, len, hash);
}


void
Perl_unshare_hek(pTHX_ const HEK *hek)
{
    assert(hek);
    unshare_hek_or_pvn(hek, NULL, 0, 0);
}

/* possibly free a shared string if no one has access to it
   hek if non-NULL takes priority over the other 3, else str, len and hash
   are used.  If so, len and hash must both be valid for str.
 */
STATIC void
S_unshare_hek_or_pvn(pTHX_ const HEK *hek, const char *str, I32 len, U32 hash)
{
    XPVHV* xhv;
    HE *entry;
#ifndef PERL_HASH_SWISS
    HE **oentry;
#endif
    bool is_utf8 = FALSE;
    int k_flags = 0;
    const char * const save = str;
    struct shared_he *he = NULL;

    if (hek) {
        if (HEK_STATIC(hek))
            return;

	/* Find the shared he which is just before us in memory.  */
	he = share_hek_he(hek);
        /* Assert that the caller passed us a genuine (or at least consistent)
           shared hek */
        assert (he->shared_he_he.hent_hek == hek);

        if (he->shared_he_he.he_valu.hent_refcount - 1) {
            --he->shared_he_he.he_valu.hent_refcount;
            return;
        }

        hash = HEK_HASH(hek);
    } else if (len < 0) {
        STRLEN tmplen = -len;
        is_utf8 = TRUE;
        /* See the note in hv_fetch(). --jhi */
        str = (char*)bytes_from_utf8((U8*)str, &tmplen, &is_utf8);
        len = tmplen;
        if (is_utf8)
            k_flags = HVhek_UTF8;
        if (str != save)
            k_flags |= HVhek_WASUTF8 | HVhek_FREEKEY;
    }

    /* what follows was the moral equivalent of:
    if ((Svp = hv_fetch(PL_strtab, tmpsv, FALSE, hash))) {
	if (--*Svp == NULL)
	    hv_delete(PL_strtab, str, len, G_DISCARD, hash);
    } */
    xhv = (XPVHV*)SvANY(PL_strtab);
    /* assert(xhv_array != 0) */
#ifdef PERL_HASH_SWISS
    {
        int collisions = -1;
        /* the shared he knows its slot, no lookup */
        const U32 slot = he
            ? he->shared_he_slot
            : S_swiss_find(aTHX_ PL_strtab, hash, NULL, str, len,
                           k_flags & HVhek_MASK, SWISS_FIND_STRTAB, NULL,
                           &collisions, NULL);
        if (slot == HV_SWISS_NOSLOT)
            entry = NULL;
        else {
            assert(slot <= HvMAX(PL_strtab));
            entry = HvARRAY(PL_strtab)[slot];
            assert(!he || entry == &he->shared_he_he);
            if (--entry->he_valu.hent_refcount == 0) {
#ifdef DEBUGGING
                dVAR;
#endif
                const HEK *fhek = HeKEY_hek(entry);
                DEBUG_H(PerlIO_printf(Perl_debug_log,
                    "HASH delete shared [%d] %u %u\tstrtab{%.*s}\n",
                    (int)slot, (unsigned)xhv->xhv_keys,
                    (unsigned)xhv->xhv_max, (int)HEK_LEN(fhek), HEK_KEY(fhek)));
                S_swiss_erase(PL_strtab, slot);
                if (UNLIKELY(!HEK_STATIC(fhek))) {
                    DEBUG_m(PerlIO_printf(Perl_debug_log,
                        "0x%" UVxf ": unshare_hek(0x%" UVxf ") %ld len\n",
                        PTR2UV(entry), PTR2UV(fhek), (long)HEK_LEN(fhek)));
                    Safefree(entry);
                }
                xhv->xhv_keys--;
            }
        }
    }
#else
    oentry = &HvARRAY(PL_strtab)[ HvHASH_INDEX(hash, HvMAX(PL_strtab)) ];
    if (he) {
	const HE *const he_he = &(he->shared_he_he);
        for (entry = *oentry; entry; oentry = &HeNEXT(entry), entry = *oentry) {
            if (entry == he_he)
                break;
        }
    } else {
        const int flags_masked = k_flags & HVhek_MASK;
        for (entry = *oentry; entry; oentry = &HeNEXT(entry), entry = *oentry) {
            if (HeHASH(entry) != hash)		/* strings can't be equal */
                continue;
            if (HeKLEN(entry) != len)
                continue;
            if (HeKEY(entry) != str && memNE(HeKEY(entry),str,len))	/* is this it? */
                continue;
            if (HeKFLAGS(entry) != flags_masked)
                continue;
            break;
        }
    }

    if (entry) {
        if (--entry->he_valu.hent_refcount == 0) {
#ifdef DEBUGGING
            dVAR;
#endif
            const HEK *fhek = HeKEY_hek(entry);
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                "HASH delete shared [%d] %u %u\tstrtab{%.*s}\n",
                (int)HvHASH_INDEX(hash, HvMAX(PL_strtab)),
                (unsigned)xhv->xhv_keys, (unsigned)xhv->xhv_max,
                (int)HEK_LEN(fhek), HEK_KEY(fhek)));
            *oentry = HeNEXT(entry);
            if (UNLIKELY(!HEK_STATIC(fhek))) {
                DEBUG_m(PerlIO_printf(Perl_debug_log,
                    "0x%" UVxf ": unshare_hek(0x%" UVxf ") %ld len\n",
                    PTR2UV(entry), PTR2UV(fhek), (long)HEK_LEN(fhek)));
                Safefree(entry);
            }
            xhv->xhv_keys--;
        }
    }
#endif /* PERL_HASH_SWISS */

    if (!entry)
	Perl_ck_warner_d(aTHX_ packWARN(WARN_INTERNAL),
			 "Attempt to free nonexistent shared string '%s'%s"
			 pTHX__FORMAT,
			 hek ? HEK_KEY(hek) : str,
			 ((k_flags & HVhek_UTF8) ? " (utf8)" : "") pTHX__VALUE);
    if (k_flags & HVhek_FREEKEY && !(k_flags & HVhek_STATIC)) {
#ifdef DEBUGGING
        dVAR;
#endif
        DEBUG_m(PerlIO_printf(Perl_debug_log, "0x%" UVxf ": unshare_pvn FREEKEY %ld len\n",
                              PTR2UV(str), (long)len));
	Safefree(str);
    }
}

/*
=for apidoc share_hek

get a (constant) string ptr from the global string table.

string will get added if it is not already there.
len and hash must both be valid for str.
A negative len denotes utf8, which is then tried to be downgraded.

The shared hek has a he entry before in memory, and the HEK_KEY
can be used as a SvPVX entry. It needs IsCOW and LEN=0 then.
See L<perlapi/newSVpvn_share>.

=cut
*/
HEK *
Perl_share_hek(pTHX_ const char *str, I32 len, U32 hash)
{
    bool is_utf8 = FALSE;
    int flags = 0;
    const char * const save = str;

    PERL_ARGS_ASSERT_SHARE_HEK;

    if (len < 0) {
        STRLEN tmplen = -len;
        is_utf8 = TRUE;
        /* See the note in hv_fetch(). --jhi */
        str = (char*)bytes_from_utf8((U8*)str, &tmplen, &is_utf8);
        len = tmplen;
        /* If we were able to downgrade here, then than means that we were passed
           in a key which only had chars 0-255, but was utf8 encoded.  */
        if (is_utf8)
            flags = HVhek_UTF8;
        /* If we found we were able to downgrade the string to bytes, then
           we should flag that it needs upgrading on keys or each.  Also flag
           that we need share_hek_flags to free the string.  */
        if (str != save) {
            dVAR;
            PERL_HASH(hash, str, len);
            flags |= HVhek_WASUTF8 | HVhek_FREEKEY;
        }
    }

    return share_hek_flags (str, len, hash, flags);
}

STATIC HEK *
S_share_hek_flags(pTHX_ const char *str, I32 len, U32 hash, int flags)
{
    HE *entry;
#ifdef PERL_HASH_SWISS
    U32 freeslot = HV_SWISS_NOSLOT; /* for the insert */
#endif
    const int flags_masked = flags & HVhek_MASK;
#ifndef PERL_HASH_SWISS
    const U32 hindex = HvHASH_INDEX(hash, HvMAX(PL_strtab));
#endif
    XPVHV * const xhv = (XPVHV*)SvANY(PL_strtab);
    int collisions = -1;

    PERL_ARGS_ASSERT_SHARE_HEK_FLAGS;
    assert(len >= 0);

    /* what follows is the moral equivalent of:

    if (!(Svp = hv_fetch(PL_strtab, str, len, FALSE)))
	hv_store(PL_strtab, str, len, NULL, hash);

	Can't rehash the shared string table, so not sure if it's worth
	counting the number of entries in the linked list
    */

    /* assert(xhv_array != 0) */
#ifdef PERL_HASH_SWISS
    {
        const U32 slot = S_swiss_find(aTHX_ PL_strtab, hash, NULL, str, len,
                                      flags_masked, SWISS_FIND_STRTAB, NULL,
                                      &collisions, &freeslot);
        entry = slot == HV_SWISS_NOSLOT ? NULL : HvARRAY(PL_strtab)[slot];
    }
#else
    entry = HvARRAY(PL_strtab)[hindex];
    for (; entry; entry = HeNEXT(entry)) {
        CHECK_HASH_FLOOD(collisions)
	if (HeHASH(entry) != hash)		/* strings can't be equal */
	    continue;
	if (HeKLEN(entry) != len)
	    continue;
	if (HeKEY(entry) != str && memNE(HeKEY(entry),str,len))	/* is this it? */
	    continue;
	if (HeKFLAGS(entry) != flags_masked)
	    continue;
	break;
    }
#endif

    if (!entry) {
	/* What used to be head of the list.
	   If this is NULL, then we're the first entry for this slot, which
	   means we need to increase fill.  */
#ifdef DEBUGGING
        dVAR;
#endif
	struct shared_he *new_entry;
	HEK *hek;
	char *k;
#ifndef PERL_HASH_SWISS
	HE **const head = &HvARRAY(PL_strtab)[hindex];
	HE *const next = *head;
#endif

	/* We don't actually store a HE from the arena and a regular HEK.
	   Instead we allocate one chunk of memory big enough for both,
	   and put the HEK straight after the HE. This way we can find the
	   HE directly from the HEK.
	*/

	Newx(k, STRUCT_OFFSET(struct shared_he, shared_he_hek.hek_key[0])
                + len + 2, char);
	new_entry = (struct shared_he *)k;
	entry = &(new_entry->shared_he_he);
	hek = &(new_entry->shared_he_hek);
	DEBUG_m(PerlIO_printf(Perl_debug_log,
            "0x%" UVxf ":   share_hek(0x%" UVxf ") %ld len\n",
            PTR2UV(entry), PTR2UV(hek), (long)len));

	Copy(str, HEK_KEY(hek), len, char);
	HEK_KEY(hek)[len] = 0;
	HEK_LEN(hek) = len;
	HEK_HASH(hek) = hash;
	HEK_FLAGS(hek) = (unsigned char)flags_masked;

	/* Still "point" to the HEK, so that other code need not know what
	   we're up to.  */
	HeKEY_hek(entry) = hek;
	entry->he_valu.hent_refcount = 0;
#ifdef PERL_HASH_SWISS
	HeNEXT(entry) = NULL;
	HV_SWISS_RESERVE_FREE(PL_strtab, freeslot);
	{
	    const U32 hindex = S_swiss_insert(PL_strtab, entry, hash, freeslot);
	    new_entry->shared_he_slot = hindex;
	    xhv->xhv_keys++;
	    DEBUG_H(PerlIO_printf(Perl_debug_log,
		"HASH insert shared [%d] %u %u %d\tstrtab{%.*s}\n",
		(int)hindex, (unsigned)xhv->xhv_keys,
		(unsigned)xhv->xhv_max, collisions, (int)len, str));
	}
#else
	HeNEXT(entry) = next;
	*head = entry;

	xhv->xhv_keys++;
        DEBUG_H(PerlIO_printf(Perl_debug_log,
            "HASH insert shared [%d] %u %u %d\tstrtab{%.*s}\n",
            (int)hindex, (unsigned)xhv->xhv_keys,
            (unsigned)xhv->xhv_max, collisions, (int)len, str));

	if (!next) {			/* initial entry? */
	} else if ( DO_HSPLIT(xhv) ) {
            const STRLEN oldsize = xhv->xhv_max + 1;
            DEBUG_H(PerlIO_printf(Perl_debug_log,
                        "HASH split %6u\t%6u => %u\tstrtab\n",
                        (unsigned)XHvTOTALKEYS(xhv), (unsigned)xhv->xhv_max,
                        (unsigned)(oldsize*2)-1));
            hsplit(PL_strtab, oldsize, (U32)(oldsize * 2));
	}
#endif
    }

    ++entry->he_valu.hent_refcount;

    if (flags & HVhek_FREEKEY && !(flags & HVhek_STATIC))
	Safefree(str);

    return HeKEY_hek(entry);
}

/*
=for apidoc hv_placeholders_p

Returns the pointer to modifiable field to the count of hash placeholders,
the deleted elements.
Used as C<HvPLACEHOLDERS(hv)++>

=for apidoc hv_placeholders_get

Returns the count of hash placeholders, deleted elements.
Used as C<HvPLACEHOLDERS_get(hv)>

=for apidoc hv_placeholders_set

Sets the count of hash placeholders, deleted elements.
Used as C<HvPLACEHOLDERS_set(hv, 0)>

=cut
*/

SSize_t *
Perl_hv_placeholders_p(pTHX_ HV *hv)
{
    MAGIC *mg = mg_find((const SV *)hv, PERL_MAGIC_rhash);

    PERL_ARGS_ASSERT_HV_PLACEHOLDERS_P;

    if (!mg) {
	mg = sv_magicext(MUTABLE_SV(hv), 0, PERL_MAGIC_rhash, 0, 0, 0);

	if (!mg) {
	    Perl_die(aTHX_ "panic: hv_placeholders_p");
	}
    }
    return &(mg->mg_len);
}


U32
Perl_hv_placeholders_get(pTHX_ const HV *hv)
{
    MAGIC * const mg = mg_find((const SV *)hv, PERL_MAGIC_rhash);

    PERL_ARGS_ASSERT_HV_PLACEHOLDERS_GET;
    PERL_UNUSED_CONTEXT;

    return mg ? (U32)(mg->mg_len) : 0;
}

void
Perl_hv_placeholders_set(pTHX_ HV *hv, U32 ph)
{
    MAGIC * const mg = mg_find((const SV *)hv, PERL_MAGIC_rhash);

    PERL_ARGS_ASSERT_HV_PLACEHOLDERS_SET;

    if (mg) {
	mg->mg_len = (SSize_t)ph;
    } else if (ph) {
	if (!sv_magicext(MUTABLE_SV(hv), 0, PERL_MAGIC_rhash, 0, 0, ph))
	    Perl_die(aTHX_ "panic: hv_placeholders_set");
    }
    /* else we don't need to add magic to record 0 placeholders.  */
}

STATIC SV *
S_refcounted_he_value(pTHX_ const struct refcounted_he *he)
{
    dVAR;
    SV *value;

    PERL_ARGS_ASSERT_REFCOUNTED_HE_VALUE;

    switch (he->refcounted_he_data[0] & HVrhek_typemask) {
    case HVrhek_undef:
	value = newSV(0);
	break;
    case HVrhek_delete:
	value = PLACEHOLDER;
	break;
    case HVrhek_IV:
	value = newSViv(he->refcounted_he_val.refcounted_he_u_iv);
	break;
    case HVrhek_UV:
	value = newSVuv(he->refcounted_he_val.refcounted_he_u_uv);
	break;
    case HVrhek_PV:
    case HVrhek_PV_UTF8:
	/* Create a string SV that directly points to the bytes in our
	   structure.  */
	value = newSV_type(SVt_PV);
	SvPV_set(value, (char *) he->refcounted_he_data + 1);
	SvCUR_set(value, he->refcounted_he_val.refcounted_he_u_len);
	/* This stops anything trying to free it  */
	SvLEN_set(value, 0);
	SvPOK_on(value);
	SvREADONLY_on(value);
	if ((he->refcounted_he_data[0] & HVrhek_typemask) == HVrhek_PV_UTF8)
	    SvUTF8_on(value);
	break;
    default:
	Perl_croak(aTHX_ "panic: refcounted_he_value bad flags %" UVxf,
		   (UV)he->refcounted_he_data[0]);
    }
    return value;
}

/*
=for apidoc m|HV *|refcounted_he_chain_2hv|const struct refcounted_he *c|U32 flags

Generates and returns a C<HV *> representing the content of a
C<refcounted_he> chain.
C<flags> is currently unused and must be zero.

=cut
*/
HV *
Perl_refcounted_he_chain_2hv(pTHX_ const struct refcounted_he *chain, U32 flags)
{
    dVAR;
    HV *hv;
    U32 placeholders, max;

    if (flags)
	Perl_croak(aTHX_ "panic: refcounted_he_chain_2hv bad flags %" UVxf,
	    (UV)flags);

    /* We could chase the chain once to get an idea of the number of keys,
       and call ksplit.  But for now we start with only 8 entries in its
       array, and split it as hv_common.  */
    hv = newHV();
#ifdef PERL_HASH_SWISS_INLINE
    /* filled directly with HEs */
    HvHEARRAY_on(hv);
#endif
    max = HvMAX(hv);
    if (!HvARRAY(hv)) {
	char *array;
	Newxz(array, PERL_HV_ARRAY_ALLOC_BYTES(max + 1), char);
	HvARRAY(hv) = (HE**)array;
    }

    placeholders = 0;
    while (chain) {
#ifdef USE_ITHREADS
	U32 hash = chain->refcounted_he_hash;
#else
	U32 hash = HEK_HASH(chain->refcounted_he_hek);
#endif
	HE *entry;
	SV *value;
	/* per lookup, as in hv_common [cperl #457] */
	int collisions = -1;
#ifdef PERL_HASH_SWISS
	/* We might have a duplicate key here.  If so, entry is older
	   than the key we've already put in the hash, so skip it. */
	{
#  ifdef USE_ITHREADS
	    if (S_swiss_find(aTHX_ hv, hash, NULL, REF_HE_KEY(chain),
			     (I32)chain->refcounted_he_keylen,
			     chain->refcounted_he_data[0] & HVhek_UTF8,
			     SWISS_FIND_KEY, NULL, &collisions, NULL) != HV_SWISS_NOSLOT)
		goto next_please;
#  else
	    const HEK * const hek = chain->refcounted_he_hek;
	    if (S_swiss_find(aTHX_ hv, hash, hek, HEK_KEY(hek), HEK_LEN(hek),
			     HEK_FLAGS(hek), SWISS_FIND_KEY, NULL,
			     &collisions, NULL) != HV_SWISS_NOSLOT)
		goto next_please;
#  endif
	}
#else
	HE **oentry = &HvARRAY(hv)[ HvHASH_INDEX(hash, max) ];
	entry = *oentry;

	for (; entry; entry = HeNEXT(entry)) {
	    if (HeHASH(entry) == hash) {
		/* We might have a duplicate key here.  If so, entry is older
		   than the key we've already put in the hash, so if they are
		   the same, skip adding entry.  */
#ifdef USE_ITHREADS
		const U32 klen = HeKLEN_UTF8(entry);
		const char *const key = HeKEY(entry);
		if (klen == chain->refcounted_he_keylen
		    && (!!HeKUTF8(entry)
			== !!(chain->refcounted_he_data[0] & HVhek_UTF8))
		    && memEQ(key, REF_HE_KEY(chain), klen))
		    goto next_please;
#else
		if (HeKEY_hek(entry) == chain->refcounted_he_hek)
		    goto next_please;
		if (HeKLEN(entry) == HEK_LEN(chain->refcounted_he_hek)
		    && HeKUTF8(entry) == HEK_UTF8(chain->refcounted_he_hek)
		    && memEQ(HeKEY(entry), HEK_KEY(chain->refcounted_he_hek),
			     HeKLEN(entry)))
		    goto next_please;
#endif
	    }
            CHECK_HASH_FLOOD(collisions)
	}
	assert (!entry);
#endif
	entry = new_HE();

#ifdef USE_ITHREADS
	HeKEY_hek(entry)
	    = share_hek_flags(REF_HE_KEY(chain),
			      chain->refcounted_he_keylen,
			      chain->refcounted_he_hash,
			      (chain->refcounted_he_data[0]
			       & (HVhek_UTF8|HVhek_WASUTF8)));
#else
	HeKEY_hek(entry) = share_hek_hek(chain->refcounted_he_hek);
#endif
	value = refcounted_he_value(chain);
	if (value == PLACEHOLDER)
	    placeholders++;
	HeVAL(entry) = value;

#ifdef PERL_HASH_SWISS
	HeNEXT(entry) = NULL;
	HV_SWISS_RESERVE(hv);
	(void)S_swiss_insert(hv, entry, hash, HV_SWISS_NOSLOT);
#else
	/* Link it into the chain.  */
	HeNEXT(entry) = *oentry;
	*oentry = entry;
#endif

	HvTOTALKEYS(hv)++;
#ifndef PERL_HASH_SWISS
	/* else all keys end up in 8 long chains, a false hash flood */
	if (DO_HSPLIT((XPVHV*)SvANY(hv))) {
	    hsplit(hv, max + 1, (max + 1) * 2);
	    max = HvMAX(hv);
	}
#endif

    next_please:
	chain = chain->refcounted_he_next;
    }

    if (placeholders) {
	clear_placeholders(hv, placeholders);
	HvTOTALKEYS(hv) -= placeholders;
    }

    /* We could check in the loop to see if we encounter any keys with key
       flags, but it's probably not worth it, as this per-hash flag is only
       really meant as an optimisation for things like Storable.  */
    HvHASKFLAGS_on(hv);
    DEBUG_A(Perl_hv_assert(aTHX_ hv));

    return hv;
}

/*
=for apidoc m|SV *|refcounted_he_fetch_pvn|const struct refcounted_he *chain|const char *keypv|STRLEN keylen|U32 hash|U32 flags

Search along a C<refcounted_he> chain for an entry with the key specified
by C<keypv> and C<keylen>.  If C<flags> has the C<REFCOUNTED_HE_KEY_UTF8>
bit set, the key octets are interpreted as UTF-8, otherwise they
are interpreted as Latin-1.  C<hash> is a precomputed hash of the key
string, or zero if it has not been precomputed.  Returns a mortal scalar
representing the value associated with the key, or C<PLACEHOLDER>
if there is no value associated with the key.

=cut
*/

SV *
Perl_refcounted_he_fetch_pvn(pTHX_ const struct refcounted_he *chain,
			 const char *keypv, STRLEN keylen, U32 hash, U32 flags)
{
    dVAR;
    U8 utf8_flag;
    PERL_ARGS_ASSERT_REFCOUNTED_HE_FETCH_PVN;

    assert(keylen <= I32_MAX);
    if (flags & ~(REFCOUNTED_HE_KEY_UTF8|REFCOUNTED_HE_EXISTS))
	Perl_croak(aTHX_ "panic: refcounted_he_fetch_pvn bad flags %" UVxf,
	    (UV)flags);
    if (!chain)
	goto ret;
    if (flags & REFCOUNTED_HE_KEY_UTF8) {
	/* For searching purposes, canonicalise to Latin-1 where possible. */
	const char *keyend = keypv + keylen, *p;
	STRLEN nonascii_count = 0;
	for (p = keypv; p != keyend; p++) {
	    if (! UTF8_IS_INVARIANT(*p)) {
		if (! UTF8_IS_NEXT_CHAR_DOWNGRADEABLE(p, keyend)) {
		    goto canonicalised_key;
                }
		nonascii_count++;
                p++;
	    }
	}
	if (nonascii_count) {
	    char *q;
	    const char *p = keypv, *keyend = keypv + keylen;
	    keylen -= nonascii_count;
	    Newx(q, keylen, char);
	    SAVEFREEPV(q);
	    keypv = q;
	    for (; p != keyend; p++, q++) {
		U8 c = (U8)*p;
                if (UTF8_IS_INVARIANT(c)) {
                    *q = (char) c;
                }
                else {
                    p++;
                    *q = (char) EIGHT_BIT_UTF8_TO_NATIVE(c, *p);
                }
	    }
	}
	flags &= ~REFCOUNTED_HE_KEY_UTF8;
	canonicalised_key: ;
    }
    utf8_flag = (flags & REFCOUNTED_HE_KEY_UTF8) ? HVhek_UTF8 : 0;
    if (!hash)
	PERL_HASH(hash, keypv, keylen);

    for (; chain; chain = chain->refcounted_he_next) {
	if (
#ifdef USE_ITHREADS
	    hash == chain->refcounted_he_hash &&
	    keylen == chain->refcounted_he_keylen &&
	    memEQ(REF_HE_KEY(chain), keypv, keylen) &&
	    utf8_flag == (chain->refcounted_he_data[0] & HVhek_UTF8)
#else
	    hash == HEK_HASH(chain->refcounted_he_hek) &&
	    keylen == (STRLEN)HEK_LEN(chain->refcounted_he_hek) &&
	    memEQ(HEK_KEY(chain->refcounted_he_hek), keypv, keylen) &&
	    utf8_flag == (HEK_FLAGS(chain->refcounted_he_hek) & HVhek_UTF8)
#endif
	) {
	    if (flags & REFCOUNTED_HE_EXISTS)
		return (chain->refcounted_he_data[0] & HVrhek_typemask)
		    == HVrhek_delete
		    ? NULL : SV_YES;
	    return sv_2mortal(refcounted_he_value(chain));
	}
    }
  ret:
    return flags & REFCOUNTED_HE_EXISTS ? NULL : PLACEHOLDER;
}

/*
=for apidoc m|SV *|refcounted_he_fetch_pv|const struct refcounted_he *chain|const char *key|U32 hash|U32 flags

Like L</refcounted_he_fetch_pvn>, but takes a nul-terminated string
instead of a string/length pair.

=cut
*/

SV *
Perl_refcounted_he_fetch_pv(pTHX_ const struct refcounted_he *chain,
			 const char *key, U32 hash, U32 flags)
{
    PERL_ARGS_ASSERT_REFCOUNTED_HE_FETCH_PV;
    return refcounted_he_fetch_pvn(chain, key, strlen(key), hash, flags);
}

/*
=for apidoc m|SV *|refcounted_he_fetch_sv|const struct refcounted_he *chain|SV *key|U32 hash|U32 flags

Like L</refcounted_he_fetch_pvn>, but takes a Perl scalar instead of a
string/length pair.

=cut
*/

SV *
Perl_refcounted_he_fetch_sv(pTHX_ const struct refcounted_he *chain,
			 SV *key, U32 hash, U32 flags)
{
    const char *keypv;
    STRLEN keylen;
    PERL_ARGS_ASSERT_REFCOUNTED_HE_FETCH_SV;
    if (flags & REFCOUNTED_HE_KEY_UTF8)
	Perl_croak(aTHX_ "panic: refcounted_he_fetch_sv bad flags %" UVxf,
	    (UV)flags);
    keypv = SvPV_const(key, keylen);
    if (SvUTF8(key))
	flags |= REFCOUNTED_HE_KEY_UTF8;
    if (!hash && SvIsCOW_shared_hash(key))
	hash = SvSHARED_HASH(key);
    return refcounted_he_fetch_pvn(chain, keypv, keylen, hash, flags);
}

/*
=for apidoc m|struct refcounted_he *|refcounted_he_new_pvn|struct refcounted_he *parent|const char *keypv|STRLEN keylen|U32 hash|SV *value|U32 flags

Creates a new C<refcounted_he>.  This consists of a single key/value
pair and a reference to an existing C<refcounted_he> chain (which may
be empty), and thus forms a longer chain.  When using the longer chain,
the new key/value pair takes precedence over any entry for the same key
further along the chain.

The new key is specified by C<keypv> and C<keylen>.  If C<flags> has
the C<REFCOUNTED_HE_KEY_UTF8> bit set, the key octets are interpreted
as UTF-8, otherwise they are interpreted as Latin-1.  C<hash> is
a precomputed hash of the key string, or zero if it has not been
precomputed.

C<value> is the scalar value to store for this key.  C<value> is copied
by this function, which thus does not take ownership of any reference
to it, and later changes to the scalar will not be reflected in the
value visible in the C<refcounted_he>.  Complex types of scalar will not
be stored with referential integrity, but will be coerced to strings.
C<value> may be either null or C<PLACEHOLDER> to indicate that no
value is to be associated with the key; this, as with any non-null value,
takes precedence over the existence of a value for the key further along
the chain.

C<parent> points to the rest of the C<refcounted_he> chain to be
attached to the new C<refcounted_he>.  This function takes ownership
of one reference to C<parent>, and returns one reference to the new
C<refcounted_he>.

=cut
*/

struct refcounted_he *
Perl_refcounted_he_new_pvn(pTHX_ struct refcounted_he *parent,
	const char *keypv, STRLEN keylen, U32 hash, SV *value, U32 flags)
{
    dVAR;
    STRLEN value_len = 0;
    const char *value_p = NULL;
    bool is_pv;
    char value_type;
    char hekflags;
    STRLEN key_offset = 1;
    struct refcounted_he *he;
    PERL_ARGS_ASSERT_REFCOUNTED_HE_NEW_PVN;

    if (!value || value == PLACEHOLDER) {
	value_type = HVrhek_delete;
    } else if (SvPOK(value)) {
	value_type = HVrhek_PV;
    } else if (SvIOK(value)) {
	value_type = SvUOK((const SV *)value) ? HVrhek_UV : HVrhek_IV;
    } else if (!SvOK(value)) {
	value_type = HVrhek_undef;
    } else {
	value_type = HVrhek_PV;
    }
    is_pv = value_type == HVrhek_PV;
    if (is_pv) {
	/* Do it this way so that the SvUTF8() test is after the SvPV, in case
	   the value is overloaded, and doesn't yet have the UTF-8flag set.  */
	value_p = SvPV_const(value, value_len);
	if (SvUTF8(value))
	    value_type = HVrhek_PV_UTF8;
	key_offset = value_len + 2;
    }
    hekflags = value_type;

    if (flags & REFCOUNTED_HE_KEY_UTF8) {
	/* Canonicalise to Latin-1 where possible. */
	const char *keyend = keypv + keylen, *p;
	STRLEN nonascii_count = 0;
	for (p = keypv; p != keyend; p++) {
	    if (! UTF8_IS_INVARIANT(*p)) {
		if (! UTF8_IS_NEXT_CHAR_DOWNGRADEABLE(p, keyend)) {
		    goto canonicalised_key;
                }
		nonascii_count++;
                p++;
	    }
	}
	if (nonascii_count) {
	    char *q;
	    const char *p = keypv, *keyend = keypv + keylen;
	    keylen -= nonascii_count;
	    Newx(q, keylen, char);
	    SAVEFREEPV(q);
	    keypv = q;
	    for (; p != keyend; p++, q++) {
		U8 c = (U8)*p;
                if (UTF8_IS_INVARIANT(c)) {
                    *q = (char) c;
                }
                else {
                    p++;
                    *q = (char) EIGHT_BIT_UTF8_TO_NATIVE(c, *p);
                }
	    }
	}
	flags &= ~REFCOUNTED_HE_KEY_UTF8;
	canonicalised_key: ;
    }
    if (flags & REFCOUNTED_HE_KEY_UTF8)
	hekflags |= HVhek_UTF8;
    if (!hash)
	PERL_HASH(hash, keypv, keylen);

#ifdef USE_ITHREADS
    he = (struct refcounted_he*)
	PerlMemShared_malloc(sizeof(struct refcounted_he) - 1
			     + keylen
			     + key_offset);
#else
    he = (struct refcounted_he*)
	PerlMemShared_malloc(sizeof(struct refcounted_he) - 1
			     + key_offset);
#endif

    he->refcounted_he_next = parent;

    if (is_pv) {
	Copy(value_p, he->refcounted_he_data + 1, value_len + 1, char);
	he->refcounted_he_val.refcounted_he_u_len = value_len;
    } else if (value_type == HVrhek_IV) {
	he->refcounted_he_val.refcounted_he_u_iv = SvIVX(value);
    } else if (value_type == HVrhek_UV) {
	he->refcounted_he_val.refcounted_he_u_uv = SvUVX(value);
    }

#ifdef USE_ITHREADS
    he->refcounted_he_hash = hash;
    he->refcounted_he_keylen = keylen;
    Copy(keypv, he->refcounted_he_data + key_offset, keylen, char);
#else
    he->refcounted_he_hek = share_hek_flags(keypv, keylen, hash, hekflags);
#endif

    he->refcounted_he_data[0] = hekflags;
    he->refcounted_he_refcnt = 1;

    return he;
}

/*
=for apidoc m|struct refcounted_he *|refcounted_he_new_pv|struct refcounted_he *parent|const char *key|U32 hash|SV *value|U32 flags

Like L</refcounted_he_new_pvn>, but takes a nul-terminated string instead
of a string/length pair.

=cut
*/

struct refcounted_he *
Perl_refcounted_he_new_pv(pTHX_ struct refcounted_he *parent,
	const char *key, U32 hash, SV *value, U32 flags)
{
    PERL_ARGS_ASSERT_REFCOUNTED_HE_NEW_PV;
    return refcounted_he_new_pvn(parent, key, strlen(key), hash, value, flags);
}

/*
=for apidoc m|struct refcounted_he *|refcounted_he_new_sv|struct refcounted_he *parent|SV *key|U32 hash|SV *value|U32 flags

Like L</refcounted_he_new_pvn>, but takes a Perl scalar instead of a
string/length pair.

=cut
*/

struct refcounted_he *
Perl_refcounted_he_new_sv(pTHX_ struct refcounted_he *parent,
	SV *key, U32 hash, SV *value, U32 flags)
{
    const char *keypv;
    STRLEN keylen;
    PERL_ARGS_ASSERT_REFCOUNTED_HE_NEW_SV;
    if (flags & REFCOUNTED_HE_KEY_UTF8)
	Perl_croak(aTHX_ "panic: refcounted_he_new_sv bad flags %" UVxf,
	    (UV)flags);
    keypv = SvPV_const(key, keylen);
    if (SvUTF8(key))
	flags |= REFCOUNTED_HE_KEY_UTF8;
    if (!hash && SvIsCOW_shared_hash(key))
	hash = SvSHARED_HASH(key);
    return refcounted_he_new_pvn(parent, keypv, keylen, hash, value, flags);
}

/*
=for apidoc m|void|refcounted_he_free|struct refcounted_he *he

Decrements the reference count of a C<refcounted_he> by one.  If the
reference count reaches zero the structure's memory is freed, which
(recursively) causes a reduction of its parent C<refcounted_he>'s
reference count.  It is safe to pass a null pointer to this function:
no action occurs in this case.

=cut
*/

void
Perl_refcounted_he_free(pTHX_ struct refcounted_he *he) {
#ifdef USE_ITHREADS
    dVAR;
#endif
    PERL_UNUSED_CONTEXT;

    while (he) {
	struct refcounted_he *copy;
	U32 new_count;

	HINTS_REFCNT_LOCK;
	new_count = --he->refcounted_he_refcnt;
	HINTS_REFCNT_UNLOCK;
	
	if (new_count) {
	    return;
	}

#ifndef USE_ITHREADS
	unshare_hek_or_pvn (he->refcounted_he_hek, 0, 0, 0);
#endif
	copy = he;
	he = he->refcounted_he_next;
	PerlMemShared_free(copy);
    }
}

/*
=for apidoc m|struct refcounted_he *|refcounted_he_inc|struct refcounted_he *he

Increment the reference count of a C<refcounted_he>.  The pointer to the
C<refcounted_he> is also returned.  It is safe to pass a null pointer
to this function: no action occurs and a null pointer is returned.

=cut
*/

struct refcounted_he *
Perl_refcounted_he_inc(pTHX_ struct refcounted_he *he)
{
#ifdef USE_ITHREADS
    dVAR;
#endif
    PERL_UNUSED_CONTEXT;
    if (he) {
	HINTS_REFCNT_LOCK;
	he->refcounted_he_refcnt++;
	HINTS_REFCNT_UNLOCK;
    }
    return he;
}

/*
=for apidoc cop_fetch_label

Returns the label attached to a cop, and stores its length in bytes into
C<*len>.
Upon return, C<*flags> will be set to either C<SVf_UTF8> or 0.

Alternatively, use the macro L</C<CopLABEL_len_flags>>;
or if you don't need to know if the label is UTF-8 or not, the macro
L</C<CopLABEL_len>>;
or if you additionally dont need to know the length, L</C<CopLABEL>>.

=cut
*/

/* pp_entereval is aware that labels are stored with a key ':' at the top of
   the linked list.  */
const char *
Perl_cop_fetch_label(pTHX_ COP *const cop, STRLEN *len, U32 *flags) {
    struct refcounted_he *const chain = cop->cop_hints_hash;

    PERL_ARGS_ASSERT_COP_FETCH_LABEL;
    PERL_UNUSED_CONTEXT;

    if (!chain)
	return NULL;
#ifdef USE_ITHREADS
    if (chain->refcounted_he_keylen != 1)
	return NULL;
    if (*REF_HE_KEY(chain) != ':')
	return NULL;
#else
    if ((STRLEN)HEK_LEN(chain->refcounted_he_hek) != 1)
	return NULL;
    if (*HEK_KEY(chain->refcounted_he_hek) != ':')
	return NULL;
#endif
    /* Stop anyone trying to really mess us up by adding their own value for
       ':' into %^H  */
    if ((chain->refcounted_he_data[0] & HVrhek_typemask) != HVrhek_PV
	&& (chain->refcounted_he_data[0] & HVrhek_typemask) != HVrhek_PV_UTF8)
	return NULL;

    if (len)
	*len = chain->refcounted_he_val.refcounted_he_u_len;
    if (flags) {
	*flags = ((chain->refcounted_he_data[0] & HVrhek_typemask)
		  == HVrhek_PV_UTF8) ? SVf_UTF8 : 0;
    }
    return chain->refcounted_he_data + 1;
}

/*
=for apidoc cop_store_label

Save a label into a C<cop_hints_hash>.
You need to set flags to C<SVf_UTF8>
for a UTF-8 label.  Any other flag is ignored.

=cut
*/

void
Perl_cop_store_label(pTHX_ COP *const cop, const char *label, STRLEN len,
		     U32 flags)
{
    SV *labelsv;
    PERL_ARGS_ASSERT_COP_STORE_LABEL;

    if (flags & ~(SVf_UTF8))
	Perl_croak(aTHX_ "panic: cop_store_label illegal flag bits 0x%" UVxf,
		   (UV)flags);
    labelsv = newSVpvn_flags(label, len, SVs_TEMP);
    if (flags & SVf_UTF8)
	SvUTF8_on(labelsv);
    cop->cop_hints_hash
	= refcounted_he_new_pvs(cop->cop_hints_hash, ":", labelsv, 0);
}

/*
=for apidoc hv_assert

Check that a hash is in an internally consistent state.

=cut
*/

#ifdef DEBUGGING

void
Perl_hv_assert(pTHX_ HV *hv)
{
    dVAR;
    HE* entry;
    int withflags = 0;
    int placeholders = 0;
    int real = 0;
    int bad = 0;
    const U32 riter = HvRITER_get(hv);
    HE *eiter = HvEITER_get(hv);

    PERL_ARGS_ASSERT_HV_ASSERT;

    (void)hv_iterinit(hv);

    while ((entry = hv_iternext_flags(hv, HV_ITERNEXT_WANTPLACEHOLDERS))) {
        const HEK* hek = HeKEY_hek(entry);
	/* sanity check the values */
	if (HeVAL(entry) == PLACEHOLDER)
	    placeholders++;
	else
	    real++;
        if (hv == PL_strtab)
            assert(entry == &(share_hek_he(hek)->shared_he_he));
        else if (HvSHAREKEYS(hv) && !HEK_UNSHARED(hek)) {
            /* not the HEK copy of a short inline key */
            struct shared_he *he = share_hek_he(hek);
            assert(he->shared_he_he.hent_hek == hek);
        }
	/* sanity check the keys */
	if (HEK_IS_SVKEY(hek)) {
	    NOOP;   /* Don't know what to check on SV keys.  */
	} else if (HEK_UTF8(hek)) {
	    withflags++;
	    if (HEK_WASUTF8(hek)) {
		PerlIO_printf(Perl_debug_log,
			    "hash key has both WASUTF8 and UTF8: '%.*s'\n",
			    (int)HEK_LEN(hek),  HEK_KEY(hek));
		bad = 1;
	    }
	} else if (HEK_WASUTF8(hek))
	    withflags++;
    }
    if (!SvTIED_mg((const SV *)hv, PERL_MAGIC_tied)) {
	static const char bad_count[] = "Count %d %s(s), but hash reports %d\n";
	const int nhashkeys = HvUSEDKEYS(hv);
	const int nhashplaceholders = HvPLACEHOLDERS_get(hv);

	if (nhashkeys != real) {
	    PerlIO_printf(Perl_debug_log, bad_count, real, "keys", nhashkeys );
	    bad = 1;
	}
	if (nhashplaceholders != placeholders) {
	    PerlIO_printf(Perl_debug_log, bad_count, placeholders, "placeholder", nhashplaceholders );
	    bad = 1;
	}
    }
    if (withflags && ! HvHASKFLAGS(hv)) {
	PerlIO_printf(Perl_debug_log,
		    "Hash has HASKFLAGS off but I count %d key(s) with flags\n",
		    withflags);
	bad = 1;
    }
    if (bad) {
	sv_dump(MUTABLE_SV(hv));
    }
    HvRITER_set(hv, riter);		/* Restore hash iterator state */
    HvEITER_set(hv, eiter);
}

#endif

#ifdef TEST_POWER2
/* correctness and speed of alternate power of 2 calculations.
   compare to the 2x slower Perl_hv_ksplit:
    while ((newsize & (1 + ~newsize)) != newsize) {
	newsize &= ~(newsize & (1 + ~newsize));	- get proper power of 2
    }

   `sh cflags "optimize='-g -O2'" hv.o` -DTEST_POWER2 hv.c; mpb -e'study %a'
 */
/* the fallback */
PERL_STATIC_INLINE
U32 flt_power2_fb(U32 k) {
    return 1 << (U32)ceil((double)Perl_log((NV)k) * M_LOG2E);
}
/* the fastest, like 10^8 faster */
#ifdef HAS_BUILTIN_CLZ
PERL_STATIC_INLINE
U32 clz_power2(U32 k) {
    return 1 << (32 - __builtin_clz(k-1));
}
#endif
/* the 2nd fastest via doubles */
PERL_STATIC_INLINE
U32 flt_power2(U32 k) {
#ifdef HAS_LOG2
    return 1 << (U32)ceil(log2((double)k));
#else
    /* the fallback */
    return 1 << (U32)ceil((double)Perl_log((NV)k) * M_LOG2E);
#endif
}
PERL_STATIC_INLINE
U32 core_power2(U32 newsize) {
    U32 newmax = newsize;
    while ((newsize & (1 + ~newsize)) != newsize) {
        newsize &= ~(newsize & (1 + ~newsize));	/* get proper power of 2 */
    }
    if (newsize < newmax)
	newsize *= 2;
    return newsize;
}
static
U32 test_all(U32 j) {
    U32 pj, other;
#ifdef HAS_BUILTIN_CLZ
    pj    = clz_power2(j);
    other = flt_power2_fb(j);
    if (pj != other)
        PerlIO_printf(Perl_debug_log, "error: clz vs flt (%u) => %u != %u\n",
                      j, pj, other);
#endif
#ifdef HAS_LOG2
    pj    = flt_power2(j);
    other = flt_power2_fb(j);
    if (pj != other)
        PerlIO_printf(Perl_debug_log, "error: fast vs slow (%u) => %u != %u\n",
                      j, pj, other);
#else
    pj    = flt_power2(j);
#endif
    other = core_power2(j);
    if (pj != other)
        PerlIO_printf(Perl_debug_log, "error: new vs old (%u) => %u != %u\n",
                      j, pj, other);
    return pj;
}

#ifdef _MSC_VER
#define rdtsc() __rdtsc()
#else
static __inline__
unsigned long long int rdtsc()
{
#ifdef __x86_64__
    unsigned int a, d;
    __asm__ volatile ("rdtsc" : "=a" (a), "=d" (d));
    return (unsigned long)a | ((unsigned long)d << 32);
#elif defined(__i386__)
    unsigned long long int x;
    __asm__ volatile ("rdtsc" : "=A" (x));
    return x;
#else
    return 0;
#endif
}
#endif

void test_power2() {
    int i;
    PerlIO_printf(Perl_debug_log, "test power2 correctness:\n");
    for (i=2; i<=31; i++) {
        U32 pj, pk;
        U32 k = 1<<i;
        pj = test_all(k-1);
        PerlIO_printf(Perl_debug_log, "2^%2d-1=%8u => %8u\n", i, k-1, pj);
        pk = test_all(k);
        PerlIO_printf(Perl_debug_log, "2^%2d  =%8u => %8u\n", i, k, pk);
        if (pk != pj)
            PerlIO_printf(Perl_debug_log, "error: %8u != %8u\n", pj, pk);
        pj = test_all(k+1);
        PerlIO_printf(Perl_debug_log, "2^%2d+1=%8u => %8u\n", i, k+1, pj);
        if (pk == pj)
            PerlIO_printf(Perl_debug_log, "error: %8u == %8u\n", pj, pk);

        pk = test_all(k+2);
        PerlIO_printf(Perl_debug_log, "2^%2d+2=%8u => %8u\n", i, k+2, pk);
        if (pk != pj)
            PerlIO_printf(Perl_debug_log, "error: %8u != %8u\n", pj, pk);
        PerlIO_printf(Perl_debug_log, "\n");
    }
    /* speed: while loop as in core vs our ceil/log2 */
    PerlIO_printf(Perl_debug_log, "test power2 speed:\n");
    {
        U32 j;
        U64 tm;
#define MAX_LOOP 536870912
#ifndef HAS_LOG2
        PerlIO_printf(Perl_debug_log, "have no fast log2, use fallback\n");
#endif

#ifdef HAS_BUILTIN_CLZ
        tm = rdtsc();
        for (j=2; j<=MAX_LOOP; j+=7) {
            clz_power2(j);
        }
        PerlIO_printf(Perl_debug_log, "time clz:        %12llu\n", rdtsc()-tm);
#endif
        tm = rdtsc();
        for (j=2; j<=MAX_LOOP; j+=7) {
            flt_power2(j);
        }
        PerlIO_printf(Perl_debug_log, "time ceil(log2): %12llu\n", rdtsc()-tm);
        tm = rdtsc();
        for (j=2; j<=MAX_LOOP; j+=7) {
            core_power2(j);
        }
        PerlIO_printf(Perl_debug_log, "time old core:   %12llu\n", rdtsc()-tm);
    }
}

#endif

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
