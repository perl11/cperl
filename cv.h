/*    cv.h
 *
 *    Copyright (C) 1991, 1992, 1993, 1994, 1995, 1996, 1997, 1999, 2000, 2001,
 *    2002, 2003, 2004, 2005, 2006, 2007, 2008 by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* This structure must match the beginning of XPVFM in sv.h  */

struct xpvcv {
    _XPV_HEAD;
    _XPVCV_COMMON;
};

/*
=head1 Handy Values

=for apidoc ADmnU||Nullcv
Null CV pointer.

(deprecated - use C<(CV *)NULL> instead)

=head1 CV Manipulation Functions

This section documents functions to manipulate CVs which are code-values,
or subroutines.  For more information, see L<perlguts>.

=for apidoc Am|HV*|CvSTASH|CV* cv
Returns the stash of the CV.  A stash is the symbol table hash, containing
the package-scoped variables in the package where the subroutine was defined.
For more information, see L<perlguts>.

This also has a special use with XS AUTOLOAD subs.
See L<perlguts/Autoloading with XSUBs>.

=cut
*/

#ifndef PERL_CORE
#  define Nullcv Null(CV*)
#endif

#define CvSTASH(sv)	(0+((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_stash)
#define CvSTASH_set(cv,st) Perl_cvstash_set(aTHX_ cv, st)
#define CvSTART(sv)	((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_start_u.xcv_start
#define CvXSUBANY(sv)	((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_start_u.xcv_xsubany
#define CvROOT(sv)	((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_root_u.xcv_root
#define CvXSUB(sv)	((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_root_u.xcv_xsub
#define CvXFFI(sv)	((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_root_u.xcv_xffi
/* Used as temp. library handle :native($lib), and then as ffi_cif handle,
   the signature */
#define CvFFILIB(sv)	((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_start_u.xcv_ffilib
#define CvGV(sv)	Perl_CvGV(aTHX_ (CV *)(sv))
#define CvGV_set(cv,gv)	Perl_cvgv_set(aTHX_ cv, gv)
#define CvHASGV(cv)	cBOOL(SvANY(cv)->xcv_gv_u.xcv_gv)
#define CvFILE(sv)	((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_file
#ifdef USE_ITHREADS
#  define CvFILE_set_from_cop(sv, cop)	\
    (CvFILE(sv) = savepv(CopFILE(cop)), CvDYNFILE_on(sv))
#else
#  define CvFILE_set_from_cop(sv, cop)	\
    (CvFILE(sv) = CopFILE(cop), CvDYNFILE_off(sv))
#endif
#define CvFILEGV(sv)	(gv_fetchfile(CvFILE(sv)))
#define CvDEPTH(sv)	(*Perl_CvDEPTH((const CV *)sv))
/* For use when you only have a XPVCV*, not a real CV*.
   Must be assert protected as in Perl_CvDEPTH before use. */
#define CvDEPTHunsafe(sv) ((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_depth

/* these CvPADLIST/CvRESERVED asserts can be reverted one day, once stabilized */
#define CvPADLIST(sv)	  (*(assert_(CvEXTERN(sv) || !CvISXSUB(sv)) \
	&(((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_padlist_u.xcv_padlist)))
/* CvPADLIST_set is not public API, it can be removed one day, once stabilized */
#ifdef DEBUGGING
#  define CvPADLIST_set(sv, padlist) Perl_set_padlist((CV*)sv, padlist)
#else
#  define CvPADLIST_set(sv, padlist) (CvPADLIST(sv) = (padlist))
#endif
#define CvHSCXT(sv)	  *(assert_(CvISXSUB(sv)) \
	&(((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_padlist_u.xcv_hscxt))
#ifdef DEBUGGING
#  if PTRSIZE == 8
#    define PoisonPADLIST(sv) \
        (((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_padlist_u.xcv_padlist = (PADLIST *)UINT64_C(0xEFEFEFEFEFEFEFEF))
#  elif PTRSIZE == 4
#    define PoisonPADLIST(sv) \
        (((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_padlist_u.xcv_padlist = (PADLIST *)0xEFEFEFEF)
#  else
#    error unknown pointer size
#  endif
#else
#  define PoisonPADLIST(sv) NOOP
#endif

#define CvOUTSIDE(sv)	  ((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_outside
#define CvOUTSIDE_SEQ(sv) ((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_outside_seq
#define CvFLAGS(sv)	  ((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_flags
#define CvSIGOP(sv)	  ((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_sigop

/* experimental: print the type of a cv in %s%s%s style */
#define CvDESC3(cv)       \
        CvEXTERN(cv) ? "extern "                       \
                     : CvISXSUB(cv) ? "XS " : "",      \
        CvMULTI(cv)  ? "multi ": "",                   \
        CvMETHOD(cv) ? "method" : "subroutine"

/* These two are sometimes called on non-CVs */
#define CvPROTO(sv)                               \
	(                                          \
	 SvPOK(sv)                                  \
	  ? SvTYPE(sv) == SVt_PVCV && CvAUTOLOAD(sv) \
	     ? SvEND(sv)+1 : SvPVX_const(sv)          \
	  : NULL                                       \
	)
#define CvPROTOLEN(sv)	                          \
	(                                          \
	 SvPOK(sv)                                  \
	  ? SvTYPE(sv) == SVt_PVCV && CvAUTOLOAD(sv) \
	     ? SvLEN(sv)-SvCUR(sv)-2                  \
	     : SvCUR(sv)                               \
	  : 0                                           \
	)

/* Stashname of the return type at index 0 in the padnames */
#define CvTYPE(cv)            PadnameTYPE(PadlistNAMESARRAY(CvPADLIST(cv))[0])
#define CvTYPE_set(cv, stash) cv_type_set(cv, stash)

#define CVf_METHOD	0x0001U	/* CV is explicitly marked as a method */
#define CVf_LVALUE	0x0002U  /* CV return value can be used as lvalue */
#define CVf_CONST	0x0004U  /* inlined sub to one single SV */
#define CVf_ISXSUB	0x0008U	/* CV is an XSUB, not pure perl.  */

#define CVf_WEAKOUTSIDE	0x0010U  /* CvOUTSIDE isn't ref counted */
#define CVf_CLONE	0x0020U	/* anon CV uses external lexicals */
#define CVf_CLONED	0x0040U	/* a clone of one of those */
#define CVf_ANON	0x0080U	/* CV is not pointed to by a GV */
#define CVf_UNIQUE	0x0100U	/* sub is only called once (eg PL_main_cv,
				 * require, eval). */
#define CVf_NODEBUG	0x0200U	/* no DB::sub indirection for this CV
				   (esp. useful for special XSUBs) */
#define CVf_CVGV_RC	0x0400U	/* CvGV is reference counted */
#ifdef PERL_CORE
# define CVf_SLABBED	0x0800U	/* Holds refcount on op slab  */
#endif
#define CVf_DYNFILE	0x1000U	/* The filename is malloced  */
#define CVf_AUTOLOAD	0x2000U	/* SvPVX contains AUTOLOADed sub name  */
#define CVf_HASEVAL	0x4000U	/* contains string eval  */
#define CVf_NAMED	0x8000U  /* Has a name HEK */
#define CVf_LEXICAL	0x10000U /* Omit package from name */
#define CVf_ANONCONST	0x20000U /* :const without name - create anonconst op */
#define CVf_HASSIG	0x40000U /* with signature sub f($a,$b) {}, without @_ */
#define CVf_TYPED	0x80000U /* Has return type */
#define CVf_PURE	0x100000U /* purely functional, side-effect free */
#define CVf_STATIC	0x200000U /* statically allocated padlist and proto */
#define CVf_INLINABLE	0x400000U /* Should be inlined */
#define CVf_EXTERN	0x800000U /* ffi declaration. extern or :native */
#define CVf_MULTI	0x1000000U /* a multi candidate, or with ISXSUB the
                                      multi dispatcher (proto) [cperl #16] */
#define CVf_LAZYPARSE	0x2000000U /* TODO GH #274 */
#define CVf_FFILIB_HANDLE 0x4000000U /* If is a DynaLoader libhandle */
#define CVf_NOINLINE	0x8000000U /* an inlined body was undefined, the call
                                     sites fall back to calls. Sticky. */
#define CVf_MACRO	0x10000000U /* a macro, run at compile-time by its call
                                     checker, see macro_install in op.c */
#define CVf_EXPANDING	0x20000000U /* a macro whose expansion is parsed, it
                                     is not expanded again. Temporary. */
#define CVf_JIT	0x40000000U /* jitted, CvXSUBANY(cv).any_ptr is the jit function */
#define CVf_MCOMB	0x80000000U /* a method combination NAME:before, :after,
                                      :around, a primary method of one, or with
                                      ISXSUB its proto or combinator [cperl #98] */

/* This symbol for optimised communication between toke.c and op.c: */
#define CVf_BUILTIN_ATTRS	(CVf_METHOD|CVf_LVALUE|CVf_CONST|CVf_ANONCONST \
                                 |CVf_TYPED|CVf_PURE|CVf_EXTERN|CVf_MULTI)

#define CvCLONE(cv)		(CvFLAGS(cv) & CVf_CLONE)
#define CvCLONE_on(cv)		(CvFLAGS(cv) |= CVf_CLONE)
#define CvCLONE_off(cv)		(CvFLAGS(cv) &= ~CVf_CLONE)

#define CvCLONED(cv)		(CvFLAGS(cv) & CVf_CLONED)
#define CvCLONED_on(cv)		(CvFLAGS(cv) |= CVf_CLONED)
#define CvCLONED_off(cv)	(CvFLAGS(cv) &= ~CVf_CLONED)

#define CvANON(cv)		(CvFLAGS(cv) & CVf_ANON)
#define CvANON_on(cv)		(CvFLAGS(cv) |= CVf_ANON)
#define CvANON_off(cv)		(CvFLAGS(cv) &= ~CVf_ANON)

/* CvEVAL or CvSPECIAL */
#define CvUNIQUE(cv)		(CvFLAGS(cv) & CVf_UNIQUE)
#define CvUNIQUE_on(cv)		(CvFLAGS(cv) |= CVf_UNIQUE)
#define CvUNIQUE_off(cv)	(CvFLAGS(cv) &= ~CVf_UNIQUE)

#define CvNODEBUG(cv)		(CvFLAGS(cv) & CVf_NODEBUG)
#define CvNODEBUG_on(cv)	(CvFLAGS(cv) |= CVf_NODEBUG)
#define CvNODEBUG_off(cv)	(CvFLAGS(cv) &= ~CVf_NODEBUG)

#define CvMETHOD(cv)		(CvFLAGS(cv) & CVf_METHOD)
#define CvMETHOD_on(cv)		(CvFLAGS(cv) |= CVf_METHOD)
#define CvMETHOD_off(cv)	(CvFLAGS(cv) &= ~CVf_METHOD)

#define CvLVALUE(cv)		(CvFLAGS(cv) & CVf_LVALUE)
#define CvLVALUE_on(cv)		(CvFLAGS(cv) |= CVf_LVALUE)
#define CvLVALUE_off(cv)	(CvFLAGS(cv) &= ~CVf_LVALUE)

/* eval or PL_main_cv */
#define CvEVAL(cv)		(CvUNIQUE(cv) && !SvFAKE(cv))
#define CvEVAL_on(cv)		(CvUNIQUE_on(cv),SvFAKE_off(cv))
#define CvEVAL_off(cv)		CvUNIQUE_off(cv)

/* BEGIN|CHECK|INIT|UNITCHECK|END */
#define CvSPECIAL(cv)		(CvUNIQUE(cv) && SvFAKE(cv))
#define CvSPECIAL_on(cv)	(CvUNIQUE_on(cv),SvFAKE_on(cv))
#define CvSPECIAL_off(cv)	(CvUNIQUE_off(cv),SvFAKE_off(cv))

#define CvCONST(cv)		(CvFLAGS(cv) & CVf_CONST)
#define CvCONST_on(cv)		(CvFLAGS(cv) |= CVf_CONST)
#define CvCONST_off(cv)		(CvFLAGS(cv) &= ~CVf_CONST)

#define CvWEAKOUTSIDE(cv)	(CvFLAGS(cv) & CVf_WEAKOUTSIDE)
#define CvWEAKOUTSIDE_on(cv)	(CvFLAGS(cv) |= CVf_WEAKOUTSIDE)
#define CvWEAKOUTSIDE_off(cv)	(CvFLAGS(cv) &= ~CVf_WEAKOUTSIDE)

#define CvISXSUB(cv)		(CvFLAGS(cv) & CVf_ISXSUB)
#define CvISXSUB_on(cv)		(CvFLAGS(cv) |= CVf_ISXSUB)
#define CvISXSUB_off(cv)	(CvFLAGS(cv) &= ~CVf_ISXSUB)

#define CvCVGV_RC(cv)		(CvFLAGS(cv) & CVf_CVGV_RC)
#define CvCVGV_RC_on(cv)	(CvFLAGS(cv) |= CVf_CVGV_RC)
#define CvCVGV_RC_off(cv)	(CvFLAGS(cv) &= ~CVf_CVGV_RC)

#ifdef PERL_CORE
# define CvSLABBED(cv)		(CvFLAGS(cv) & CVf_SLABBED)
# define CvSLABBED_on(cv)	(CvFLAGS(cv) |= CVf_SLABBED)
# define CvSLABBED_off(cv)	(CvFLAGS(cv) &= ~CVf_SLABBED)
#endif

#define CvDYNFILE(cv)		(CvFLAGS(cv) & CVf_DYNFILE)
#define CvDYNFILE_on(cv)	(CvFLAGS(cv) |= CVf_DYNFILE)
#define CvDYNFILE_off(cv)	(CvFLAGS(cv) &= ~CVf_DYNFILE)

#define CvAUTOLOAD(cv)		(CvFLAGS(cv) & CVf_AUTOLOAD)
#define CvAUTOLOAD_on(cv)	(CvFLAGS(cv) |= CVf_AUTOLOAD)
#define CvAUTOLOAD_off(cv)	(CvFLAGS(cv) &= ~CVf_AUTOLOAD)

#define CvHASEVAL(cv)		(CvFLAGS(cv) & CVf_HASEVAL)
#define CvHASEVAL_on(cv)	(CvFLAGS(cv) |= CVf_HASEVAL)
#define CvHASEVAL_off(cv)	(CvFLAGS(cv) &= ~CVf_HASEVAL)

#define CvNAMED(cv)		(CvFLAGS(cv) & CVf_NAMED)
#define CvNAMED_on(cv)		(CvFLAGS(cv) |= CVf_NAMED)
#define CvNAMED_off(cv)		(CvFLAGS(cv) &= ~CVf_NAMED)

#define CvLEXICAL(cv)		(CvFLAGS(cv) & CVf_LEXICAL)
#define CvLEXICAL_on(cv)	(CvFLAGS(cv) |= CVf_LEXICAL)
#define CvLEXICAL_off(cv)	(CvFLAGS(cv) &= ~CVf_LEXICAL)

#define CvANONCONST(cv)		(CvFLAGS(cv) & CVf_ANONCONST)
#define CvANONCONST_on(cv)	(CvFLAGS(cv) |= CVf_ANONCONST)
#define CvANONCONST_off(cv)	(CvFLAGS(cv) &= ~CVf_ANONCONST)

#define CvHASSIG(cv)		(CvFLAGS(cv) & CVf_HASSIG)
#define CvHASSIG_on(cv)	        (CvFLAGS(cv) |= CVf_HASSIG)
#define CvHASSIG_off(cv)	(CvFLAGS(cv) &= ~CVf_HASSIG)

#define CvTYPED(cv)		(CvFLAGS(cv) & CVf_TYPED)
#define CvTYPED_on(cv)		(CvFLAGS(cv) |= CVf_TYPED)

#define CvINLINABLE(cv)		(CvFLAGS(cv) & CVf_INLINABLE)
#define CvINLINABLE_on(cv)	(CvFLAGS(cv) |= CVf_INLINABLE)
#define CvINLINABLE_off(cv)	(CvFLAGS(cv) &= ~CVf_INLINABLE)
/* the pristine optree of an inlinable sub, see cv_inline_cache in op.c */
#define CvINLINE(sv)		((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_inline
#define CvNOINLINE(cv)		(CvFLAGS(cv) & CVf_NOINLINE)
#define CvNOINLINE_on(cv)	(CvFLAGS(cv) |= CVf_NOINLINE)
#define CvMACRO(cv)		(CvFLAGS(cv) & CVf_MACRO)

#define CvPURE(cv)		(CvFLAGS(cv) & CVf_PURE)
#define CvPURE_on(cv)		(CvFLAGS(cv) |= CVf_PURE)
#define CvSTATIC(cv)		(CvFLAGS(cv) & CVf_STATIC)
#define CvEXTERN(cv)		(CvFLAGS(cv) & CVf_EXTERN)
#ifdef PERL_CORE
#define CvEXTERN_on(cv)	        (CvFLAGS(cv) |= (CVf_EXTERN|CVf_ISXSUB), CvSLABBED_off(cv))
#define CvFFILIB_HANDLE(cv)	(CvFLAGS(cv) & CVf_FFILIB_HANDLE)
#define CvFFILIB_HANDLE_on(cv)  (CvFLAGS(cv) |= CVf_FFILIB_HANDLE)
#define CvFFILIB_HANDLE_off(cv) (CvFLAGS(cv) &= ~CVf_FFILIB_HANDLE)
#endif

#define CvMULTI(cv)		(CvFLAGS(cv) & CVf_MULTI)
#define CvMULTI_on(cv)		(CvFLAGS(cv) |= CVf_MULTI)
/* The proto of a multi sub or method: the XS dispatcher under the short
   name, with the dispatch entry in CvXSUBANY. The candidates are normal
   subs named NAME(TYPES). See L<perlclass/MULTI>. [cperl #16] */
#define CvMULTIPROTO(cv)	((CvFLAGS(cv) & (CVf_MULTI|CVf_ISXSUB)) \
                                 == (CVf_MULTI|CVf_ISXSUB))
#define CvMULTIENTRY(cv)	((MULTI*)CvXSUBANY(cv).any_ptr)

#define CvMCOMB(cv)		(CvFLAGS(cv) & CVf_MCOMB)
#define CvMCOMB_on(cv)		(CvFLAGS(cv) |= CVf_MCOMB)
/* The XS combinator of the :before, primary and :after methods, with its
   proto in CvXSUBANY. [cperl #98] */
#define CvMCOMBINNER(cv)	((CvFLAGS(cv) & (CVf_MCOMB|CVf_ISXSUB|CVf_MULTI)) \
                                 == (CVf_MCOMB|CVf_ISXSUB))
/* The kinds of method combinations */
#define MCOMB_BEFORE	1
#define MCOMB_AFTER	2
#define MCOMB_AROUND	3
#define MCOMB_PRIMARY	4

/* MULTI: the dispatch entry of a multi sub or method, in C<CvXSUBANY(proto).any_ptr>
of its proto, the dispatcher CV under the short name.

C<cands> are the candidate CVs of the class or package of the proto, in
declaration order, the primary methods.  The dispatcher merges them
with the candidates of the same name along the mro of the invocant
for multi methods.

C<before>, C<after> and C<around> are the method combinations of cperl
#98, the CLOS standard method combination of the primary methods: the
C<NAME:before>, C<NAME:after> and C<NAME:around> methods of the class of
the proto, at most one each, or NULL.  A method with combinations gets a
proto and entry with CvMCOMB, with its normal method, renamed to
C<NAME:primary>, as the only candidate, so plain calls of methods and subs
never pay for them.  C<inner> is the XS combinator calling the before,
primary and after methods, which the last around method calls via
next::method, created on demand.

The rest is the run-time dispatch cache: the merged, decoded candidates
of the last invocant class, rebuilt when the class or one of its
parents changed, and never saved nor cloned.  C<cache_comb> holds the
effective before methods along the mro of the invocant, most specific
first, followed by the after methods, least specific first, and
C<cache_around> the most specific around method.

*/
struct multi_cand;
struct multi_entry {
    AV *	cands;		/* candidate CVs, the primary methods */
    AV *	before;		/* the :before method of the class [cperl #98] */
    AV *	after;		/* the :after method */
    AV *	around;		/* the :around method */
    CV *	inner;		/* the combinator of before, primary and after */
    U32		gen;		/* incremented when a candidate is added */
    /* the run-time dispatch cache */
    U32		cache_gen;
    HV *	cache_stash;	/* the invocant class of a multi method */
    struct multi_cand *cache;
    SSize_t	ncache;
    AV *	cache_comb;	/* the effective before and after methods */
    CV *	cache_around;	/* the most specific around method */
    SSize_t	cache_nbefore;	/* the number of before methods in cache_comb */
    bool	cache_multi;	/* has multi candidates, else at most one */
};

#define CvJIT(cv)		(CvFLAGS(cv) & CVf_JIT)
#define CvJIT_on(cv)		(CvFLAGS(cv) |= CVf_JIT)
#define CvJIT_off(cv)		(CvFLAGS(cv) &= ~CVf_JIT)

/* Flags for newXS_flags  */
#define XS_DYNAMIC_FILENAME	0x01	/* The filename isn't static  */

PERL_STATIC_INLINE HEK *
CvNAME_HEK(CV *sv)
{
    return CvNAMED(sv)
	? ((XPVCV*)MUTABLE_PTR(SvANY(sv)))->xcv_gv_u.xcv_hek
	: 0;
}

/* helper for the common pattern:
   CvNAMED(sv) ? CvNAME_HEK((CV *)sv) : GvNAME_HEK(CvGV(sv))
*/
#define CvGvNAME_HEK(sv) ( \
        CvNAMED((CV*)sv) ? \
            ((XPVCV*)MUTABLE_PTR(SvANY((SV*)sv)))->xcv_gv_u.xcv_hek\
            : GvNAME_HEK(CvGV( (SV*) sv)) \
        )

/* This lowers the reference count of the previous value, but does *not*
   increment the reference count of the new value. */
#define CvNAME_HEK_set(cv, hek) ( \
	CvNAME_HEK((CV *)(cv))						 \
	    ? unshare_hek(SvANY((CV *)(cv))->xcv_gv_u.xcv_hek)	  \
	    : (void)0,						   \
	((XPVCV*)MUTABLE_PTR(SvANY(cv)))->xcv_gv_u.xcv_hek = (hek), \
	CvNAMED_on(cv)						     \
    )
#define CvNAMEPV(cv) \
    (CvNAME_HEK(cv) ? HEK_KEY(CvNAME_HEK(cv)) : "")


/*
=head1 CV reference counts and CvOUTSIDE

=for apidoc m|bool|CvWEAKOUTSIDE|CV *cv

Each CV has a pointer, C<CvOUTSIDE()>, to its lexically enclosing
CV (if any).  Because pointers to anonymous sub prototypes are
stored in C<&> pad slots, it is a possible to get a circular reference,
with the parent pointing to the child and vice-versa.  To avoid the
ensuing memory leak, we do not increment the reference count of the CV
pointed to by C<CvOUTSIDE> in the I<one specific instance> that the parent
has a C<&> pad slot pointing back to us.  In this case, we set the
C<CvWEAKOUTSIDE> flag in the child.  This allows us to determine under what
circumstances we should decrement the refcount of the parent when freeing
the child.

There is a further complication with non-closure anonymous subs (i.e. those
that do not refer to any lexicals outside that sub).  In this case, the
anonymous prototype is shared rather than being cloned.  This has the
consequence that the parent may be freed while there are still active
children, I<e.g.>,

    BEGIN { $a = sub { eval '$x' } }

In this case, the BEGIN is freed immediately after execution since there
are no active references to it: the anon sub prototype has
C<CvWEAKOUTSIDE> set since it's not a closure, and $a points to the same
CV, so it doesn't contribute to BEGIN's refcount either.  When $a is
executed, the C<eval '$x'> causes the chain of C<CvOUTSIDE>s to be followed,
and the freed BEGIN is accessed.

To avoid this, whenever a CV and its associated pad is freed, any
C<&> entries in the pad are explicitly removed from the pad, and if the
refcount of the pointed-to anon sub is still positive, then that
child's C<CvOUTSIDE> is set to point to its grandparent.  This will only
occur in the single specific case of a non-closure anon prototype
having one or more active references (such as C<$a> above).

One other thing to consider is that a CV may be merely undefined
rather than freed, eg C<undef &foo>.  In this case, its refcount may
not have reached zero, but we still delete its pad and its C<CvROOT> etc.
Since various children may still have their C<CvOUTSIDE> pointing at this
undefined CV, we keep its own C<CvOUTSIDE> for the time being, so that
the chain of lexical scopes is unbroken.  For example, the following
should print 123:

    my $x = 123;
    sub tmp { sub { eval '$x' } }
    my $a = tmp();
    undef &tmp;
    print  $a->();

=cut
*/

typedef OP *(*Perl_call_checker)(pTHX_ OP *, GV *, SV *);

#define CALL_CHECKER_REQUIRE_GV	MGf_REQUIRE_GV

/* cv_name flag to omit the package name */
#define CV_NAME_NOTQUAL		1
/* cv_name flag to omit "main::" */
#define CV_NAME_NOMAIN		2
#define CV_NAME_METHOD                  4

#ifdef PERL_CORE
# define CV_UNDEF_KEEP_NAME	1
#endif

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
