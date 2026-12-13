/* dl_none.xs
 * 
 * Stubs for platforms that do not support dynamic linking
 */


#include "EXTERN.h"
#define PERL_IN_DL_NONE_XS
#include "perl.h"
#include "XSUB.h"

/* DynaLoader::bootstrap and XSLoader::load are needed also for the
   statically linked extensions. [cperl #423] */
#include "dlutils.c"	/* dl_boot() etc	*/

static void
dl_private_init(pTHX)
{
    (void)dl_generic_private_init(aTHX);
}

MODULE = DynaLoader	PACKAGE = DynaLoader

BOOT:
    (void)dl_private_init(aTHX);

SV *
dl_error()
  CODE:
    dMY_CXT;
    RETVAL = newSVsv(MY_CXT.x_dl_last_error);
  OUTPUT:
    RETVAL

#if defined(USE_ITHREADS)

void
CLONE(...)
  CODE:
    MY_CXT_CLONE;

    PERL_UNUSED_VAR(items);
    MY_CXT.x_dl_last_error = newSVpvs("");

#endif

# end.
