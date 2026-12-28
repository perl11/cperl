/*    av.h
 *
 *    Copyright (C) 1991, 1992, 1993, 1995, 1996, 1997, 1998, 1999, 2000,
 *    2001, 2002, 2005, 2006, 2007, 2008, by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

struct xpvav {
    HV*		xmg_stash;	/* class package */
    union _xmgu	xmg_u;
    SSize_t	xav_fill;       /* Index of last element present */
    SSize_t	xav_max;        /* max index for which array has space */
    SV**	xav_alloc;	/* pointer to beginning of C array of SVs */
};

/* SV*	xav_arylen; */

/* SVpav_REAL is set for all AVs whose xav_array contents are refcounted.
 * Some things like "@_" and the scratchpad list do not set this, to
 * indicate that they are cheating (for efficiency) by not refcounting
 * the AV's contents.
 * 
 * SVpav_REIFY is only meaningful on such "fake" AVs (i.e. where SVpav_REAL
 * is not set).  It indicates that the fake AV is capable of becoming
 * real if the array needs to be modified in some way.  Functions that
 * modify fake AVs check both flags to call av_reify() as appropriate.
 *
 * Note that the Perl stack has neither flag set. (Thus,
 * items that go on the stack are never refcounted.)
 *
 * These internal details are subject to change any time.  AV
 * manipulations external to perl should not care about any of this.
 * GSAR 1999-09-10
 */

/* Native arrays (cperl #14): my int @a, my uint @a and my num @a (num
 * only with PERL_NATIVE_NUM, when an NV fits into a pointer) store the
 * raw unboxed IV, UV or NV values contiguously in xav_alloc/AvARRAY, no
 * SV per element. One of the SVpav_NATIVE_INT, _UINT or _NUM flags is
 * set. AvMAX, AvFILLp and the shift offset AvARRAY - AvALLOC count
 * elements of AvNATIVE_SIZE bytes. Native arrays are neither AvREAL
 * nor AvREIFY, there are no element refcounts. They carry the
 * PERL_MAGIC_nativearray magic, so they are SvRMAGICAL and all generic
 * code takes the slow av_fetch/av_store paths, as for tied arrays.
 *
 * av_fetch returns a new mortal SV with a copy of the value, or with
 * lval a mortal PVLV proxy with PERL_MAGIC_nativeelem get and set magic,
 * which reads and writes the element (as for a tied element). The
 * SV** points into the mortal, it is valid until the next FREETMPS.
 * av_store converts the SV to the native type and returns NULL, as
 * for tied arrays, so the caller still owns the SV. av_push and
 * av_pop transfer a refcount as usual. AvARRAY must not be used on a
 * native array, use the
 * av_ API or the AvNATIVE_ARRAY accessors below. DEBUGGING builds
 * assert this.
 */

/*
=head1 Handy Values

=for apidoc ADmnU||Nullav
Null AV pointer.

(deprecated - use C<(AV *)NULL> instead)

=head1 Array Manipulation Functions

=for apidoc Am|SSize_t|AvFILL|AV* av
Same as C<av_top_index()> or C<av_tindex()>.

=for apidoc Am|SSize_t|av_tindex|AV* av
Same as C<av_top_index()>.

=for apidoc m|int|AvFILLp|AV* av

=cut
*/

#ifndef PERL_CORE
#  define Nullav Null(AV*)
#endif

#if defined(DEBUGGING) && defined(PERL_USE_GCC_BRACE_GROUPS)
/* AvARRAY of a native array holds no SVs, see above */
#  define AvARRAY(av)	(*({ assert(SvTYPE(av) != SVt_PVAV		\
                                    || !(SvFLAGS(av) & SVpav_NATIVE));	\
                             &((av)->sv_u.svu_array); }))
#else
#  define AvARRAY(av)	((av)->sv_u.svu_array)
#endif
/* the raw buffer of a native array */
#define AvNATIVE_ARRAY(av)	((av)->sv_u.svu_array)
#define AvIVARRAY(av)	((IV*)AvNATIVE_ARRAY(av))
#define AvUVARRAY(av)	((UV*)AvNATIVE_ARRAY(av))
#define AvNVARRAY(av)	((NV*)AvNATIVE_ARRAY(av))
#define AvNATIVE(av)	(SvFLAGS(av) & SVpav_NATIVE)
#define AvNATIVE_INT(av)  (SvFLAGS(av) & SVpav_NATIVE_INT)
#define AvNATIVE_UINT(av) (SvFLAGS(av) & SVpav_NATIVE_UINT)
#define AvNATIVE_NUM(av)  (SvFLAGS(av) & SVpav_NATIVE_NUM)
#define AvNATIVE_SIZE(av) (AvNATIVE_NUM(av) ? sizeof(NV) : sizeof(IV))
/* a new pad array, native as the proto */
#define newAV_like(proto) (UNLIKELY((proto)				\
                                    && SvTYPE(proto) == SVt_PVAV	\
                                    && AvNATIVE(proto))		\
                           ? av_native_like(MUTABLE_AV(proto)) : newAV())
#ifdef PERL_CORE
/* The lval argument of av_fetch for an element which is an lvalue, or
   a deferred lvalue as the sub argument foo($a[i]). An existing
   element of a native array is fetched as the lvalue proxy, an alias,
   not as a copy. */
#  define NATIVE_FETCH_LVAL(av, key, lval, defer)			\
    (UNLIKELY(defer)							\
     ? ((lval) && SvRMAGICAL(av) && AvNATIVE(av) && av_exists((av), (key))) \
     : (lval))
#endif
#define AvALLOC(av)	((XPVAV*)  SvANY(av))->xav_alloc
#define AvMAX(av)	((XPVAV*)  SvANY(av))->xav_max
#define AvFILLp(av)	((XPVAV*)  SvANY(av))->xav_fill
#define AvARYLEN(av)	(*Perl_av_arylen_p(aTHX_ MUTABLE_AV(av)))

/* holds SVs? */
#define AvREAL(av)	(SvFLAGS(av) & SVpav_REAL)
#define AvREAL_on(av)	(SvFLAGS(av) |= SVpav_REAL)
#define AvREAL_off(av)	(SvFLAGS(av) &= ~SVpav_REAL)
#define AvREAL_only(av)	(AvREIFY_off(av), SvFLAGS(av) |= SVpav_REAL)
#define AvREIFY(av)	(SvFLAGS(av) & SVpav_REIFY)
#define AvREIFY_on(av)	(SvFLAGS(av) |= SVpav_REIFY)
#define AvREIFY_off(av)	(SvFLAGS(av) &= ~SVpav_REIFY)
#define AvREIFY_only(av)(AvREAL_off(av), SvFLAGS(av) |= SVpav_REIFY)
/* native shaped arrays also set AvREAL_off */
#define AvSHAPED(av)	(SvFLAGS(av) & SVpav_SHAPED)
#define AvNONLINEAR(av)	(SvFLAGS(av) & SVpav_NONLINEAR)
#define AvSHAPED_on(av)	(SvFLAGS(av) |= SVpav_SHAPED)
/* STATIC: simple COG (copy-on-grow) or COW (copy-on-write) .rodata */
#define AvSTATIC(av)	SvIsCOW(av)
#define AvSTATIC_off(av) (SvFLAGS(av) &= ~SVf_IsCOW)
/* COW: cannot be written to */
#define AvIsCOW(av)	(SvIsCOW(av) && SvREADONLY(av))
#define AvIsCOW_off(av)	(SvFLAGS(av) &= ~(SVf_IsCOW|SVf_READONLY))

#define AvREALISH(av)	(SvFLAGS(av) & (SVpav_REAL|SVpav_REIFY))
                                          
#define AvFILL(av)	((SvRMAGICAL((const SV *) (av))) \
			 ? mg_size(MUTABLE_SV(av)) : AvFILLp(av))
#define av_tindex(av)   av_top_index(av)

/* Note that it doesn't make sense to do this:
 *      SvGETMAGIC(av); IV x = av_tindex_nomg(av);
 */
#   define av_top_index_skip_len_mg(av)                                     \
                            (__ASSERT_(SvTYPE(av) == SVt_PVAV) AvFILLp(av))
#   define av_tindex_skip_len_mg(av)  av_top_index_skip_len_mg(av)

#define NEGATIVE_INDICES_VAR "NEGATIVE_INDICES"

/*
=for apidoc newAV

Creates a new AV.  The reference count is set to 1.

Perl equivalent: C<my @array;>.

=cut
*/

#define newAV()	MUTABLE_AV(newSV_type(SVt_PVAV))

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
