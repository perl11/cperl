/*    av.c
 *
 *    Copyright (C) 1991, 1992, 1993, 1994, 1995, 1996, 1997, 1998, 1999, 2000,
 *    2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008 by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/*
 * '...for the Entwives desired order, and plenty, and peace (by which they
 *  meant that things should remain where they had set them).' --Treebeard
 *
 *     [p.476 of _The Lord of the Rings_, III/iv: "Treebeard"]
 */

/*
=head1 Array Manipulation Functions
*/

#include "EXTERN.h"
#define PERL_IN_AV_C
#include "perl.h"

/*
=for apidoc av_reify

The elements of the @_ argarray, marked as !AvREAL && AvREIFY, become
real refcounted SVs.

Bumps the refcount for every non-empty value, and clears all the
invalid values.

Sets AvREIFY_off and AvREAL_on.

AvREAL arrays handle refcounts of the elements, !AvREAL arrays ignore them.

=cut
*/

void
Perl_av_reify(pTHX_ AV *av)
{
    SSize_t key;

    PERL_ARGS_ASSERT_AV_REIFY;
    assert(SvTYPE(av) == SVt_PVAV);

    if (AvREAL(av))
	return;
#ifdef DEBUGGING
    if (SvTIED_mg((const SV *)av, PERL_MAGIC_tied))
	Perl_ck_warner_d(aTHX_ packWARN(WARN_DEBUGGING), "av_reify called on tied array");
#endif
    key = AvMAX(av) + 1;
    while (key > AvFILLp(av) + 1)
	AvARRAY(av)[--key] = NULL;
    while (key) {
	SV * const sv = AvARRAY(av)[--key];
	if (sv != UNDEF)
	    SvREFCNT_inc_simple_void(sv);
    }
    key = AvARRAY(av) - AvALLOC(av);
    while (key)
	AvALLOC(av)[--key] = NULL;
    AvREIFY_off(av);
    AvREAL_on(av);
}

/*
=head1 Native Arrays

Native arrays, C<my int @a>, C<my uint @a> and C<my num @a>, store the
raw IV, UV or NV values in C<AvALLOC>, without SVs, see F<av.h> and
L<perltypes/"Native arrays">. The C<av_> API boxes and unboxes the
values: C<av_fetch> returns a mortal copy or an lvalue proxy,
C<av_store> converts and frees the value. C<AvARRAY> must not be used
on them.

=for apidoc av_native_type

Returns the C<SVpav_NATIVE_INT>, C<SVpav_NATIVE_UINT> or
C<SVpav_NATIVE_NUM> flag for the native type stash C<int>, C<uint> or
C<num>, or 0. C<num> only when a NV fits into a pointer.

=cut
*/

U32
Perl_av_native_type(const HV *stash)
{
    const char *name;
    I32 len;
    if (!stash || !(name = HvNAME(stash)))
        return 0;
    len = HvNAMELEN(stash);
    if (len > 6 && memEQs(name, 6, "main::")) {
        name += 6;
        len -= 6;
    }
    if (memEQs(name, len, "int"))
        return SVpav_NATIVE_INT;
    if (memEQs(name, len, "uint"))
        return SVpav_NATIVE_UINT;
#ifdef PERL_NATIVE_NUM
    if (memEQs(name, len, "num"))
        return SVpav_NATIVE_NUM;
#endif
    return 0;
}

/* Grows the buffer of the native array to hold the index key */
static void
S_av_native_extend(pTHX_ AV *av, SSize_t key)
{
    const Size_t size = AvNATIVE_SIZE(av);
    char *alloc = (char *)AvALLOC(av);
    char * const ary = (char *)AvNATIVE_ARRAY(av);
    SSize_t newmax;

    PERL_ARGS_ASSERT_AV_NATIVE_EXTEND;
    if (key <= AvMAX(av))
        return;
    if (alloc != ary) {
        /* shifted: move the elements back to the start */
        Move(ary, alloc, (AvFILLp(av) + 1) * size, char);
        AvMAX(av) += (ary - alloc) / size;
        AvNATIVE_ARRAY(av) = (SV **)alloc;
        if (key <= AvMAX(av))
            return;
    }
    newmax = AvMAX(av) / 5;
    newmax = key > SSize_t_MAX - newmax ? SSize_t_MAX : key + newmax;
    if (newmax < 3)
        newmax = 3;
    if ((Size_t)newmax >= (Size_t)(SSize_t_MAX / size))
        croak_no_mem();
    Renew(alloc, (newmax + 1) * size, char);
    AvALLOC(av) = (SV **)alloc;
    AvNATIVE_ARRAY(av) = (SV **)alloc;
    AvMAX(av) = newmax;
}

/* Makes key a valid index of the native array. The new elements are 0 */
static void
S_av_native_grow(pTHX_ AV *av, SSize_t key)
{
    PERL_ARGS_ASSERT_AV_NATIVE_GROW;
    if (key > AvFILLp(av)) {
        const Size_t size = AvNATIVE_SIZE(av);
        if (UNLIKELY(AvSHAPED(av)))
            /* diag_listed_as: Array index out of bounds %s[%d] */
            Perl_croak(aTHX_ "Array index out of bounds %s[%" IVdf "]",
                       "", (IV)key);
        if (key > AvMAX(av))
            S_av_native_extend(aTHX_ av, key);
        /* 0, 0 and 0.0 are all bits zero */
        Zero((char *)AvNATIVE_ARRAY(av) + (AvFILLp(av) + 1) * size,
             (key - AvFILLp(av)) * size, char);
        AvFILLp(av) = key;
    }
}

/*
=for apidoc av_native_box

Returns a new SV with the value of the element C<key> of the native
array, which must be in its range. The caller owns the reference.

=cut
*/

SV *
Perl_av_native_box(pTHX_ AV *av, SSize_t key)
{
    PERL_ARGS_ASSERT_AV_NATIVE_BOX;
    assert(AvNATIVE(av));
    assert(key >= 0 && key <= AvFILLp(av));
    if (AvNATIVE_NUM(av))
        return newSVnv(AvNVARRAY(av)[key]);
    if (AvNATIVE_UINT(av))
        return newSVuv(AvUVARRAY(av)[key]);
    return newSViv(AvIVARRAY(av)[key]);
}

/*
=for apidoc av_native_store_sv

Converts the value of C<sv> to the native type of the array, as
C<int()> or C<0+> would, without get magic, and stores it at the index
C<key>. Extends the array with 0 elements if needed. C<sv> is not
freed.

=cut
*/

void
Perl_av_native_store_sv(pTHX_ AV *av, SSize_t key, SV *sv)
{
    void *slot;
    PERL_ARGS_ASSERT_AV_NATIVE_STORE_SV;
    assert(AvNATIVE(av));
    /* convert first, it may die or change the array */
    if (AvNATIVE_NUM(av)) {
        const NV nv = SvNV_nomg(sv);
        slot = av_native_slot(av, key);
        *(NV *)slot = nv;
    }
    else if (AvNATIVE_UINT(av)) {
        const UV uv = SvUV_nomg(sv);
        slot = av_native_slot(av, key);
        *(UV *)slot = uv;
    }
    else {
        const IV iv = SvIV_nomg(sv);
        slot = av_native_slot(av, key);
        *(IV *)slot = iv;
    }
}

/*
=for apidoc av_native_slot

Returns a pointer to the raw IV, UV or NV of the element C<key> of the
native array, for a store. Extends the array with 0 elements if
needed, a negative C<key> counts from the end. Croaks on a readonly
array. The pointer is valid until the array is changed.

=cut
*/

void *
Perl_av_native_slot(pTHX_ AV *av, SSize_t key)
{
    PERL_ARGS_ASSERT_AV_NATIVE_SLOT;
    assert(AvNATIVE(av));
    if (UNLIKELY(SvREADONLY(av)))
	croak_no_modify_sv(MUTABLE_SV(av));
    if (key < 0) {
        const SSize_t orig = key;
        key += AvFILLp(av) + 1;
        if (key < 0)
            /* diag_listed_as: Modification of non-creatable array value attempted, subscript %d */
            Perl_croak(aTHX_ PL_no_aelem, (int)orig);
    }
    S_av_native_grow(aTHX_ av, key);
    return (char *)AvNATIVE_ARRAY(av) + key * AvNATIVE_SIZE(av);
}

/*
=for apidoc av_native_elem

Returns a new mortal lvalue proxy for the element C<key> of the native
array: a PVLV with C<PERL_MAGIC_nativeelem> magic, whose get and set
magic read and write the element, as a tied element. The array is
refcounted by the proxy. Used for C<\$a[0]>, the aliases of C<foreach>,
C<map>, C<grep> and sub arguments, and C<local $a[0]>.

=cut
*/

SV *
Perl_av_native_elem(pTHX_ AV *av, SSize_t key)
{
    SV * const sv = sv_newmortal();
    MAGIC *mg;
    PERL_ARGS_ASSERT_AV_NATIVE_ELEM;
    assert(AvNATIVE(av));
    sv_upgrade(sv, SVt_PVLV);
    LvTYPE(sv) = 't';
    LvTARG(sv) = sv; /* fake (SV**), not refcounted */
    if (key >= 0 && key <= AvFILLp(av)) {
        if (AvNATIVE_NUM(av))
            sv_setnv(sv, AvNVARRAY(av)[key]);
        else if (AvNATIVE_UINT(av))
            sv_setuv(sv, AvUVARRAY(av)[key]);
        else
            sv_setiv(sv, AvIVARRAY(av)[key]);
    }
    mg = sv_magicext(sv, MUTABLE_SV(av), PERL_MAGIC_nativeelem,
                     &PL_vtbl_nativeelem, NULL, 0);
    mg->mg_len = key;
    return sv;
}

/*
=for apidoc av_make_native

Makes C<av> a native array of the type C<SVpav_NATIVE_INT>,
C<SVpav_NATIVE_UINT> or C<SVpav_NATIVE_NUM>, see L</av_native_type>.
Existing elements are converted to the type. Croaks on tied arrays.
Used for the lexical declarations C<my int @a>.

=cut
*/

void
Perl_av_make_native(pTHX_ AV *av, const U32 type)
{
    SSize_t i, fill;
    char *ary;
    PERL_ARGS_ASSERT_AV_MAKE_NATIVE;
    assert(SvTYPE(av) == SVt_PVAV);
    assert(type == SVpav_NATIVE_INT || type == SVpav_NATIVE_UINT
           || type == SVpav_NATIVE_NUM);
    if (AvNATIVE(av)) {
        if (AvNATIVE(av) == type)
            return;
        Perl_croak(aTHX_ "Cannot change the type of a native array");
    }
    if (SvTIED_mg((const SV *)av, PERL_MAGIC_tied))
        Perl_croak(aTHX_ "Cannot make a tied array native");
    fill = AvFILLp(av);
    if (fill >= 0) {
        const SV ** const svs = (const SV **)AvARRAY(av);
        Newx(ary, (fill + 1) * (type == SVpav_NATIVE_NUM ? sizeof(NV) : sizeof(IV)),
             char);
        for (i = 0; i <= fill; i++) {
            SV * const sv = (SV *)svs[i];
            if (type == SVpav_NATIVE_NUM)
                ((NV *)ary)[i] = sv ? SvNV(sv) : 0.0;
            else if (type == SVpav_NATIVE_UINT)
                ((UV *)ary)[i] = sv ? SvUV(sv) : 0;
            else
                ((IV *)ary)[i] = sv ? SvIV(sv) : 0;
        }
    }
    else
        ary = NULL;
    if (AvREAL(av))
        for (i = 0; i <= fill; i++)
            SvREFCNT_dec(AvARRAY(av)[i]);
    if (!AvSTATIC(av))
        Safefree(AvALLOC(av));
    AvREAL_off(av);
    AvREIFY_off(av);
    AvALLOC(av) = (SV **)ary;
    AvNATIVE_ARRAY(av) = (SV **)ary;
    AvMAX(av) = fill;
    SvFLAGS(av) |= type;
    sv_magicext(MUTABLE_SV(av), NULL, PERL_MAGIC_nativearray, NULL, NULL, 0);
}

/*
=for apidoc newAV_native

Creates a new empty native array of the type C<SVpav_NATIVE_INT>,
C<SVpav_NATIVE_UINT> or C<SVpav_NATIVE_NUM>.

=cut
*/

AV *
Perl_newAV_native(pTHX_ const U32 type)
{
    AV * const av = newAV();
    av_make_native(av, type);
    return av;
}

/* the native array with the type and the shape of the old one, for
   the new pad entries of closures, recursion and abandoned lexicals */
AV *
Perl_av_native_like(pTHX_ const AV *proto)
{
    AV * const av = newAV_native(AvNATIVE(proto));
    PERL_ARGS_ASSERT_AV_NATIVE_LIKE;
    if (AvSHAPED(proto)) {
        const SSize_t size = AvMAX(proto) + 1;
        const Size_t esize = AvNATIVE_SIZE(proto);
        char *ary;
        Newxz(ary, size * esize, char);
        AvALLOC(av) = (SV **)ary;
        AvNATIVE_ARRAY(av) = (SV **)ary;
        AvMAX(av) = AvFILLp(av) = size - 1;
        AvSHAPED_on(av);
    }
    return av;
}

/* av_clear, av_undef and av_fill for native arrays.
   A shaped array keeps its size, cleared to 0. */
static void
S_av_native_fill(pTHX_ AV *av, SSize_t fill)
{
    const Size_t size = AvNATIVE_SIZE(av);
    PERL_ARGS_ASSERT_AV_NATIVE_FILL;
    if (UNLIKELY(SvREADONLY(av)))
	croak_no_modify_sv(MUTABLE_SV(av));
    if (UNLIKELY(AvSHAPED(av))) {
        if (fill < 0 && AvALLOC(av))
            Zero(AvNATIVE_ARRAY(av), (AvFILLp(av) + 1) * size, char);
        else if (fill != AvFILLp(av))
            Perl_croak_shaped_array("fill");
        return;
    }
    if (fill < 0) {
        char * const ary = (char *)AvNATIVE_ARRAY(av);
        char * const alloc = (char *)AvALLOC(av);
        if (ary != alloc) {
            AvMAX(av) += (ary - alloc) / size;
            AvNATIVE_ARRAY(av) = (SV **)alloc;
        }
        AvFILLp(av) = -1;
    }
    else if (fill > AvFILLp(av))
        S_av_native_grow(aTHX_ av, fill);
    else
        AvFILLp(av) = fill;
}

/*
=for apidoc av_extend

Pre-extend an array so that it is capable of storing values at indexes
C<0..key>. Thus C<av_extend(av,99)> guarantees that the array can store 100
elements, i.e. that C<av_store(av, 0, sv)> through C<av_store(av, 99, sv)>
on a plain array will work without any further memory allocation.

If the av argument is a tied array then will call the C<EXTEND> tied
array method with an argument of C<(key+1)>.

=cut
*/

void
Perl_av_extend(pTHX_ AV *av, SSize_t key)
{
    MAGIC *mg;

    PERL_ARGS_ASSERT_AV_EXTEND;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(AvNATIVE(av))) {
        S_av_native_extend(aTHX_ av, key);
        return;
    }
    mg = SvTIED_mg((const SV *)av, PERL_MAGIC_tied);
    if (UNLIKELY(mg)) {
	SV *arg1 = sv_newmortal();
        /* NOTE: the API for av_extend() is NOT the same as the tie method EXTEND.
         *
         * The C function takes an *index* (assumes 0 indexed arrays) and ensures
         * that the array is at least as large as the index provided.
         *
         * The tied array method EXTEND takes a *count* and ensures that the array
         * is at least that many elements large. Thus we have to +1 the key when
         * we call the tied method.
         */
	sv_setiv(arg1, (IV)(key + 1));
	Perl_magic_methcall(aTHX_ MUTABLE_SV(av), mg, SV_CONST(EXTEND), G_DISCARD, 1,
			    arg1);
	return;
    }
    av_extend_guts(av,key,&AvMAX(av),&AvALLOC(av),&AvARRAY(av));
}    

/* The guts of av_extend.  *Not* for general use! */
void
Perl_av_extend_guts(pTHX_ AV *av, SSize_t key, SSize_t *maxp, SV ***allocp,
			  SV ***arrayp)
{
    PERL_ARGS_ASSERT_AV_EXTEND_GUTS;

    if (key < -1) /* -1 is legal */
        Perl_croak(aTHX_
            "panic: av_extend_guts() negative count (%" IVdf ")", (IV)key);

    if (key > *maxp) {
	SV** ary;
	SSize_t tmp;
	SSize_t newmax;

#if INTSIZE > 4
        if ((Size_t)key > SSize_t_MAX)
#else
        if (key > I32_MAX)
#endif
	    Perl_croak(aTHX_ "Too many elements");

	if (av && *allocp != *arrayp) {
	    ary = *allocp + AvFILLp(av) + 1;
	    tmp = *arrayp - *allocp;
            if (UNLIKELY(AvSTATIC(av))) { /* copy on grow */
                SV ** const old_alloc = *allocp;
                Newx(*allocp, AvFILLp(av)+1, SV*);
                Copy(old_alloc, *allocp, *maxp + 1, SV*);
                AvSTATIC_off(av);
            } else {
                Move(*arrayp, *allocp, AvFILLp(av)+1, SV*);
            }
            *maxp += tmp;
            *arrayp = *allocp;
	    if (AvREAL(av)) {
		while (tmp)
		    ary[--tmp] = NULL;
	    }
	    if (key > *maxp - 10) {
		newmax = key + *maxp;
		goto resize;
	    }
	}
	else {
	    if (*allocp) {

#ifdef Perl_safesysmalloc_size
		/* Whilst it would be quite possible to move this logic around
		   (as I did in the SV code), so as to set AvMAX(av) early,
		   based on calling Perl_safesysmalloc_size() immediately after
		   allocation, I'm not convinced that it is a great idea here.
		   In an array we have to loop round setting everything to
		   NULL, which means writing to memory, potentially lots
		   of it, whereas for the SV buffer case we don't touch the
		   "bonus" memory. So there there is no cost in telling the
		   world about it, whereas here we have to do work before we can
		   tell the world about it, and that work involves writing to
		   memory that might never be read. So, I feel, better to keep
		   the current lazy system of only writing to it if our caller
		   has a need for more space. NWC  */
		newmax = Perl_safesysmalloc_size((void*)*allocp) /
		    sizeof(const SV *) - 1;

		if (key <= newmax) 
		    goto resized;
#endif 
                /* overflow-safe version of newmax = key + *maxp/5 */
		newmax = *maxp / 5;
                newmax = (key > SSize_t_MAX - newmax)
                            ? SSize_t_MAX : key + newmax;
	      resize:
		{
                    /* it should really be newmax+1 here, but if newmax
                     * happens to equal SSize_t_MAX, then newmax+1 is
                     * undefined. This means technically we croak one
                     * index lower than we should in theory; in practice
                     * its unlikely the system has SSize_t_MAX/sizeof(SV*)
                     * bytes to spare! */
		    MEM_WRAP_CHECK_s(newmax, SV*, "Out of memory during array extend");
		}
#ifdef STRESS_REALLOC
		{
		    SV ** const old_alloc = *allocp;
		    Newx(*allocp, newmax+1, SV*);
		    Copy(old_alloc, *allocp, *maxp + 1, SV*);
                    if (!AvSTATIC(av))
                        Safefree(old_alloc);
                    else
                        AvSTATIC_off(av);
		}
#else
            if (UNLIKELY(av && AvSTATIC(av))) { /* copy on grow */
                SV ** const old_alloc = *allocp;
                Newx(*allocp, newmax+1, SV*);
                Copy(old_alloc, *allocp, *maxp + 1, SV*);
                AvSTATIC_off(av);
            } else {
		Renew(*allocp,newmax+1, SV*);
            }
#endif
#ifdef Perl_safesysmalloc_size
	      resized:
#endif
		ary = *allocp + *maxp + 1;
		tmp = newmax - *maxp;
		if (av == PL_curstack) {	/* Oops, grew stack (via av_store()?) */
		    PL_stack_sp = *allocp + (PL_stack_sp - PL_stack_base);
		    PL_stack_base = *allocp;
		    PL_stack_max = PL_stack_base + newmax;
		}
	    }
	    else {
		newmax = key < 1 ? 1 : key; /* initially 2 elems (not 4) */
		{
                    /* see comment above about newmax+1*/
		    MEM_WRAP_CHECK_s(newmax, SV*, "Out of memory during array extend");
		}
		Newx(*allocp, newmax+1, SV*);
		ary = *allocp + 1;
		tmp = newmax;
		*allocp[0] = NULL;	/* For the stacks */
	    }
	    if (av && AvREAL(av)) {
		while (tmp)
		    ary[--tmp] = NULL;
	    }
	    
	    *arrayp = *allocp;
	    *maxp = newmax;
	}
    }
}

/*
=for apidoc av_fetch

Returns the SV at the specified index in the array.  The C<key> is the
index.  If lval is true, you are guaranteed to get a real SV back (in case
it wasn't real before), which you can then modify.  Check that the return
value is non-null before dereferencing it to a C<SV*>.

See L<perlguts/"Understanding the Magic of Tied Hashes and Arrays"> for
more information on how to use this function on tied arrays. 

The rough perl equivalent is C<$myarray[$key]>.

=cut
*/

static bool
S_adjust_index(pTHX_ AV *av, const MAGIC *mg, SSize_t *keyp)
{
    bool adjust_index = 1;
    if (UNLIKELY(mg)) {
	/* Handle negative array indices 20020222 MJD */
	SV * const ref = SvTIED_obj(MUTABLE_SV(av), mg);
	SvGETMAGIC(ref);
	if (SvROK(ref) && SvOBJECT(SvRV(ref))) {
	    SV * const * const negative_indices_glob =
		hv_fetchs(SvSTASH(SvRV(ref)), NEGATIVE_INDICES_VAR, 0);

	    if (negative_indices_glob && isGV(*negative_indices_glob)
	     && SvTRUE(GvSV(*negative_indices_glob)))
		adjust_index = 0;
	}
    }

    if (adjust_index) {
	*keyp += AvFILL(av) + 1;
	if (*keyp < 0)
	    return FALSE;
    }
    return TRUE;
}

SV**
Perl_av_fetch(pTHX_ AV *av, SSize_t key, I32 lval)
{
    SSize_t neg;
    SSize_t size;

    PERL_ARGS_ASSERT_AV_FETCH;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(SvRMAGICAL(av))) {
        const MAGIC * tied_magic;
        /* native arrays are always magical */
        if (UNLIKELY(AvNATIVE(av))) {
            SV *sv;
            if (key < 0) {
                key += AvFILLp(av) + 1;
                if (key < 0)
                    return NULL;
            }
            if (lval) {
                S_av_native_grow(aTHX_ av, key);
                sv = av_native_elem(av, key);
            }
            else {
                /* a mortal copy */
                if (key > AvFILLp(av))
                    return NULL;
                sv = sv_newmortal();
                sv_upgrade(sv, SVt_PVLV);
                LvTYPE(sv) = 't';
                LvTARG(sv) = sv; /* fake (SV**) */
                if (AvNATIVE_NUM(av))
                    sv_setnv(sv, AvNVARRAY(av)[key]);
                else if (AvNATIVE_UINT(av))
                    sv_setuv(sv, AvUVARRAY(av)[key]);
                else
                    sv_setiv(sv, AvIVARRAY(av)[key]);
            }
            return &(LvTARG(sv));
        }
        tied_magic = mg_find((const SV *)av, PERL_MAGIC_tied);
        if (tied_magic || mg_find((const SV *)av, PERL_MAGIC_regdata)) {
	    SV *sv;
	    if (key < 0) {
		if (!S_adjust_index(aTHX_ av, tied_magic, &key))
                    return NULL;
	    }

            sv = sv_newmortal();
	    sv_upgrade(sv, SVt_PVLV);
	    mg_copy(MUTABLE_SV(av), sv, 0, key);
	    if (!tied_magic) /* for regdata, force leavesub to make copies */
		SvTEMP_off(sv);
	    LvTYPE(sv) = 't';
	    LvTARG(sv) = sv; /* fake (SV**) */
	    return &(LvTARG(sv));
        }
    }

    neg  = (key < 0);
    /* XXX tmp restore old behaviour to make Variable::Magic pass */
    size = (neg ? AvFILL(av): AvFILLp(av)) + 1;
    key += neg * size; /* handle negative index without using branch */

    /* the cast from SSize_t to Size_t allows both (key < 0) and (key >= size)
     * to be tested as a single condition */
    if ((Size_t)key >= (Size_t)size) {
	if (UNLIKELY(neg))
	    return NULL;
        goto emptyness;
    }

    if (!AvARRAY(av)[key]) {
      emptyness:
	return lval ? av_store(av,key,newSV(0)) : NULL;
    }

    return &AvARRAY(av)[key];
}

PERL_STATIC_INLINE void
av_uncow(AV* av) {
    SV ** allocp;
    Newx(allocp, AvFILLp(av), SV*);
    Copy(AvALLOC(av), allocp, AvFILLp(av), SV*);
    AvIsCOW_off(av);
    AvALLOC(av) = allocp;
}

/*
=for apidoc av_store

Stores an SV in an array.  The array index is specified as C<key>.  The
return value will be C<NULL> if the operation failed or if the value did not
need to be actually stored within the array (as in the case of tied
arrays).  Otherwise, it can be dereferenced
to get the C<SV*> that was stored there (= C<val>)).

Note that the caller is responsible for suitably incrementing the reference
count of C<val> before the call, and decrementing it if the function
returned C<NULL>.

Approximate Perl equivalent: C<$myarray[$key] = $val>
or better C<splice(@myarray, $key, 1, $val)>.
It is not exactly like C<$myarray[$key] = $val>, since it replaces the
stored SV with a different SV, rather than just updating the current
SV's value.

See L<perlguts/"Understanding the Magic of Tied Hashes and Arrays"> for
more information on how to use this function on tied arrays.

=cut
*/

SV**
Perl_av_store(pTHX_ AV *av, SSize_t key, SV *val)
{
    SV** ary;

    PERL_ARGS_ASSERT_AV_STORE;
    assert(SvTYPE(av) == SVt_PVAV);

    /* S_regclass relies on being able to pass in a NULL sv
       (unicode_alternate may be NULL).
    */

    if (UNLIKELY(SvRMAGICAL(av))) {
        const MAGIC * tied_magic;
        /* native arrays are always magical */
        if (UNLIKELY(AvNATIVE(av))) {
            /* As for tied arrays: converts val and returns NULL, the
               caller still owns val */
            if (key < 0) {
                key += AvFILLp(av) + 1;
                if (key < 0)
                    return NULL;
            }
            if (val) {
                SvGETMAGIC(val);
                av_native_store_sv(av, key, val);
            }
            else
                S_av_native_grow(aTHX_ av, key);
            return NULL;
        }
        tied_magic = mg_find((const SV *)av, PERL_MAGIC_tied);
        if (tied_magic) {
            if (key < 0) {
		if (!S_adjust_index(aTHX_ av, tied_magic, &key))
                        return 0;
            }
	    if (val) {
		mg_copy(MUTABLE_SV(av), val, 0, key);
	    }
	    return NULL;
        }
    }


    if (key < 0) {
	key += AvFILL(av) + 1;
	if (key < 0)
	    return NULL;
    }

    if (UNLIKELY(AvIsCOW(av)))
        av_uncow(av);
    if (UNLIKELY(SvREADONLY(av) && key >= AvFILL(av)))
	croak_no_modify_sv(av);

    if (!AvREAL(av) && AvREIFY(av))
	av_reify(av);
    if (key > AvMAX(av))
	av_extend(av, key);
    ary = AvARRAY(av);
    if (AvFILLp(av) < key) {
	if (!AvREAL(av)) {
	    if (av == PL_curstack && key > PL_stack_sp - PL_stack_base)
		PL_stack_sp = PL_stack_base + key;	/* XPUSH in disguise */
	    do {
		ary[++AvFILLp(av)] = NULL;
	    } while (AvFILLp(av) < key);
	}
	AvFILLp(av) = key;
    }
    else if (AvREAL(av))
	SvREFCNT_dec(ary[key]);
    ary[key] = val;
    if (UNLIKELY(SvSMAGICAL(av))) {
	const MAGIC *mg = SvMAGIC(av);
	bool set = TRUE;
	for (; mg; mg = mg->mg_moremagic) {
	  if (!isUPPER(mg->mg_type)) continue;
	  if (val) {
	    sv_magic(val, MUTABLE_SV(av), toLOWER(mg->mg_type), 0, key);
	  }
	  if (PL_delaymagic && mg->mg_type == PERL_MAGIC_isa) {
	    PL_delaymagic |= DM_ARRAY_ISA;
	    set = FALSE;
	  }
	}
	if (set)
	   mg_set(MUTABLE_SV(av));
    }
    return &ary[key];
}

/*
=for apidoc av_make

Creates a new AV and populates it with a list of SVs.  The SVs are copied
into the array, so they may be freed after the call to C<av_make>.  The new AV
will have a reference count of 1.

Perl equivalent: C<my @new_array = ($scalar1, $scalar2, $scalar3...);>

=cut
*/

AV *
Perl_av_make(pTHX_ SSize_t size, SV **strp)
{
    AV * const av = MUTABLE_AV(newSV_type(SVt_PVAV));
    /* sv_upgrade does AvREAL_only()  */
    PERL_ARGS_ASSERT_AV_MAKE;
    assert(SvTYPE(av) == SVt_PVAV);

    if (size) {		/* "defined" was returning undef for size==0 anyway. */
        SV** ary;
        SSize_t i;
        SSize_t orig_ix;

	Newx(ary,size,SV*);
	AvALLOC(av) = ary;
	AvARRAY(av) = ary;
	AvMAX(av) = size - 1;
	AvFILLp(av) = -1;
        /* avoid av being leaked if croak when calling magic below */
        EXTEND_MORTAL(1);
        PL_tmps_stack[++PL_tmps_ix] = (SV*)av;
        orig_ix = PL_tmps_ix;

	for (i = 0; i < size; i++) {
	    assert (*strp);

	    /* Don't let sv_setsv swipe, since our source array might
	       have multiple references to the same temp scalar (e.g.
	       from a list slice) */

	    SvGETMAGIC(*strp); /* before newSV, in case it dies */
	    AvFILLp(av)++;
	    ary[i] = newSV(0);
	    sv_setsv_flags(ary[i], *strp,
			   SV_DO_COW_SVSETSV|SV_NOSTEAL);
	    strp++;
	}
        /* disarm av's leak guard */
        if (LIKELY(PL_tmps_ix == orig_ix))
            PL_tmps_ix--;
        else
            PL_tmps_stack[orig_ix] = UNDEF;
    }
    return av;
}

/*
=for apidoc av_init_shaped

Populates the shaped array with empty default values, where the values
depend on the optional type declaration.
undef for none, 0 for int and uint, 0.0 for num, "" for str.
The type can empty, native like int, uint, str, num,
or a coretype like Int, UInt, Str, Num.

Perl equivalent: C<my @a[5]; my int @b[5]; my Int @c[5];>

=cut
*/

AV *
Perl_av_init_shaped(pTHX_ AV* av, const SSize_t size, const HV *type)
{
    SV** ary;
    SSize_t i;
    SV *def = NULL;
    PERL_ARGS_ASSERT_AV_INIT_SHAPED;
    assert(SvTYPE(av) == SVt_PVAV);

    if (type && av_native_type(type)) {
        /* my int @a[5]: native, initialized to 0 */
        const U32 ntype = av_native_type(type);
        char *nary;
        av_make_native(av, ntype);
        Safefree(AvALLOC(av));
        Newxz(nary, size * AvNATIVE_SIZE(av), char);
        AvALLOC(av) = (SV **)nary;
        AvNATIVE_ARRAY(av) = (SV **)nary;
        AvMAX(av)   = size-1;
        AvFILLp(av) = size-1;
        AvSHAPED_on(av);
        return av;
    }
    AvSHAPED_on(av);
    Newx(ary,size,SV*);
    AvALLOC(av) = ary;
    AvARRAY(av) = ary;
    AvMAX(av)   = size-1;
    AvFILLp(av) = size-1;
    if (UNLIKELY(type)) {
        /* for now dispatch only by name. this is just the initializer */
        char *name = HvNAME(type);
        int l      = HvNAMELEN(type);
        if (*name == 'm' && l > 6) { /* old-style main:: type names */
            if (memEQs(name, 6, "main::")) {
                l -= 6;
                assert(l > 0); /* main and "" are not a valid types */
                name += 6;
            }
        }
        if      (memEQs(name, l, "Int")
              || memEQs(name, l, "Numeric"))
            def = newSViv(0);
        else if (memEQs(name, l, "UInt"))
            def = newSVuv(0);
        else if (memEQs(name, l, "Num"))
            def = newSVnv(0.0);
        else if (memEQs(name, l, "Str"))
            def = newSVpvs("");
        else if (memEQs(name, l, "Scalar"))
            def = NULL; /* not UNDEF, it's r-o */
        else if (memEQs(name, l, "int")
              || memEQs(name, l, "uint")
              || memEQs(name, l, "str"))
            ;
        else if (memEQs(name, l, "num")) {
#if IVSIZE != NVSIZE
            name = "Num";
            def = newSVnv(0.0);
            Perl_warner(aTHX_ packWARN(WARN_MISC),
                        "Invalid type for shaped array declaration:"
                        " num on 32-bit used as Num");
#else
            ;
#endif
        }
        else
            /* XXX we might want to pass op_targ down here to display
               the name of the variable */
            Perl_croak(aTHX_ "Invalid type for shaped array declaration: %s\n"
                  "Only coretypes are supported.", name);
        if (LIKELY(!isLOWER(*name))) {   /* no native type */
            if (def)                     /* and !Scalar NULL */
                SvREFCNT(def) += size;
        } else {
            AvREAL_off(av); /* skip clear */
            memset(ary, 0, size*sizeof(SV*));
            return av;
        }
    }
    /* TODO: use a better wordwise_memset. https://github.com/Smattr/memset
       Does it the optimizer for us? */
    for (i = 0; i < size; i++) {
        ary[i] = def;
    }
    return av;
}

/*
=for apidoc av_clear

Frees the all the elements of an array, leaving it empty.
The XS equivalent of C<@array = ()>.  See also L</av_undef>.

Does not free the memory C<av> uses to store its list of scalars.  If
any destructors are triggered as a result, C<av> itself may be freed
when this function returns.

Note that it is possible that the actions of a destructor called directly
or indirectly by freeing an element of the array could cause the reference
count of the array itself to be reduced (e.g. by deleting an entry in the
symbol table). So it is a possibility that the AV could have been freed
(or even reallocated) on return from the call unless you hold a reference
to it.

=cut
*/

void
Perl_av_clear(pTHX_ AV *av)
{
    SSize_t extra;
    SSize_t orig_ix = 0;
    bool real = FALSE;

    PERL_ARGS_ASSERT_AV_CLEAR;
    assert(SvTYPE(av) == SVt_PVAV);

#ifdef DEBUGGING
    if (SvREFCNT(av) == 0) {
	Perl_ck_warner_d(aTHX_ packWARN(WARN_DEBUGGING), "Attempt to clear deleted array");
    }
#endif

    if (UNLIKELY(AvNATIVE(av))) {
        S_av_native_fill(aTHX_ av, -1);
        return;
    }
    if (UNLIKELY(AvIsCOW(av)))
        av_uncow(av);
    if (UNLIKELY(SvREADONLY(av)))
	croak_no_modify_sv(av);

    /* Give any tie a chance to cleanup first */
    if (UNLIKELY(SvRMAGICAL(av))) {
	const MAGIC* const mg = SvMAGIC(av);
	if (PL_delaymagic && mg && mg->mg_type == PERL_MAGIC_isa)
	    PL_delaymagic |= DM_ARRAY_ISA;
        else
	    mg_clear(MUTABLE_SV(av)); 
    }

    if (AvMAX(av) < 0)
	return;

    if (LIKELY(!AvSHAPED(av) && (real = cBOOL(AvREAL(av))))) {
	SV** const ary = AvARRAY(av);
	SSize_t index = AvFILLp(av) + 1;

        /* avoid av being freed when calling destructors below */
        EXTEND_MORTAL(1);
        PL_tmps_stack[++PL_tmps_ix] = SvREFCNT_inc_simple_NN(av);
        orig_ix = PL_tmps_ix;

	while (index) {
	    SV * const sv = ary[--index];
	    /* undef the slot before freeing the value, because a
	     * destructor might try to modify this array */
	    ary[index] = NULL;
	    SvREFCNT_dec(sv);
	}
    }
    extra = AvARRAY(av) - AvALLOC(av);
    if (extra) {
	AvMAX(av) += extra;
	AvARRAY(av) = AvALLOC(av);
    }
    AvFILLp(av) = -1;
    if (real) {
        /* disarm av's premature free guard */
        if (LIKELY(PL_tmps_ix == orig_ix))
            PL_tmps_ix--;
        else
            PL_tmps_stack[orig_ix] = UNDEF;
        SvREFCNT_dec_NN(av);
    }
}

/*
=for apidoc av_undef

Undefines the array. The XS equivalent of C<undef(@array)>.

As well as freeing all the elements of the array (like C<av_clear()>), this
also frees the memory used by the av to store its list of scalars.

If any destructors are triggered as a result, C<av> itself may
be freed.

See L</av_clear> for a note about the array possibly being invalid on
return.

=cut
*/

void
Perl_av_undef(pTHX_ AV *av)
{
    bool real;
    SSize_t orig_ix = PL_tmps_ix; /* silence bogus warning about possible unitialized use */

    PERL_ARGS_ASSERT_AV_UNDEF;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(AvNATIVE(av))) {
        /* keeps the type, a shaped array its size */
        if (AvSHAPED(av)) {
            S_av_native_fill(aTHX_ av, -1);
            return;
        }
        Safefree(AvALLOC(av));
        AvALLOC(av) = NULL;
        AvNATIVE_ARRAY(av) = NULL;
        AvMAX(av) = AvFILLp(av) = -1;
        return;
    }
    /* Give any tie a chance to cleanup first */
    if (UNLIKELY(SvTIED_mg((const SV *)av, PERL_MAGIC_tied)))
	av_fill(av, -1);

    real = cBOOL(AvREAL(av));
    if (real) {
	SSize_t key = AvFILLp(av) + 1;

        /* avoid av being freed when calling destructors below */
        EXTEND_MORTAL(1);
        PL_tmps_stack[++PL_tmps_ix] = SvREFCNT_inc_simple_NN(av);
        orig_ix = PL_tmps_ix;

	while (key)
	    SvREFCNT_dec(AvARRAY(av)[--key]);
    }

    if (!AvSTATIC(av))
        Safefree(AvALLOC(av));
    AvALLOC(av) = NULL;
    AvARRAY(av) = NULL;
    AvMAX(av) = AvFILLp(av) = -1;

    if (UNLIKELY(SvRMAGICAL(av)))
        mg_clear(MUTABLE_SV(av));
    if (real) {
        /* disarm av's premature free guard */
        if (LIKELY(PL_tmps_ix == orig_ix))
            PL_tmps_ix--;
        else {
            /* known gcc bug, since 4.7 */
            GCC47_DIAG_IGNORE(-Wmaybe-uninitialized)
            PL_tmps_stack[orig_ix] = UNDEF;
            GCC47_DIAG_RESTORE
        }
        SvREFCNT_dec_NN(av);
    }
}

/*

=for apidoc av_create_and_push

Push an SV onto the end of the array, creating the array if necessary.
A small internal helper function to remove a commonly duplicated idiom.

=cut
*/

void
Perl_av_create_and_push(pTHX_ AV **const avp, SV *const val)
{
    PERL_ARGS_ASSERT_AV_CREATE_AND_PUSH;

    if (!*avp)
	*avp = newAV();
    av_push(*avp, val);
}

/*
=for apidoc av_push

Pushes an SV (transferring control of one reference count) onto the end of the
array.  The array will grow automatically to accommodate the addition.

Perl equivalent: C<push @myarray, $val;>.

=cut
*/

void
Perl_av_push(pTHX_ AV *av, SV *val)
{             
    MAGIC *mg;

    PERL_ARGS_ASSERT_AV_PUSH;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(SvREADONLY(av)))
	croak_no_modify_sv(av);
    if (UNLIKELY(AvSHAPED(av)))
        Perl_croak_shaped_array("push");

    if (UNLIKELY((mg = SvTIED_mg((const SV *)av, PERL_MAGIC_tied)))) {
	Perl_magic_methcall(aTHX_ MUTABLE_SV(av), mg, SV_CONST(PUSH), G_DISCARD, 1,
			    val);
	return;
    }
    if (UNLIKELY(AvNATIVE(av))) {
        SvGETMAGIC(val);
        av_native_store_sv(av, AvFILLp(av)+1, val);
        SvREFCNT_dec_NN(val);
        return;
    }
    av_store(av, AvFILLp(av)+1, val);
}

/*
=for apidoc av_pop

Removes one SV from the end of the array, reducing its size by one and
returning the SV (transferring control of one reference count) to the
caller.  Returns C<UNDEF> if the array is empty.

Perl equivalent: C<pop(@myarray);>

=cut
*/

SV *
Perl_av_pop(pTHX_ AV *av)
{
    SV *retval;
    MAGIC* mg;

    PERL_ARGS_ASSERT_AV_POP;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(SvREADONLY(av)))
	croak_no_modify_sv(av);
    if (UNLIKELY(AvSHAPED(av)))
        Perl_croak_shaped_array("pop");
    if (UNLIKELY((mg = SvTIED_mg((const SV *)av, PERL_MAGIC_tied)))) {
	retval = Perl_magic_methcall(aTHX_ MUTABLE_SV(av), mg, SV_CONST(POP), 0, 0);
	if (retval)
	    retval = newSVsv(retval);
	return retval;
    }
    if (UNLIKELY(AvNATIVE(av))) {
        if (AvFILLp(av) < 0)
            return UNDEF;
        retval = av_native_box(av, AvFILLp(av));
        AvFILLp(av)--;
        return retval;
    }
    if (AvFILL(av) < 0)
	return UNDEF;
    retval = AvARRAY(av)[AvFILLp(av)];
    AvARRAY(av)[AvFILLp(av)--] = NULL;
    if (UNLIKELY(SvSMAGICAL(av)))
	mg_set(MUTABLE_SV(av));
    return retval ? retval : UNDEF;
}

/*

=for apidoc av_create_and_unshift_one

Unshifts an SV onto the beginning of the array, creating the array if
necessary.
A small internal helper function to remove a commonly duplicated idiom.

=cut
*/

SV **
Perl_av_create_and_unshift_one(pTHX_ AV **const avp, SV *const val)
{
    PERL_ARGS_ASSERT_AV_CREATE_AND_UNSHIFT_ONE;

    if (!*avp)
	*avp = newAV();
    av_unshift(*avp, 1);
    return av_store(*avp, 0, val);
}

/*
=for apidoc av_unshift

Unshift the given number of C<undef> values onto the beginning of the
array.  The array will grow automatically to accommodate the addition.

Perl equivalent: S<C<unshift @myarray, ((undef) x $num);>>

=cut
*/

void
Perl_av_unshift(pTHX_ AV *av, SSize_t num)
{
    SSize_t i;
    MAGIC* mg;

    PERL_ARGS_ASSERT_AV_UNSHIFT;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(SvREADONLY(av)))
	croak_no_modify_sv(av);
    if (UNLIKELY(AvSHAPED(av)))
        Perl_croak_shaped_array("unshift");

    if (UNLIKELY((mg = SvTIED_mg((const SV *)av, PERL_MAGIC_tied)))) {
	Perl_magic_methcall(aTHX_ MUTABLE_SV(av), mg, SV_CONST(UNSHIFT),
			    G_DISCARD | G_UNDEF_FILL, num);
	return;
    }

    if (num <= 0)
      return;
    if (UNLIKELY(AvNATIVE(av))) {
        /* the new elements are 0 */
        const Size_t size = AvNATIVE_SIZE(av);
        const SSize_t fill = AvFILLp(av);
        const SSize_t avail
            = ((char *)AvNATIVE_ARRAY(av) - (char *)AvALLOC(av)) / size;
        char *ary;
        if (avail < num) {
            /* moves the elements to the start, then up */
            S_av_native_extend(aTHX_ av, fill + num);
            ary = (char *)AvNATIVE_ARRAY(av);
            Move(ary, ary + num * size, (fill + 1) * size, char);
        }
        else {
            ary = (char *)AvNATIVE_ARRAY(av) - num * size;
            AvNATIVE_ARRAY(av) = (SV **)ary;
            AvMAX(av) += num;
        }
        Zero(ary, num * size, char);
        AvFILLp(av) = fill + num;
        return;
    }
    if (!AvREAL(av) && AvREIFY(av))
	av_reify(av);
    i = AvARRAY(av) - AvALLOC(av);
    if (i) {
	if (i > num)
	    i = num;
	num -= i;
    
	AvMAX(av) += i;
	AvFILLp(av) += i;
	AvARRAY(av) = AvARRAY(av) - i;
    }
    if (num) {
	SV **ary;
	const SSize_t i = AvFILLp(av);
	/* Create extra elements */
	const SSize_t slide = i > 0 ? i : 0;
	num += slide;
	av_extend(av, i + num);
	AvFILLp(av) += num;
	ary = AvARRAY(av);
	Move(ary, ary + num, i + 1, SV*);
	do {
	    ary[--num] = NULL;
	} while (num);
	/* Make extra elements into a buffer */
	AvMAX(av) -= slide;
	AvFILLp(av) -= slide;
	AvARRAY(av) = AvARRAY(av) + slide;
    }
}

/*
=for apidoc av_shift

Removes one SV from the start of the array, reducing its size by one and
returning the SV (transferring control of one reference count) to the
caller.  Returns C<UNDEF> if the array is empty.

Perl equivalent: C<shift(@myarray);>

=cut
*/

SV *
Perl_av_shift(pTHX_ AV *av)
{
    SV *retval;
    MAGIC* mg;

    PERL_ARGS_ASSERT_AV_SHIFT;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(SvREADONLY(av)))
	croak_no_modify_sv(av);
    if (UNLIKELY(AvSHAPED(av)))
        Perl_croak_shaped_array("shift");
    if (UNLIKELY((mg = SvTIED_mg((const SV *)av, PERL_MAGIC_tied)))) {
	retval = Perl_magic_methcall(aTHX_ MUTABLE_SV(av), mg, SV_CONST(SHIFT), 0, 0);
	if (retval)
	    retval = newSVsv(retval);
	return retval;
    }
    if (UNLIKELY(AvNATIVE(av))) {
        if (AvFILLp(av) < 0)
            return UNDEF;
        retval = av_native_box(av, 0);
        AvNATIVE_ARRAY(av) = (SV **)((char *)AvNATIVE_ARRAY(av)
                                     + AvNATIVE_SIZE(av));
        AvMAX(av)--;
        AvFILLp(av)--;
        return retval;
    }
    if (AvFILL(av) < 0)
      return UNDEF;
    retval = *AvARRAY(av);
    if (AvREAL(av))
	*AvARRAY(av) = NULL;
    AvARRAY(av) = AvARRAY(av) + 1;
    AvMAX(av)--;
    AvFILLp(av)--;
    if (UNLIKELY(SvSMAGICAL(av)))
	mg_set(MUTABLE_SV(av));
    return retval ? retval : UNDEF;
}

/*
=for apidoc av_top_index

Returns the highest index in the array.  The number of elements in the
array is S<C<av_top_index(av) + 1>>.  Returns -1 if the array is empty.

The Perl equivalent for this is C<$#myarray>.

(A slightly shorter form is C<av_tindex>.)

=for apidoc av_len

Same as L</av_top_index>.  Note that, unlike what the name implies, it returns
the highest index in the array, so to get the size of the array you need to use
S<C<av_len(av) + 1>>.  This is unlike L</sv_len>, which returns what you would
expect.

=cut
*/

SSize_t
Perl_av_len(pTHX_ AV *av)
{
    PERL_ARGS_ASSERT_AV_LEN;

    return av_top_index(av);
}

/*
=for apidoc av_fill

Set the highest index in the array to the given number, equivalent to
Perl's S<C<$#array = $fill;>>.

The number of elements in the array will be S<C<fill + 1>> after
C<av_fill()> returns.  If the array was previously shorter, then the
additional elements appended are set to NULL.  If the array
was longer, then the excess elements are freed.  S<C<av_fill(av, -1)>> is
the same as C<av_clear(av)>.

=cut
*/
void
Perl_av_fill(pTHX_ AV *av, SSize_t fill)
{
    MAGIC *mg;

    PERL_ARGS_ASSERT_AV_FILL;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(fill < 0))
	fill = -1;
    if (UNLIKELY((mg = SvTIED_mg((const SV *)av, PERL_MAGIC_tied)))) {
	SV *arg1 = sv_newmortal();
	sv_setiv(arg1, (IV)(fill + 1));
	Perl_magic_methcall(aTHX_ MUTABLE_SV(av), mg, SV_CONST(STORESIZE), G_DISCARD,
			    1, arg1);
	return;
    }
    if (UNLIKELY(AvNATIVE(av))) {
        S_av_native_fill(aTHX_ av, fill);
        return;
    }
    if (fill <= AvMAX(av)) {
	SSize_t key = AvFILLp(av);
	SV** const ary = AvARRAY(av);

	if (AvREAL(av)) {
	    while (key > fill) {
		SvREFCNT_dec(ary[key]);
		ary[key--] = NULL;
	    }
	}
	else {
	    while (key < fill)
		ary[++key] = NULL;
	}
	    
	AvFILLp(av) = fill;
	if (UNLIKELY(SvSMAGICAL(av)))
	    mg_set(MUTABLE_SV(av));
    }
    else
	(void)av_store(av,fill,NULL);
}

/*
=for apidoc av_delete

Deletes the element indexed by C<key> from the array, makes the element
mortal, and returns it.  If C<flags> equals C<G_DISCARD>, the element is
freed and NULL is returned. NULL is also returned if C<key> is out of
range.

Perl equivalent: S<C<splice(@myarray, $key, 1, undef)>> (with the
C<splice> in void context if C<G_DISCARD> is present).

=cut
*/
SV *
Perl_av_delete(pTHX_ AV *av, SSize_t key, I32 flags)
{
    SV *sv;

    PERL_ARGS_ASSERT_AV_DELETE;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(SvREADONLY(av)))
	croak_no_modify_sv(av);
    if (UNLIKELY(AvSHAPED(av)))
        Perl_croak_shaped_array("delete");

    if (UNLIKELY(AvNATIVE(av))) {
        /* sets the element to 0, the last one is removed */
        if (key < 0) {
            key += AvFILLp(av) + 1;
            if (key < 0)
                return NULL;
        }
        if (key > AvFILLp(av))
            return NULL;
        sv = flags & G_DISCARD ? NULL : sv_2mortal(av_native_box(av, key));
        if (key == AvFILLp(av))
            AvFILLp(av)--;
        else if (AvNATIVE_NUM(av))
            AvNVARRAY(av)[key] = 0.0;
        else
            AvIVARRAY(av)[key] = 0;
        return sv;
    }
    if (UNLIKELY(SvRMAGICAL(av))) {
        const MAGIC * const tied_magic
	    = mg_find((const SV *)av, PERL_MAGIC_tied);
        if ((tied_magic || mg_find((const SV *)av, PERL_MAGIC_regdata))) {
            SV **svp;
            if (key < 0) {
		if (!S_adjust_index(aTHX_ av, tied_magic, &key))
			return NULL;
            }
            svp = av_fetch(av, key, TRUE);
            if (svp) {
                sv = *svp;
                mg_clear(sv);
                if (mg_find(sv, PERL_MAGIC_tiedelem)) {
                    sv_unmagic(sv, PERL_MAGIC_tiedelem); /* No longer an element */
                    return sv;
                }
		return NULL;
            }
        }
    }

    if (key < 0) {
	key += AvFILL(av) + 1;
	if (key < 0)
	    return NULL;
    }

    if (key > AvFILLp(av))
	return NULL;
    else {
	if (!AvREAL(av) && AvREIFY(av))
	    av_reify(av);
	sv = AvARRAY(av)[key];
	AvARRAY(av)[key] = NULL;
	if (key == AvFILLp(av)) {
	    do {
		AvFILLp(av)--;
	    } while (--key >= 0 && !AvARRAY(av)[key]);
	}
	if (UNLIKELY(SvSMAGICAL(av)))
	    mg_set(MUTABLE_SV(av));
    }
    if(sv != NULL) {
	if (flags & G_DISCARD) {
	    SvREFCNT_dec_NN(sv);
	    return NULL;
	}
	else if (AvREAL(av))
	    sv_2mortal(sv);
    }
    return sv;
}

/*
=for apidoc av_exists

Returns true if the element indexed by C<key> has been initialized.

This relies on the fact that uninitialized array elements are set to
C<NULL>.

Perl equivalent: C<exists($myarray[$key])>.

=cut
*/
bool
Perl_av_exists(pTHX_ AV *av, SSize_t key)
{
    PERL_ARGS_ASSERT_AV_EXISTS;
    assert(SvTYPE(av) == SVt_PVAV);

    if (UNLIKELY(AvNATIVE(av))) {
        /* all elements exist */
        if (key < 0)
            key += AvFILLp(av) + 1;
        return key >= 0 && key <= AvFILLp(av);
    }
    if (UNLIKELY(SvRMAGICAL(av))) {
        const MAGIC * const tied_magic
	    = mg_find((const SV *)av, PERL_MAGIC_tied);
        const MAGIC * const regdata_magic
            = mg_find((const SV *)av, PERL_MAGIC_regdata);
        if (tied_magic || regdata_magic) {
            MAGIC *mg;
            /* Handle negative array indices 20020222 MJD */
            if (key < 0) {
		if (!S_adjust_index(aTHX_ av, tied_magic, &key))
                        return FALSE;
            }

            if(key >= 0 && regdata_magic) {
                if (key <= AvFILL(av))
                    return TRUE;
                else
                    return FALSE;
            }
	    {
		SV * const sv = sv_newmortal();
		mg_copy(MUTABLE_SV(av), sv, 0, key);
		mg = mg_find(sv, PERL_MAGIC_tiedelem);
		if (mg) {
		    magic_existspack(sv, mg);
		    {
			I32 retbool = SvTRUE_nomg_NN(sv);
			return cBOOL(retbool);
		    }
		}
	    }
        }
    }

    if (UNLIKELY(key < 0)) {
	key += AvFILL(av) + 1;
	if (key < 0)
	    return FALSE;
    }

    if (key <= AvFILLp(av) && AvARRAY(av)[key])
    {
	if (SvSMAGICAL(AvARRAY(av)[key])
	 && mg_find(AvARRAY(av)[key], PERL_MAGIC_nonelem))
	    return FALSE;
	return TRUE;
    }
    else
	return FALSE;
}

static MAGIC *
S_get_aux_mg(pTHX_ AV *av) {
    MAGIC *mg;

    PERL_ARGS_ASSERT_GET_AUX_MG;
    assert(SvTYPE(av) == SVt_PVAV);

    mg = mg_find((const SV *)av, PERL_MAGIC_arylen_p);

    if (!mg) {
	mg = sv_magicext(MUTABLE_SV(av), 0, PERL_MAGIC_arylen_p,
			 &PL_vtbl_arylen_p, 0, 0);
	assert(mg);
	/* sv_magicext won't set this for us because we pass in a NULL obj  */
	mg->mg_flags |= MGf_REFCOUNTED;
    }
    return mg;
}

SV **
Perl_av_arylen_p(pTHX_ AV *av) {
    MAGIC *const mg = get_aux_mg(av);

    PERL_ARGS_ASSERT_AV_ARYLEN_P;
    assert(SvTYPE(av) == SVt_PVAV);

    return &(mg->mg_obj);
}

IV *
Perl_av_iter_p(pTHX_ AV *av) {
    MAGIC *const mg = get_aux_mg(av);

    PERL_ARGS_ASSERT_AV_ITER_P;
    assert(SvTYPE(av) == SVt_PVAV);

    if (sizeof(IV) == sizeof(SSize_t)) {
	return (IV *)&(mg->mg_len);
    } else {
	if (!mg->mg_ptr) {
	    IV *temp;
	    mg->mg_len = IVSIZE;
	    Newxz(temp, 1, IV);
	    mg->mg_ptr = (char *) temp;
	}
	return (IV *)mg->mg_ptr;
    }
}

SV *
Perl_av_nonelem(pTHX_ AV *av, SSize_t ix) {
    SV * const sv = newSV(0);
    PERL_ARGS_ASSERT_AV_NONELEM;
    if (!av_store(av,ix,sv))
	return sv_2mortal(sv); /* has tie magic */
    sv_magic(sv, NULL, PERL_MAGIC_nonelem, NULL, 0);
    return sv;
}

/*
=for apidoc Apd	|void	|av_study	|NN AV *av

Possibly optimizes the internal representation of an array if typed or sparse.
For now does nothing.
=cut
*/
void
Perl_av_study(pTHX_ AV *av)
{
    PERL_ARGS_ASSERT_AV_STUDY;
    PERL_UNUSED_ARG(av);
    NOOP;
}

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
