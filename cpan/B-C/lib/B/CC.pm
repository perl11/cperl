#      CC.pm
#
#      Copyright (c) 1996, 1997, 1998 Malcolm Beattie
#      Copyright (c) 2009, 2010, 2011 Reini Urban
#      Copyright (c) 2010 Heinz Knutzen
#      Copyright (c) 2012-2017 cPanel Inc
#
#      You may distribute under the terms of either the GNU General Public
#      License or the Artistic License, as specified in the README file.

=head1 NAME

B::CC - Perl compiler's optimized C translation backend

=head1 SYNOPSIS

	perl -MO=CC[,OPTIONS] foo.pl

=head1 DESCRIPTION

This compiler backend takes Perl source and generates C source code
corresponding to the flow of your program with unrolled ops and optimised
stack handling and lexicals variable types. In other words, this backend is
somewhat a "real" compiler in the sense that many people think about
compilers. Note however that, currently, it is a very poor compiler in that
although it generates (mostly, or at least sometimes) correct code, it
performs relatively few optimisations.  This will change as the compiler and
the types develops. The result is that running an executable compiled with
this backend may start up more quickly than running the original Perl program
(a feature shared by the B<C> compiler backend--see L<B::C>) and may also
execute slightly faster. This is by no means a good optimising compiler--yet.

=head1 OPTIONS

If there are any non-option arguments, they are taken to be
names of objects to be saved (probably doesn't work properly yet).
Without extra arguments, it saves the main program.

=over 4

=item B<-ofilename>

Output to filename instead of STDOUT

=item B<-c>

Check and abort.

Compiles and prints only warnings, but does not emit C code.

=item B<-v>

Verbose compilation (prints a few compilation stages).

=item B<-->

Force end of options

=item B<-uPackname>

Force apparently unused subs from package Packname to be compiled.
This allows programs to use eval "foo()" even when sub foo is never
seen to be used at compile time. The down side is that any subs which
really are never used also have code generated. This option is
necessary, for example, if you have a signal handler foo which you
initialise with C<$SIG{BAR} = "foo">.  A better fix, though, is just
to change it to C<$SIG{BAR} = \&foo>. You can have multiple B<-u>
options. The compiler tries to figure out which packages may possibly
have subs in which need compiling but the current version doesn't do
it very well. In particular, it is confused by nested packages (i.e.
of the form C<A::B>) where package C<A> does not contain any subs.

=item B<-UPackname>  "unuse" skip Package

Ignore all subs from Package to be compiled.

Certain packages might not be needed at run-time, even if the pessimistic
walker detects it.

=item B<-mModulename>

Instead of generating source for a runnable executable, generate
source for an XSUB module. The boot_Modulename function (which
DynaLoader can look for) does the appropriate initialisation and runs
the main part of the Perl source that is being compiled.

=item B<-nInitname>

Provide a different init name for additional objects added via cmdline.

=item B<-strict>

Accepted for backwards compatibility, without any effect. The context
of a range or flip-flop without compile-time context is decided at run-time.

=item B<-On>

Optimisation level (n = 0, 1, 2, 3). B<-O> means B<-O1>.

The following L<B::C> optimisations are applied automatically:

optimize_warn_sv save_data_fh av-init2|av_init save_sig destruct
pv_copy_on_grow

B<-O1> sets B<-ffreetmps-each-bblock> and B<-ftype-attr>.

B<-O2> sets B<-ffreetmps-each-loop> instead, adds B<-ftype-infer> since
perl 5.18, with the native arrays, and C<-faelem> on non-threaded perls.

B<-O3> adds B<-fno-taint> and B<-fno-magic> to B<-O2>. The compiled code
then ignores taint checks, and does not call set-magic on stores into
lexicals, so tied or otherwise magical lexicals and elements are not
updated. Use B<-ftaint> and B<-fmagic> after B<-O3> to re-enable them.

B<-finline-ops> and B<-fname-magic> are enabled by default, on all levels.

The following options must be set explicitly, they are not changed
by any B<-On>:

  B<-fslow-signals>,

  B<-fno-autovivify>.

B<-fno-taint> or B<-fomit-taint> and B<-fno-magic> can also be set
explicitly on lower levels.

=item B<-f>C<OPTIM>

Force optimisations on or off one at a time.
Unknown optimizations are passed down to L<B::C>.

=item B<-ffreetmps-each-bblock>

Delays FREETMPS from the end of each statement to the end of the each
basic block.

Enabled with B<-O1>.

=item B<-ffreetmps-each-loop>

Delays FREETMPS from the end of each statement to the end of the group
of basic blocks forming a loop. At most one of the freetmps-each-*
options can be used.

Enabled with B<-O2>.

=item B<-faelem>

Enable array element access optimizations, allowing unchecked
fast access under certain circumstances.

Enabled with B<-O2> and not-threaded perls only.

=item B<-fno-inline-ops>

Do not inline calls to certain small pp ops, and do not call the pp
functions directly. With B<-fno-inline-ops> every op is called via
the C<PL_ppaddr> table, as the run-loop does it.

Most of the inlinable ops were already inlined.
Turns off inlining for some new ops.

B<-finline-ops> is the default, but not on Windows, where the pp
functions are not exported.

Since perl 5.37.1 the pp functions are hidden, a shared F<libperl.so>
does not export them anymore. With such a perl the F<Makefile.PL> of
B::C stores the offsets of all pp functions in F<libperl.so> to
C<@B::C::Config::pp_offsets>. The compiled code calls a pp function
then by its offset to the address of C<pp_null>, which is the only
value needed at run-time.

These offsets are only valid for the F<libperl.so> B::C was installed
with. B<You need to re-install B::C whenever libperl is rebuilt or
updated>, e.g. with a perl security update of your distro, and
recompile your programs. A program compiled for another libperl dies
at startup with "B::CC pp offset table mismatch. libperl changed,
reinstall B::C". Use B<-fno-inline-ops> to be independent of that.
A perl with a static F<libperl.a> is not affected.

AUTOMATICALLY inlined:

pp_null pp_stub pp_unstack pp_and pp_andassign pp_or pp_orassign pp_cond_expr
pp_padsv pp_const pp_nextstate pp_dbstate pp_rv2gv pp_sort pp_gv pp_gvsv
pp_aelemfast pp_ncmp pp_add pp_subtract pp_multiply pp_divide pp_modulo
pp_left_shift pp_right_shift pp_i_add pp_i_subtract pp_i_multiply pp_i_divide
pp_i_modulo pp_eq pp_ne pp_lt pp_gt pp_le pp_ge pp_i_eq pp_i_ne pp_i_lt
pp_i_gt pp_i_le pp_i_ge pp_scmp pp_slt pp_sgt pp_sle pp_sge pp_seq pp_sne
pp_sassign pp_preinc pp_pushmark pp_list pp_entersub pp_formline pp_goto
pp_enterwrite pp_leavesub pp_leavewrite pp_entergiven pp_leavegiven
pp_entereval pp_dofile pp_require pp_entertry pp_leavetry pp_grepstart
pp_mapstart pp_grepwhile pp_mapwhile pp_return pp_range pp_flip pp_flop
pp_enterloop pp_enteriter pp_leaveloop pp_next pp_redo pp_last pp_subst
pp_substcont

DONE with -finline-ops:

pp_enter pp_reset pp_regcreset pp_stringify

TODO with -finline-ops:

pp_anoncode pp_wantarray pp_srefgen pp_refgen pp_ref pp_trans pp_schop pp_chop
pp_schomp pp_chomp pp_not pp_sprintf pp_anonlist pp_shift pp_once pp_lock
pp_rcatline pp_close pp_time pp_alarm pp_av2arylen: no lvalue, pp_length: no
magic

=item B<-fomit-taint>

Omits generating code for handling perl's tainting mechanism.

=item B<-fslow-signals>

Add PERL_ASYNC_CHECK after every op as in the old Perl runloop before 5.13.

perl "Safe signals" check the state of incoming signals after every op.
See L<http://perldoc.perl.org/perlipc.html#Deferred-Signals-(Safe-Signals)>
We trade safety for more speed and delay the execution of non-IO signals
(IO signals are already handled in PerlIO) from after every single Perl op
to the same ops as used in 5.14.

Only with -fslow-signals we get the old slow and safe behaviour.

=item B<-fno-name-magic>

With the default C<-fname-magic> we infer the SCALAR type for specially named
locals vars and most ops use C vars then, not the perl vars.
Arithmetic and comparison is inlined. Scalar magic is bypassed.

With C<-fno-name-magic> do not infer a local variable type from its name:

  B<_i> suffix for int, B<_d> for double/num, B<_ir> for register int

See the experimental C<-ftype-attr> type attributes.
Currently supported are B<int> and B<num> only. See </load_pad>.

=item B<-ftype-attr> (DOES NOT WORK YET)

Experimentally support B<type attributes> for B<int> and B<num>,
SCALAR only so far.
For most ops new C vars are used then, not the fat perl vars.
Very awkward to use until the basic type classes are supported from
within core or use types.

Enabled with B<-O1>. See L<TYPES> and </load_pad>.

=item B<-ftype-infer>

Infer the types B<int> and B<num> of untyped lexicals from all values
assigned to them, with a flow analysis of each sub. See L</flow_analysis>.
A lexical which only holds integers or numbers, and which is not visible
to any other code, is then compiled as with C<my int $i> or C<my num $n>.
Its value is kept in a C variable across basic blocks, e.g. in loops.

  my $sum = 0;                  # {int,num} => num
  for (my $i = 0; $i < $n; $i++) {    # {int} => int
    $sum += $i * 0.5;
  }

Lexical arrays of numbers, which are set in a BEGIN block and only used as
elements with a constant index, are compiled to static C arrays. See
L</native_analysis>.

Enabled with B<-O2>. It needs perl 5.18.
See L</Typed lexicals> for the differences.

=item B<-fno-autovivify>

Do not vivify array and soon also hash elements when accessing them.
Beware: Vivified elements default to undef, unvivified elements are
invalid.

This is the same as the pragma "no autovivification" and allows
very fast array accesses, 4-6 times faster, without the overhead of
L<autovivification>.

=item B<-fno-magic>

Assume certain data being optimized is never tied or is holding other magic.
This mainly holds for arrays being optimized, but in the future hashes also.

=item B<-D>

Debug options (concatenated or separate flags like C<perl -D>).
Verbose debugging options are crucial, because the interactive
debugger L<Od> adds a lot of ballast to the resulting code.

=item B<-Dr>

Writes debugging output to STDERR just as it's about to write to the
program's runtime (otherwise writes debugging info as comments in
its C output).

=item B<-DO>

Outputs each OP as it's compiled

=item B<-DT>

Outputs the contents of the B<stack> at each OP.
Values are B::Stackobj objects.

=item B<-Dc>

Outputs the contents of the loop B<context stack>, the @cxstack.

=item B<-Dw>

Outputs the contents of the B<shadow> stack at each OP.

=item B<-Da>

Outputs the contents of the shadow pad of lexicals as it's loaded for
each sub or the main program.

=item B<-Dq>

Outputs the name of each fake PP function in the queue as it's about
to process it.

=item B<-Dl>

Output the filename and line number of each original line of Perl
code as it's processed (C<pp_nextstate>).

=item B<-Dt>

Outputs timing information of compilation stages.

=item B<-Dy>

Outputs the type sets of the lexicals of each sub with B<-ftype-infer>,
and the inferred type.

=item B<-DF>

Add Flags info to the code.

=back

=head1 NOTABLE FUNCTIONS

=cut


package B::CC;

our $VERSION = '1.17_02';

# Start registering the L<types> namespaces.
use strict;
our %Config;
BEGIN {
  require B::C::Config;
  *Config = \%B::C::Config::Config;
  # make it a restricted hash
  Internals::SvREADONLY(%Config, 1) if $] >= 5.008004;
}
unless ($Config{usecperl}) {
  eval '$main::int::B_CC = $main::num::B_CC = $main::str::B_CC = $main::double::B_CC = $main::string::B_CC = $VERSION;';
}

#use 5.008;
use B qw(main_start main_root main_cv comppadlist peekop svref_2object
  timing_info init_av end_av sv_undef
  OPf_WANT_VOID OPf_WANT_SCALAR OPf_WANT_LIST OPf_WANT
  OPf_MOD OPf_REF OPf_KIDS OPf_STACKED OPf_SPECIAL OPpLVAL_DEFER OPpLVAL_INTRO
  SVf_IOK SVf_NOK SVf_POK SVf_ROK SVf_FAKE SVf_IVisUV SVf_READONLY SVs_GMG SVs_SMG
  OPpASSIGN_BACKWARDS OPpLVAL_INTRO OPpDEREF_AV OPpDEREF_HV
  OPpDEREF OPpFLIP_LINENUM G_VOID G_SCALAR);
#CXt_NULL CXt_SUB CXt_EVAL CXt_SUBST CXt_BLOCK
use B::C qw(save_unused_subs objsym init_sections mark_unused mark_skip
  output_all output_boilerplate output_main output_main_rest fixup_ppaddr
  save_sig svop_or_padop_pv inc_cleanup curcv set_curcv cross_config);
use B::Bblock qw(find_leaders);
use B::Stackobj qw(:types :flags);
use B::C::Config;
# use attributes qw(get reftype);

@B::OP::ISA = qw(B);                    # support -Do
@B::LISTOP::ISA = qw(B::BINOP B);       # support -Do
push @B::OP::ISA, 'B::NULLOP' if exists $main::B::{'NULLOP'};

# These should probably be elsewhere
# Flags for $op->flags

my $module;         # module name (when compiled with -m)
my $cross;          # cross config.sh path
my %done;           # hash keyed by $$op of leaders of basic blocks
                    # which have already been done.
my $leaders;        # ref to hash of basic block leaders. Keys are $$op
                    # addresses, values are the $op objects themselves.
my @bblock_todo;    # list of leaders of basic blocks that need visiting
                    # sometime.
my @cc_todo;       # list of tuples defining what PP code needs to be
                    # saved (e.g. CV, main or PMOP repl code). Each tuple
                    # is [$name, $root, $start, @padlist]. PMOP repl code
                    # tuples inherit padlist.
my $OPpPAD_STATE = $] >= 5.009004 ? eval { B::OPpPAD_STATE() } || 0 : 0;
my %cc_pp_sub;     # hashed names of pp_sub functions already saved
my $cc_root;       # root op of the function being compiled
my %loop_roots;    # root ops of functions with loops
my $dyn_loopex;    # a next/last/redo leaves its function
my @stack;         # shadows perl's stack when contents are known.
                    # Values are objects derived from class B::Stackobj
my @pad;           # Lexicals in current pad as Stackobj-derived objects
my @padlist;       # Copy of current padlist so PMOP repl code can find it
my @cxstack;       # Shadows the (compile-time) cxstack for next,last,redo
		    # This covers only a small part of the perl cxstack
my $labels;         # hashref to array of op labels
my %constobj;      # OP_CONST constants as Stackobj-derived objects
                    # keyed by $$sv.
my $need_freetmps = 0;	# We may postpone FREETMPS to the end of each basic
			# block or even to the end of each loop of blocks,
			# depending on optimisation options.
my $know_op       = 0;	# Set when C variable op already holds the right op
			# (from an immediately preceding DOOP(ppname)).
my $errors        = 0;	# Number of errors encountered
my $op_count      = 0;	# for B::compile_stats on verbose
my %no_stack;		# PP names which don't need save pp restore stack
my %skip_stack;	# PP names which don't need write_back_stack (empty)
my %skip_lexicals;	# PP names which don't need write_back_lexicals
my %skip_invalidate;	# PP names which don't need invalidate_lexicals
my %ignore_op;		# ops which do nothing except returning op_next
my %need_curcop;	# ops which need PL_curcop
my $package_pv;         # sv->pv of previous op for method_named

my %lexstate;           # state of padsvs at the start of a bblock
my %flow_cv;            # root op of a function => its CV, for -ftype-infer
my $flow_types;         # the inferred types of the function being compiled
my ( $verbose, $check );
my ( $entertry_defined, $vivify_ref_defined );
my ( $init_name, %debug, $strict );

# Optimisation options. On the command line, use hyphens instead of
# underscores for compatibility with gcc-style options. We use
# underscores here because they are OK in (strict) barewords.
# Disable with -fno-
my ( $freetmps_each_bblock, $freetmps_each_loop, $inline_ops, $opt_taint, $opt_omit_taint,
     $opt_slow_signals, $opt_name_magic, $opt_type_attr, $opt_type_infer, $opt_autovivify,
     $opt_magic, $opt_aelem, %c_optimise );
# Since 5.37.1 the pp functions are hidden in a shared libperl. They are then
# called via the pp offset table written at install-time to B::C::Config.
my $pp_hidden = ( $] >= 5.037001 and exists $Config{useshrplib}
                  and ( $Config{useshrplib} || '' ) eq 'true' ) ? 1 : 0;
my %pp_offset_used; # names of the ops called via the pp offset table
my %optimise = (
  freetmps_each_bblock => \$freetmps_each_bblock, # -O1
  freetmps_each_loop   => \$freetmps_each_loop,	  # -O2
  aelem                => \$opt_aelem,	          # -O2
  inline_ops 	       => \$inline_ops,	  	  # not on Win32
  omit_taint           => \$opt_omit_taint,
  taint                => \$opt_taint,
  slow_signals         => \$opt_slow_signals,
  name_magic           => \$opt_name_magic,
  type_attr            => \$opt_type_attr,
  type_infer           => \$opt_type_infer,
  autovivify           => \$opt_autovivify,
  magic                => \$opt_magic,
);
my %async_signals = map { $_ => 1 } # 5.14 ops which do PERL_ASYNC_CHECK
  qw(wait waitpid nextstate and cond_expr unstack or subst dorassign);
$async_signals{$_} = 1 for # more 5.16 ops which do PERL_ASYNC_CHECK
  qw(substcont next redo goto leavewhen);
# perl patchlevel to generate code for (defaults to current patchlevel)
my $patchlevel = int( 0.5 + 1000 * ( $] - 5 ) );    # XXX unused?
my $MULTI      = $Config{usemultiplicity};
my $ITHREADS   = $Config{useithreads};
my $PERL510    = ( $] >= 5.009005 );
my $PERL512    = ( $] >= 5.011 );

my $SVt_PVLV = $PERL510 ? 10 : 9;
my $SVt_PVAV = $PERL510 ? 11 : 10;
# use sub qw(CXt_LOOP_PLAIN CXt_LOOP);
BEGIN {
  if ($PERL512) {
    sub CXt_LOOP_PLAIN {5} # CXt_LOOP_FOR CXt_LOOP_LAZYSV CXt_LOOP_LAZYIV
  } else {
    sub CXt_LOOP {3}
  }
  sub CxTYPE_no_LOOP  {
    $PERL512
      ? ( $_[0]->{type} < 4 or $_[0]->{type} > 7 )
        : $_[0]->{type} != 3
  }
  if ($] < 5.008) {
    eval "sub SVs_RMG {0x8000};";
  } else {
    B->import('SVs_RMG');
  }
  if ($] <= 5.010) {
    eval "sub PMf_ONCE() {0xff}; # unused";
  } elsif ($] >= 5.018) { # PMf_ONCE not exported
    eval q[sub PMf_ONCE(){ 0x10000 }];
  } elsif ($] >= 5.014) {
    eval q[sub PMf_ONCE(){ 0x8000 }];
  } elsif ($] >= 5.012) {
    eval q[sub PMf_ONCE(){ 0x0080 }];
  } else { # 5.10. not used with <= 5.8
    eval q[sub PMf_ONCE(){ 0x0002 }];
  }
  if ($] >= 5.036) {
    B->import('G_LIST');
    eval "sub G_ARRAY {G_LIST};";
  } else {
    B->import('G_ARRAY');
  }
}

# Could rewrite push_runtime() and output_runtime() to use a
# temporary file if memory is at a premium.
my $ppname;    	     # name of current fake PP function
my $runtime_list_ref;
my $declare_ref;     # Hash ref keyed by C variable type of declarations.

my @pp_list;        # list of [$ppname, $runtime_list_ref, $declare_ref]
		     # tuples to be written out.

my ( $init, $decl );

sub init_hash {
  map { $_ => 1 } @_;
}

# Initialise the hashes for the default PP functions where we can avoid
# either stack save/restore,write_back_stack, write_back_lexicals or invalidate_lexicals.
# XXX We should really take some of this info from Opcodes (was: CORE opcode.pl)
#
# no args and no return value = Opcodes::argnum 0
%no_stack         = init_hash qw(pp_unstack pp_break pp_continue);
				# pp_enter pp_leave, use/change global stack.
#skip write_back_stack (no args). Not pp_leave: it returns the values of the
#block, e.g. the last lexical of a map block, before it clears the lexicals.
%skip_stack       = init_hash qw(pp_enter pp_nextstate pp_dbstate);
# which ops do not read pad vars
%skip_lexicals   = init_hash qw(pp_enter pp_enterloop pp_leave pp_nextstate pp_dbstate);
# which ops no not write to pad vars
%skip_invalidate = init_hash qw(pp_enter pp_enterloop pp_leave pp_nextstate pp_dbstate
  pp_return pp_leavesub pp_list pp_pushmark 
  pp_anonlist
  );

%need_curcop     = init_hash qw(pp_rv2gv pp_bless pp_repeat pp_sort pp_caller
  pp_reset pp_rv2cv pp_entereval pp_require pp_dofile
  pp_entertry pp_enterloop pp_enteriter pp_entersub pp_entergiven
  pp_enter pp_method);
%ignore_op = init_hash qw(pp_scalar pp_regcmaybe pp_lineseq pp_scope pp_null);

{ # block necessary for caller to work
  my $caller = caller;
  if ( $caller eq 'O' ) {
    require XSLoader;
    XSLoader::load('B::C'); # for r-magic only
  }
}

sub debug {
  if ( $debug{runtime} ) {
    # TODO: fix COP to callers line number
    warn(@_) if $verbose;
  }
  else {
    my @tmp = @_;
    runtime( map { chomp; "/* $_ */" } @tmp );
  }
}

sub declare {
  my ( $type, $var ) = @_;
  push( @{ $declare_ref->{$type} }, $var );
}

sub push_runtime {
  push( @$runtime_list_ref, @_ );
  warn join( "\n", @_ ) . "\n" if $debug{runtime};
}

sub save_runtime {
  push( @pp_list, [ $ppname, $runtime_list_ref, $declare_ref ] );
}

sub output_runtime {
  my $ppdata;
  print qq(\n#include "cc_runtime.h"\n);
  # CC coverage: 12, 32

  # Perls >=5.8.9 have a broken PP_ENTERTRY. See PERL_FLEXIBLE_EXCEPTIONS in cop.h
  # Fixed in CORE with 5.11.4
  print'
#undef PP_ENTERTRY
#define PP_ENTERTRY(label)  	        \
	STMT_START {                    \
	    int ret;			\
	    JMPENV_PUSH(ret);		\
	    switch (ret) {		\
		case 1: JMPENV_POP; JMPENV_JUMP(1);\
		case 2: JMPENV_POP; JMPENV_JUMP(2);\
		case 3: JMPENV_POP; SPAGAIN; goto label;\
	    }                                      \
	} STMT_END' 
    if $entertry_defined and $] < 5.011004;
  # XXX need to find out when PERL_FLEXIBLE_EXCEPTIONS were actually active.
  # 5.6.2 not, 5.8.9 not. coverage 32

  # test 12. Used by entereval + dofile
  if ($PERL510 or $MULTI) {
    # Threads error Bug#55302: too few arguments to function
    # CALLRUNOPS()=>CALLRUNOPS(aTHX)
    # fixed with 5.11.4
    print '
#undef  PP_EVAL
#define PP_EVAL(ppaddr, nxt) do {		\
	int ret;				\
        PUTBACK;				\
	JMPENV_PUSH(ret);			\
	switch (ret) {				\
	case 0:					\
	    PL_op = ppaddr(aTHX);		\\';
    if ($PERL510) {
      # pp_leaveeval sets: retop = cx->blk_eval.retop
      print '
	    cxstack[cxstack_ix].blk_eval.retop = Nullop; \\';
    } else {
      # up to 5.8 pp_entereval did set the retstack to next.
      # nullify that so that we can now exec the rest of this bblock.
      # (nextstate .. leaveeval)
      print '
	    PL_retstack[PL_retstack_ix - 1] = Nullop;  \\';
    }
    print '
	    if (PL_op != nxt) CALLRUNOPS(aTHX);	\
	    JMPENV_POP;				\
	    break;				\
	case 1: JMPENV_POP; JMPENV_JUMP(1);	\
	case 2: JMPENV_POP; JMPENV_JUMP(2);	\
	case 3:					\
            JMPENV_POP; 			\
	    if (PL_restartop && PL_restartop != nxt) \
		JMPENV_JUMP(3);			\
        }                                       \
	PL_op = nxt;                            \
	SPAGAIN;                                \
    } while (0)
';
  }

  # Perl_vivify_ref not exported on MSWin32, and hidden in a shared libperl
  # coverage: 18
  if ($PERL510 and ($^O eq 'MSWin32' or $B::C::HIDDEN_SYMS)) {
    # CC coverage: 18, 29
    print << '__EOV' if $vivify_ref_defined;

/* Code to take a scalar and ready it to hold a reference */
#  ifndef SVt_RV
#    define SVt_RV   SVt_IV
#  endif
#  ifndef prepare_SV_for_RV
#  define prepare_SV_for_RV(sv)						\
    STMT_START {							\
		    if (SvTYPE(sv) < SVt_RV)				\
			sv_upgrade(sv, SVt_RV);				\
		    else if (SvPVX_const(sv)) {				\
			SvPV_free(sv);					\
			SvLEN_set(sv, 0);				\
                        SvCUR_set(sv, 0);				\
		    }							\
		 } STMT_END
#  endif

#if (PERL_VERSION > 15) || ((PERL_VERSION == 15) && (PERL_SUBVERSION >= 2))
SV*
#else
void
#endif
Perl_vivify_ref(pTHX_ SV *sv, U32 to_what)
{
    SvGETMAGIC(sv);
    if (!SvOK(sv)) {
	if (SvREADONLY(sv))
	    Perl_croak(aTHX_ "%s", PL_no_modify);
	prepare_SV_for_RV(sv);
	switch (to_what) {
	case OPpDEREF_SV:
	    SvRV_set(sv, newSV(0));
	    break;
	case OPpDEREF_AV:
	    SvRV_set(sv, (SV*)newAV());
	    break;
	case OPpDEREF_HV:
	    SvRV_set(sv, (SV*)newHV());
	    break;
	}
	SvROK_on(sv);
	SvSETMAGIC(sv);
#if (PERL_VERSION > 15) || ((PERL_VERSION == 15) && (PERL_SUBVERSION >= 2))
	SvGETMAGIC(sv);
#endif
    }
#if (PERL_VERSION > 15) || ((PERL_VERSION == 15) && (PERL_SUBVERSION >= 2))
    if (SvGMAGICAL(sv)) {
	/* copy the sv without magic to prevent magic from being executed twice */
	SV* msv = sv_newmortal();
	sv_setsv_nomg(msv, sv);
	return msv;
    }
    return sv;
#endif
}

__EOV

  }

    print '

OP *Perl_pp_aelem_nolval(pTHXx);
#ifndef SVfARG
# define SVfARG(x) (void *)x
#endif
#ifndef MUTABLE_AV
# define MUTABLE_AV(av) av
#endif
PP(pp_aelem_nolval)
{
    dSP;
    SV** svp;
    SV* const elemsv = POPs;
    IV elem = SvIV(elemsv);
    AV *const av = MUTABLE_AV(POPs);
    SV *sv;

#if PERL_VERSION > 6
    if (SvROK(elemsv) && !SvGAMAGIC(elemsv) && ckWARN(WARN_MISC))
        Perl_warner(aTHX_ packWARN(WARN_MISC),
                    "Use of reference \"%"SVf"\" as array index",
                    SVfARG(elemsv));
#endif
    if (SvTYPE(av) != SVt_PVAV)	RETPUSHUNDEF;
    svp = av_fetch(av, elem, 0);
    sv = (svp ? *svp : &PL_sv_undef);
    if (SvRMAGICAL(av) && SvGMAGICAL(sv)) mg_get(sv);
    PUSHs(sv);
    RETURN;
}
' if 0;

  foreach $ppdata (@pp_list) {
    my ( $name, $runtime, $declare ) = @$ppdata;
    print "\nstatic\nCCPP($name)\n{\n";
    my ( $type, $varlist, $line );
    while ( ( $type, $varlist ) = each %$declare ) {
      $varlist = $declare->{$type};
      print "\t$type ", join( ", ", @$varlist ), ";\n";
    }
    foreach $line (@$runtime) {
      print $line, "\n";
    }
    print "}\n";
  }
}

sub runtime {
  foreach (@_) {
    if (/ goto lab_0;/) {
      my $line = $_; # readonly $_ needs a copy
      $line =~ s/ goto lab_0;/ PUTBACK; return NULL;/;
      push_runtime("\t$line");
    } else {
      push_runtime("\t$_");
    }
  }
}

sub init_pp {
  $ppname           = shift;
  $runtime_list_ref = [];
  $declare_ref      = {};
  runtime("dVAR; dSP;");
  declare( "I32", "oldsave" );
  map { declare( "SV", "*$_" ) } qw(sv src dst left right);
  declare( "MAGIC", "*mg" );
  $decl->add( "#undef cxinc", "#define cxinc() Perl_cxinc(aTHX)")
    if $] < 5.011001 and $inline_ops;
  declare( "PERL_CONTEXT", "*cx" );
  declare( "I32", "gimme");
  $decl->add("static OP * $ppname (pTHX);");
  debug "init_pp: $ppname\n" if $debug{queue};
}

# Initialise runtime_callback function for Stackobj class
BEGIN { B::Stackobj::set_callback( \&runtime ) }

=head2 cc_queue

Creates a new ccpp optree.

Initialised by saveoptree_callback in L<B::C>, replaces B::C::walk_and_save_optree.
Called by every C<CV::save> if ROOT.
B<blocksort> also creates its block closure with cc_queue.

=cut

# coverage: test 18, 28 (fixed with B-C-1.30 r971)
sub cc_queue {
  my ( $name, $root, $start, @pl ) = @_;
  debug "cc_queue: name $name, root $root, start $start, padlist (@pl)\n"
    if $debug{queue};
  # The B::CC type attribute subs are replaced by save_type_attrs
  if ( $name eq "*ignore*" or $name =~ /^pp_sub_B__CC__(FETCH|MODIFY)_SCALAR_ATTRIBUTES$/) {
    $name = '';
  } else {
    # Several subs may share a name, e.g. multiple END blocks or redefined subs.
    # Rename here, before the name is stored as ppaddr of the fakeop.
    while (exists $cc_pp_sub{$name}) {
      if ($name =~ /^(pp_(?:lex)?sub_.*_)(\d+)$/) {
        $name = $1 . ($2 + 1);
      } else {
        $name .= '_0';
      }
    }
    $cc_pp_sub{$name}++;
    # not for a sort block, which shares the pad of its sub
    $flow_cv{$$root} = curcv if $opt_type_infer and @pl;
    push( @cc_todo, [ $name, $root, $start, ( @pl ? @pl : @padlist ) ] );
  }
  my $fakeop_next = 0;
  if ($name =~ /^pp_sub_.*DESTROY$/) {
    # curse in sv_clean_objs() checks for ->op_next->op_type
    $fakeop_next = $start->next->save;
  }
  my $fakeop = B::FAKEOP->new( "next" => $fakeop_next, ppaddr => $name );
  $start = $fakeop->save;
  debug "cc_queue: name $name returns $start\n" if $debug{queue};
  return $start;
}
BEGIN { B::C::set_callback( \&cc_queue ) }

sub valid_int     { $_[0]->{flags} & VALID_INT }
sub valid_double  { $_[0]->{flags} & VALID_NUM }
sub valid_numeric { $_[0]->{flags} & ( VALID_INT | VALID_NUM ) }
sub valid_str     { $_[0]->{flags} & VALID_STR }
sub valid_sv      { $_[0]->{flags} & VALID_SV }

sub top_int     { @stack ? $stack[-1]->as_int     : "TOPi" }
sub top_double  { @stack ? $stack[-1]->as_double  : "TOPn" }
sub top_numeric { @stack ? $stack[-1]->as_numeric : "TOPn" }
sub top_sv      { @stack ? $stack[-1]->as_sv      : "TOPs" }
sub top_str     { @stack ? $stack[-1]->as_str     : "TOPs" }
sub top_bool    { @stack ? $stack[-1]->as_bool    : "SvTRUE(TOPs)" }

sub pop_int     { @stack ? ( pop @stack )->as_int     : "POPi" }
sub pop_double  { @stack ? ( pop @stack )->as_double  : "POPn" }
sub pop_numeric { @stack ? ( pop @stack )->as_numeric : "POPn" }
sub pop_str     { @stack ? ( pop @stack )->as_str      : "POPs" }
sub pop_sv      { @stack ? ( pop @stack )->as_sv      : "POPs" }

sub pop_bool {
  if (@stack) {
    return ( ( pop @stack )->as_bool );
  }
  else {
    # Careful: POPs has an auto-decrement and SvTRUE evaluates
    # its argument more than once.
    runtime("sv = POPs;");
    return "SvTRUE(sv)";
  }
}

sub write_back_lexicals {
  my $avoid = shift || 0;
  debug "write_back_lexicals($avoid) called from @{[(caller(1))[3]]}\n"
    if $debug{shadow};
  my $lex;
  foreach $lex (@pad) {
    next unless ref($lex);
    $lex->write_back unless $lex->{flags} & $avoid;
  }
}

=head1 save_or_restore_lexical_state

The compiler tracks state of lexical variables in @pad to generate optimised
code. But multiple execution paths lead to the entry point of a basic block.
The state of the first execution path is saved and all other execution
paths are restored to the state of the first one.

Missing flags are regenerated by loading values.

Added flags must are removed; otherwise the compiler would be too optimistic,
hence generating code which doesn't match state of the other execution paths.

=cut

sub save_or_restore_lexical_state {
  my $bblock = shift;
  unless ( exists $lexstate{$bblock} ) {
    foreach my $lex (@pad) {
      next unless ref($lex);
      ${ $lexstate{$bblock} }{ $lex->{iv} } = $lex->{flags};
    }
  }
  else {
    foreach my $lex (@pad) {
      next unless ref($lex);
      my $old_flags = ${ $lexstate{$bblock} }{ $lex->{iv} };
      next if ( $old_flags eq $lex->{flags} );
      # Load what was valid with the first path, and forget the rest. The SV
      # of a typed lexical is not valid on the first path, if not there.
      $lex->write_back  if $old_flags & VALID_SV  and !( $lex->{flags} & VALID_SV );
      $lex->load_double if $old_flags & VALID_NUM and !( $lex->{flags} & VALID_NUM );
      $lex->load_int    if $old_flags & VALID_INT and !( $lex->{flags} & VALID_INT );
      $lex->load_str    if $old_flags & VALID_STR and !( $lex->{flags} & VALID_STR );
      my $valid = VALID_SV | VALID_NUM | VALID_INT | VALID_STR;
      $lex->{flags} = ( $lex->{flags} & ~$valid ) | ( $old_flags & $valid );
      $lex->{flags} &= ~VALID_UNSIGNED unless $old_flags & VALID_INT;
    }
  }
}

sub write_back_stack {
  debug "write_back_stack() ".scalar(@stack)." called from @{[(caller(1))[3]]}\n"
    if $debug{shadow};
  return unless @stack;
  runtime( sprintf( "EXTEND(sp, %d);", scalar(@stack) ) );
  foreach my $obj (@stack) {
    runtime( sprintf( "PUSHs((SV*)%s);", $obj->as_sv ) );
  }
  @stack = ();
}

# An inlined op stores into an SV on the perl stack, which may be the SV
# of a lexical. Its C variables are not valid anymore.
sub runtime_store {
  write_back_lexicals();
  runtime(@_);
  invalidate_lexicals();
}

sub invalidate_lexicals {
  my $avoid = shift || 0;
  debug "invalidate_lexicals($avoid) called from @{[(caller(1))[3]]}\n"
    if $debug{shadow};
  my $lex;
  foreach $lex (@pad) {
    next unless ref($lex);
    $lex->invalidate unless $lex->{flags} & $avoid;
  }
}

sub reload_lexicals {
  my $lex;
  foreach $lex (@pad) {
    next unless ref($lex);
    my $type = $lex->{type};
    if ( $type == T_INT ) {
      $lex->as_int;
    }
    elsif ( $type == T_NUM ) {
      $lex->as_double;
    }
    elsif ( $type == T_STR ) {
      $lex->as_str;
    }
    else {
      $lex->as_sv;
    }
  }
}

{

  package B::Pseudoreg;

  #
  # This class allocates pseudo-registers (OK, so they're C variables).
  #
  my %alloc;   # Keyed by variable name. A value of 1 means the
               # variable has been declared. A value of 2 means
               # it's in use.

  sub new_scope { %alloc = () }

  sub new ($$$) {
    my ( $class, $type, $prefix ) = @_;
    my ( $ptr, $i, $varname, $status, $obj );
    $prefix =~ s/^(\**)//;
    $ptr = $1;
    $i   = 0;
    do {
      $varname = "$prefix$i";
      $status  = exists $alloc{$varname} ? $alloc{$varname} : 0;
    } while $status == 2;

    if ( $status != 1 ) {
      # Not declared yet
      B::CC::declare( $type, "$ptr$varname" );
      $alloc{$varname} = 2;    # declared and in use
    }
    $obj = bless \$varname, $class;
    return $obj;
  }

  sub DESTROY {
    my $obj = shift;
    $alloc{$$obj} = 1;         # no longer in use but still declared
  }
}
{

  package B::Shadow;

  #
  # This class gives a standard API for a perl object to shadow a
  # C variable and only generate reloads/write-backs when necessary.
  #
  # Use $obj->load($foo) instead of runtime("shadowed_c_var = foo").
  # Use $obj->write_back whenever shadowed_c_var needs to be up to date.
  # Use $obj->invalidate whenever an unknown function may have
  # set shadow itself.

  sub new {
    my ( $class, $write_back ) = @_;

    # Object fields are perl shadow variable, validity flag
    # (for *C* variable) and callback sub for write_back
    # (passed perl shadow variable as argument).
    bless [ undef, 1, $write_back ], $class;
  }

  sub load {
    my ( $obj, $newval ) = @_;
    $obj->[1] = 0;         # C variable no longer valid
    $obj->[0] = $newval;
  }

  sub value {
    return $_[0]->[0];
  }

  sub write_back {
    my $obj = shift;
    if ( !( $obj->[1] ) ) {
      $obj->[1] = 1;       # C variable will now be valid
      &{ $obj->[2] }( $obj->[0] );
    }
  }
  sub invalidate { $_[0]->[1] = 0 }    # force C variable to be invalid
}
{

  package B::CC::TypeSet;

  #
  # The set of types of an op or lexical, for the flow analysis.
  # A bitset of the type indices, a vec() string. The universe of types is
  # open, the reference types are created per allocating op.
  #
  # The set is [ bits, size, location ].
  # The location is the op or the pad index the set belongs to.

  sub new {
    my ( $class, $location ) = @_;
    bless [ '', 0, $location ], $class;
  }

  sub size     { $_[0]->[1] }
  sub location { $_[0]->[2] }

  sub has { vec( $_[0]->[0], $_[1], 1 ) }

  # Returns true if the type was not yet a member
  sub insert {
    my ( $set, $index ) = @_;
    return 0 if vec( $set->[0], $index, 1 );
    vec( $set->[0], $index, 1 ) = 1;
    $set->[1]++;
    return 1;
  }

  # The type indices in ascending order
  sub members {
    my $bits = unpack( 'b*', $_[0]->[0] );
    my ( @members, $i );
    $i = -1;
    push @members, $i while ( $i = index( $bits, '1', $i + 1 ) ) >= 0;
    return @members;
  }
}

my $curcop = B::Shadow->new(
  sub {
    my $op = shift;
    my $opsym = $op->save;
    runtime("PL_curcop = (COP*)$opsym;");
  }
);

#
# Context stack shadowing. Mimics stuff in pp_ctl.c, cop.h and so on.
#
sub dopoptoloop {
  my $cxix = $#cxstack;
  while ( $cxix >= 0 && CxTYPE_no_LOOP( $cxstack[$cxix] ) ) {
    $cxix--;
  }
  debug "dopoptoloop: returning $cxix" if $debug{cxstack};
  return $cxix;
}

sub dopoptolabel {
  my $label = shift;
  my $cxix  = $#cxstack;
  while (
    $cxix >= 0
    && ( CxTYPE_no_LOOP( $cxstack[$cxix] )
      || $cxstack[$cxix]->{label} ne $label )
    )
  {
    $cxix--;
  }
  debug "dopoptolabel: returning $cxix\n" if $debug{cxstack};
  if ($cxix < 0 and $debug{cxstack}) {
    for my $cx (0 .. $#cxstack) {
      debug "$cx: ",$cxstack[$cx]->{label},"\n";
    }
    for my $op (keys %{$labels->{label}}) {
      debug $labels->{label}->{$op},"\n";
    }
  }
  return $cxix;
}

sub push_label {
  my $op = shift;
  my $type = shift;
  push @{$labels->{$type}}, ( $op );
}

sub pop_label {
  my $type = shift;
  my $op = pop @{$labels->{$type}};
  write_label ($op); # avoids duplicate labels
}

sub error {
  my $format = shift;
  my $file   = $curcop->[0]->file;
  my $line   = $curcop->[0]->line;
  $errors++;
  if (@_) {
    warn sprintf( "ERROR at %s:%d: $format\n", $file, $line, @_ );
  }
  else {
    warn sprintf( "ERROR at %s:%d: %s\n", $file, $line, $format );
  }
}

# run-time eval is too late for attrs being checked by perlcore. BEGIN does not help.
# use types is the right approach. But until types is fixed we use this hack.
# Note that we also need a new CHECK_SCALAR_ATTRIBUTES hook, starting with v5.22.
sub init_type_attrs {
  eval q[

  our $valid_attr = '^(int|num|str|double|string|unsigned|register|temporary|ro|readonly|const)$';
  sub MODIFY_SCALAR_ATTRIBUTES {
    my $pkg = shift;
    my $v = shift;
    my $attr = $B::CC::valid_attr;
    $attr =~ s/\b$pkg\b//;
    if (my @bad = grep !/$attr/, @_) {
      return @bad;
    } else {
      no strict 'refs';
      push @{"$pkg\::$v\::attributes"}, @_; # create a magic glob
      return ();
    }
  }
  sub FETCH_SCALAR_ATTRIBUTES {
    my ($pkg, $v) = @_;
    no strict 'refs';
    return @{"$pkg\::$v\::attributes"};
  }

  # pollute our callers namespace for attributes to be accepted with -MB::CC
  *main::MODIFY_SCALAR_ATTRIBUTES = \&B::CC::MODIFY_SCALAR_ATTRIBUTES;
  *main::FETCH_SCALAR_ATTRIBUTES  = \&B::CC::FETCH_SCALAR_ATTRIBUTES;

  # my int $i : register : ro;
  *int::MODIFY_SCALAR_ATTRIBUTES = \&B::CC::MODIFY_SCALAR_ATTRIBUTES;
  *int::FETCH_SCALAR_ATTRIBUTES  = \&B::CC::FETCH_SCALAR_ATTRIBUTES;

  # my double $d : ro;
  *num::MODIFY_SCALAR_ATTRIBUTES = \&B::CC::MODIFY_SCALAR_ATTRIBUTES;
  *num::FETCH_SCALAR_ATTRIBUTES  = \&B::CC::FETCH_SCALAR_ATTRIBUTES;
  *str::MODIFY_SCALAR_ATTRIBUTES = \&B::CC::MODIFY_SCALAR_ATTRIBUTES;
  *str::FETCH_SCALAR_ATTRIBUTES  = \&B::CC::FETCH_SCALAR_ATTRIBUTES;

  # deprecated:
  *double::MODIFY_SCALAR_ATTRIBUTES = \&B::CC::MODIFY_SCALAR_ATTRIBUTES;
  *double::FETCH_SCALAR_ATTRIBUTES  = \&B::CC::FETCH_SCALAR_ATTRIBUTES;
  *string::MODIFY_SCALAR_ATTRIBUTES = \&B::CC::MODIFY_SCALAR_ATTRIBUTES;
  *string::FETCH_SCALAR_ATTRIBUTES  = \&B::CC::FETCH_SCALAR_ATTRIBUTES;
  ];

}

# The type attributes, like my $i :int, are checked at run-time by
# attributes->import, which calls MODIFY_SCALAR_ATTRIBUTES of the package.
# The perl version from init_type_attrs is not compiled, so add a C version,
# unless the program has its own.
sub save_type_attrs {
  no strict 'refs';
  my $ours = defined &B::CC::MODIFY_SCALAR_ATTRIBUTES
    ? \&B::CC::MODIFY_SCALAR_ATTRIBUTES : 0;
  # The cperl core type stashes %int::, %num::, %str:: are restricted.
  my @pkgs = grep {
    my $name = "$_\::MODIFY_SCALAR_ATTRIBUTES";
    eval { !defined &$name or \&$name == $ours }
  } qw(main int num str double string);
  return unless @pkgs;
  $decl->add(<<'EOT');
/* B::CC type attributes, like my $i :int. Returns the invalid ones. */
static const char * const cc_type_attrs[] = {
  "int", "num", "str", "double", "string", "unsigned", "register",
  "temporary", "ro", "readonly", "const", NULL };
XS(cc_modify_scalar_attributes) {
  dXSARGS;
  int i, j, n = 0;
  const char *pkg = items ? SvPV_nolen(ST(0)) : "";
  for (i = 2; i < items; i++) {
    const char *attr = SvPV_nolen(ST(i));
    for (j = 0; cc_type_attrs[j]; j++)
      if (strEQ(attr, cc_type_attrs[j]) && strNE(attr, pkg))
        break;
    if (!cc_type_attrs[j])
      ST(n++) = ST(i);
  }
  XSRETURN(n);
}
EOT
  $init->add( map {
    sprintf( 'newXS("%s::MODIFY_SCALAR_ATTRIBUTES", cc_modify_scalar_attributes, __FILE__);', $_ )
  } @pkgs );
}

=head2 flow_analysis

With B<-ftype-infer> the types of the lexicals of a sub are inferred by a
flow analysis of its optree, as in the Stalin Scheme compiler: A
flow-insensitive analysis, which assigns each op and each lexical and op
target a B<type set>, the set of the abstract types its values may have.

The types have an index. The fixed types are C<undef>, C<bool>, C<int>,
C<num>, C<str> and C<any>, the references are distinguished by their
allocating op, as C<aref@addr>, C<href@addr>, C<code@addr> and C<ref@addr>.
The type sets are bitsets of the type indices, C<B::CC::TypeSet>. They
only grow.

All ops are inferred until no type set changes anymore. An op with a changed
type set pushes its parent to the worklist, a changed lexical all the ops
accessing it. Each kind of op has its rule:

A constant has the type of its value. A lexical gets the types of all
values assigned to it, by C<sassign>, C<padsv_store>, as target of an op
(C<$x = $a + $b>), by an assignment op (C<$x += 1>) or by C<++> and C<-->.
C<my $x;> adds C<undef>, but not if the next statement of the same sequence
which accesses C<$x> only assigns to it, as in C<my ($dx, $dy); $dx = $x1 -
$x2;>, and the sub has no C<goto>. The arithmetic ops, which B::CC does in C doubles,
result in C<num>, the integer ops, C<%> and the increment of an C<int> in
C<int>, the comparisons in C<bool>. The logical ops result in the types of
their branches. The result of any other op is C<any>.

C<any> is also the type of every lexical which may be modified behind the
back of the compiled function: As lvalue of any other op, such as a sub
argument, a reference, a list assignment or a loop variable, as lexical
captured by a closure, a named sub, a format or a sort block, with a
string eval or a run-time regex code block in the sub or its inner subs,
and in lvalue subs.

A lexical with only C<int> is then typed as C<int>, with C<int> and C<num>
as C<num>, as with C<my int $i> and C<my num $n>, if it is used in at least
one inlined numeric op. The sub and the method calls are not followed, their
arguments and results are C<any>. C<-Dy> prints the type sets.

=cut

# The fixed types. Their index is the key in the type sets.
sub FT_UNDEF () { 0 }
sub FT_BOOL ()  { 1 }
sub FT_INT ()   { 2 }
sub FT_NUM ()   { 3 }
sub FT_STR ()   { 4 }
sub FT_ANY ()   { 5 }    # unknown, or modified behind our back

my @flow_types = qw(undef bool int num str any);    # the names of all types
my %flow_site_type;    # index of the reference types, keyed by kind and op
my %flow_done;         # root op => inferred types, per pad index
my $flow_formats;      # outer CV => names of the lexicals captured by formats
my $CVf_HASEVAL = eval { B::CVf_HASEVAL() };    # since 5.18

# The state of the analysis of one function
my ( %flow_ts,         # $$op => type set of its scalar result
     @flow_var,        # pad index => type set of the lexical or op target
     %flow_parent,     # $$op => parent op
     %flow_kids,       # $$op => [ kid ops ]
     @flow_users,      # pad index => [ ops with this targ ]
     @flow_ops,        # all ops
     @flow_padsv,      # the pad
     $flow_curcv,
     @flow_stack, %flow_queued,    # worklist
     $flow_again,      # a type set changed
     $flow_unknown,    # an op with unknown side-effects on lexicals
     $flow_goto,       # a goto, which may jump over an assignment
     %flow_unread,     # $$op => the undef of this declaration is never read
     %flow_native_users,    # native C symbol => [ its element loads ]
);
# The native arrays, see native_analysis. $$av => { sym, name, size, values,
# elem => type set of the elements, bad }. Before the decision the
# candidates, then only the native arrays.
my %native;
my ( $native_done, $native_changed );
my @padvalues;         # the pad values of the function being compiled

# Ops inlined by B::CC, with their result types
my %flow_result = (
  ( map { $_ => [FT_NUM] } qw(add subtract multiply divide rand) ),
  ( map { $_ => [FT_INT] } qw(modulo i_add i_subtract i_multiply i_divide
                              i_modulo i_ncmp scmp time ord index rindex) ),
  ( map { $_ => [FT_BOOL] } qw(lt gt le ge eq ne i_lt i_gt i_le i_ge i_eq i_ne
                               slt sgt sle sge seq sne defined) ),
  ncmp => [ FT_UNDEF, FT_INT ],
);
# pp ops with overloading, with their result types for plain scalars
my %flow_plain = (
  ( map { $_ => [ FT_INT, FT_NUM ] }
      qw(negate abs int sqrt sin cos exp log pow hex oct) ),
  i_negate => [FT_INT],
  not      => [FT_BOOL],
);
# With OPf_STACKED the result is stored into the first kid
my %flow_assignop = map { $_ => 1 } qw(add subtract multiply divide modulo pow
  i_add i_subtract i_multiply i_divide i_modulo);
my %flow_incdec = map { $_ => 1 } qw(preinc predec postinc postdec
  i_preinc i_predec i_postinc i_postdec);
my %flow_logop = map { $_ => 1 } qw(and or dor cond_expr);
my %flow_alloc = ( anonlist => 'aref', anonhash => 'href', anoncode => 'code',
                   srefgen  => 'ref',  refgen   => 'ref' );
# The ops of a statement list. Their values are not used, or copied.
my %flow_stmt = map { $_ => 1 } qw(lineseq leave leavesub leaveloop leavetry
  scope return);
# Ops which only read their operands
my %flow_reader = map { $_ => 1 } keys(%flow_result), keys(%flow_plain),
  qw(sassign padsv_store aelem);
# The targ of these ops is not the target of their result. With the root op
# it is its refcount.
my %flow_notarg = map { $_ => 1 } qw(null const hintseval padsv padav padhv padany
  padcv introcv clonecv padrange aelemfast_lex aelemfastlex_store anoncode
  entereval iter leave leavesub leaveeval leavewrite);
# The ops which B::CC compiles to C variables
my %flow_inline = map { $_ => 1 } qw(add subtract multiply divide modulo
  i_add i_subtract i_multiply i_divide i_modulo left_shift right_shift
  lt gt le ge eq ne i_lt i_gt i_le i_ge i_eq i_ne ncmp preinc);
my %flow_unop_aux = map { $_ => 1 } qw(null multideref multiconcat argcheck multiparam);

# One reference type per allocating op
sub flow_site_type {
  my ( $kind, $op ) = @_;
  my $index = $flow_site_type{"$kind$$op"};
  unless ($index) {
    push @flow_types, sprintf( "%s\@%x", $kind, $$op );
    $index = $flow_site_type{"$kind$$op"} = $#flow_types;
  }
  return $index;
}

sub flow_ts {
  my $op = shift;
  return $flow_ts{$$op} ||= B::CC::TypeSet->new($op);
}

sub flow_var {
  my $ix = shift;
  return $flow_var[$ix] ||= B::CC::TypeSet->new($ix);
}

sub flow_push {
  foreach my $op (@_) {
    push @flow_stack, $op unless $flow_queued{$$op}++;
  }
}

# All changes to the type sets are monotone. A change pushes the dependent
# ops: The parent of an op, or all ops accessing a lexical.
sub flow_member {
  my ( $set, $type ) = @_;
  return if $set->has(FT_ANY) or !$set->insert($type);
  $flow_again = 1;
  my $location = $set->location;
  if ( ref $location ) {
    my $parent = $flow_parent{$$location};
    flow_push($parent) if $parent;
  }
  elsif ( $flow_users[$location] ) {
    flow_push( @{ $flow_users[$location] } );
  }
}

sub flow_subset {
  my ( $from, $to ) = @_;
  flow_member( $to, $_ ) for $from->members;
}

# The name of a pad entry, and if it is captured from an outer sub
sub flow_padname {
  my $name = shift;
  return unless ref $name and $$name and ref $name ne 'B::SPECIAL' and $name->can('PV');
  my $pv = $name->PV;
  return unless defined $pv and length $pv;
  my $flags = $name->FLAGS;
  return ( $pv, $flags & SVf_FAKE || ( ref $name eq 'B::PADNAME' && $flags & 1 ) );
}

# Adds the names of the lexicals a closure captures from its outer sub
sub flow_captures {
  my ( $cv, $captured ) = @_;
  my $padlist = $cv->PADLIST;
  return unless ref $padlist and $$padlist and $padlist->can('ARRAY');
  my ($names) = $padlist->ARRAY;
  return unless ref $names and $$names;
  foreach my $name ( $names->ARRAY ) {
    my ( $pv, $outer ) = flow_padname($name);
    $captured->{$pv} = 1 if $outer;
  }
}

# The formats capture the lexicals of their outer sub at run-time, as the
# closures. But they are not in its pad, only in their glob.
sub flow_formats {
  my ( %formats, %seen );
  my @todo = ( svref_2object( \%main:: ) );
  while ( my $stash = pop @todo ) {
    next if $seen{$$stash}++;
    my %gvs = $stash->ARRAY;
    while ( my ( $key, $gv ) = each %gvs ) {
      next unless ref $gv eq 'B::GV' and !$gv->is_empty;
      if ( $key =~ /::\z/ ) {
        my $hv = $gv->HV;
        push @todo, $hv if ref $hv eq 'B::HV' and $$hv;
      }
      my $form = $gv->FORM;
      next unless ref $form and $$form and $form->isa('B::CV');
      my $outside = $form->OUTSIDE;
      flow_captures( $form, $formats{$$outside} ||= {} )
        if ref $outside and $$outside;
    }
  }
  return \%formats;
}

# Annotates the ops with their parent and kids, and the lexicals with their
# users. Returns the lexicals used in blocks which are compiled to an own
# function, or which alias their arguments.
sub flow_annotate {
  my $root = shift;
  my %unsafe;
  my @todo = ( [ $root, undef, 0 ] );
  while ( my $todo = pop @todo ) {
    my ( $op, $parent, $unsafe ) = @$todo;
    next if exists $flow_parent{$$op};
    $flow_parent{$$op} = $parent;
    push @flow_ops, $op;
    my $name = $op->name;
    my $ix   = $name eq 'null' ? 0 : $op->targ;
    if ( $ix and $ix <= $#flow_padsv ) {
      push @{ $flow_users[$ix] }, $op;
      $unsafe{$ix} = 1 if $unsafe;
    }
    $unsafe ||= $name eq 'sort' || $name eq 'entergiven';
    # a string eval may access all lexicals by name
    $flow_goto = 1 if $name eq 'goto';
    $flow_unknown = 1
      if $name eq 'entereval'
      or ( ref $op eq 'B::UNOP_AUX' and !$flow_unop_aux{$name} )
      or ( ref $op eq 'B::COP' and $op->can('hints') and $op->hints & 0x00200000 ); # HINT_RE_EVAL
    if ( $op->flags & OPf_KIDS ) {
      my @kids;
      for ( my $kid = $op->first ; $$kid ; $kid = $kid->sibling ) {
        push @kids, $kid;
        push @todo, [ $kid, $op, $unsafe ];
      }
      $flow_kids{$$op} = \@kids;
    }
    if ( ref $op eq 'B::PMOP' ) {    # the replacement code of s///
      my $repl = $op->pmreplroot;
      push @todo, [ $repl, $op, $unsafe ]
        if ref $repl and $$repl and $repl->isa('B::OP');
      # the (?{ }) blocks of a constant regex are run by the regex engine
      my $code = $op->can('code_list') && $op->code_list;
      push @todo, [ $code, $op, 1 ]
        if ref $code and $$code and $code->isa('B::OP');
    }
  }
  return keys %unsafe;
}

sub flow_const {
  my $op = shift;
  my $sv = $op->sv;
  $sv = $flow_padsv[ $op->targ ] unless $$sv;    # in the pad with ithreads
  return FT_ANY unless ref $sv;
  if ( ref $sv eq 'B::SPECIAL' ) {
    my $special = $B::specialsv_name[$$sv] || '';
    return $special eq '&PL_sv_undef' ? FT_UNDEF
      : $special =~ /^&PL_sv_(?:yes|no)$/ ? FT_BOOL
      :                                     FT_ANY;
  }
  my $flags = $sv->FLAGS;
  return FT_ANY if $flags & SVf_ROK;
  if ( $flags & SVf_POK ) {
    return $flags & ( SVf_IOK | SVf_NOK ) ? FT_ANY : FT_STR;
  }
  if ( $flags & SVf_IOK ) {
    # only integers which are exact and print the same as a double
    my $iv = $flags & SVf_IVisUV ? $sv->UVX : $sv->IV;
    return abs($iv) < 1e15 ? FT_INT : FT_ANY;
  }
  return $flags & SVf_NOK ? FT_NUM : FT_ANY;
}

# The value of an op is used by its parent as a statement or as an operand
# which is only read. If not, the parent may modify the stored lexical.
sub flow_escapes {
  my $op = shift;
  while (1) {
    return 0 if ( $op->flags & OPf_WANT ) == OPf_WANT_VOID;
    my $parent = $flow_parent{$$op} or return 0;
    my $name = $parent->name;
    return 0 if $flow_stmt{$name};
    my $kid   = ( $flow_kids{$$parent} || [] )->[0];
    my $first = $kid && $$kid == $$op;
    if ( $flow_logop{$name} ) {    # passed through as value of the logop
      return 0 if $first and $name eq 'cond_expr';
      $op = $parent;
      next;
    }
    return 1 unless $flow_reader{$name};
    return $first if $flow_assignop{$name} and $parent->flags & OPf_STACKED;
    return !$first if $name eq 'sassign';
    return 0;
  }
}

# A lexical in lvalue context is assigned to by its parent, with a rule
sub flow_claimed {
  my $op     = shift;
  my $parent = $flow_parent{$$op} or return 0;
  my $name   = $parent->name;
  my $kids   = $flow_kids{$$parent} or return 0;
  return 1
    if $name eq 'sassign'
    and @$kids == 2
    and ${ $kids->[1] } == $$op
    and !( $parent->private & OPpASSIGN_BACKWARDS );
  return 0 unless ${ $kids->[0] } == $$op;
  return 1 if $flow_incdec{$name};
  return $flow_assignop{$name} && $parent->flags & OPf_STACKED;
}

# The pad index of the lexical or op target an op stores its result into
sub flow_target {
  my ( $op, $name ) = @_;
  if ( $flow_assignop{$name} and $op->flags & OPf_STACKED ) {
    my $kid = $flow_kids{$$op}->[0];
    return $kid && $kid->name eq 'padsv' ? $kid->targ : undef;
  }
  my $ix = $op->targ;
  return $ix && $ix <= $#flow_padsv && !$flow_notarg{$name} ? $ix : undef;
}

# A lexical gets the types of an assigned value
sub flow_store {
  my ( $op, $ix, @types ) = @_;
  my $var = flow_var($ix);
  flow_member( $var, $_ ) for @types;
  flow_member( $var, FT_ANY ) if flow_escapes($op);
}

sub flow_result {
  my ( $op, @types ) = @_;
  my $set = flow_ts($op);
  flow_member( $set, $_ ) for @types;
  my $ix = flow_target( $op, $op->name );
  flow_store( $op, $ix, @types ) if defined $ix;
}

sub flow_padsv {
  my $op      = shift;
  my $var     = flow_var( $op->targ );
  my $private = $op->private;
  flow_subset( $var, flow_ts($op) );
  if ( $private & $OPpPAD_STATE ) {    # keeps its value
    flow_member( $var, FT_ANY );
  }
  elsif ( $op->flags & ( OPf_MOD | OPf_REF ) and !flow_claimed($op) ) {
    # my $x; as statement, or the lvalue of an unknown op
    my $parent = $flow_parent{$$op};
    my $intro  = $private & OPpLVAL_INTRO
      && ( ( $op->flags & OPf_WANT ) == OPf_WANT_VOID
        || ( $parent && $flow_stmt{ $parent->name } ) );
    return if $intro and flow_undef_unread($op);
    flow_member( $var, $intro ? FT_UNDEF : FT_ANY );
  }
}

# If an op or its kids may access the lexical. Conservative with the ops
# which name lexicals elsewhere than in their targ.
sub flow_mentions {
  my ( $op, $ix ) = @_;
  my @todo = ($op);
  while ( my $o = pop @todo ) {
    # the targ of a null op is its former type
    return 1 if ( $o->name ne 'null' and $o->targ == $ix ) or $o->isa('B::PMOP');
    if ( $o->name eq 'padrange' ) {
      my $first = $o->targ;
      return 1 if $ix >= $first and $ix < $first + ( $o->private & 0x7f );
    }
    elsif ( ref $o eq 'B::UNOP_AUX' ) {
      return 1 if grep { !ref $_ and defined $_ and $_ == $ix } $o->aux_list($flow_curcv);
    }
    push @todo, @{ $flow_kids{$$o} || [] };
  }
  return 0;
}

# The undef of a lexical declared as statement, my $x; or my ($x, $y);, is
# never read, if the next statement of the same sequence which accesses the
# lexical only assigns a value to it, which does not depend on it. Every path
# to a later use passes this assignment: a loop runs the declaration again,
# next, last, redo, return and die leave its scope. But not with goto.
sub flow_undef_unread {
  my $op = shift;
  return $flow_unread{$$op} if exists $flow_unread{$$op};
  return $flow_unread{$$op} = 0 if $flow_goto;
  my $ix     = $op->targ;
  my $stmt   = $op;
  my $parent = $flow_parent{$$stmt};
  if ( $parent and $parent->name eq 'list' ) {
    return $flow_unread{$$op} = 0
      if grep { my $n = $_->name;
                $n ne 'pushmark' and $n ne 'padrange'
                  and !( $n eq 'padsv' and $_->private & OPpLVAL_INTRO ) }
         @{ $flow_kids{$$parent} };
    $stmt   = $parent;
    $parent = $flow_parent{$$stmt};
  }
  return $flow_unread{$$op} = 0
    unless $parent and ( $parent->name eq 'lineseq' or $parent->name eq 'leave' );
  my @stmts = @{ $flow_kids{$$parent} };
  shift @stmts while @stmts and ${ $stmts[0] } != $$stmt;
  shift @stmts;
  foreach my $s (@stmts) {
    next unless flow_mentions( $s, $ix );
    my $name = $s->name;
    my $kids = $flow_kids{$$s} || [];
    my @src;
    if ( $name eq 'sassign' ) {
      @src = ( $kids->[0] )
        if @$kids == 2 and !( $s->private & OPpASSIGN_BACKWARDS )
        and $kids->[1]->name eq 'padsv' and $kids->[1]->targ == $ix
        and !( $kids->[1]->private & OPpLVAL_INTRO );
    }
    elsif ( $name eq 'padsv_store' ) {
      @src = @$kids if $s->targ == $ix and !( $s->private & OPpLVAL_INTRO );
    }
    elsif ( !( $flow_assignop{$name} and $s->flags & OPf_STACKED ) ) {
      my $target = flow_target( $s, $name );
      @src = @$kids if defined $target and $target == $ix;    # TARGMY
    }
    return $flow_unread{$$op} = ( @src and !grep { flow_mentions( $_, $ix ) } @src ) ? 1 : 0;
  }
  return $flow_unread{$$op} = 0;
}

# The lexicals which are vivified to a reference, $lex->[0] and $lex->{k}
sub flow_multideref {
  my $op      = shift;
  my @items   = $op->aux_list($flow_curcv);
  my $actions = shift @items;
  while ( defined $actions ) {
    my $action = $actions & 0xf;    # MDEREF_ACTION_MASK
    if ( $action == 0 ) {           # MDEREF_reload
      $actions = shift @items;
      next;
    }
    # *_padsv_vivify_*, and the other actions with an item for the aggregate
    if ( $action == 3 or $action == 10 ) {
      flow_member( flow_var( shift @items ), FT_ANY );
    }
    elsif ( $action == 2 or $action == 5 or $action == 6
         or $action == 9 or $action == 12 or $action == 13 ) {
      shift @items;
    }
    elsif ( $action != 1 and $action != 4 and $action != 8 and $action != 11 ) {
      last;
    }
    return if !( $actions & 0x30 );    # MDEREF_INDEX_none
    shift @items;                      # const, padsv or gvsv index
    return if $actions & 0x40;         # MDEREF_FLAG_last
    $actions >>= 7;                    # MDEREF_SHIFT
  }
  $flow_unknown = 1;
}

# The native array of an element op, or of an element in a null op
sub flow_native {
  my $op = shift;
  $op = $flow_kids{$$op}->[0] while $op and $op->name eq 'null' and $flow_kids{$$op};
  return unless $op and ( $op->name eq 'aelemfast_lex' or $op->name eq 'aelemfastlex_store' );
  my $av = $flow_padsv[ $op->targ ];
  my $n  = ref $av && $$av && $native{$$av};
  return $n && !$n->{bad} ? $n : undef;
}

# The elements of a native array get the types of an assigned value. A
# change pushes the element loads of this function. The other functions see
# it in the next round of native_analysis.
sub flow_native_store {
  my ( $n, @types ) = @_;
  my $elem = $n->{elem};
  foreach my $type (@types) {
    last if $elem->has(FT_ANY);
    next unless $elem->insert($type);
    $flow_again = $native_changed = 1;
    flow_push( @{ $flow_native_users{ $n->{sym} } || [] } );
  }
}

# The rules for each kind of op
sub flow_infer {
  my $op   = shift;
  my $name = $op->name;
  my $kids = $flow_kids{$$op} || [];
  my $types;
  my $native;
  if ( $name eq 'aelemfast_lex' and $native = flow_native($op) ) {
    my $users = $flow_native_users{ $native->{sym} } ||= [];
    push @$users, $op unless grep { $$_ == $$op } @$users;
    flow_member( flow_ts($op), $_ ) for $native->{elem}->members;
  }
  elsif ( $name eq 'aelemfastlex_store' and $native = flow_native($op) ) {
    my @types = @$kids ? flow_ts( $kids->[0] )->members : (FT_ANY);
    flow_native_store( $native, @types );
    flow_member( flow_ts($op), $_ ) for @types;
  }
  elsif ( $name eq 'null' ) {    # passes its only value
    @$kids == 1
      ? flow_subset( flow_ts( $kids->[0] ), flow_ts($op) )
      : flow_member( flow_ts($op), FT_ANY );
  }
  elsif ( $name eq 'const' ) {
    flow_member( flow_ts($op), flow_const($op) );
  }
  elsif ( $name eq 'padsv' ) {
    flow_padsv($op);
  }
  elsif ( $name eq 'sassign' ) {
    if ( @$kids and !( @$kids == 2 and $op->private & OPpASSIGN_BACKWARDS ) ) {
      my $src = flow_ts( $kids->[0] );
      flow_subset( $src, flow_ts($op) );
      flow_store( $op, $kids->[1]->targ, $src->members )
        if @$kids == 2 and $kids->[1]->name eq 'padsv';
      flow_native_store( $native, $src->members )
        if @$kids == 2 and $native = flow_native( $kids->[1] );
    }
    else {
      flow_member( flow_ts($op), FT_ANY );
    }
  }
  elsif ( $name eq 'padsv_store' ) {
    my @types = @$kids ? flow_ts( $kids->[0] )->members : (FT_ANY);
    push @types, FT_ANY if $op->private & $OPpPAD_STATE;
    flow_result( $op, @types );
  }
  elsif ( $flow_incdec{$name} ) {
    my $kid = $kids->[0];
    if ( $kid and $kid->name eq 'padsv' ) {
      # ++ of undef or a bool is an int, the magic string increment not
      my @old = flow_ts($kid)->members;
      my @new = map {
            $_ == FT_INT || $_ == FT_NUM ? $_
          : $_ <= FT_BOOL                ? FT_INT
          :                                FT_ANY
      } @old;
      my $var = flow_var( $kid->targ );
      flow_member( $var, $_ ) for @new;
      if ( $name =~ /post/ ) {    # the old value
        flow_member( flow_ts($op), $_ == FT_UNDEF ? FT_INT : $_ ) for @old;
      }
      else {                      # the lexical
        flow_member( flow_ts($op), $_ ) for @new;
        flow_member( $var, FT_ANY ) if flow_escapes($op);
      }
    }
    else {
      flow_member( flow_ts($op), FT_ANY );
    }
  }
  elsif ( $flow_logop{$name} ) {
    my @branches = @$kids;
    shift @branches if $name eq 'cond_expr';
    flow_subset( flow_ts($_), flow_ts($op) ) for @branches;
  }
  elsif ( $types = $flow_result{$name} ) {
    flow_result( $op, @$types );
    # $xs[0] -= $x: the C arithmetic of the numeric values of a plain right
    # side. Overloading of any other value would store its result.
    if ( $flow_assignop{$name} and $op->flags & OPf_STACKED and @$kids == 2
         and $native = flow_native( $kids->[0] ) ) {
      my $plain = !grep { $_ >= FT_STR } flow_ts( $kids->[1] )->members;
      flow_native_store( $native, $plain ? @$types : FT_ANY );
    }
  }
  elsif ( $types = $flow_plain{$name} ) {
    # overloaded with a reference, and -"str" is a string
    my $limit = $name eq 'negate' ? FT_STR : FT_ANY;
    my $plain = @$kids
      && !grep { $_ >= $limit } map { flow_ts($_)->members } @$kids;
    flow_result( $op, $plain ? @$types : FT_ANY );
  }
  elsif ( $flow_alloc{$name} ) {
    flow_result( $op, flow_site_type( $flow_alloc{$name}, $op ) );
  }
  elsif ( $name eq 'iter' ) {
    # for my ($k, $v) (...) sets the lexicals following the one of enteriter
    if ( my $more = $op->targ ) {
      my $loop = $op;
      $loop = $flow_parent{$$loop} while $loop and $loop->name ne 'leaveloop';
      my $enter = $loop && $flow_kids{$$loop}->[0];
      my $ix    = $enter && $enter->name eq 'enteriter' && $enter->targ;
      if ($ix) {
        flow_member( flow_var($_), FT_ANY ) for $ix .. $ix + $more;
      }
      else {
        $flow_unknown = 1;
      }
    }
    flow_member( flow_ts($op), FT_ANY );
  }
  else {
    if ( $name eq 'multideref' ) {
      flow_multideref($op);
    }
    elsif ( $name eq 'multiparam' ) {    # the signature, since 5.44
      my @items = $op->aux_list($flow_curcv);
      flow_member( flow_var($_), FT_ANY ) for grep { $_ } @items[ 3 .. $#items ];
    }
    flow_result( $op, FT_ANY );
  }
}

# Infers the type sets of the ops and lexicals of a function. Returns false
# if it does not know all accesses to its lexicals.
sub flow_solve {
  my ( $cv, $root, $namelistav, $valuelistav, $evals_known ) = @_;
  # Not for a sort block with the pad of its sub, with a string eval in the
  # sub or its inner subs, and with a lexical returned as lvalue. The native
  # analysis knows the string evals which run.
  return 0
    if !$cv
    or !$CVf_HASEVAL
    or ( !$evals_known and $cv->CvFLAGS & $CVf_HASEVAL )
    or $root->name eq 'leavesublv';

  ( %flow_ts, %flow_parent, %flow_kids, %flow_queued, %flow_unread ) = ();
  ( @flow_var, @flow_users, @flow_ops, @flow_stack ) = ();
  %flow_native_users = ();
  $flow_unknown = $flow_goto = 0;
  $flow_curcv   = $cv;
  @flow_padsv   = ref $valuelistav eq "ARRAY" ? @$valuelistav : $valuelistav->ARRAY;
  my @names = $namelistav->ARRAY;
  flow_member( flow_var($_), FT_ANY ) for flow_annotate($root);

  # The lexicals captured by the closures and lexical subs in the pad, and by
  # the formats. They capture them at run-time. A named sub already holds a
  # refcount. They and the lexicals of the outer subs may be changed by
  # other code.
  $flow_formats ||= flow_formats();
  my %captured = %{ $flow_formats->{$$cv} || {} };
  foreach my $sv (@flow_padsv) {
    flow_captures( $sv, \%captured ) if ref $sv and $$sv and $sv->isa('B::CV');
  }
  foreach my $name (@names) {    # my sub, with its prototype in the padname
    my ($pv) = flow_padname($name) or next;
    next unless $pv =~ /^&./;
    my $proto = $name->can('PROTOCV') && $name->PROTOCV;
    if ( ref $proto and $$proto and $proto->isa('B::CV') ) {
      flow_captures( $proto, \%captured );
    }
    else {
      $flow_unknown = 1;
    }
  }
  for my $ix ( 1 .. $#names ) {
    my ( $pv, $outer ) = flow_padname( $names[$ix] ) or next;
    flow_member( flow_var($ix), FT_ANY ) if $outer or $captured{$pv};
  }

  do {
    $flow_again = 0;
    flow_push(@flow_ops);
    while ( my $op = pop @flow_stack ) {
      delete $flow_queued{$$op};
      flow_infer($op);
    }
  } while $flow_again;
  return !$flow_unknown;
}

=head2 native_analysis

With B<-ftype-infer> a lexical array whose elements all have the same type,
C<int> or C<num>, is compiled to a static C array of C<IV> or C<NV>, as in the
Stalin Scheme compiler, which unboxes the vectors of a single type. The
elements are then read and written as C variables, with no SV and no pp
call.

The analysis is whole-program, over all functions which may run: main, the
subs of all packages, INIT and END blocks, and the closures and lexical subs
in their pads. A lexical array is native if:

=over

=item It holds only numbers at compile-time, set in a BEGIN block as with
C<my @xs; BEGIN { @xs = (...) }>, without magic, and nothing else holds a
reference to it or to its elements: Its refcount is the number of the pads
which hold it.

=item It is accessed at run-time only by its declaration in main,
C<my @xs;>, and by elements with a constant index within its size: read
(C<$xs[0] + 1>), assigned to (C<$xs[0] = $x>) or by an numeric assignment
operator (C<$xs[0] -= $x * $y>), whose right side is inlined arithmetic.
Not by C<$#xs>, a variable index, a slice, a sub argument, a reference or a
loop alias.

=item None of these functions has a string eval.

=item All values assigned to its elements have the same type, C<int>, or
C<int> and C<num>. The element type set is shared by all functions. The
values loaded from it have its types. The functions are inferred until no
element type set changes anymore.

=back

C<-Dy> prints the native arrays.

=cut

# The functions which may hold a lexical array in their pad: [ cv, root,
# names, values, all pads, may run ]
sub native_functions {
  my ( @funcs, %seen );
  my $add;
  $add = sub {
    my ( $cv, $runs, $root, $padlist ) = @_;
    return unless ref $cv and $$cv and $cv->isa('B::CV');
    return if $seen{$$cv}++;
    # compile-time only blocks
    my $gv = $cv->GV;
    $runs = 0 if ref $gv eq 'B::GV' and $gv->NAME =~ /^(?:BEGIN|CHECK|UNITCHECK)\z/;
    $padlist ||= $cv->PADLIST;
    return unless ref $padlist and $$padlist and $padlist->can('ARRAY');
    my ( $names, @pads ) = $padlist->ARRAY;
    @pads = grep { ref $_ and $$_ and $_->can('ARRAY') } @pads;
    $root ||= $cv->ROOT;
    push @funcs, [ $cv, $root, $names, $pads[0], \@pads, $runs && $root && $$root ];
    foreach my $pad (@pads) {
      $add->( $_, 1 ) for grep { ref $_ and $$_ and $_->isa('B::CV') } $pad->ARRAY;
    }
    if ( ref $names and $$names and $names->can('ARRAY') ) {
      foreach my $name ( $names->ARRAY ) {
        my $proto = ref $name && $name->can('PROTOCV') && $name->PROTOCV;
        $add->( $proto, 1 ) if ref $proto and $$proto;
      }
    }
  };
  $add->( main_cv, 1, main_root, comppadlist );
  foreach my $list ( [ \&B::begin_av, 0 ], [ \&B::check_av, 0 ], [ \&B::unitcheck_av, 0 ],
                     [ \&B::init_av, 1 ], [ \&B::end_av, 1 ] ) {
    my $av = eval { $list->[0]->() };
    next unless ref $av and $$av and $av->isa('B::AV');
    $add->( $_, $list->[1] ) for $av->ARRAY;
  }
  my @todo = ( svref_2object( \%main:: ) );
  my %stash;
  while ( my $stash = pop @todo ) {
    next if $stash{$$stash}++;
    my %gvs = $stash->ARRAY;
    while ( my ( $key, $gv ) = each %gvs ) {
      # since 5.22 a stash entry may be a reference to the sub
      if ( ref $gv and $gv->can('FLAGS') and $gv->FLAGS & SVf_ROK ) {
        $add->( $gv->RV, 1 );
        next;
      }
      next unless ref $gv eq 'B::GV' and !$gv->is_empty;
      if ( $key =~ /::\z/ ) {
        my $hv = $gv->HV;
        push @todo, $hv if ref $hv eq 'B::HV' and $$hv;
      }
      $add->( $gv->CV, 1 );
      $add->( $gv->FORM, 1 );
    }
  }
  # The outer subs, as the string evals which defined a sub, and BEGIN
  # blocks. A finished eval has no root anymore.
  for ( my $i = 0 ; $i < @funcs ; $i++ ) {
    my $outside = $funcs[$i]->[0]->OUTSIDE;
    $add->( $outside, 1 ) if ref $outside and $$outside and $outside->isa('B::CV');
  }

  # The pad values, with the captured lexicals of the outer subs. The pad of
  # a closure prototype has no value for them before it is cloned at
  # run-time. [6] are the names of captured lexicals not found.
  my %func = map { ( ${ $_->[0] } => $_ ) } @funcs;
  my $resolve;
  $resolve = sub {
    my ( $func, $ix, $depth ) = @_;
    my $names = $func->[2];
    my $name  = ref $names && $$names && ( $names->ARRAY )[$ix];
    my ( $pv, $outer ) = flow_padname($name);
    my $value = $func->[3] ? ( $func->[3]->ARRAY )[$ix] : undef;
    return $value unless $outer;
    my $cv = $func->[0]->OUTSIDE;
    my $parent = ref $cv && $$cv && $func{$$cv};
    return undef
      unless $parent and $depth < 100 and $name->can('PARENT_PAD_INDEX');
    return $resolve->( $parent, $name->PARENT_PAD_INDEX, $depth + 1 );
  };
  foreach my $func (@funcs) {
    my @values = $func->[3] ? $func->[3]->ARRAY : ();
    my @names  = ref $func->[2] && ${ $func->[2] } ? $func->[2]->ARRAY : ();
    my @lost;
    for my $ix ( 1 .. $#names ) {
      my ( $pv, $outer ) = flow_padname( $names[$ix] ) or next;
      next unless $outer and $pv =~ /^@/;
      my $av = $resolve->( $func, $ix, 0 );
      if ( ref $av and $$av ) { $values[$ix] = $av }
      else                    { push @lost, $pv }
    }
    $func->[7] = \@values;
    $func->[6] = \@lost;
  }
  return @funcs;
}

# The index of an element op, signed
sub native_index {
  my $ix = shift->private;
  return $ix > 127 ? $ix - 256 : $ix;
}

# The parent of an op, without the null ops around it
sub native_parent {
  my ( $op, $parent ) = @_;
  my $kid = $op;
  while ( $parent->{$$kid} and $parent->{$$kid}->name eq 'null' ) {
    $kid = $parent->{$$kid};
  }
  return ( $parent->{$$kid}, $kid );
}

# If the right side of a numeric assignment op is inlined, with no pp call
# which writes back the perl stack with its native lvalue
sub native_inline {
  my ( $op, $kids ) = @_;
  my @todo = ($op);
  while ( my $o = pop @todo ) {
    my $name = $o->name;
    return 0
      unless $name eq 'null' or $name eq 'const' or $name eq 'aelemfast_lex'
      or ( $name eq 'padsv' and !( $o->private & OPpLVAL_INTRO ) )
      or ( $flow_inline{$name} and !( $o->flags & OPf_STACKED ) and $name ne 'preinc' );
    return 0 if $name eq 'aelemfast_lex' and $o->flags & OPf_MOD;
    push @todo, @{ $kids->{$$o} || [] };
  }
  return 1;
}

# Rules out the candidates with an other access than an element with a
# constant index. Returns false for unknown accesses.
sub native_check {
  my ( $func, $main ) = @_;
  my ( $cv, $root ) = @$func;
  my @values = @{ $func->[7] };
  my $cand = sub {
    my $ix = shift;
    my $av = $ix && $values[$ix];
    return ref $av && $$av && $native{$$av};
  };
  my ( %parent, %kids, @ops );
  my @todo = ($root);
  while ( my $op = pop @todo ) {
    push @ops, $op;
    my @kids;
    if ( $op->flags & OPf_KIDS ) {
      for ( my $kid = $op->first ; $$kid ; $kid = $kid->sibling ) {
        push @kids, $kid;
      }
    }
    if ( ref $op eq 'B::PMOP' ) {
      my $repl = $op->pmreplroot;
      push @kids, $repl if ref $repl and $$repl and $repl->isa('B::OP');
      my $code = $op->can('code_list') && $op->code_list;
      push @kids, $code if ref $code and $$code and $code->isa('B::OP');
    }
    $kids{$$op} = \@kids;
    $parent{$$_} = $op for @kids;
    push @todo, @kids;
  }
  # a declaration as statement of the main program
  my $toplevel = sub {
    my $op = shift;
    return 0 unless $main and ( $op->flags & OPf_WANT ) == OPf_WANT_VOID;
    for ( my $p = $parent{$$op} ; $p ; $p = $parent{$$p} ) {
      my $name = $p->name;
      return 0 unless $name eq 'lineseq' or $name eq 'leave' or $name eq 'list'
        or $name eq 'null';
    }
    return 1;
  };
  foreach my $op (@ops) {
    my $name = $op->name;
    next if $name eq 'null';
    if ( $name eq 'aelemfast_lex' or $name eq 'aelemfastlex_store' ) {
      my $n = $cand->( $op->targ ) or next;
      my $ix = native_index($op);
      if ( $ix < 0 or $ix >= $n->{size} ) {
        $n->{bad} ||= "index $ix";
        next;
      }
      next if $name eq 'aelemfastlex_store' or !( $op->flags & OPf_MOD );
      # an element as lvalue of an assignment, whose value is not used, or
      # copied as value of a statement
      my ( $p, $kid ) = native_parent( $op, \%parent );
      my $pname = $p ? $p->name : '';
      my $pkids = $p ? $kids{$$p} : [];
      my ($user) = $p ? native_parent( $p, \%parent ) : ();
      my $ok = $p && ( ( $p->flags & OPf_WANT ) == OPf_WANT_VOID
        || ( $user && $user->name =~ /^(?:leavesub|return|lineseq|leave|scope)\z/ ) );
      if ( $ok and $pname eq 'sassign' ) {
        $ok = @$pkids == 2 && ${ $pkids->[1] } == $$kid
          && !( $p->private & OPpASSIGN_BACKWARDS );
      }
      elsif ( $ok and $flow_assignop{$pname} and $p->flags & OPf_STACKED ) {
        $ok = @$pkids == 2 && ${ $pkids->[0] } == $$kid
          && native_inline( $pkids->[1], \%kids );
      }
      else {
        $ok = 0;
      }
      $n->{bad} ||= "lvalue in $pname" unless $ok;
    }
    elsif ( $name eq 'padav' ) {
      my $n = $cand->( $op->targ ) or next;
      $n->{bad} ||= "padav" unless $op->private & OPpLVAL_INTRO and $toplevel->($op);
    }
    elsif ( $name eq 'padrange' ) {
      my $intro = $op->private & OPpLVAL_INTRO && $toplevel->($op);
      for my $ix ( $op->targ .. $op->targ + ( $op->private & 0x7f ) - 1 ) {
        my $n = $cand->($ix) or next;
        $n->{bad} ||= "padrange" unless $intro;
      }
    }
    elsif ( $name eq 'multideref' or $name eq 'multiparam' ) {    # pad indices in aux
      for my $item ( $op->aux_list($cv) ) {
        next if ref $item or !defined $item or $item !~ /^\d+$/;
        my $n = $cand->($item) or next;
        $n->{bad} ||= $name;
      }
    }
    elsif ( !$flow_notarg{$name} and my $n = $cand->( $op->targ ) ) {
      $n->{bad} ||= $name;
    }
    return 0 if $name eq 'entereval';
  }
  return 1;
}

# Decides which lexical arrays are native, once for the whole program
sub native_analysis {
  return if $native_done++;
  return unless $CVf_HASEVAL;
  my @funcs = native_functions();
  # the candidates: lexical arrays of numbers, held only by these pads
  my %holders;
  foreach my $func (@funcs) {
    foreach my $pad ( @{ $func->[4] } ) {
      $holders{$$_}++ for grep { ref $_ eq 'B::AV' and $$_ } $pad->ARRAY;
    }
  }
  my $count = 0;
  foreach my $func (@funcs) {
    next unless $func->[3] and ref $func->[2] and ${ $func->[2] };
    my @names  = $func->[2]->ARRAY;
    my @values = @{ $func->[7] };
    for my $ix ( 1 .. $#values ) {
      my $av = $values[$ix];
      next unless ref $av eq 'B::AV' and $$av and !exists $native{$$av};
      my ($pv) = flow_padname( $names[$ix] ) or next;
      next unless $pv =~ /^@\w/;
      $native{$$av} = undef;    # seen
      next if $av->REFCNT != $holders{$$av} or $av->MAGICAL or $av->FLAGS & SVf_READONLY;
      my @elems = $av->ARRAY;
      next unless @elems;
      my @nums;
      foreach my $sv (@elems) {
        last unless ref $sv and $$sv and ref $sv ne 'B::SPECIAL' and $sv->REFCNT == 1;
        my $flags = $sv->FLAGS;
        last if $flags & ( SVf_POK | SVf_ROK | SVs_GMG | SVs_SMG | SVs_RMG );
        if ( $flags & SVf_IOK ) {
          my $iv = $flags & SVf_IVisUV ? $sv->UVX : $sv->IV;
          last if abs($iv) > 2**53;
          push @nums, [ FT_INT, $iv ];
        }
        elsif ( $flags & SVf_NOK ) {
          my $nv = $sv->NV;
          last if $nv != $nv or $nv * 0 != 0;    # nan, inf
          push @nums, [ FT_NUM, $nv ];
        }
        else {
          last;
        }
      }
      next if @nums != @elems;
      my $elem = B::CC::TypeSet->new('native');
      $elem->insert( $_->[0] ) for @nums;
      $native{$$av} = { id => ++$count, sym => "native$count", name => $pv,
                        size => scalar @nums, values => [ map { $_->[1] } @nums ],
                        elem => $elem };
    }
  }
  delete $native{$_} for grep { !$native{$_} } keys %native;
  return unless %native;
  # a running closure with a captured array, which was not found
  my %lost = map { ( $_ => 1 ) } map { @{ $_->[6] } } grep { $_->[5] } @funcs;
  $_->{bad} ||= "captured" for grep { $lost{ $_->{name} } } values %native;

  # only accessed as elements, by functions without a string eval
  my @run = grep { $_->[5] and $_->[3] } @funcs;
  my %func = map { ( ${ $_->[0] } => $_ ) } @funcs;
  my $held = sub {    # the candidates in the pads of a function
    my $func = shift;
    return grep { $native{$_} }
      map { ${$_} } grep { ref $_ and $$_ } @{ $func->[7] };
  };
  my @uses;
  foreach my $func (@run) {
    my %in = map { ( $_ => 1 ) } $held->($func);
    my $main = ${ $func->[1] } == ${ main_root() } ? 1 : 0;
    if ( ( %in or $func->[0]->CvFLAGS & $CVf_HASEVAL ) and !native_check( $func, $main ) ) {
      # A string eval which runs sees all lexicals of its outer subs
      my @seen = keys %in;
      for ( my $cv = $func->[0]->OUTSIDE ; ref $cv and $$cv ; $cv = $cv->OUTSIDE ) {
        my $outer = $func{$$cv} or last;
        push @seen, $held->($outer);
      }
      $native{$_}{bad} ||= "string eval" for @seen;
    }
    push @uses, [ $func, [ keys %in ] ] if %in;
  }

  # the element types, until no type set changes
  do {
    $native_changed = 0;
    foreach my $use (@uses) {
      my ( $func, $in ) = @$use;
      next unless grep { !$native{$_}{bad} } @$in;
      my ( $cv, $root, $names, $values ) = @$func;
      unless ( flow_solve( $cv, $root, $names, $func->[7], 1 ) ) {
        for (@$in) {
          $native_changed = 1 unless $native{$_}{bad}; $native{$_}{bad} ||= "unknown ops";
        }
      }
    }
  } while $native_changed;
  ( %flow_ts, %flow_parent, %flow_kids, %flow_queued, %flow_unread ) = ();
  ( @flow_var, @flow_users, @flow_ops, @flow_stack ) = ();

  foreach my $key ( sort { $native{$a}{id} <=> $native{$b}{id} } keys %native ) {
    my $n       = $native{$key};
    my @members = $n->{elem}->members;
    my $type    = !$n->{bad} && @members
      && !grep( { $_ != FT_INT and $_ != FT_NUM } @members )
      ? ( @members == 1 && $members[0] == FT_INT ? 'IV' : 'NV' ) : '';
    debug sprintf( "native array %s: {%s}%s\n", $n->{name},
      join( ",", map { $flow_types[$_] } @members ),
      $type ? " => $type\[$n->{size}]" : $n->{bad} ? " ($n->{bad})" : "" )
      if $debug{types};
    if ($type) {
      $n->{type} = $type;
      $decl->add( sprintf( "static %s %s[%d] = { %s };", $type, $n->{sym}, $n->{size},
        join( ", ", map { $type eq 'IV' ? sprintf( "%d", $_ ) : sprintf( "%.17g", $_ ) }
              @{ $n->{values} } ) ) );
    }
    else {
      delete $native{$key};
    }
  }
}

sub flow_analysis {
  my ( $root, $namelistav, $valuelistav ) = @_;
  return undef unless $$root;    # no optree, e.g. after a failed BEGIN
  return $flow_done{$$root} if exists $flow_done{$$root};
  $flow_done{$$root} = undef;
  my $cv = $flow_cv{$$root};
  return undef unless flow_solve( $cv, $root, $namelistav, $valuelistav );
  my @names = $namelistav->ARRAY;
  # Typed are only lexicals which are used in inlined numeric ops, or which
  # are assigned from one
  my @numeric;
  foreach my $op (@flow_ops) {
    my $name = $op->name;
    my $kids = $flow_kids{$$op} || [];
    if ( $flow_inline{$name} ) {
      my $ix = flow_target( $op, $name );
      $numeric[$ix]++ if defined $ix;
      $numeric[ $_->targ ]++ for grep { $_->name eq 'padsv' } @$kids;
    }
    elsif ( @$kids and $flow_inline{ $kids->[0]->name } ) {
      $numeric[ $op->targ ]++ if $name eq 'padsv_store';
      $numeric[ $kids->[1]->targ ]++
        if $name eq 'sassign' and @$kids == 2 and $kids->[1]->name eq 'padsv';
    }
  }
  my @types;
  for my $ix ( 1 .. $#names ) {
    my ( $pv, $outer ) = flow_padname( $names[$ix] ) or next;
    my $var = $flow_var[$ix];
    next unless $var and $pv =~ /^\$/;
    my @members = $var->members;
    my $sv      = $flow_padsv[$ix];
    $types[$ix] = @members == 1 && $members[0] == FT_INT ? T_INT : T_NUM
      if  !$outer
      and $numeric[$ix]
      and @members
      and !grep( { $_ != FT_INT and $_ != FT_NUM } @members )
      and ref $sv
      and $$sv
      and ref $sv ne 'B::SPECIAL'
      and $sv->REFCNT == 1
      and !( $sv->FLAGS & ( SVs_GMG | SVs_SMG | SVs_RMG ) );
    debug sprintf( "flow type %s: {%s}%s\n",
      $pv, join( ",", map { $flow_types[$_] } @members ),
      !$types[$ix] ? "" : $types[$ix] == T_INT ? " => int" : " => num" )
      if $debug{types};
  }
  return $flow_done{$$root} = \@types;
}

=head2 load_pad

Load pad takes (the elements of) a PADLIST as arguments and loads up @pad
with Stackobj-derived objects which represent those lexicals.

If/when perl itself can generate type information C<(my int $foo; my $foo : int)> then we'll
take advantage of that here. Until then, we'll use the L<-fname-magic/-fno-name-magic>
hack to tell the compiler when we want a lexical to be a particular type or to be a register.

=cut

sub load_pad {
  my ( $namelistav, $valuelistav ) = @_;
  @padlist = @_;
  my @namelist  = $namelistav->ARRAY;
  my @valuelist = $valuelistav->ARRAY;
  @padvalues = @valuelist;
  my $ix;
  @pad = ();
  debug "load_pad: $#namelist names, $#valuelist values\n" if $debug{pad};

  # Temporary lexicals don't get named so it's possible for @valuelist
  # to be strictly longer than @namelist. We count $ix up to the end of
  # @valuelist but index into @namelist for the name. Any temporaries which
  # run off the end of @namelist will make $namesv undefined and we treat
  # that the same as having an explicit SPECIAL sv_undef object in @namelist.
  # [XXX If/when @_ becomes a lexical, we must start at 0 here.]
  for ( $ix = 1 ; $ix < @valuelist ; $ix++ ) {
    my $namesv = $namelist[$ix];
    my $type   = T_UNKNOWN;
    my $flags  = 0;
    my $name   = "tmp";
    my $class  = B::class($namesv);
    if ( !defined($namesv) || $class eq "SPECIAL" ) {
      # temporaries have &PL_sv_undef instead of a PVNV for a name
      $flags = VALID_SV | TEMPORARY | REGISTER;
    }
    else {
      my ($nametry) = $namesv->PV =~ /^\$(.+)$/ if $namesv->PV;
      $name = $nametry if $nametry;

      # my int $i; my num $d; compiled code only, unless the source provides the int and num packages.
      # With Ctypes it is easier. my c_int $i; defines an external Ctypes int, which can be efficiently
      # compiled in Perl also.
      # XXX Better use attributes, like my $i:int; my $d:num; which works un-compiled also.
      if (ref($namesv) eq 'B::PVMG' and ref($namesv->SvSTASH) eq 'B::HV') { # my int
        $class = $namesv->SvSTASH->NAME;
        if ($class eq 'int') {
          $type  = T_INT;
          $flags = VALID_SV | VALID_INT;
        }
        elsif ($class eq 'num' or $class eq 'double') { # my num
          $type  = T_NUM;
          $flags = VALID_SV | VALID_NUM;
        }
        elsif ($class eq 'str' or $class eq 'string') { # my str
          $type  = T_STR;
          $flags = VALID_SV | VALID_STR;
        }
        #elsif ($class eq 'c_int') {  # use Ctypes;
        #  $type  = T_INT;
        #  $flags = VALID_SV | VALID_INT;
        #}
        #elsif ($class eq 'c_double') {
        #  $type  = T_NUM;
        #  $flags = VALID_SV | VALID_NUM;
        #}
        # TODO: MooseX::Types
      }

      # Valid scalar type attributes:
      #   int num str ro readonly const unsigned
      # Note: PVMG from above also.
      # Typed arrays and hashes later.
      if (0 and $class =~ /^(I|P|S|N)V/
	  and $opt_type_attr
	  and UNIVERSAL::can($class,"CHECK_SCALAR_ATTRIBUTES")) # with 5.18
      {
        require attributes;
        #my $svtype = uc reftype ($namesv);
        # test 105
        my @attr = attributes::get(\$namesv); # how to get em from B? see optimize
        warn "\$$name attrs: ".@attr if $verbose or $debug{pad};
        #my $valid_types = ${"$class\::valid_attr"}; # They ARE valid, parser checked already.
      }

      # XXX We should try Devel::TypeCheck for type inference also

      # magic names: my $i_ir, my $d_d. without -fno-name-magic cmdline option only
      if ( $type == T_UNKNOWN and $opt_name_magic and $name =~ /^(.*)_([dis])(r?)$/ ) {
        $name = $1;
        if ( $2 eq "i" ) {
          $type  = T_INT;
          $flags = VALID_SV | VALID_INT;
        }
        elsif ( $2 eq "d" ) {
          $type  = T_NUM;
          $flags = VALID_SV | VALID_NUM;
        }
        elsif ( $2 eq "s" ) {
          $type  = T_STR;
          $flags = VALID_SV | VALID_STR;
        }
        $flags |= REGISTER if $3;
      }

      # -ftype-infer
      if ( $type == T_UNKNOWN and $flow_types and $flow_types->[$ix] ) {
        $type  = $flow_types->[$ix];
        $flags = VALID_SV | ( $type == T_INT ? VALID_INT : VALID_NUM );
      }
    }
    $name = "${ix}_$name";
    # comppadname bug with overlong strings
    if ($] < 5.008008 and length($name) > 100 and $name =~ /\0\0/) {
      my $i = index($name,"\0");
      $name = substr($name,0,$i) if $i > -1;
    }
    $pad[$ix] =
      B::Stackobj::Padsv->new( $type, $flags, $ix, "i$name", "d$name" );

    debug sprintf( "PL_curpad[$ix] = %s\n", $pad[$ix]->peek ) if $debug{pad};
  }
}

sub declare_pad {
  my $ix;
  for ( $ix = 1 ; $ix <= $#pad ; $ix++ ) {
    my $type = $pad[$ix]->{type};
    declare( "IV",
      $type == T_INT ? sprintf( "%s=0", $pad[$ix]->{iv} ) : $pad[$ix]->{iv} )
      if $pad[$ix]->save_int;
    declare( "NV",
      $type == T_NUM
        ? sprintf( "%s = 0", $pad[$ix]->{nv} )
        : $pad[$ix]->{nv} )
      if $pad[$ix]->save_double;
    declare( "PV",
      $type == T_STR
        ? sprintf( "%s = 0", $pad[$ix]->{sv} )
        : $pad[$ix]->{sv} )
      if $pad[$ix]->save_str;
  }
}

# for cc: unique ascii representation of an utf8 string, for labels
sub encode_utf8($) {
  my $l = shift;
  if ($] > 5.007 and utf8::is_utf8($l)) {
    #  utf8::encode($l);
    #  $l =~ s/([\x{0100}-\x{ffff}])/sprintf("u%x", $1)/ge;
    #$l = substr(B::cstring($l), 1, -1);
    #$l =~ s/\\/u/g;
    $l = join('', map { $_ < 127 ? $_ : sprintf("u_%x_", $_) } unpack("U*", $l));
  }
  return $l;
}

#
# Debugging stuff
#
sub peek_stack {
  sprintf "stack = %s\n", join( " ", map( $_->minipeek, @stack ) );
}

#
# OP stuff
#

=head2 label

We not only mark named labels in C as such - with prefix "label_".

We also have to mark each known (back jumps) and yet unknown branch targets
(forward jumps) for compile-time generated branch points, with the "lab_"
prefix.

=cut

sub label {
  my $op = shift;
  # Preserve original label name for "real" labels
  if ($op->can("label") and $op->label) {
    my $l = encode_utf8 $op->label;
    # cc should error on duplicate named labels
    return sprintf( "label_%s_%x", $l, $$op);
  } else {
    return sprintf( "lab_%x", $$op );
  }
}

sub write_label {
  my $op = shift;
  $op->save if $$op;
  # debug sprintf("lab_%x:?\n", $$op) if $debug{cxstack};
  unless ($labels->{label}->{$$op}) {
    my $l = label($op);
    # named label but op not yet known?
    if ( $op->can("label") and $op->label ) {
      $l = "label_" . encode_utf8 $op->label;
      # only print first such label. test 21
      push_runtime(sprintf( "  %s:", $l))
	unless $labels->{label}->{$l};
      $labels->{label}->{$l} = $$op;
    }
    if ($verbose) {
      push_runtime(sprintf( "  %s:\t/* %s */", label($op), $op->name ));
    } else {
      push_runtime(sprintf( "  %s:", label($op) ));
    }
    # avoid printing duplicate jump labels
    $labels->{label}->{$$op} = $l;
    if ($op->can("label") and $op->label ) {
      push(@cxstack, {
		      type   => 0,
		      op     => $op,
		      nextop => ((ref($op) eq 'B::LOOP') && $op->nextop) ? $op->nextop : $op,
		      redoop => ((ref($op) eq 'B::LOOP') && $op->redoop) ? $op->redoop : $op,
		      lastop => ((ref($op) eq 'B::LOOP') && $op->lastop) ? $op->lastop : $op,
		      'label' => $op->can("label") && $op->label ? $op->label : $l
		     });
    }
  }
}

sub loadop {
  my $op    = shift;
  my $opsym = $op->save;
  $op_count++; # for statistics
  runtime("PL_op = $opsym;") unless $know_op;
  return $opsym;
}

# Win32 cannot link to the unexported pp functions, a shared libperl since
# 5.37.1 only with the pp offset table.
sub can_inline_ops {
  return 0 if $^O eq 'MSWin32';
  return 1 unless $pp_hidden;
  return scalar @B::C::Config::pp_offsets;
}

# The address of a hidden pp function is the address of pp_null plus its
# offset in libperl at install-time. Checked at startup for a changed libperl.
sub pp_offset_sym {
  my $op   = shift;
  my $name = $op->name;
  my $sym  = "cc_pp_$name";
  unless ( $pp_offset_used{$name} ) {
    unless (%pp_offset_used) {
      $decl->add( "static char *cc_ppbase;",
        "#define CC_PP_CHECK(op,pp) if ((pp) != PL_ppaddr[op]) "
        . "Perl_croak(aTHX_ \"B::CC pp offset table mismatch. libperl changed, reinstall B::C\\n\")" );
      $init->add("cc_ppbase = (char*)PL_ppaddr[OP_NULL];");
    }
    $decl->add( sprintf( "#define %s ((Perl_ppaddr_t)(cc_ppbase + %dL))",
                         $sym, $B::C::Config::pp_offsets[ $op->type ] ) );
    $init->add( sprintf( "CC_PP_CHECK(OP_%s, %s);", uc $name, $sym ) );
    $pp_offset_used{$name} = 1;
  }
  return $sym;
}

sub doop {
  my $op     = shift;
  my $ppaddr = $op->ppaddr;
  my $sym    = loadop($op);
  my $ppname = "pp_" . $op->name;
  # cperl: enteriter specializes the following generic iter LOGOP at run-time
  # to the iter of its loop type, e.g. iter_lazyiv with for (1 .. $n).
  # The generic pp_iter panics then.
  if ( $ppname eq 'pp_iter' and ref($op) eq 'B::LOGOP' ) {
    runtime("PUTBACK; PL_op = PL_op->op_ppaddr(aTHX); SPAGAIN;");
    $know_op = 1;
    return $sym;
  }
  if ($inline_ops) {
    # inlining direct calls is safe, just CALLRUNOPS for macros not
    $ppaddr = $pp_hidden ? pp_offset_sym($op) : "Perl_".$ppname;
    $no_stack{$ppname}
      ? runtime("PL_op = $ppaddr(aTHX);")
      : runtime("PUTBACK; PL_op = $ppaddr(aTHX); SPAGAIN;");
  } else {
    $no_stack{$ppname}
      ? runtime("PL_op = $ppaddr(aTHX);")
      : runtime("DOOP($ppaddr);");
  }
  $know_op = 1;
  return $sym;
}

sub gimme {
  my $op    = shift;
  my $want = $op->flags & OPf_WANT;
  return ( $want == OPf_WANT_VOID ? G_VOID :
           $want == OPf_WANT_SCALAR ? G_SCALAR :
           $want == OPf_WANT_LIST ? G_ARRAY :
           undef );
}

#
# Code generation for PP code
#

# coverage: 18,19,25,...
sub pp_null {
  my $op = shift;
  $B::C::nullop_count++;
  return $op->next;
}

# coverage: 102
sub pp_stub {
  my $op    = shift;
  my $gimme = gimme($op);
  if ( not defined $gimme ) {
    write_back_stack();
    runtime("if (block_gimme() == G_SCALAR)",
            "\tXPUSHs(&PL_sv_undef);");
  } elsif ( $gimme == G_SCALAR ) {
    my $obj = B::Stackobj::Const->new(sv_undef);
    push( @stack, $obj );
  }
  return $op->next;
}

# coverage: 2,21,28,30
sub pp_unstack {
  my $op = shift;
  @stack = ();
  if ($op->flags & OPf_SPECIAL) {
    # unstack before a loop, e.g. after for (my $i=0;...) init: no LEAVE_SCOPE
    runtime("TAINT_NOT;",
            "sp = PL_stack_base + cxstack[cxstack_ix].blk_oldsp;",
            "FREETMPS;");
  } else {
    runtime("PP_UNSTACK;");
  }
  return $op->next;
}

# coverage: 2,21,27,28,30
sub pp_and {
  my $op   = shift;
  my $next = $op->next;
  reload_lexicals();
  unshift( @bblock_todo, $next );
  if ( @stack >= 1 ) {
    my $obj  = pop @stack;
    my $bool = $obj->as_bool;
    write_back_stack();
    save_or_restore_lexical_state($$next);
    if ($bool =~ /POPs/) { # Aelem: pop only once, and no bool as SV
      runtime(sprintf("sv = %s;", $obj->as_sv),
	      sprintf("if (!SvTRUE(sv)) { PUSHs(sv); goto %s;}", label($next)));
    } else {
      runtime(sprintf(
		"if (!$bool) { PUSHs((SV*)%s); goto %s;}", $obj->as_sv, label($next)
	      ));
    }
  }
  else {
    save_or_restore_lexical_state($$next);
    runtime( sprintf( "if (!%s) goto %s;", top_bool(), label($next) ),
      "sp--;" );
  }
  return $op->other;
}

# A LOGOP decided at run-time, which returns either its op_next or op_other.
sub logop_runtime {
  my $op   = shift;
  my $sym  = $op->save;
  my $next = $op->next;
  default_pp($op);
  reload_lexicals();
  unshift( @bblock_todo, $next );
  save_or_restore_lexical_state($$next);
  runtime( sprintf( "if (PL_op == (%s)->op_next) goto %s;", $sym, label($next) ) );
  return $op->other;
}

# state $x = ...: op_other initializes, op_next skips it
sub pp_once { logop_runtime(@_) }
# $a // $b: op_next if defined, else op_other
sub pp_dor  { logop_runtime(@_) }

# Since 5.27.3 pp_iter bypasses its and. It returns the op_other of the and,
# or with &PL_sv_no on the stack the op_next. Only with a replaced op_ppaddr
# of the and it returns the and itself, with the bool on the stack. (5.28)
# coverage: 2,21,28,30
sub pp_iter {
  my $op  = shift;
  my $and = $op->next;
  # cperl: iter is a LOGOP, returning op_other for the next item and op_next
  # at the end of the loop.
  return logop_runtime($op) if ref($op) eq 'B::LOGOP';
  return default_pp($op) if $] < 5.027003 or $and->name ne 'and';
  default_pp($op);
  my $next = $and->next;
  my $sym  = $and->save;
  reload_lexicals();
  unshift( @bblock_todo, $next );
  save_or_restore_lexical_state($$next);
  runtime( sprintf( "if (PL_op == (%s)->op_next) goto %s;", $sym, label($next) ),
           sprintf( "if (PL_op == %s) { if (!%s) goto %s; sp--; }",
                    $sym, top_bool(), label($next) ) );
  return $and->other;
}

# cperl: specialized iter LOGOPs over arrays and integer ranges
sub pp_iter_ary    { pp_iter(@_) }
sub pp_iter_lazyiv { pp_iter(@_) }

# Nearly identical to pp_and, but leaves stack unchanged.
sub pp_andassign {
  my $op   = shift;
  my $next = $op->next;
  reload_lexicals();
  unshift( @bblock_todo, $next );
  if ( @stack >= 1 ) {
    my $obj  = pop @stack;
    my $bool = $obj->as_bool;
    write_back_stack();
    save_or_restore_lexical_state($$next);
    if ($bool =~ /POPs/) {
      runtime(sprintf("sv = %s;", $obj->as_sv),
	      sprintf("PUSHs(sv); if (!SvTRUE(sv)) { goto %s;}", label($next)));
    } else {
      runtime(
	sprintf("PUSHs((SV*)%s); if (!$bool) { goto %s;}",
		$obj->as_sv, label($next)));
    }
  }
  else {
    save_or_restore_lexical_state($$next);
    runtime( sprintf( "if (!%s) goto %s;", top_bool(), label($next) ) );
  }
  return $op->other;
}

# coverage: 28
sub pp_or {
  my $op   = shift;
  my $next = $op->next;
  reload_lexicals();
  unshift( @bblock_todo, $next );
  if ( @stack >= 1 ) {
    my $obj  = pop @stack;
    my $bool = $obj->as_bool;
    write_back_stack();
    save_or_restore_lexical_state($$next);
    if ($bool =~ /POPs/) {
      runtime(sprintf("sv = %s;", $obj->as_sv),
	      sprintf("if (SvTRUE(sv)) { PUSHs(sv); goto %s;}", label($next)));
    } else {
      runtime(
	sprintf("if ($bool) { PUSHs((SV*)%s); goto %s; }", $obj->as_sv, label($next)));
    }
  }
  else {
    save_or_restore_lexical_state($$next);
    runtime( sprintf( "if (%s) goto %s;", top_bool(), label($next) ),
      "sp--;" );
  }
  return $op->other;
}

# Nearly identical to pp_or, but leaves stack unchanged.
sub pp_orassign {
  my $op   = shift;
  my $next = $op->next;
  reload_lexicals();
  unshift( @bblock_todo, $next );
  if ( @stack >= 1 ) {
    my $obj  = pop @stack;
    my $bool = $obj->as_bool;
    write_back_stack();
    save_or_restore_lexical_state($$next);
    runtime(
      sprintf(
        "PUSHs((SV*)%s); if ($bool) { goto %s; }", $obj->as_sv, label($next)
      )
    );
  }
  else {
    save_or_restore_lexical_state($$next);
    runtime( sprintf( "if (%s) goto %s;", top_bool(), label($next) ) );
  }
  return $op->other;
}

# coverage: issue 45 (1,2)
# in CORE aliased to pp_defined
# default dor is okay issue 45 (3,4)
sub pp_dorassign {
  my $op   = shift;
  my $next = $op->next;
  reload_lexicals();
  unshift( @bblock_todo, $next );
  my $sv  = pop @stack;
  write_back_stack();
  save_or_restore_lexical_state($$next);
  runtime( sprintf( "PUSHs(%s); if (%s && SvANY(%s)) goto %s;\t/* dorassign */",
                    $sv->as_sv, $sv->as_sv, $sv->as_sv, label($next)) ) if $sv;
  return $op->other;
}

# coverage: 102
sub pp_cond_expr {
  my $op    = shift;
  my $false = $op->next;
  unshift( @bblock_todo, $false );
  reload_lexicals();
  my $bool = pop_bool();
  write_back_stack();
  save_or_restore_lexical_state($$false);
  runtime( sprintf( "if (!$bool) goto %s;\t/* cond_expr */", label($false) ) );
  return $op->other;
}

# coverage: 9,10,12,17,18,22,28,32
sub pp_padsv {
  my $op = shift;
  my $ix = $op->targ;
  push( @stack, $pad[$ix] ) if $pad[$ix];
  if ( $op->flags & OPf_MOD ) {
    my $private = $op->private;
    if ( $private & OPpLVAL_INTRO ) {
      # coverage: 9,10,12,17,18,19,20,22,27,28,31,32
      # state vars keep their value
      runtime("SAVECLEARSV(PL_curpad[$ix]);") unless $private & $OPpPAD_STATE;
    }
    elsif ( $private & OPpDEREF ) {
      # coverage: 18
      if ($] >= 5.015002) {
	runtime(sprintf( "PL_curpad[%d] = Perl_vivify_ref(aTHX_ PL_curpad[%d], %d);",
			 $ix, $ix, $private & OPpDEREF ));
      } else {
	runtime(sprintf( "Perl_vivify_ref(aTHX_ PL_curpad[%d], %d);",
			 $ix, $private & OPpDEREF ));
      }
      $vivify_ref_defined++;
      $pad[$ix]->invalidate if $pad[$ix];
    }
  }
  return $op->next;
}

# coverage: 1-5,7-14,18-23,25,27-32
sub pp_const {
  my $op = shift;
  my $sv = $op->sv;
  my $obj;

  # constant could be in the pad (under useithreads)
  if ($$sv) {
    $obj = $constobj{$$sv};
    if ( !defined($obj) ) {
      $obj = $constobj{$$sv} = B::Stackobj::Const->new($sv);
    }
  }
  else {
    $obj = $pad[ $op->targ ];
  }
  # XXX looks like method_named has only const as prev op
  if ($op->next
      and $op->next->can('name')
      and $op->next->name eq 'method_named'
     ) {
    $package_pv = svop_or_padop_pv($op);
    debug "save package_pv \"$package_pv\" for method_name\n" if $debug{op};
  }
  push( @stack, $obj );
  return $op->next;
}

# coverage: 1-39, fails in 33
sub pp_nextstate {
  my $op = shift;
  if ($labels->{'nextstate'}->[-1] and $labels->{'nextstate'}->[-1] == $op) {
    debug sprintf("pop_label nextstate: cxstack label %s\n", $curcop->[0]->label) if $debug{cxstack};
    pop_label 'nextstate';
  } else {
    write_label($op);
  }
  $curcop->load($op);
  loadop($op);
  #testcc 48: protect CopFILE_free and CopSTASH_free in END block (#296)
  if ($ppname =~ /^pp_sub_END(_\d+)?$/ and $ITHREADS) {
    runtime("#ifdef USE_ITHREADS",
            "CopFILE((COP*)PL_op) = NULL;");
    if ($] >= 5.018) {
      runtime("CopSTASH_set((COP*)PL_op, NULL);");
    } elsif ($] >= 5.016 and $] <= 5.017) {
      runtime("CopSTASHPV_set((COP*)PL_op, NULL, 0);");
    } else {
      runtime("CopSTASHPV_set((COP*)PL_op, NULL);");
    }
    runtime("#endif");
  }
  @stack = ();
  debug( sprintf( "%s:%d\n", $op->file, $op->line ) ) if $debug{lineno};
  debug( sprintf( "CopLABEL %s\n", $op->label ) ) if $op->label and $debug{cxstack};
  runtime("TAINT_NOT;") if $opt_taint; # TODO Not always needed (resets PL_taint = 0)
  runtime("sp = PL_stack_base + cxstack[cxstack_ix].blk_oldsp;"); # TODO reset sp not needed always
  if ( $freetmps_each_bblock || $freetmps_each_loop ) {
    $need_freetmps = 1;
  }
  else {
    runtime("FREETMPS;"); # TODO Not always needed
  }
  return $op->next;
}

# Like pp_nextstate, but used instead when the debugger is active.
sub pp_dbstate { pp_nextstate(@_) }

#default_pp will handle this:
#sub pp_bless { $curcop->write_back; default_pp(@_) }
#sub pp_repeat { $curcop->write_back; default_pp(@_) }
# The following subs need $curcop->write_back if we decide to support arybase:
# pp_pos, pp_substr, pp_index, pp_rindex, pp_aslice, pp_lslice, pp_splice
#sub pp_caller { $curcop->write_back; default_pp(@_) }

# coverage: ny
sub bad_pp_reset {
  if ($inline_ops) {
    my $op = shift;
    warn "inlining reset\n" if $debug{op};
    $curcop->write_back if $curcop;
    runtime '{ /* pp_reset */';
    runtime '  const char * const tmps = (MAXARG < 1) ? (const char *)"" : POPpconstx;';
    runtime '  sv_reset(tmps, CopSTASH(PL_curcop));}';
    runtime 'PUSHs(&PL_sv_yes);';
    return $op->next;
  } else {
    default_pp(@_);
  }
}

# coverage: 20
sub pp_regcreset {
  if ($inline_ops) {
    my $op = shift;
    warn "inlining regcreset\n" if $debug{op};
    $curcop->write_back if $curcop;
    runtime 'PL_reginterp_cnt = 0;	/* pp_regcreset */' if $] < 5.017001;
    runtime 'TAINT_NOT;' if $opt_taint;
    return $op->next;
  } else {
    default_pp(@_);
  }
}

# coverage: 103
sub pp_stringify {
  if ($inline_ops and $] >= 5.008) {
    my $op = shift;
    warn "inlining stringify\n" if $debug{op};
    my $sv = top_sv();
    my $ix = $op->targ;
    my $targ = $pad[$ix];
    runtime "sv_copypv(PL_curpad[$ix], $sv);\t/* pp_stringify */";
    runtime "SvSETMAGIC(PL_curpad[$ix]);" if $opt_magic;
    $targ->invalidate;
    if (@stack) {
      $stack[-1] = $targ;
    } else {
      runtime "SETs(PL_curpad[$ix]);";
    }
    return $op->next;
  } else {
    default_pp(@_);
  }
}

# coverage: 9,10,27
sub bad_pp_anoncode {
  if ($inline_ops) {
    my $op = shift;
    warn "inlining anoncode\n" if $debug{op};
    my $ix = $op->targ;
    my $ppname = "pp_" . $op->name;
    write_back_lexicals() unless $skip_lexicals{$ppname};
    write_back_stack()    unless $skip_stack{$ppname};
    # XXX finish me. this works only with >= 5.10
    runtime '{ /* pp_anoncode */',
	'  CV *cv = MUTABLE_CV(PAD_SV(PL_op->op_targ));',
	'  if (CvCLONE(cv))',
	'    cv = MUTABLE_CV(sv_2mortal(MUTABLE_SV(Perl_cv_clone(aTHX_ cv))));',
	'  EXTEND(SP,1);',
	'  PUSHs(MUTABLE_SV(cv));',
	'}';
    invalidate_lexicals() unless $skip_invalidate{$ppname};
    return $op->next;
  } else {
    default_pp(@_);
  }
}

# coverage: 35
# XXX TODO get prev op. For now saved in pp_const.
sub pp_method_named {
  my ( $op ) = @_;
  my $name = svop_or_padop_pv($op);
  # The pkg PV is at [PL_stack_base+TOPMARK+1], the previous op->sv->PV.
  my $stash = $package_pv ? $package_pv."::" : "main::";
  $name = $stash . $name;
  if (exists &$name) {
    debug "save method_name \"$name\"\n" if $debug{op};
    svref_2object( \&{$name} )->save;
  } else {
    debug "skip saving non-existing method_name \"$name\"\n" if $debug{op}; #CC 50
  }
  default_pp(@_);
}

# inconsequence: gvs are not passed around on the stack
# coverage: 26,103
sub bad_pp_srefgen {
  if ($inline_ops) {
    my $op = shift;
    warn "inlining srefgen\n" if $debug{op};
    #my $ppname = "pp_" . $op->name;
    #$curcop->write_back;
    #write_back_lexicals() unless $skip_lexicals{$ppname};
    #write_back_stack()    unless $skip_stack{$ppname};
    my $svobj = $stack[-1]->as_sv;
    my $sv = pop_sv();
    # XXX fix me
    runtime "{ /* pp_srefgen */
	SV* rv;
	SV* sv = $sv;";
    # sv = POPs
    #B::svref_2object(\$sv);
    if (($svobj->flags & 0xff) == $SVt_PVLV
	and B::PVLV::LvTYPE($svobj) eq ord('y'))
    {
      runtime 'if (LvTARGLEN(sv))
	    vivify_defelem(sv);
	if (!(sv = LvTARG(sv)))
	    sv = &PL_sv_undef;
	else
	    SvREFCNT_inc_void_NN(sv);';
    }
    elsif (($svobj->flags & 0xff) == $SVt_PVAV) {
      runtime 'if (!AvREAL((const AV *)sv) && AvREIFY((const AV *)sv))
	    av_reify(MUTABLE_AV(sv));
	SvTEMP_off(sv);
	SvREFCNT_inc_void_NN(sv);';
    }
    #elsif ($sv->SvPADTMP && !IS_PADGV(sv)) {
    #  runtime 'sv = newSVsv(sv);';
    #}
    else {
      runtime 'SvTEMP_off(sv);
	SvREFCNT_inc_void_NN(sv);';
    }
    runtime 'rv = sv_newmortal();
	sv_upgrade(rv, SVt_IV);
	SvRV_set(rv, sv);
	SvROK_on(rv);
        PUSHBACK;
	}';
    return $op->next;
  } else {
    default_pp(@_);
  }
}

# coverage: 9,10,27
#sub pp_refgen

# coverage: 28, 14
sub pp_rv2gv {
  my $op = shift;
  $curcop->write_back if $curcop;
  my $ppname = "pp_" . $op->name;
  write_back_lexicals() unless $skip_lexicals{$ppname};
  write_back_stack()    unless $skip_stack{$ppname};
  my $sym = doop($op);
  if ( $op->private & OPpDEREF ) {
    $init->add( sprintf("((UNOP *)$sym)->op_first = $sym;") );
    $init->add( sprintf( "((UNOP *)$sym)->op_type = %d;", $op->first->type ) );
  }
  return $op->next;
}

# coverage: 18,19,25
sub pp_sort {
  my $op     = shift;
  #my $ppname = $op->ppaddr;
  if ( $op->flags & OPf_SPECIAL && $op->flags & OPf_STACKED ) {
    # blocksort is awful. E.g. we need to the leading NULL op, invalidates -fcop
    # Ugly surgery required. sort expects as block: pushmark rv2gv leave => enter
    # pp_sort() OP *kid = cLISTOP->op_first->op_sibling;/* skip over pushmark 4 to null */
    #	    kid = cUNOPx(kid)->op_first;		/* pass rv2gv (null'ed) */
    #	    kid = cUNOPx(kid)->op_first;		/* pass leave */
    #
    #3        <0> pushmark s ->4
    #8        <@> sort lKS* ->9
    #4           <0> pushmark s ->5
    #-           <1> null sK/1 ->5
    #-              <1> ex-leave sKP ->-
    #-                 <0> enter s ->-
    #                      some code doing cmp or ncmp
    #            Example with 3 const args: print sort { bla; $b <=> $a } 1,4,3
    #5           <$> const[IV 1] s ->6
    #6           <$> const[IV 4] s ->7
    #7           <$> const[IV 3] s ->8 => sort
    #
    my $root  = $op->first->sibling->first; #leave or null
    my $start = $root->first;  #enter
    warn "blocksort: root=",$root->name,", start=",$start->name,"\n" if $debug{op};
    my $pushmark = $op->first->save; #pushmark sibling to null
    $op->first->sibling->save; #null->first to leave
    $root->save;               #ex-leave
    my $sym = $start->save;    #enter
    if ($] >= 5.019010) {
      # pp_sort starts the block at null->op_next, skipping the nulled enter
      my $null = $op->first->sibling;
      $sym   = $null->save;
      $start = $null->next;
      $start->save;
    }
    my $fakeop = cc_queue( "pp_sort" . sprintf("%x",abs($$op)), $root, $start );
    $init->add( sprintf( "(%s)->op_next = %s;", $sym, $fakeop ) );
  }
  $curcop->write_back;
  write_back_lexicals();
  write_back_stack();
  doop($op);
  return $op->next;
}

# coverage: 2-4,6,7,13,15,21,24,26,27,30,31
sub pp_gv {
  my $op = shift;
  my $gvsym;
  if ($ITHREADS) {
    $gvsym = $pad[ $op->padix ]->as_sv;
    #push @stack, ($pad[$op->padix]);
  }
  else {
    $gvsym = $op->gv->save;
    # XXX
    #my $obj = new B::Stackobj::Const($op->gv);
    #push( @stack, $obj );
  }
  write_back_stack();
  runtime("XPUSHs((SV*)$gvsym);");
  return $op->next;
}

# coverage: 2,3,4,9,11,14,20,21,23,28
sub pp_gvsv {
  my $op = shift;
  my $gvsym;
  if ($ITHREADS) {
    #debug(sprintf("OP name=%s, class=%s\n",$op->name,B::class($op))) if $debug{pad};
    debug( sprintf( "GVSV->padix = %d\n", $op->padix ) ) if $debug{pad};
    $gvsym = $pad[ $op->padix ]->as_sv;
    debug( sprintf( "GVSV->private = 0x%x\n", $op->private ) ) if $debug{pad};
  }
  else {
    $gvsym = $op->gv->save;
  }
  write_back_stack();
  # Expects GV*, not SV* PL_curpad
  $gvsym = "(GV*)$gvsym" if $gvsym =~ /PL_curpad/;
  if ($gvsym eq '(SV*)&PL_sv_undef') {
    runtime("XPUSHs($gvsym);");
  }
  elsif ( $op->private & OPpLVAL_INTRO ) {
    runtime("XPUSHs(save_scalar($gvsym));");
    #my $obj = new B::Stackobj::Const($op->gv);
    #push( @stack, $obj );
  }
  else {
    $PERL510
      ? runtime("XPUSHs(GvSVn($gvsym));")
      : runtime("XPUSHs(GvSV($gvsym));");
  }
  return $op->next;
}

# Check for faster fetch calls. Returns 0 if the fast 'no' is in effect.
sub autovivification {
  if (!$opt_autovivify) {
    return 0;
  } elsif ($INC{'autovivification.pm'}) {
    return _autovivification($curcop->[0]);
  } else {
    return 1;
  }
}

# coverage: 16, issue44
sub pp_aelemfast {
  my $op = shift;
  my ($av, $rmg);
  if ($op->flags & OPf_SPECIAL) {
    my $sv = $pad[ $op->targ ]->as_sv;
    my @c = comppadlist->ARRAY;
    my @p = $c[1]->ARRAY;
    my $lex = $p[ $op->targ ];
    $rmg  = ($lex and ref $lex eq 'B::AV' and ($lex->MAGICAL & SVs_RMG or !$lex->ARRAY)) ? 1 : 0;
    # MUTABLE_AV is only needed to catch compiler const loss
    # $av = $] > 5.01000 ? "MUTABLE_AV($sv)" : $sv;
    $av = "(AV*)$sv";
  } else {
    my $gvsym;
    if ($ITHREADS) { #padop XXX if it's only a OP, no PADOP? t/CORE/op/ref.t test 36
      if ($op->can('padix')) {
        #warn "padix\n";
        $gvsym = $pad[ $op->padix ]->as_sv;
	my @c = comppadlist->ARRAY; # XXX curpad, not comppad!!
	my @p = $c[1]->ARRAY;
	my $lex = $p[ $op->padix ];
	$rmg  = ($lex and ref $lex eq 'B::AV' and ($lex->MAGICAL & SVs_RMG or !$lex->ARRAY)) ? 1 : 0;
      } else {
        $gvsym = 'PL_incgv'; # XXX passes, but need to investigate why. cc test 43 5.10.1
        #write_back_stack();
        #runtime("PUSHs(&PL_sv_undef);");
        #return $op->next;
      }
    }
    else { #svop
      my $gv = $op->gv;
      $gvsym = $gv->save;
      my $gvav = $gv->AV; # test 16, tied gvav
      $rmg  = $] < 5.007 ? 0 : ($gvav and ($gvav->MAGICAL & SVs_RMG  or !$gvav->ARRAY)) ? 1 : 0;
    }
    $av = "GvAV($gvsym)";
  }
  my $ix   = $op->private;
  my $lval = $op->flags & OPf_MOD;
  my $vivify = !$rmg ? autovivification() : 1; # no need to call if $rmg
  debug "aelemfast: vivify=$vivify, rmg=$rmg, lval=$lval, -fautovivify=$opt_autovivify -faelem=$opt_aelem\n" if $debug{pad};
  return _aelem($op, $av, $ix, $lval, $rmg, $vivify);
}

# The native array of an element op in the function being compiled
sub native_elem {
  my $op = shift;
  my $av = $padvalues[ $op->targ ];
  return ref $av && $$av && $native{$$av};
}

# $lex[const]. As pp_aelemfast_lex, but inlined, or the C variable of an
# element of a native array.
sub pp_aelemfast_lex {
  my $op   = shift;
  my $ix   = native_index($op);
  my $lval = $op->flags & OPf_MOD ? 1 : 0;
  if ( %native and my $n = native_elem($op) ) {
    push @stack, B::Stackobj::Native->new( $n->{type}, $n->{sym}, $ix, $lval );
    return $op->next;
  }
  write_back_stack();
  runtime(
    sprintf( "{ AV* const av = MUTABLE_AV(PL_curpad[%d]);", $op->targ ),
    "  SV** const svp = av_fetch(av, $ix, $lval);",
    "  SV *sv = (svp ? *svp : &PL_sv_undef);",
    $lval
      ? "  if (!svp) DIE(aTHX_ PL_no_aelem, $ix);"
      : "  if (SvRMAGICAL(av) && SvGMAGICAL(sv)) mg_get(sv);",
    "  PUSHs(sv);",
    "}"
  );
  return $op->next;
}

# $lex[const] = value, since 5.38. Into the C variable of an element of a
# native array, which the analysis proved to have the type of the value.
sub pp_aelemfastlex_store {
  my $op = shift;
  my $n  = %native && native_elem($op) or return default_pp($op);
  my $ix  = native_index($op);
  my $dst = B::Stackobj::Native->new( $n->{type}, $n->{sym}, $ix, 1 );
  if (@stack) {
    my $src = pop @stack;
    if    ( $src->{type} == T_INT ) { $dst->set_int( $src->as_int ) }
    elsif ( $src->{type} == T_NUM ) { $dst->set_double( $src->as_double ) }
    else                            { $dst->set_sv( $src->as_sv ) }
  }
  else {
    runtime("sv = POPs;");
    $dst->set_sv("sv");
  }
  push @stack, B::Stackobj::Native->new( $n->{type}, $n->{sym}, $ix, 0 );
  return $op->next;
}

sub _aelem {
  my ($op, $av, $ix, $lval, $rmg, $vivify) = @_;
  # a C variable as index may be negative at run-time
  if ($opt_aelem and !$rmg and !$vivify and $ix =~ /^\d+$/) {
    push @stack, B::Stackobj::Aelem->new($av, $ix, $lval);
  } else {
    write_back_stack();
    runtime(
      # the index was pushed last, so POPi must be evaluated before POPs
      "{ const IV aix = $ix; AV* av = (AV*)$av;",
      "  SV** const svp = av_fetch(av, aix, $lval);",
      "  SV *sv = (svp ? *svp : &PL_sv_undef);",
      (!$lval and $rmg) ? "  if (SvRMAGICAL(av) && SvGMAGICAL(sv)) mg_get(sv);" : "",
      "  PUSHs(sv);",
      "}"
    );
  }
  return $op->next;
}

# coverage: ?
sub pp_aelem {
  my $op = shift;
  my ($ix, $av);
  my $lval = ($op->flags & OPf_MOD or $op->private & (OPpLVAL_DEFER || OPpLVAL_INTRO)) ? 1 : 0;
  my $vivify = autovivification();
  my $rmg = $opt_magic;  # use -fno-magic for the av (2nd stack arg)
  if (@stack >= 1) { # at least ix
    $ix = pop_int(); # TODO: substract CopARYBASE from ix
    if (@stack >= 1) {
      my $avobj = $stack[-1]->as_obj;
      $rmg  = ($avobj and $avobj->MAGICAL & SVs_RMG) ? 1 : 0;
    }
    $av = pop_sv();
    debug "aelem: vivify = $vivify, rmg = $rmg, lval = $lval\n" if $debug{pad};
    return _aelem($op, $av, $ix, $lval, $rmg, $vivify);
  } else {
    if ($lval or $rmg) { # always
      return default_pp($op);
    } else {
      $ix = pop_int(); # TODO: substract CopARYBASE from ix
      $av = pop_sv();
      debug "aelem: vivify = $vivify, rmg = $rmg, lval = $lval\n" if $debug{pad};
      return _aelem($op, $av, $ix, $lval, $rmg, $vivify);
    }
  }
}

# coverage: ?
sub int_binop {
  my ( $op, $operator, $unsigned ) = @_;
  if ( $op->flags & OPf_STACKED ) {
    my $right = pop_int();
    if ( @stack >= 1 ) {
      my $left = top_int();
      $stack[-1]->set_int( &$operator( $left, $right ), $unsigned );
    }
    else {
      my $sv_setxv = $unsigned ? 'sv_setuv' : 'sv_setiv';
      runtime_store( sprintf( "$sv_setxv(TOPs, %s);", &$operator( "TOPi", $right ) ) );
    }
  }
  else {
    my $targ  = $pad[ $op->targ ];
    my $right = B::Pseudoreg->new( "IV", "riv" );
    my $left  = B::Pseudoreg->new( "IV", "liv" );
    runtime( sprintf( "$$right = %s; $$left = %s;", pop_int(), pop_int ) );
    $targ->set_int( &$operator( $$left, $$right ), $unsigned );
    push( @stack, $targ );
  }
  return $op->next;
}

sub INTS_CLOSED ()    { 0x1 }
sub INT_RESULT ()     { 0x2 }
sub NUMERIC_RESULT () { 0x4 }

# coverage: 101
sub numeric_binop {
  my ( $op, $operator, $flags ) = @_;
  my $force_int = 0;
  $flags = 0 unless $flags;
  $force_int ||= ( $flags & INT_RESULT );
  $force_int ||=
    (    $flags & INTS_CLOSED
      && @stack >= 2
      && valid_int( $stack[-2] )
      && valid_int( $stack[-1] ) );
  if ( $op->flags & OPf_STACKED ) {
    runtime(sprintf("/* %s */", $op->name)) if $verbose;
    my $right = pop_numeric();
    if ( @stack >= 1 ) {
      my $left = top_numeric();
      if ($force_int) {
        $stack[-1]->set_int( &$operator( $left, $right ) );
      }
      else {
        $stack[-1]->set_numeric( &$operator( $left, $right ) );
      }
    }
    else {
      if ($force_int) {
        my $rightruntime = B::Pseudoreg->new( "IV", "riv" );
        runtime( sprintf( "$$rightruntime = %s;", $right ) );
        runtime_store(
          sprintf(
            "sv_setiv(TOPs, %s);", &$operator( "TOPi", $$rightruntime )
          )
        );
      }
      else {
        my $rightruntime = B::Pseudoreg->new( "NV", "rnv" );
        runtime( sprintf( "$$rightruntime = %s;\t/* %s */", $right, $op->name ) );
        runtime_store(
          sprintf(
            "sv_setnv(TOPs, %s);", &$operator( "TOPn", $$rightruntime )
          )
        );
      }
    }
  }
  else {
    my $targ = $pad[ $op->targ ];
    $force_int ||= ( $targ->{type} == T_INT );
    if ($force_int) {
      my $right = B::Pseudoreg->new( "IV", "riv" );
      my $left  = B::Pseudoreg->new( "IV", "liv" );
      runtime(
        sprintf( "$$right = %s;", pop_numeric()),
        sprintf( "$$left = %s;\t/* %s */", pop_numeric(), pop_numeric(), $op->name ) );
      $targ->set_int( &$operator( $$left, $$right ) );
    }
    else {
      my $right = B::Pseudoreg->new( "NV", "rnv" );
      my $left  = B::Pseudoreg->new( "NV", "lnv" );
      runtime(
        sprintf( "$$right = %s;", pop_numeric()),
        sprintf( "$$left = %s;\t/* %s */", pop_numeric(), $op->name ) );
      $targ->set_numeric( &$operator( $$left, $$right ) );
    }
    push( @stack, $targ );
  }
  return $op->next;
}

sub numeric_unop {
  my ( $op, $operator, $flags ) = @_;
  my $force_int = 0;
  $force_int ||= ( $flags & INT_RESULT );
  $force_int ||=
    (    $flags & INTS_CLOSED
      && @stack >= 1
      && valid_int( $stack[-1] ) );
  my $targ = $pad[ $op->targ ];
  $force_int ||= ( $targ->{type} == T_INT );
  if ($force_int) {
    my $arg  = B::Pseudoreg->new( "IV", "liv" );
    runtime(sprintf( "$$arg = %s;\t/* %s */",
                     pop_numeric, $op->name ) );
    # XXX set targ?
    $targ->set_int( &$operator( $$arg ) );
  }
  else {
    my $arg  = B::Pseudoreg->new( "NV", "lnv" );
    runtime(sprintf( "$$arg = %s;\t/* %s */",
                     pop_numeric, $op->name ) );
    # XXX set targ?
    $targ->set_numeric( &$operator( $$arg ) );
  }
  push( @stack, $targ );
  return $op->next;
}

# sqrt of a C number, which may not be an object with overloading: a typed
# value, or the result of inlined arithmetic, not loaded from its SV. As
# pp_sin in pp.c, with its error for a negative number.
sub pp_sqrt {
  my $op   = shift;
  my $targ = $pad[ $op->targ ];
  my $arg  = $stack[-1];
  return default_pp($op)
    unless $arg and $targ
    and ( $arg->{type} == T_NUM or $arg->{type} == T_INT
      or ( $arg->{flags} & ( VALID_NUM | VALID_INT ) and !( $arg->{flags} & VALID_SV ) ) );
  $curcop->write_back if $curcop;    # for the line number of the error
  $arg = B::Pseudoreg->new( "NV", "lnv" );
  runtime( sprintf( "$$arg = %s;\t/* sqrt */", pop_numeric() ),
    "if ($$arg < 0.0) DIE(aTHX_ \"Can't take %s of %\" NVgf, \"sqrt\", $$arg);" );
  $targ->set_double("Perl_sqrt($$arg)");
  push @stack, $targ;
  return $op->next;
}

# coverage: 18
sub pp_ncmp {
  my ($op) = @_;
  if ( $op->flags & OPf_STACKED ) {
    my $right = pop_numeric();
    if ( @stack >= 1 ) {
      my $left = top_numeric();
      runtime sprintf( "if (%s > %s){\t/* %s */", $left, $right, $op->name );
      $stack[-1]->set_int(1);
      $stack[-1]->write_back();
      runtime sprintf( "}else if (%s < %s ) {", $left, $right );
      $stack[-1]->set_int(-1);
      $stack[-1]->write_back();
      runtime sprintf( "}else if (%s == %s) {", $left, $right );
      $stack[-1]->set_int(0);
      $stack[-1]->write_back();
      runtime sprintf("}else {");
      $stack[-1]->set_sv("&PL_sv_undef");
      runtime "}";
    }
    else {
      my $rightruntime = B::Pseudoreg->new( "NV", "rnv" );
      runtime( sprintf( "$$rightruntime = %s;\t/* %s */", $right, $op->name ) );
      runtime sprintf( qq/if ("TOPn" > %s){/, $rightruntime );
      runtime sprintf("  sv_setiv(TOPs,1);");
      runtime sprintf( qq/}else if ( "TOPn" < %s ) {/, $$rightruntime );
      runtime sprintf("  sv_setiv(TOPs,-1);");
      runtime sprintf( qq/} else if ("TOPn" == %s) {/, $$rightruntime );
      runtime sprintf("  sv_setiv(TOPs,0);");
      runtime sprintf(qq/}else {/);
      runtime sprintf("  sv_setiv(TOPs,&PL_sv_undef;");
      runtime "}";
    }
  }
  else {
    my $targ  = $pad[ $op->targ ];
    my $right = B::Pseudoreg->new( "NV", "rnv" );
    my $left  = B::Pseudoreg->new( "NV", "lnv" );
    runtime(
      sprintf( "$$right = %s; $$left = %s;\t/* %s */",
               pop_numeric(), pop_numeric, $op->name ) );
    runtime sprintf( "if (%s > %s){ /*targ*/", $$left, $$right );
    $targ->set_int(1);
    $targ->write_back();
    runtime sprintf( "}else if (%s < %s ) {", $$left, $$right );
    $targ->set_int(-1);
    $targ->write_back();
    runtime sprintf( "}else if (%s == %s) {", $$left, $$right );
    $targ->set_int(0);
    $targ->write_back();
    runtime sprintf("}else {");
    $targ->set_sv("&PL_sv_undef");
    runtime "}";
    push( @stack, $targ );
  }
  #runtime "return NULL;";
  return $op->next;
}

# coverage: ?
sub sv_binop {
  my ( $op, $operator, $flags ) = @_;
  if ( $op->flags & OPf_STACKED ) {
    my $right = pop_sv();
    if ( @stack >= 1 ) {
      my $left = top_sv();
      if ( $flags & INT_RESULT ) {
        $stack[-1]->set_int( &$operator( $left, $right ) );
      }
      elsif ( $flags & NUMERIC_RESULT ) {
        $stack[-1]->set_numeric( &$operator( $left, $right ) );
      }
      else {
        # XXX Does this work?
        runtime(
          sprintf( "sv_setsv($left, %s);\t/* %s */",
                   &$operator( $left, $right ), $op->name ) );
        $stack[-1]->invalidate;
      }
    }
    else {
      my $f;
      if ( $flags & INT_RESULT ) {
        $f = "sv_setiv";
      }
      elsif ( $flags & NUMERIC_RESULT ) {
        $f = "sv_setnv";
      }
      else {
        $f = "sv_setsv";
      }
      runtime( sprintf( "%s(TOPs, %s);\t/* %s */",
                        $f, &$operator( "TOPs", $right ), $op->name ) );
    }
  }
  else {
    my $targ = $pad[ $op->targ ];
    runtime( sprintf( "right = %s; left = %s;\t/* %s */",
                      pop_sv(), pop_sv, $op->name ) );
    if ( $flags & INT_RESULT ) {
      $targ->set_int( &$operator( "left", "right" ) );
    }
    elsif ( $flags & NUMERIC_RESULT ) {
      $targ->set_numeric( &$operator( "left", "right" ) );
    }
    else {
      # XXX Does this work?
      runtime(sprintf("sv_setsv(%s, %s);",
                      $targ->as_sv, &$operator( "left", "right" ) ));
      $targ->invalidate;
    }
    push( @stack, $targ );
  }
  return $op->next;
}

# coverage: ?
sub bool_int_binop {
  my ( $op, $operator ) = @_;
  my $right = B::Pseudoreg->new( "IV", "riv" );
  my $left  = B::Pseudoreg->new( "IV", "liv" );
  runtime( sprintf( "$$right = %s; $$left = %s;\t/* %s */",
                    pop_int(), pop_int(), $op->name ) );
  my $bool = B::Stackobj::Bool->new( B::Pseudoreg->new( "int", "b" ) );
  $bool->set_int( &$operator( $$left, $$right ) );
  push( @stack, $bool );
  return $op->next;
}

# coverage: ?
sub bool_numeric_binop {
  my ( $op, $operator ) = @_;
  my $right = B::Pseudoreg->new( "NV", "rnv" );
  my $left  = B::Pseudoreg->new( "NV", "lnv" );
  runtime(
    sprintf( "$$right = %s; $$left = %s;\t/* %s */",
             pop_numeric(), pop_numeric(), $op->name ) );
  my $bool = B::Stackobj::Bool->new( B::Pseudoreg->new( "int", "b" ) );
  $bool->set_numeric( &$operator( $$left, $$right ) );
  push( @stack, $bool );
  return $op->next;
}

# coverage: ?
sub bool_sv_binop {
  my ( $op, $operator ) = @_;
  runtime( sprintf( "right = %s; left = %s;\t/* %s */",
                    pop_sv(), pop_sv(), $op->name ) );
  my $bool = B::Stackobj::Bool->new( B::Pseudoreg->new( "int", "b" ) );
  $bool->set_numeric( &$operator( "left", "right" ) );
  push( @stack, $bool );
  return $op->next;
}

# coverage: ?
sub infix_op {
  my $opname = shift;
  return sub { "$_[0] $opname $_[1]" }
}

# coverage: ?
sub prefix_op {
  my $opname = shift;
  return sub { sprintf( "%s(%s)", $opname, join( ", ", @_ ) ) }
}

BEGIN {
  my $plus_op     = infix_op("+");
  my $minus_op    = infix_op("-");
  my $multiply_op = infix_op("*");
  my $divide_op   = infix_op("/");
  my $modulo_op   = infix_op("%");
  my $lshift_op   = infix_op("<<");
  my $rshift_op   = infix_op(">>");
  my $urshift_op  = sub { "(UV)($_[0]) >> $_[1]" };
  my $OPpUSEINT   = defined(&B::OPpUSEINT) ? B::OPpUSEINT() : 1; # HINT_INTEGER
  my $scmp_op     = prefix_op("sv_cmp");
  my $seq_op      = prefix_op("sv_eq");
  my $sne_op      = prefix_op("!sv_eq");
  my $slt_op      = sub { "sv_cmp($_[0], $_[1]) < 0" };
  my $sgt_op      = sub { "sv_cmp($_[0], $_[1]) > 0" };
  my $sle_op      = sub { "sv_cmp($_[0], $_[1]) <= 0" };
  my $sge_op      = sub { "sv_cmp($_[0], $_[1]) >= 0" };
  my $eq_op       = infix_op("==");
  my $ne_op       = infix_op("!=");
  my $lt_op       = infix_op("<");
  my $gt_op       = infix_op(">");
  my $le_op       = infix_op("<=");
  my $ge_op       = infix_op(">=");

  #
  # XXX The standard perl PP code has extra handling for
  # some special case arguments of these operators.
  #
  sub pp_add      { numeric_binop( $_[0], $plus_op ) }
  sub pp_subtract { numeric_binop( $_[0], $minus_op ) }
  sub pp_multiply { numeric_binop( $_[0], $multiply_op ) }
  sub pp_divide   { numeric_binop( $_[0], $divide_op ) }

  sub pp_modulo      { int_binop( $_[0], $modulo_op ) }    # differs from perl's
  # http://perldoc.perl.org/perlop.html#Shift-Operators:
  # If use integer is in force then signed C integers are used,
  # else unsigned C integers are used.
  sub pp_left_shift  { int_binop( $_[0], $lshift_op, VALID_UNSIGNED ) }
  sub pp_right_shift {
    $_[0]->private & $OPpUSEINT
      ? int_binop( $_[0], $rshift_op )
      : int_binop( $_[0], $urshift_op, VALID_UNSIGNED )
  }
  sub pp_i_add       { int_binop( $_[0], $plus_op ) }
  sub pp_i_subtract  { int_binop( $_[0], $minus_op ) }
  sub pp_i_multiply  { int_binop( $_[0], $multiply_op ) }
  sub pp_i_divide    { int_binop( $_[0], $divide_op ) }
  sub pp_i_modulo    { int_binop( $_[0], $modulo_op ) }

  sub pp_eq { bool_numeric_binop( $_[0], $eq_op ) }
  sub pp_ne { bool_numeric_binop( $_[0], $ne_op ) }
  # coverage: 21
  sub pp_lt { bool_numeric_binop( $_[0], $lt_op ) }
  # coverage: 28
  sub pp_gt { bool_numeric_binop( $_[0], $gt_op ) }
  sub pp_le { bool_numeric_binop( $_[0], $le_op ) }
  sub pp_ge { bool_numeric_binop( $_[0], $ge_op ) }

  sub pp_i_eq { bool_int_binop( $_[0], $eq_op ) }
  sub pp_i_ne { bool_int_binop( $_[0], $ne_op ) }
  sub pp_i_lt { bool_int_binop( $_[0], $lt_op ) }
  sub pp_i_gt { bool_int_binop( $_[0], $gt_op ) }
  sub pp_i_le { bool_int_binop( $_[0], $le_op ) }
  sub pp_i_ge { bool_int_binop( $_[0], $ge_op ) }

  sub pp_scmp { sv_binop( $_[0], $scmp_op, INT_RESULT ) }
  sub pp_slt { bool_sv_binop( $_[0], $slt_op ) }
  sub pp_sgt { bool_sv_binop( $_[0], $sgt_op ) }
  sub pp_sle { bool_sv_binop( $_[0], $sle_op ) }
  sub pp_sge { bool_sv_binop( $_[0], $sge_op ) }
  sub pp_seq { bool_sv_binop( $_[0], $seq_op ) }
  sub pp_sne { bool_sv_binop( $_[0], $sne_op ) }

#  sub pp_sin  { numeric_unop( $_[0], prefix_op("Perl_sin"), NUMERIC_RESULT ) }
#  sub pp_cos  { numeric_unop( $_[0], prefix_op("Perl_cos"), NUMERIC_RESULT ) }
#  sub pp_exp  { numeric_unop( $_[0], prefix_op("Perl_exp"), NUMERIC_RESULT ) }
#  sub pp_abs  { numeric_unop( $_[0], prefix_op("abs") ) }
#  sub pp_negate { numeric_unop( $_[0], sub { "- $_[0]" }; ) }

# pow has special perl logic
##  sub pp_pow  { numeric_binop( $_[0], prefix_op("Perl_pow"), NUMERIC_RESULT ) }
#XXX log and sqrt need to check negative args
#  sub pp_sqrt { numeric_unop( $_[0], prefix_op("Perl_sqrt"), NUMERIC_RESULT ) }
#  sub pp_log  { numeric_unop( $_[0], prefix_op("Perl_log"), NUMERIC_RESULT ) }
#  sub pp_atan2 { numeric_binop( $_[0], prefix_op("Perl_atan2"), NUMERIC_RESULT ) }

}

# coverage: 3,4,9,10,11,12,17,18,20,21,23
sub pp_sassign {
  my $op = shift;
  return sassign( $op, $op->private & OPpASSIGN_BACKWARDS );
}

# Since 5.38 a padsv with a sassign. Without it the assignment to a typed
# lexical would always be done at run-time.
sub pp_padsv_store {
  my $op = shift;
  my $ix = $op->targ;
  return default_pp($op) unless $pad[$ix];
  runtime("SAVECLEARSV(PL_curpad[$ix]);")
    if ( $op->private & ( OPpLVAL_INTRO | $OPpPAD_STATE ) ) == OPpLVAL_INTRO;
  push @stack, $pad[$ix];
  return sassign( $op, 0 );
}

sub sassign {
  my ( $op, $backwards ) = @_;
  debug( sprintf( "sassign->private=0x%x\n", $op->private ) ) if $debug{op};
  my ( $dst, $src );
  runtime("/* pp_sassign */") if $verbose;
  if ( @stack >= 2 ) {
    $dst = pop @stack;
    $src = pop @stack;
    ( $src, $dst ) = ( $dst, $src ) if $backwards;
    my $type = $src->{type};
    # A typed lexical gets the C value of a number or another lexical
    my $dtype = ref $dst eq 'B::Stackobj::Padsv' ? $dst->{type} : T_UNKNOWN;
    $dtype = T_UNKNOWN
      unless $type == T_INT or $type == T_NUM or ref $src eq 'B::Stackobj::Padsv';
    if ( $dtype == T_NUM ) {
      $dst->set_double( $src->as_double );
    }
    elsif ( $type == T_INT or $dtype == T_INT ) {
      $dst->set_int( $src->as_int, $src->{flags} & VALID_UNSIGNED );
    }
    elsif ( $type == T_NUM ) {
      $dst->set_numeric( $src->as_numeric );
    }
    else {
      $dst->set_sv( $src->as_sv, $opt_magic );
    }
    push( @stack, $dst );
  }
  elsif ( @stack == 1 ) {
    if ($backwards) {
      my $src  = pop @stack;
      my $type = $src->{type};
      runtime("if (PL_tainting && PL_tainted) TAINT_NOT;") if $opt_taint;
      my $store;
      if ( $type == T_INT ) {
        if ( $src->{flags} & VALID_UNSIGNED ) {
          $store = sprintf( "sv_setuv(TOPs, %s);", $src->as_int );
        }
        else {
          $store = sprintf( "sv_setiv(TOPs, %s);", $src->as_int );
        }
      }
      elsif ( $type == T_NUM ) {
        $store = sprintf( "sv_setnv(TOPs, %s);", $src->as_double );
      }
      else {
        $store = sprintf( "sv_setsv(TOPs, %s);", $src->as_sv );
      }
      runtime_store( $store, $opt_magic ? "SvSETMAGIC(TOPs);" : () );
    }
    else {
      my $dst  = $stack[-1];
      my $type = $dst->{type};
      runtime("sv = POPs;");
      runtime("MAYBE_TAINT_SASSIGN_SRC(sv);") if $opt_taint;
      if ( $type == T_INT ) {
        $dst->set_int("SvIV(sv)");
      }
      elsif ( $type == T_NUM ) {
        $dst->set_double("SvNV(sv)");
      }
      else {
	$opt_magic
	  ? runtime("SvSetMagicSV($dst->{sv}, sv);")
	  : runtime("SvSetSV($dst->{sv}, sv);");
        $dst->invalidate;
      }
    }
  }
  else {
    # empty perl stack, both at run-time
    if ($backwards) {
      runtime("src = POPs; dst = TOPs;");
    }
    else {
      runtime("dst = POPs; src = TOPs;");
    }
    runtime_store(
      $opt_taint ? "MAYBE_TAINT_SASSIGN_SRC(src);" : "",
      "SvSetSV(dst, src);",
      $opt_magic ? "SvSETMAGIC(dst);" : "",
      "SETs(dst);"
    );
  }
  return $op->next;
}

# coverage: ny
sub pp_preinc {
  my $op = shift;
  if ( @stack >= 1 ) {
    my $obj  = $stack[-1];
    my $type = $obj->{type};
    if ( $type == T_INT ) {
      $obj->set_int( $obj->as_int . " + 1" );
    }
    elsif ( $type == T_NUM ) {
      $obj->set_double( $obj->as_double . " + 1" );
    }
    else {
      runtime sprintf( "PP_PREINC(%s);", $obj->as_sv );
      $obj->invalidate();
    }
  }
  else {
    runtime_store("PP_PREINC(TOPs);");
  }
  return $op->next;
}

# coverage: 1-32,35
sub pp_pushmark {
  my $op = shift;
  # runtime(sprintf("/* %s */", $op->name)) if $verbose;
  write_back_stack();
  runtime("PUSHMARK(sp);");
  return $op->next;
}

# coverage: 28
sub pp_list {
  my $op = shift;
  runtime(sprintf("/* %s */", $op->name)) if $verbose;
  write_back_stack();
  my $gimme = gimme($op);
  if ( not defined $gimme ) {
    runtime("PP_LIST(block_gimme());");
  } elsif ( $gimme == G_ARRAY ) {    # sic
    runtime("POPMARK;");        # need this even though not a "full" pp_list
  }
  else {
    runtime("PP_LIST($gimme);");
  }
  return $op->next;
}

# coverage: 6,8,9,10,24,26,27,31,35
sub pp_entersub {
  my $op = shift;
  runtime(sprintf("/* %s */", $op->name)) if $verbose;
  $curcop->write_back if $curcop;
  write_back_lexicals( REGISTER | TEMPORARY );
  write_back_stack();
  # A next/last LABEL in the sub may continue at an outer loop, which may run
  # until the end of the program, leaving our context.
  runtime("{ const I32 cxix_entersub = cxstack_ix;") if ${$op->next};
  my $sym = doop($op);
  $op->next->save if ${$op->next};
  $op->first->save if ${$op->first} and $op->first->type;
  # sometimes needs an additional check
  my $ck_next = ${$op->next} ? "PL_op != ($sym)->op_next && " : "";
  runtime("while ($ck_next PL_op != (OP*)0 ){",
          "\tPL_op = (*PL_op->op_ppaddr)(aTHX);",
          "\tSPAGAIN;}");
  runtime("if (!PL_op && cxstack_ix < cxix_entersub) { PUTBACK; return NULL; }}")
    if $ck_next;
  $know_op = 0;
  invalidate_lexicals( REGISTER | TEMPORARY );
  # B::C::check_entersub($op);
  return $op->next;
}

# coverage: 16,26,35,51,72,73
sub pp_bless {
  my $op = shift;
  $curcop->write_back if $curcop;
  # B::C::check_bless($op);
  default_pp($op);
}


# coverage: ny
sub pp_formline {
  my $op     = shift;
  my $ppname = "pp_" . $op->name;
  runtime(sprintf("/* %s */", $ppname)) if $verbose;
  write_back_lexicals() unless $skip_lexicals{$ppname};
  write_back_stack()    unless $skip_stack{$ppname};
  my $sym = doop($op);

  # See comment in pp_grepwhile to see why!
  $init->add("((LISTOP*)$sym)->op_first = $sym;");
  runtime("if (PL_op == ((LISTOP*)($sym))->op_first) {");
  save_or_restore_lexical_state( ${ $op->first } );
  runtime( sprintf( "goto %s;", label( $op->first ) ),
           "}");
  return $op->next;
}

# coverage: 2,17,21,28,30
sub pp_goto {
  my $op     = shift;
  my $ppname = "pp_" . $op->name;
  runtime(sprintf("/* %s */", $ppname)) if $verbose;
  write_back_lexicals() unless $skip_lexicals{$ppname};
  write_back_stack()    unless $skip_stack{$ppname};
  my $sym = doop($op);
  runtime("if (PL_op != ($sym)->op_next && PL_op != (OP*)0){return PL_op;}");
  invalidate_lexicals() unless $skip_invalidate{$ppname};
  return $op->next;
}

# coverage: 1-39, c_argv.t 2
sub pp_enter {
  # XXX fails with simple c_argv.t 2. no cxix. Disabled for now
  if (0 and $inline_ops) {
    my $op = shift;
    runtime(sprintf("/* %s */", $op->name)) if $verbose;
    warn "inlining enter\n" if $debug{op};
    $curcop->write_back if $curcop;
    if (!($op->flags & OPf_WANT)) {
      my $cxix = $#cxstack;
      if ( $cxix >= 0 ) {
        if ( $op->flags & OPf_SPECIAL ) {
          runtime "gimme = block_gimme();";
        } else {
          runtime "gimme = cxstack[cxstack_ix].blk_gimme;";
        }
      } else {
        runtime "gimme = G_SCALAR;";
      }
    } else {
      runtime "gimme = OP_GIMME(PL_op, -1);";
    }
    runtime($] >= 5.011001 and $] < 5.011004
	    ? 'ENTER_with_name("block");' : 'ENTER;',
      "SAVETMPS;",
      "PUSHBLOCK(cx, CXt_BLOCK, SP);");
    return $op->next;
  } else {
    return default_pp(@_);
  }
}

# coverage: ny
sub pp_enterwrite { pp_entersub(@_) }

# coverage: 6,8,9,10,24,26,27,31
sub pp_leavesub {
  my $op = shift;
  my $ppname = "pp_" . $op->name;
  write_back_lexicals() unless $skip_lexicals{$ppname};
  write_back_stack()    unless $skip_stack{$ppname};
  # 5.10 pp_leavesub returns 0 itself for a sort sub (CxMULTICALL).
  # Checking PERLSI_SORT would wrongly skip leavesub for subs called from
  # within a sort block or sort sub. #74
  runtime("if (PL_curstackinfo->si_type == PERLSI_SORT){",
          "\tPUTBACK;return 0;",
          "}") if $] < 5.010;
  doop($op);
  # Return the retop of the caller, which may be run by the run-loop, not by
  # the compiled entersub of a caller.
  runtime( "PUTBACK;", "return PL_op;" );
  $know_op = 0;
  return $op->next;
}

sub pp_leavesublv { pp_leavesub(@_) }

# coverage: ny
sub pp_leavewrite {
  my $op = shift;
  write_back_lexicals( REGISTER | TEMPORARY );
  write_back_stack();
  my $sym = doop($op);

  # XXX Is this the right way to distinguish between it returning
  # CvSTART(cv) (via doform) and pop_return()?
  #runtime("if (PL_op) PL_op = (*PL_op->op_ppaddr)(aTHX);");
  runtime("SPAGAIN;");
  $know_op = 0;
  invalidate_lexicals( REGISTER | TEMPORARY );
  return $op->next;
}

# coverage: ny
sub pp_entergiven { pp_enterwrite(@_) }
# coverage: ny
sub pp_leavegiven { pp_leavewrite(@_) }

sub doeval {
  my $op = shift;
  $curcop->write_back;
  write_back_lexicals( REGISTER | TEMPORARY );
  write_back_stack();
  my $sym    = loadop($op);
  my $ppaddr = $op->ppaddr;
  runtime("PP_EVAL($ppaddr, ($sym)->op_next);");
  $know_op = 1;
  invalidate_lexicals( REGISTER | TEMPORARY );
  return $op->next;
}

# coverage: 12
sub pp_entereval { doeval(@_) }
# coverage: ny
sub pp_dofile    { doeval(@_) }

# coverage: 28
#pp_require is protected by pp_entertry, so no protection for it.
sub pp_require {
  my $op = shift;
  $curcop->write_back;
  write_back_lexicals( REGISTER | TEMPORARY );
  write_back_stack();
  my $sym = doop($op);
  # sometimes needs an additional check
  my $ck_next = ${$op->next} ? "PL_op != ($sym)->op_next && " : "";
  runtime("while ($ck_next PL_op != (OP*)0 ) {", #(test 28).
          "  PL_op = (*PL_op->op_ppaddr)(aTHX);",
          "  SPAGAIN;",
          "}");
  $know_op = 1;
  invalidate_lexicals( REGISTER | TEMPORARY );
  # B::C::check_require($op); # mark package
  return $op->next;
}

# coverage: 32
sub pp_entertry {
  my $op = shift;
  $curcop->write_back;
  write_back_lexicals( REGISTER | TEMPORARY );
  write_back_stack();
  my $sym = doop($op);
  $entertry_defined = 1;
  my $next = $op->next; # broken in 5.12, fixed in B::C by upgrading BASEOP
  # jump past leavetry
  $next = $op->other->next if $op->can("other"); # before 5.11.4 and after 5.13.8
  my $l = label( $next );
  debug "ENTERTRY label=$l (".ref($op).") ->".$next->name."(".ref($next).")\n";
  runtime(sprintf( "PP_ENTERTRY(%s);", $l));
  if ($next->isa('B::COP')) {
    push_label($next, 'nextstate');
  } else {
    push_label($op->other, 'leavetry') if $op->can("other");
  }
  invalidate_lexicals( REGISTER | TEMPORARY );
  return $op->next;
}

# coverage: 32
sub pp_leavetry {
  my $op = shift;
  pop_label 'leavetry' if $labels->{'leavetry'}->[-1] and $labels->{'leavetry'}->[-1] == $op;
  default_pp($op);
  runtime("PP_LEAVETRY;");
  write_label($op->next);
  return $op->next;
}

# coverage: ny
sub pp_grepstart {
  my $op = shift;
  # No delayed FREETMPS here: the list of grep may be temps on the stack.
  # pp_grepstart protects the older temps with SAVETMPS.
  write_back_stack();
  my $sym  = doop($op);
  my $next = $op->next;
  $next->save;
  my $nexttonext = $next->next;
  $nexttonext->save;
  save_or_restore_lexical_state($$nexttonext);
  runtime(
    sprintf( "if (PL_op == (($sym)->op_next)->op_next) goto %s;",
      label($nexttonext) )
  );
  return $op->next->other;
}

# coverage: ny
sub pp_mapstart {
  my $op = shift;
  # No delayed FREETMPS here: the list of map may be temps on the stack.
  # pp_mapstart protects the older temps with SAVETMPS.
  write_back_stack();

  # pp_mapstart can return either op_next->op_next or op_next->op_other and
  # we need to be able to distinguish the two at runtime.
  my $sym  = doop($op);
  my $next = $op->next;
  $next->save;
  my $nexttonext = $next->next;
  $nexttonext->save;
  save_or_restore_lexical_state($$nexttonext);
  runtime(
    sprintf( "if (PL_op == (($sym)->op_next)->op_next) goto %s;",
      label($nexttonext) )
  );
  return $op->next->other;
}

# coverage: ny
sub pp_grepwhile {
  my $op   = shift;
  my $next = $op->next;
  unshift( @bblock_todo, $next );
  write_back_lexicals();
  write_back_stack();
  my $sym = doop($op);

  # pp_grepwhile can return either op_next or op_other and we need to
  # be able to distinguish the two at runtime. Since it's possible for
  # both ops to be "inlined", the fields could both be zero. To get
  # around that, we hack op_next to be our own op (purely because we
  # know it's a non-NULL pointer and can't be the same as op_other).
  $init->add("((LOGOP*)$sym)->op_next = $sym;");
  save_or_restore_lexical_state($$next);
  runtime( sprintf( "if (PL_op == ($sym)->op_next) goto %s;", label($next) ) );
  $know_op = 0;
  return $op->other;
}

# coverage: ny
sub pp_mapwhile { pp_grepwhile(@_) }

# More LOGOPs returning op_next or op_other:
# The default of a signature arg, 5.26 - 5.42, and since 5.44
sub pp_argdefelem { pp_grepwhile(@_) }
sub pp_paramtest  { pp_grepwhile(@_) }
# $a < $b < $c, since 5.32
sub pp_cmpchain_and { pp_grepwhile(@_) }
# exists $h{k} ? $h{k} : ..., since 5.38
sub pp_helemexistsor { pp_grepwhile(@_) }
# any {} @list, all {} @list, since 5.42
sub pp_anystart { pp_grepstart(@_) }
sub pp_allstart { pp_grepstart(@_) }
sub pp_anywhile { pp_grepwhile(@_) }

# coverage: 24
sub pp_return {
  my $op = shift;
  write_back_lexicals( REGISTER | TEMPORARY );
  write_back_stack();
  doop($op);
  runtime( "PUTBACK;", "return PL_op;" );
  $know_op = 0;
  return $op->next;
}

sub nyi {
  my $op = shift;
  warn sprintf( "Warning: %s not yet implemented properly\n", $op->ppaddr );
  return default_pp($op);
}

# coverage: 17
# The context of a range as last statement of a sub is only known at run-time,
# it is the context of the sub call.
sub runtime_gimme_list {
  return sprintf("block_gimme() == %d", G_ARRAY);
}

sub pp_range {
  my $op    = shift;
  my $flags = $op->flags;
  my $want  = $flags & OPf_WANT;
  write_back_lexicals();
  write_back_stack();
  unless ( $want == OPf_WANT_LIST ) {
    # We need to save our UNOP structure since pp_flop uses
    # it to find and adjust out targ. We don't need it ourselves.
    $op->save;
    save_or_restore_lexical_state( ${ $op->other } );
    runtime sprintf( "if (%sSvTRUE(PL_curpad[%d])) goto %s;",
      $want ? "" : "!(" . runtime_gimme_list() . ") && ",
      $op->targ, label( $op->other ) );
    unshift( @bblock_todo, $op->other );
  }
  return $op->next;
}

# coverage: 17, 30
sub pp_flip {
  my $op    = shift;
  my $flags = $op->flags;
  if ( ( $flags & OPf_WANT ) == OPf_WANT_LIST ) {
    return $op->first->other;
  }
  write_back_lexicals();
  write_back_stack();
  unless ( $flags & OPf_WANT ) {
    my $listop = $op->first->other;
    save_or_restore_lexical_state( $$listop );
    runtime sprintf( "if (%s) goto %s;", runtime_gimme_list(), label($listop) );
    unshift( @bblock_todo, $listop );
  }
  # We need to save our UNOP structure since pp_flop uses
  # it to find and adjust out targ. We don't need it ourselves.
  $op->save;
  my $ix      = $op->targ;
  my $rangeix = $op->first->targ;
  runtime(
    ( $op->private & OPpFLIP_LINENUM )
    ? "if (PL_last_in_gv && SvIV(TOPs) == IoLINES(GvIOp(PL_last_in_gv))) {"
    : "if (SvTRUE(TOPs)) {"
  );
  runtime("\tsv_setiv(PL_curpad[$rangeix], 1);");
  if ( $op->flags & OPf_SPECIAL ) {
    runtime("sv_setiv(PL_curpad[$ix], 1);");
  }
  else {
    save_or_restore_lexical_state( ${ $op->first->other } );
    runtime( "\tsv_setiv(PL_curpad[$ix], 0);",
      "\tsp--;", sprintf( "\tgoto %s;", label( $op->first->other ) ) );
  }
  runtime( "}", qq{sv_setpv(PL_curpad[$ix], "");}, "SETs(PL_curpad[$ix]);" );
  $know_op = 0;
  return $op->next;
}

# coverage: 17
sub pp_flop {
  my $op = shift;
  default_pp($op);
  $know_op = 0;
  return $op->next;
}

sub enterloop {
  my $op     = shift;
  my $nextop = $op->nextop;
  my $lastop = $op->lastop;
  my $redoop = $op->redoop;
  $loop_roots{$$cc_root} = $cc_root if $cc_root;
  $curcop->write_back if $curcop;
  debug "enterloop: pushing on cxstack\n" if $debug{cxstack};
  push(
    @cxstack,
    {
      type => $PERL512 ? CXt_LOOP_PLAIN : CXt_LOOP,
      op => $op,
      "label" => $curcop->[0]->label,
      nextop  => $nextop,
      lastop  => $lastop,
      redoop  => $redoop
    }
  );
  debug sprintf("enterloop: cxstack label %s\n", $curcop->[0]->label) if $debug{cxstack};
  $nextop->save;
  $lastop->save;
  $redoop->save;
  # We need to compile the corresponding pp_leaveloop even if it's
  # never executed. This is needed to get @cxstack right.
  # Use case:  while(1) { .. }
  unshift @bblock_todo, ($lastop);
  if (0 and $inline_ops and $op->name eq 'enterloop') {
    warn "inlining enterloop\n" if $debug{op};
    # XXX = GIMME_V fails on freebsd7 5.8.8 (28)
    # = block_gimme() fails on the rest, but passes on freebsd7
    runtime "gimme = GIMME_V;"; # XXX
    if ($PERL512) {
      runtime('ENTER_with_name("loop1");',
              'SAVETMPS;',
              'ENTER_with_name("loop2");',
              'PUSHBLOCK(cx, CXt_LOOP_PLAIN, SP);',
              'PUSHLOOP_PLAIN(cx, SP);');
    } else {
      runtime('ENTER;',
              'SAVETMPS;',
              'ENTER;',
              'PUSHBLOCK(cx, CXt_LOOP, SP);',
              'PUSHLOOP(cx, 0, SP);');
    }
    return $op->next;
  } else {
    return default_pp($op);
  }
}

# coverage: 6,21,28,30
sub pp_enterloop { enterloop(@_) }
# coverage: 2
sub pp_enteriter { enterloop(@_) }

# coverage: 6,21,28,30
sub pp_leaveloop {
  my $op = shift;
  if ( !@cxstack ) {
    die "panic: leaveloop, no cxstack";
  }
  debug "leaveloop: popping from cxstack\n" if $debug{cxstack};
  pop(@cxstack);
  return default_pp($op);
}

# The label of next/last/redo is not in a loop of this function, e.g. in a loop
# of the caller. The run-time op unwinds the cxstack to the loop and returns its
# next/last/redo op, which we return to the run-loop of the caller.
# coverage: t/testcc 21
sub loopex_dynamic {
  my $op = shift;
  warn sprintf("Warning: loop not found at compile time for \"%s%s\"\n",
               $op->name, $op->can('pv') ? " ".$op->pv : "") if $verbose;
  $dyn_loopex = 1;
  default_pp($op);
  runtime( "PUTBACK;", "return PL_op;" );
  $know_op = 0;
  return $op->next;
}

# coverage: ?
sub pp_next {
  my $op = shift;
  my $cxix;
  if ( $op->flags & OPf_SPECIAL ) {
    $cxix = dopoptoloop();
    return loopex_dynamic($op) if $cxix < 0;
  }
  else {
    my $label = $op->pv;
    if ($label) {
      $cxix = dopoptolabel( $label );
      return loopex_dynamic($op) if $cxix < 0;
    }
    # Add support to leave non-loop blocks.
    if ( CxTYPE_no_LOOP( $cxstack[$cxix] ) ) {
      if (!$cxstack[$cxix]->{'nextop'} or !$cxstack[$cxix]->{'label'}) {
	error("Use of \"next\" for non-loop and non-label blocks not yet implemented\n");
      }
    }
  }
  default_pp($op);
  my $nextop = $cxstack[$cxix]->{nextop};
  if ($nextop) {
    push( @bblock_todo, $nextop );
    save_or_restore_lexical_state($$nextop);
    runtime( sprintf( "goto %s;", label($nextop) ) );
  }
  return $op->next;
}

# coverage: ?
sub pp_redo {
  my $op = shift;
  my $cxix;
  if ( $op->flags & OPf_SPECIAL ) {
    $cxix = dopoptoloop();
    return loopex_dynamic($op) if $cxix < 0;
  }
  else {
    my $label = $op->pv;
    if ($label) {
      $cxix = dopoptolabel( $label );
      return loopex_dynamic($op) if $cxix < 0;
    }
    # Add support to leave non-loop blocks.
    if ( CxTYPE_no_LOOP( $cxstack[$cxix] ) ) {
      if (!$cxstack[$cxix]->{'redoop'} or !$cxstack[$cxix]->{'label'}) {
	error("Use of \"redo\" for non-loop and non-label blocks not yet implemented\n");
      }
    }
  }
  default_pp($op);
  my $redoop = $cxstack[$cxix]->{redoop};
  if ($redoop) {
    push( @bblock_todo, $redoop );
    save_or_restore_lexical_state($$redoop);
    runtime( sprintf( "goto %s;", label($redoop) ) );
  }
  return $op->next;
}

# coverage: issue36, cc_last.t
sub pp_last {
  my $op = shift;
  my $cxix;
  if ( $op->flags & OPf_SPECIAL ) {
    $cxix = dopoptoloop();
    return loopex_dynamic($op) if $cxix < 0;
  }
  elsif (ref($op) eq 'B::PVOP') { # !OPf_STACKED
    my $label = $op->pv;
    if ($label) {
      $cxix = dopoptolabel( $label );
      return loopex_dynamic($op) if $cxix < 0;
    }
    # Add support to leave non-loop blocks. label fixed with 1.11
    if ( CxTYPE_no_LOOP( $cxstack[$cxix] ) ) {
      if (!$cxstack[$cxix]->{'lastop'} or !$cxstack[$cxix]->{'label'}) {
	error("Use of \"last\" for non-loop and non-label blocks not yet implemented\n");
      }
    }
  }
  default_pp($op);
  if ($cxstack[$cxix]->{lastop} and $cxstack[$cxix]->{lastop}->next) {
    my $lastop = $cxstack[$cxix]->{lastop}->next;
    push( @bblock_todo, $lastop );
    save_or_restore_lexical_state($$lastop);
    runtime( sprintf( "goto %s;", label($lastop) ) );
  }
  return $op->next;
}

# coverage: 3,4
sub pp_subst {
  my $op = shift;
  write_back_lexicals();
  write_back_stack();
  my $sym      = doop($op);
  my $replroot = $op->pmreplroot;
  if ($$replroot) {
    save_or_restore_lexical_state($$replroot);
    runtime sprintf(
      "if (PL_op == ((PMOP*)(%s))%s) goto %s;",
      $sym, $PERL510 ? "->op_pmreplrootu.op_pmreplroot" : "->op_pmreplroot",
      label($replroot)
    );
    $op->pmreplstart->save;
    push( @bblock_todo, $replroot );
  }
  invalidate_lexicals();
  return $op->next;
}

# coverage: 3
sub pp_substcont {
  my $op = shift;
  write_back_lexicals();
  write_back_stack();
  doop($op);
  my $pmop = $op->other;
  #warn sprintf( "substcont: op = %s, pmop = %s\n", peekop($op), peekop($pmop) ) if $verbose;

  #   my $pmopsym = objsym($pmop);
  my $pmopsym = $pmop->save;    # XXX can this recurse?
  # warn "pmopsym = $pmopsym\n" if $verbose;
  save_or_restore_lexical_state( ${ $pmop->pmreplstart } );
  runtime sprintf(
    "if (PL_op == ((PMOP*)(%s))%s) goto %s;",
    $pmopsym,
    $PERL510 ? "->op_pmstashstartu.op_pmreplstart" : "->op_pmreplstart",
    label( $pmop->pmreplstart )
  );
  push( @bblock_todo, $pmop->pmreplstart );
  invalidate_lexicals();
  return $pmop->next;
}

# coverage: issue24
# resolve the DBM library at compile-time, not at run-time
sub pp_dbmopen {
  my $op = shift;
  require AnyDBM_File;
  my $dbm = $AnyDBM_File::ISA[0];
  svref_2object( \&{"$dbm\::bootstrap"} )->save;
  return default_pp($op);
}

sub default_pp {
  my $op     = shift;
  my $ppname = "pp_" . $op->name;
  # runtime(sprintf("/* %s */", $ppname)) if $verbose;
  if ( $curcop and $need_curcop{$ppname} ) {
    $curcop->write_back;
  }
  write_back_lexicals() unless $skip_lexicals{$ppname};
  write_back_stack()    unless $skip_stack{$ppname};
  doop($op);

  # XXX If the only way that ops can write to a TEMPORARY lexical is
  # when it's named in $op->targ then we could call
  # invalidate_lexicals(TEMPORARY) and avoid having to write back all
  # the temporaries. For now, we'll play it safe and write back the lot.
  invalidate_lexicals() unless $skip_invalidate{$ppname};
  return $op->next;
}

sub compile_op {
  my $op     = shift;
  my $ppname = "pp_" . $op->name;
  if ( exists $ignore_op{$ppname} ) {
    return $op->next;
  }
  debug peek_stack() if $debug{stack};
  if ( $debug{op} ) {
    debug sprintf( "%s [%s]\n",
      peekop($op), $op->flags & OPf_STACKED ? "OPf_STACKED" : $op->targ );
  }
  no strict 'refs';
  if ( defined(&$ppname) ) {
    $know_op = 0;
    return &$ppname($op);
  }
  else {
    return default_pp($op);
  }
}

sub compile_bblock {
  my $op = shift;
  warn "compile_bblock: ", peekop($op), "\n" if $debug{bblock};
  save_or_restore_lexical_state($$op);
  write_label($op);
  $know_op = 0;
  do {
    $op = compile_op($op);
    if ($] < 5.013 and ($opt_slow_signals or ($$op and $async_signals{$op->name}))) {
      runtime("PERL_ASYNC_CHECK();");
    }
  } while ( defined($op) && $$op && !exists( $leaders->{$$op} ) );
  write_back_stack();    # boo hoo: big loss
  reload_lexicals();
  return $op;
}

sub cc {
  my ( $name, $root, $start, @padlist ) = @_;
  my $op;
  if ( $done{$$start} ) {
    warn "repeat=>" . ref($start) . " $name,\n" if $verbose;
    $decl->add( sprintf( "#define $name  %s", $done{$$start} ) );
    return;
  }
  return if ref($padlist[0]) !~ /^B::(AV|PADNAMELIST)$/ or ref($padlist[1]) ne 'B::AV';
  warn "cc $name\n" if $verbose;
  $cc_root = $root;
  init_pp($name);
  native_analysis() if $opt_type_infer;
  $flow_types = $opt_type_infer ? flow_analysis( $root, @padlist ) : undef;
  load_pad(@padlist);
  %lexstate = ();
  B::Pseudoreg->new_scope;
  @cxstack = ();
  if ( $debug{timings} ) {
    warn sprintf( "Basic block analysis at %s\n", timing_info );
  }
  $leaders = find_leaders( $root, $start );
  my @leaders = keys %$leaders;
  if ( $#leaders > -1 ) {
    # Don't add basic blocks of dead code.
    # It would produce errors when processing $cxstack.
    # @bblock_todo = ( values %$leaders );
    # Instead, save $root (pp_leavesub) separately,
    # because it will not get compiled if located in dead code.
    $root->save;
    # The kids of the root are not saved. Since 5.31.x cv_undef of a clone
    # walks them with find_and_forget_pmops
    $init->add( sprintf( "(%s)->op_flags &= ~OPf_KIDS;", $root->save ) )
      if $] >= 5.031 and $root->name =~ /^leavesub/;
    unshift @bblock_todo, ($start) if $$start;
  }
  else {
    runtime("return PL_op?PL_op->op_next:0;");
  }
  if ( $debug{timings} ) {
    warn sprintf( "Compilation at %s\n", timing_info );
  }
  while (@bblock_todo) {
    $op = shift @bblock_todo;
    warn sprintf( "Considering basic block %s\n", peekop($op) ) if $debug{bblock};
    next if !defined($op) || !$$op || $done{$$op};
    warn "...compiling it\n" if $debug{bblock};
    do {
      $done{$$op} = $name;
      $op = compile_bblock($op);
      # The delayed FREETMPS only at the end of a statement. A basic block
      # ends also within one, with its temps on the stack. bless {} with 5.38
      if ( $need_freetmps && $freetmps_each_bblock
           && defined($op) && $$op && $op->isa('B::COP') ) {
        runtime("FREETMPS;");
        $need_freetmps = 0;
      }
    } while defined($op) && $$op && !$done{$$op};
    if ( $need_freetmps && $freetmps_each_loop
         && defined($op) && $$op && $op->isa('B::COP') ) {
      runtime("FREETMPS;");
      $need_freetmps = 0;
    }
    if ( !$$op ) {
      runtime( "PUTBACK;",
               "return NULL;" );
    }
    elsif ( $done{$$op} ) {
      save_or_restore_lexical_state($$op);
      runtime( sprintf( "goto %s;", label($op) ) );
    }
  }
  if ( $debug{timings} ) {
    warn sprintf( "Saving runtime at %s\n", timing_info );
  }
  declare_pad(@padlist);
  save_runtime();
}

sub cc_recurse {
  my ($ccinfo);
  my $start = cc_queue(@_) if @_;

  while ( $ccinfo = shift @cc_todo ) {
    if ($ccinfo->[0] eq 'pp_sub_warnings__register_categories') {
      # patch broken PADLIST
      #warn "cc $ccinfo->[0] patch broken PADLIST (inc-i340)\n" if $verbose;
      #debug "cc(ccinfo): @$ccinfo skipped (inc-i340)\n" if $debug{queue};
      #$ccinfo->[0] = 'NULL';
      my @empty = ();
      #$ccinfo->[3] = $ccinfo->[4] = svref_2object(\@empty);
    }
    if ($DB::deep and $ccinfo->[0] =~ /^pp_sub_(DB|Term__ReadLine)_/) {
      warn "cc $ccinfo->[0] skipped (debugging)\n" if $verbose;
      debug "cc(ccinfo): @$ccinfo skipped (debugging)\n" if $debug{queue};
    }
    else {
      debug "cc(ccinfo): @$ccinfo\n" if $debug{queue};
      cc(@$ccinfo);
    }
  }
  return $start;
}

sub cc_obj {
  my ( $name, $cvref ) = @_;
  my $cv         = svref_2object($cvref);
  my @padlist    = $cv->PADLIST->ARRAY;
  my $curpad_sym = $padlist[1]->save;
  set_curcv $cv;
  cc_recurse( $name, $cv->ROOT, $cv->START, @padlist );
}

sub cc_main {
  my @comppadlist = comppadlist->ARRAY;
  my $curpad_nam  = $comppadlist[0]->save('curpad_name');
  my $curpad_sym  = $comppadlist[1]->save('curpad_syms');;
  my $init_av     = init_av->save('INIT');
  set_curcv B::main_cv;
  my $start = cc_recurse( "pp_main", main_root, main_start, @comppadlist );

  # Do save_unused_subs before saving inc_hv
  B::C::module($module) if $module;
  save_unused_subs();

  my $warner = $SIG{__WARN__};
  save_sig($warner);

  my($inc_hv, $inc_av, $end_av);
  if ( !defined($module) ) {
    # forbid run-time extends of curpad syms, names and INC
    warn "save context:\n" if $verbose;
    $init->add("/* save context */");
    $init->add('/* %INC */');
    inc_cleanup();
    my $inc_gv = svref_2object( \*main::INC );
    $inc_hv    = $inc_gv->HV->save('main::INC');
    $init->add( sprintf( "GvHV(%s) = s\\_%x;",
			 $inc_gv->save('main::INC'), $inc_hv ) );
    local ($B::C::const_strings);
    $B::C::const_strings = 1 if $B::C::ro_inc;
    if ($cross) {
      $init->add('/* cross @INC */');
      my @crossinc = ($Config{archlib});
      if ($Config{archlib} ne $Config{privlib}) {
        push @crossinc, $Config{privlib};
      }
      if (exists $Config{sitearch} and $Config{sitearch}) {
        unshift @crossinc, $Config{sitearch};
        unshift @crossinc, $Config{sitelib}
          if $Config{sitearch} ne $Config{sitelib};
      }
      if (exists $Config{vendorarch} and $Config{vendorarch}) {
        push @crossinc, $Config{vendorarch};
        push @crossinc, $Config{vendorlib}
          if $Config{vendorarch} ne $Config{vendorlib};
      }
      if ($] < 5.026 and !$Config{usecperl}) {
        push @crossinc, '.';
      }
      $inc_av    = svref_2object(\@crossinc)->save('main::INC');
    } else {
      $inc_av    = $inc_gv->AV->save('main::INC');
    }
    $init->add( sprintf( "GvAV(%s) = s\\_%x;",
			 $inc_gv->save('main::INC'), $inc_av ) );
  }
  {
    # >=5.10 needs to defer nullifying of all vars in END, not only new ones.
    local ($B::C::const_strings);
    $B::C::in_endav = 1;
    $end_av  = end_av->save('END');
  }
  cc_recurse();
  # A dynamic next/last/redo continues in the run-loop at a loop of another
  # function, so its ops need to be saved with all their op_next links.
  while ($dyn_loopex and %loop_roots) {
    my @roots = values %loop_roots;
    %loop_roots = ();
    B::walkoptree( $_, "save" ) for @roots;
    cc_recurse();
  }
  save_type_attrs() if $INC{'attributes.pm'};
  return if $errors or $check;

  if ( !defined($module) ) {
    # XXX TODO push BEGIN/END blocks to modules code.
    $init->add(
      sprintf( "PL_main_root = s\\_%x;", ${ main_root() } ),
      "PL_main_start = $start;",
      "PL_curpad = AvARRAY($curpad_sym);",
      "PL_comppad = $curpad_sym;");
    if ($] < 5.017005) {
      $init->add(
	"av_store((AV*)CvPADLIST(PL_main_cv), 0, SvREFCNT_inc($curpad_nam)); /* namepad */",
	"av_store((AV*)CvPADLIST(PL_main_cv), 1, SvREFCNT_inc($curpad_sym)); /* curpad */");
    } elsif ($] >= 5.022) { # the PADNAMELIST is no SV
      $init->add(
	"PadlistNAMES(CvPADLIST(PL_main_cv)) = PL_comppad_name = $curpad_nam; /* namepad */",
	"PadlistARRAY(CvPADLIST(PL_main_cv))[1] = (PAD*)$curpad_sym; /* curpad */");
    } elsif ($] < 5.019003) {
      $init->add(
	"PadlistARRAY(CvPADLIST(PL_main_cv))[0] = (PAD*)SvREFCNT_inc($curpad_nam); /* namepad */",
	"PadlistARRAY(CvPADLIST(PL_main_cv))[1] = (PAD*)SvREFCNT_inc($curpad_sym); /* curpad */");
    } else { # 5.19.3 - 5.21: the names are still an AV, with a separate max named index
      $init->add(
	"PadlistARRAY(CvPADLIST(PL_main_cv))[0] = PL_comppad_name = (PAD*)SvREFCNT_inc($curpad_nam); /* namepad */",
	"PadnamelistMAXNAMED(PL_comppad_name) = AvFILL($curpad_nam);",
	"PadlistARRAY(CvPADLIST(PL_main_cv))[1] = (PAD*)SvREFCNT_inc($curpad_sym); /* curpad */");
    }
    $init->add(
      "GvHV(PL_incgv) = $inc_hv;",
      "GvAV(PL_incgv) = $inc_av;",
      "PL_initav = (AV*)$init_av;",
      "PL_endav = (AV*)$end_av;");
    if ($] < 5.017) {
      my $amagic_generate = B::amagic_generation;
      $init->add("PL_amagic_generation = $amagic_generate;");
    };
  }

  seek( STDOUT, 0, 0 );   #prevent print statements from BEGIN{} into the output
  fixup_ppaddr();
  print "/* using B::CC $B::CC::VERSION backend */\n";
  output_boilerplate();
  print "\n";
  output_all("perl_init");
  output_runtime();
  print "\n";
  output_main_rest();

  if ( defined($module) ) {
    my $cmodule = $module ||= 'main';
    $cmodule =~ s/::/__/g;
    print <<"EOT";

#include "XSUB.h"
XS(boot_$cmodule)
{
    dVAR;
    dXSARGS;
    perl_init();
    ENTER;
    SAVETMPS;
    SAVEVPTR(PL_curpad);
    SAVEVPTR(PL_op);
    PL_curpad = AvARRAY($curpad_sym);
    PL_op = $start;
    pp_main(aTHX);
    FREETMPS;
    LEAVE;
    ST(0) = &PL_sv_yes;
    XSRETURN(1);
}
EOT
  } else {
    output_main();
  }
  if ( $debug{timings} ) {
    warn sprintf( "Done at %s\n", timing_info );
  }
}

sub compile_stats {
   my $s = "Total number of OPs processed: $op_count\n";
   $s .= "Total number of unresolved symbols: $B::C::unresolved_count\n"
     if $B::C::unresolved_count;
   return $s;
}

# Accessible via use B::CC '-ftype-attr'; in user code, or -MB::CC=-O2 on the cmdline
sub import {
  my @options = @_;
  # Allow debugging in CHECK blocks without Od
  $DB::single = 1 if defined &DB::DB;
  my ( $option, $opt, $arg );
  # init with -O0
  foreach my $ref ( values %optimise ) {
    $$ref = 0;
  }
  $inline_ops = 1 if can_inline_ops();
  $opt_name_magic = 1;
  $B::C::fold     = 0 if $] >= 5.013009; # utf8::Cased tables
  $B::C::warnings = 0 if $] >= 5.013005; # Carp warnings categories and B
  $B::C::destruct = 0 unless $] < 5.008; # fast_destruct
  $opt_taint = 1;
  $opt_magic = 1;      # only makes sense with -fno-magic
  $opt_autovivify = 1; # only makes sense with -fno-autovivify
OPTION:
  while ( $option = shift @options ) {
    if ( $option =~ /^-(cross)=(.*)/ ) {
      $opt = $1;
      $arg = $2;
    }
    elsif ( $option =~ /^-(.)(.*)/ ) {
      $opt = $1;
      $arg = $2;
    }
    else {
      unshift @options, $option;
      last OPTION;
    }
    if ( $opt eq "-" && $arg eq "-" ) {
      shift @options;
      last OPTION;
    }
    elsif ( $opt eq "o" ) {
      $arg ||= shift @options;
      open( STDOUT, ">$arg" ) or return "open '>$arg': $!\n";
    }
    elsif ( $opt eq "c" ) {
      $check       = 1;
      $B::C::check = 1;
    }
    elsif ( $opt eq "v" ) {
      $verbose       = 1;
      B::C::verbose(1); # crashed in C _save_common_middle(B::FAKEOP)
    }
    elsif ( $opt eq "u" ) {
      $arg ||= shift @options;
      eval "require $arg;";
      mark_unused( $arg, 1 );
    }
    elsif ( $opt eq "U" ) {
      $arg ||= shift @options;
      mark_skip( $arg );
    }
    elsif ( $opt eq "strict" ) {
      $arg ||= shift @options;
      $strict++;
    }
    elsif ( $opt eq "f" ) {
      $arg ||= shift @options;
      my $value = $arg !~ s/^no-//;
      $arg =~ s/-/_/g;
      my $ref = $optimise{$arg};
      if ( defined($ref) ) {
        $$ref = $value;
      }
      else {
        # Pass down to B::C, which uses dashes in its option names
        (my $carg = $arg) =~ s/_/-/g;
        my $ref = $B::C::option_map{$carg};
        if ( defined($ref) ) {
          $$ref = $value;
	  $c_optimise{$ref}++;
        }
        else {
          warn qq(Warning: ignoring unknown optimisation "$arg"\n);
        }
      }
    }
    elsif ( $opt eq "O" ) {
      $arg = 1 if $arg eq "";
      # only the optimisations of the levels, not the ones to be set explicitly
      $freetmps_each_bblock = $freetmps_each_loop = $opt_aelem = $opt_type_attr = 0;
      $opt_type_infer = 0;
      if ($arg >= 2) {
        $freetmps_each_loop = 1;
        $opt_type_infer = 1 if $CVf_HASEVAL; # silently not before 5.18
        if (!$ITHREADS) {
          #warn qq(Warning: ignoring -faelem with threaded perl\n);
          $opt_aelem = 1; # unstable, test: 68 pp_padhv targ assert
        }
      }
      if ( $arg >= 1 ) {
        $opt_type_attr = 1;
        $freetmps_each_bblock = 1 unless $freetmps_each_loop;
      }
      if ( $arg >= 3 ) {
        # unsafe for tainting and tied/magical lexicals. Re-enable with -ftaint -fmagic
        $opt_taint = 0;
        $opt_magic = 0;
      }
    }
    elsif ( $opt eq "n" ) {
      $arg ||= shift @options;
      $init_name = $arg;
    }
    elsif ( $opt eq "m" ) {
      $module = $arg;
      mark_unused( $arg, undef );
    }
    elsif ( $opt eq "cross" ) {
      $cross = $arg;
      cross_config($cross); # overrides %B::C::Config::Config
    }
    #elsif ( $opt eq "p" ) {
    #  $arg ||= shift @options;
    #  $patchlevel = $arg;
    #}
    elsif ( $opt eq "D" ) {
      $arg ||= shift @options;
      $verbose++;
      # note that we should not clash too much with the B::C debug map
      # because we set theirs also
      my %debug_map = (O => 'op',
                       T => 'stack',    # was S
                       c => 'cxstack',
                       a => 'pad',      # was p
                       r => 'runtime',
                       w => 'shadow',   # was s
                       q => 'queue',
                       l => 'lineno',
                       t => 'timings',
                       y => 'types',
                       b => 'bblock');
      $arg = join('',keys %debug_map).'Fsp' if $arg eq 'full';
      foreach $arg ( split( //, $arg ) ) {
        if ( $arg eq "o" ) {
          B->debug(1);
        }
        elsif ( $debug_map{$arg} ) {
          $debug{ $debug_map{$arg} }++;
        }
        elsif ( $arg eq "F" and eval "require B::Flags;" ) {
          $debug{flags}++;
          $B::C::debug{flags}++;
        }
	elsif ( exists $B::C::debug_map{$arg} ) {
          $B::C::verbose++;
          $B::C::debug{ $B::C::debug_map{$arg} }++;
	}
	else {
	  warn qq(Warning: ignoring unknown -D option "$arg"\n);
	}
      }
    }
  }
  if ( $inline_ops and !can_inline_ops() ) {
    warn "Warning: ignoring -finline-ops, the pp functions are not exported\n";
    $inline_ops = 0;
  }
  $strict++ if !$strict and $Config{ccflags} !~ m/-DDEBUGGING/;
  if ($opt_omit_taint) {
    $opt_taint = 0;
    warn "Warning: -fomit_taint is deprecated. Use -fno-taint instead.\n";
  }
  if ( $opt_type_infer and !$CVf_HASEVAL ) {
    warn "Warning: ignoring -ftype-infer, it needs perl 5.18\n";
    $opt_type_infer = 0;
  }

  # rgs didn't want opcodes to be added to Opcode. So I had to add it to a
  # seperate Opcodes package.
  eval { require Opcodes; };
  if (!$@ and $Opcodes::VERSION) {
    my $MAXO = Opcodes::opcodes();
    for (0..$MAXO-1) {
      no strict 'refs';
      my $ppname = "pp_".Opcodes::opname($_);
      # opflags n: no args, no return values. don't need save/restore stack
      # But pp_enter, pp_leave use/change global stack.
      next if $ppname eq 'pp_enter' || $ppname eq 'pp_leave';
      $no_stack{$ppname} = 1
        if Opcodes::opflags($_) & 512;
      # XXX More Opcodes options to be added later
    }
  }
  #if ($debug{op}) {
  #  warn "no_stack: ",join(" ",sort keys %no_stack),"\n";
  #}

  mark_skip(qw(B::C B::C::Config B::CC B::Asmdata B::FAKEOP
               B::Pseudoreg B::Shadow B::CC::TypeSet B::C::InitSection
               O B::Stackobj B::Stackobj::Bool B::Stackobj::Padsv
               B::Stackobj::Const B::Stackobj::Aelem B::Bblock));
  $B::C::all_bc_deps{$_}++ for qw(Opcodes Opcode B::Concise attributes double int num str string subs);
  mark_skip(qw(DB Term::ReadLine)) if defined &DB::DB;

  # Set some B::C optimizations, unless explicitly given with -f.
  # %c_optimise is keyed by the B::C option variable ref.
  # optimize_ppaddr is not needed with B::CC as CC does it even better.
  for (qw(optimize_warn_sv save_data_fh av_init save_sig destruct const_strings)) {
    no strict 'refs';
    ${"B::C::$_"} = 1 unless $c_optimise{\${"B::C::$_"}};
  }
  $B::C::destruct = 0 unless $c_optimise{\$B::C::destruct} and $] > 5.008;
  $B::C::stash = 0 unless $c_optimise{\$B::C::stash};
  if (!$B::C::Config::have_independent_comalloc) {
    $B::C::av_init = 1 unless $c_optimise{\$B::C::av_init};
    $B::C::av_init2 = 0 unless $c_optimise{\$B::C::av_init2};
  } else {
    $B::C::av_init = 0 unless $c_optimise{\$B::C::av_init};
    $B::C::av_init2 = 1 unless $c_optimise{\$B::C::av_init2};
  }
  init_type_attrs() if $opt_type_attr; # but too late for -MB::CC=-O2 on import. attrs are checked before
  @options;
}

# -MO=CC entry point
sub compile {
  my @options = @_;
  @options = import(@options);

  init_sections();
  $init = B::C::Section->get("init");
  $decl = B::C::Section->get("decl");

  # just some subs or main?
  if (@options) {
    return sub {
      my ( $objname, $ppname );
      foreach $objname (@options) {
        $objname = "main::$objname" unless $objname =~ /::/;
        ( $ppname = $objname ) =~ s/^.*?:://;
        eval "cc_obj(qq(pp_sub_$ppname), \\&$objname)";
        die "cc_obj(qq(pp_sub_$ppname, \\&$objname) failed: $@" if $@;
        return if $errors;
      }
      my $warner = $SIG{__WARN__};
      save_sig($warner);
      fixup_ppaddr();
      return if $check;
      output_boilerplate();
      print "\n";
      output_all( $init_name || "init_module" );
      output_runtime();
      output_main_rest();
    }
  }
  else {
    return sub { cc_main() };
  }
}

1;

__END__

=head1 EXAMPLES

        perl -MO=CC,-O2,-ofoo.c foo.pl
        perl cc_harness -o foo foo.c

Note that C<cc_harness> lives in the C<B> subdirectory of your perl
library directory. The utility called C<perlcc> may also be used to
help make use of this compiler.

	# create a shared XS module
        perl -MO=CC,-mFoo,-oFoo.c Foo.pm
        perl cc_harness -shared -c -o Foo.so Foo.c

        # side-effects just for the types and attributes
        perl -MB::CC -e'my int $i:unsigned; ...'

=head1 TYPES

Implemented type classes are B<int> and B<num>.
Planned is B<str> also.
Implemented are only SCALAR types yet.
Typed arrays and hashes and perfect hashes need L<coretypes>, L<types> and
proper C<const> support first.

Deprecated are inferred types via the names of locals, with '_i', '_d' suffix
and an optional 'r' suffix for register allocation.

  C<my ($i_i, $j_ir, $num_d);>

Planned type attributes are B<int>, B<num>, B<str>, B<unsigned>, B<ro> / B<const>.

The attributes are perl attributes, and C<int|num|str> are either
compiler classes or hints for more allowed types.

  C<my int $i :num;>  declares a NV with SVf_IOK. Same as C<my $i:int:double;>
  C<my int $i;>          declares an IV. Same as C<my $i:int;>
  C<my int $i :str;>  declares a PVIV. Same as C<my $i:int:string;>

  C<my int @array :unsigned = (0..4);> will be used as c var in faster arithmetic and cmp.
                                       With :const or :ro even more.
  C<my str %hash :const
    = (foo => 'foo', bar => 'bar');> declare string values,
                                     generate as read-only perfect hash.

B<:unsigned> is valid for int only and declares an UV.

B<:register> denotes optionally a short and hot life-time.

B<:temporary> are usually generated internally, nameless lexicals.
They are more aggressivly destroyed and ignored.

B<:ro> or B<:const> throw a compile-time error on write access and may optimize
the internal structure of the variable. We don't need to write back the variable
to perl (lexical write_back).

STATUS

OK (classes only):

  my int $i;
  my num $d;

NOT YET OK (attributes):

  my int $i :register;
  my $i :int;
  my $const :int:const;
  my $uv :int:unsigned;

ISSUES

This does not work with pure perl, unless you C<use B::CC> or C<use types> or
implement the classes and attribute type stubs in your code,
C<sub Mypkg::MODIFY_SCALAR_ATTRIBUTES {}> and C<sub Mypkg::FETCH_SCALAR_ATTRIBUTES {}>.
(TODO: empty should be enough to be detected by the compiler.)

Compiled code pulls in the magic MODIFY_SCALAR_ATTRIBUTES and FETCH_SCALAR_ATTRIBUTES
functions, even if they are used at compile time only.

Using attributes adds an import block to your code.

Up until 5.20 only B<our> variable attributes are checked at compile-time,
B<my> variables attributes at run-time only, which is too late for the compiler.
Perl attributes need to be fixed for types hints by adding C<CHECK_SCALAR_ATTRIBUTES>.

FUTURE

We should be able to support types on ARRAY and HASH., as in cperl.
For arrays also sizes to omit bounds-checking.

  my int @array; # array of ints, faster magic-less access esp. in inlined arithmetic and cmp.
  my str @array : const = qw(foo bar);   # compile-time error on write. no lexical write_back

  my int $hash = {"1" => 1, "2" => 2};   # int values, type-checked on write my
  str %hash1 : const = (foo => 'bar');   # string keys only => maybe gperf
                                         # compile-time error on write

Typed hash keys are always strings, as array keys are always int. Only the values are typed.

We should be also able to add type attributes for functions and methods,
i.e. for argument and return types. See L<types> and
L<http://blogs.perl.org/users/rurban/2011/02/use-types.html>

=head1 BUGS

Plenty. Current status: experimental.

=head1 DIFFERENCES

These aren't really bugs but they are constructs which are heavily
tied to perl's compile-and-go implementation and with which this
compiler backend cannot cope.

=head2 Typed lexicals

Lexicals with a type, by name with the default B<-fname-magic>, as
C<my $i_i>, by a type attribute with B<-ftype-attr>, or inferred with
B<-ftype-infer>, are held in C variables. Their scalar magic is bypassed,
they may not be tied.

An B<int> lexical wraps on overflow, as with C<use integer>. A B<num>
lexical holds its integers as double. They lose precision above 2**53 and
stringify in exponent notation from 1e15 on.

B<-ftype-infer> does not see a string eval in a sub, which accesses a
lexical of an outer sub or of the file by name only.

=head2 Arithmetic

Compiled Perl programs use native C arithmetic much more frequently
than standard perl. Operations on large numbers or on boundary
cases may produce different behaviour.

Arithmetic with untyped scalars is done with C doubles. Integer results
above 2**53 lose precision, where standard perl keeps the integer.
Only typed integer lexicals behave like with C<use integer>.

=head2 Deprecated features

Features of standard perl such as C<$[> which have been deprecated
in standard perl since Perl5 was released have not been implemented
in the optimizing compiler.

=head1 AUTHORS

Malcolm Beattie C<MICB at cpan.org> I<(1996-1998, retired)>,
Vishal Bhatia <vishal at deja.com> I(1999),
Gurusamy Sarathy <gsar at cpan.org> I(1998-2001),
Reini Urban C<perl-compiler at googlegroups.com> I(2008-now),
Heinz Knutzen C<heinz.knutzen at gmx.de> I(2010)
Will Braswell C<wbraswell at hush.com> I(2012)

=cut

# Local Variables:
#   mode: cperl
#   cperl-indent-level: 2
#   fill-column: 78
# End:
# vim: expandtab shiftwidth=2:
