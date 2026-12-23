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
source for a shared library. The boot_Modulename function does the
appropriate initialisation and runs the main part of the Perl source
that is being compiled. Only the packages of the module file are
compiled, all others are extern. See L<B::C/OPTIONS> and C<perlcc -m>.

Since perl 5.38 the pp functions cannot be called directly from a
shared library, the pp calls are not inlined then.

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

Lexical arrays of numbers, which are only used as elements, by C<$#array>,
C<push> and list assignments, are compiled to C arrays. See
L</native_analysis>. A loop C<for my $i ($from .. $to)> over integers is a
C loop with C<$i> as C<IV>, and a sub which is only called by its name and
only computes numbers is a C function, cloned for each combination of
C<IV> and C<NV> arguments. See L</direct_analysis>.

The types of the arguments and of the return value of a sub, which is only
called by its name, are inferred from all its calls. See L</ipo_analysis>.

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

our $VERSION = '1.18';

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
my @direct;         # the C functions of the closed subs, see direct_analysis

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

  # the closed subs as C functions, see direct_analysis
  print direct_helpers();
  foreach my $direct (@direct) {
    my ( $proto, $vars, $lines, $enter ) = @$direct;
    print "\n$proto\n{\n";
    foreach my $ctype ( grep { $vars->{$_} } qw(IV NV bool SV) ) {
      print "\t$ctype ", join( ", ", map { "$_ = 0" } @{ $vars->{$ctype} } ), ";\n";
    }
    # with native arrays which are local to the sub: freed by each return
    print "\tENTER;\n" if $enter;
    foreach my $line (@$lines) {
      if ( ref $line ) {    # an error, with the line of its statement
        my ( $indent, $cop, $cond, $croak ) = @$line;
        my $sym = $cop && objsym($cop);
        printf "%sif (%s) {%s Perl_croak(aTHX_ %s); }\n", $indent, $cond,
          $sym ? " PL_curcop = (COP*)$sym;" : "", $croak;
      }
      else {
        print "$line\n";
      }
    }
    unless ( @$lines and !ref $lines->[-1] and $lines->[-1] =~ /^\treturn / ) {
      print "\tLEAVE;\n" if $enter;
      print "\treturn 0;\n";
    }
    print "}\n";
  }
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
  # The LOGOPs reload before they pop and write back the shadow stack
  my %live = map { ( $_ => 1 ) } grep { ref } @stack;
  foreach $lex (@pad) {
    next unless ref($lex);
    my $type = $lex->{type};
    # An op target is dead at the end of a basic block, if not on the
    # shadow stack. No store of its C variable.
    if ( $type == T_UNKNOWN and $lex->{flags} & TEMPORARY and !$live{$lex} ) {
      $lex->{flags} &= ~( VALID_INT | VALID_UNSIGNED | VALID_NUM | VALID_STR );
      $lex->{flags} |= VALID_SV;
      next;
    }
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
their branches. C<$#array> as rvalue is an C<int>. The lexicals of the
statement C<my ($x, $y) = ($v, $w);> get the types of their values, if
each value is a single scalar. The result of any other op is C<any>.

A loop over a range of numbers, whose ends are computed without a call,
iterates over integers: The variable of C<for my $i ($from .. $to)> is an
C<int>. C<$_> is a global, so only its reads at the begin of each iteration
of C<for ($from .. $to)>, C<map> or C<grep> over such a range are an
C<int>: up to the first op which may run other code or assign to C<$_>,
after ops which only push values and after C<my $i = $_;> or C<my ($i,
$t) = ($_, 0);>. Not in a sub with C<redo> or C<goto>. It is assumed that
no signal handler assigns to the C<$_> of the interrupted code.

C<any> is also the type of every lexical which may be modified behind the
back of the compiled function: As lvalue of any other op, such as a sub
argument, a reference, any other list assignment or loop variable, as
lexical captured by a closure, a named sub, a format or a sort block, or
with any other reference to it at compile-time, with
a string eval or a run-time regex code block in the sub or its inner subs,
and in lvalue subs.

A lexical with only C<int> is then typed as C<int>, with C<int> and C<num>
as C<num>, as with C<my int $i> and C<my num $n>, if it is used in at least
one inlined numeric op. The sub and the method calls are not followed,
their arguments and results are C<any>, but see L</ipo_analysis>. C<-Dy>
prints the type sets.

The variable of a foreach is an alias of each value, with a new SV for
each integer of a range. But C<for my $i ($from .. $to)> over numbers,
whose variable is only read in the loop and not captured, is compiled to a
C loop: C<$i> is an C<IV>, which is typed C<int> without any numeric op,
and no SV is created for an iteration. The context of the loop is the one
of a C<while> loop, for C<next>, C<last> and C<redo>, the ends of the
range are checked as by perl. C<-Dy> prints such a variable with C<C loop>.

C<for ($from .. $to)> over C<$_> with numbers as ends keeps the loop of
perl, which saves and restores C<$_>, and the SV of C<$_>, as any called
sub, a tied value or a reference may see or change it. But the range is
in two C variables, and the iteration is inlined: it sets the integer of
the SV, or creates a new one if anything else holds it, as C<pp_iter>.

    $sum += eval_A($i, $_) * $_[$_] for 0 .. $#_;

    lab_iter:
	if (ncur2 > nend2) goto lab_leaveloop;
	cc_iter_defsv(aTHX_ ncur2);
	if (ncur2 == IV_MAX) nend2 = IV_MIN; else ncur2++;
	ncall1 = direct1_eval_A(aTHX_ SvIV(PL_curpad[1]), SvIV(DEFSV));
	PL_op = (OP*)&unopaux_list[0];
	argelem1 = cc_args_elem(aTHX_ cc_args_index(aTHX_ GvSVn(PL_defgv)));
	rnv0 = SvNV(argelem1);
	lnv0 = ncall1;
	d4_tmp = lnv0 * rnv0;

An argument as rvalue with one index, C<$_[$i]>, C<$_[$_]> or C<$_[3]>,
is fetched inline as by C<pp_multideref>, also if C<@_> is tied or the
index is beyond its end, negative, undefined or a reference. So the other
values of its expression stay in their C variables, without an SV on the
perl stack. For the same reason the expression of a C<for> statement
modifier does not start a new basic block.

    for my $j (0 .. $#xs) { $sum += $xs[$j] }

    nix8 = native1_n - 1;
    nend1 = nix8;
    ncur1 = 0;
  lab_iter:
    if (ncur1 > nend1) goto lab_leaveloop;
    i8_j = ncur1;
    if (ncur1 == IV_MAX) nend1 = IV_MIN; else ncur1++;
    nix9 = i8_j;
    d5_sum = d5_sum + native1[nix9];
    goto lab_iter;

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
     %flow_listassign, # $$aassign => [ [ pad indices ], [ value ops ] ] of my (...) = (...)
     %flow_claim,      # $$padsv => 1 for the lexicals of these
     %flow_iter,       # $$enteriter => [ the ends of its integer range ]
     %flow_defiter,    # the same for a loop over $_
     @flow_itervar,    # pad index => 1 for the variable of a foreach
     @flow_iterends,   # pad index => the ends of the range of for my $i (...)
     %flow_range,      # $$gvsv => [ the ends of the integer range of its $_ ]
);
my $CVf_WEAKOUTSIDE = eval { B::CVf_WEAKOUTSIDE() } || 0x10;
# The native arrays, see native_analysis. $$av => { sym, name, size, values,
# elem => type set of the elements, bad, assigned, shrinks, resized, ops }.
# Before the decision the candidates, then only the native arrays, with
# their C type and if their size is dynamic.
my %native;
# The ops of the candidates with a rule, $$op => { role, n => its array }:
# elem with its index [ kind, value ], proven if it is always in the array,
# lvalue, and the assignment operator which stores into it,
# len for $#a, count for the array in scalar context,
# push with the number of its values, assign with them or as repeat,
# skip for the ops of these which are not run.
my %native_op;
my %native_pending;    # $$op => the element an assignment operator stores into
my %native_grow;       # C type => 1 with its function to extend an array
my %native_pp = map { $_ => 1 } qw(pp_multideref pp_padav pp_av2arylen pp_repeat pp_push pp_aassign);
my %args_elem;         # $$multideref => [ kind, value ] of the index of $_[$i] as rvalue
# cperl has MDEREF_INDEX_uoob as 0x40
my ( $MDEREF_last, $MDEREF_shift ) = $Config{usecperl} ? ( 0x80, 8 ) : ( 0x40, 7 );
my $args_tmps = 0;
# for my $i ($from .. $to) with a typed variable as C loop, see flow_cloop:
# $$enteriter => { ix, ctypes of its ends, iter, and, mark, cur, end }, also
# by its iter and its pushmark
my ( %cloop, %cloop_iter, %cloop_mark );
my $cloop_def = 0;     # with the function for a loop over $_
my $native_tmps = 0;
my ( $native_done, $native_changed );
my @padvalues;         # the pad values of the function being compiled
# The interprocedural types, see ipo_analysis
my %ipo;               # $$cv => { name, params => [ type sets ], rest, min, ret }
my %ipo_call;          # $$entersub => [ callee, arg ops ] of the direct calls
my %ipo_calls;         # $$cv => [ the callees of its direct calls ]
my %ipo_param;         # $$op => index of the argument read by $_[N] or shift
my %ipo_assign;        # $$aassign => [ pad indices ] of my (...) = @_
my %ipo_claim;         # $$padsv => 1 for the lexicals of these
my %ipo_arg;           # $$padsv => 1 for a lexical passed to a sub which only reads it
my %ipo_argtype;       # $$op => IV or NV for a numeric argument of a call
my %ipo_holders;       # $$cv => { the stash entries and references to it }
my %ipo_mark;          # $$entersub => the pushmark of a direct call
my %ipo_callops;       # $$cv => [ the entersubs of its direct calls ]
my %ipo_variant_of;    # $$entersub => the variant of the sub for its arguments
my %ipo_failed;        # $$cv => 1 for a function with unknown types
my $ipo_variant;       # a variant of a sub is being inferred
my %direct_mark;       # $$pushmark => [ entersub, sub, arg ops ] of their calls
my $ipo_self;          # the sub being inferred, if all its callers are known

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
      qw(negate abs int sqrt sin cos exp log pow i_pow hex oct) ),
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
# Ops with exactly one scalar value in any context
my %flow_scalar = map { $_ => 1 } keys(%flow_result), keys(%flow_plain),
  keys(%flow_incdec), qw(const padsv gvsv sassign padsv_store aelemfast aelemfast_lex
  aelemfastlex_store aelem multideref av2arylen);
# The ops of the ends of a range which create no object: a destructor may
# not run in the first statement of the loop body
my %flow_simple = map { $_ => 1 } keys(%flow_result), keys(%flow_plain),
  qw(null const padsv gvsv gv rv2av padav av2arylen aelemfast aelemfast_lex);
# The ops at the begin of the body of a loop which run no other code
my %flow_pure = map { $_ => 1 } qw(nextstate pushmark const gv enter padrange padsv null);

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

# The kids of an op which are run. Not the former leaf ops, as the index
# of an ex-aelem around an aelemfast.
sub flow_real_kids {
  my $op = shift;
  return grep { $_->name ne 'null' or $_->flags & OPf_KIDS } @{ $flow_kids{$$op} || [] };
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
  return 1 if $ipo_arg{$$op} or ( $ipo_self and $ipo_claim{$$op} );    # my (...) = @_
  return 1 if $flow_claim{$$op};                                      # my (...) = (...)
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
  # $_[$i], $_[$_] or $_[const] as rvalue: MDEREF_AV_gvav_aelem with one
  # index, without local, exists or delete. See args_element.
  if (     @items == 3
       and !ref $items[0]
       and ( $items[0] & ( $MDEREF_last | 0xf ) ) == ( $MDEREF_last | 6 )
       and ref $items[1] eq 'B::GV'
       and $items[1]->NAME eq '_'
       and $items[1]->STASH->NAME eq 'main'
       and !( $op->flags & ( OPf_MOD | OPf_REF ) )
       and !( $op->private & 0xf8 )
       and !grep( { $_->name ne 'null' or $_->flags & OPf_KIDS } @{ $flow_kids{$$op} || [] } ) ) {
    my $kind = $items[0] & 0x30;    # MDEREF_INDEX_MASK
    my $index = $kind == 0x10 && !ref $items[2] ? [ const => $items[2] ]
              : $kind == 0x20 && !ref $items[2] ? [ padsv => $items[2] ]
              : $kind == 0x30 && ref $items[2] eq 'B::GV' && $items[2]->NAME eq '_'
                && $items[2]->STASH->NAME eq 'main' ? ['defsv']
              :                                       undef;
    $args_elem{$$op} = $index if $index;
  }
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
    return if $actions & $MDEREF_last;
    $actions >>= $MDEREF_shift;
  }
  $flow_unknown = 1;
}

# The native array of an element op, or of an element in a null op
sub flow_native {
  my $op = shift;
  $op = $flow_kids{$$op}->[0] while $op and $op->name eq 'null' and $flow_kids{$$op};
  my $r = $op && $native_op{$$op};
  return $r && $r->{role} eq 'elem' && !$r->{n}->{bad} ? $r->{n} : undef;
}

# The value of a numeric constant
sub flow_number {
  my $op = flow_leaf(shift);
  return unless $op and $op->name eq 'const';
  my $type = flow_const($op);
  return unless $type == FT_INT or $type == FT_NUM;
  my $sv = $op->sv;
  $sv = $flow_padsv[ $op->targ ] unless $$sv;
  return $type == FT_INT ? $sv->int_value : $sv->NV;
}

# The ends of the range of an index: of for my $i ($from .. $to), whose
# variable is only read, or of $_ at the begin of an iteration
sub flow_index_range {
  my $op = flow_leaf(shift) or return;
  return $flow_range{$$op} if $op->name eq 'gvsv';
  return $flow_iterends[ $op->targ ]
    if $op->name eq 'padsv' and !( $op->flags & ( OPf_MOD | OPf_REF ) );
  return;
}

# If a value is never negative
sub flow_nonneg {
  my $op = flow_leaf(shift) or return 0;
  my $name = $op->name;
  if ( $name eq 'const' ) {
    my $value = flow_number($op);
    return defined $value && $value >= 0;
  }
  if ( ( $name eq 'add' or $name eq 'i_add' ) and !( $op->flags & OPf_STACKED ) ) {
    my @kids = @{ $flow_kids{$$op} || [] };
    return @kids == 2 && flow_nonneg( $kids[0] ) && flow_nonneg( $kids[1] );
  }
  my $ends = flow_index_range($op) or return 0;
  return flow_nonneg( $ends->[0] );
}

# If a value is never greater than the last index of a native array, which
# is never made shorter
sub flow_below {
  my ( $op, $n ) = @_;
  $op = flow_leaf($op) or return 0;
  my $name = $op->name;
  my $r    = $native_op{$$op};
  return 1 if $r and $r->{role} eq 'len' and $r->{n} == $n;    # $#a
  if ( $name eq 'const' ) {
    my $value = flow_number($op);
    return defined $value && !$n->{assigned} && $value < $n->{size};
  }
  if ( ( $name eq 'subtract' or $name eq 'i_subtract' ) and !( $op->flags & OPf_STACKED ) ) {
    my @kids = @{ $flow_kids{$$op} || [] };
    return 0 unless @kids == 2;
    my $sub = flow_number( $kids[1] );
    return 0 unless defined $sub and $sub >= 0;
    my $left = flow_leaf( $kids[0] );
    my $lr   = $left && $native_op{$$left};
    return 1 if $lr and $lr->{role} eq 'count' and $lr->{n} == $n and $sub >= 1;    # @a - 1
    return flow_below( $kids[0], $n );
  }
  my $ends = flow_index_range($op) or return 0;
  return flow_below( $ends->[1], $n );
}

# If the index of an element is always in its native array: a constant
# below its size at compile-time, or within 0 .. $#a
sub flow_native_proven {
  my ( $op, $r ) = @_;
  my $n = $r->{n};
  return 0 if $n->{shrinks};
  my ( $kind, $arg ) = @{ $r->{index} };
  return $arg >= 0 && $arg < $n->{size} && !$n->{assigned} ? 1 : 0 if $kind eq 'const';
  if ( $kind eq 'stack' ) {    # of an aelem
    my $index = $flow_kids{$$op}->[1];
    return $index && flow_nonneg($index) && flow_below( $index, $n ) ? 1 : 0;
  }
  my $ends = $kind eq 'padsv' ? $flow_iterends[$arg] : $flow_range{$$op};
  return $ends && flow_nonneg( $ends->[0] ) && flow_below( $ends->[1], $n ) ? 1 : 0;
}

# The rules of the ops of a native array. Returns false for the other ops.
sub flow_native_op {
  my ( $op, $kids ) = @_;
  my $r = $native_op{$$op} or return 0;
  my $n = $r->{n};
  return 0 if $n->{bad};
  my $role = $r->{role};
  if ( $role eq 'elem' ) {
    $r->{proven} = flow_native_proven( $op, $r );
    # A store which is not proven to be in the array may extend it by more
    # than one element. The elements between are undef.
    if ( $r->{lvalue} and !$r->{proven} and !$n->{holes} ) {
      $n->{holes} = 1;
      $flow_again = $native_changed = 1;
      flow_push( @{ $flow_native_users{ $n->{sym} } || [] } );
    }
    if ( $op->name eq 'aelemfastlex_store' ) {
      my @types = @$kids ? flow_ts( $kids->[0] )->members : (FT_ANY);
      flow_native_store( $n, @types );
      flow_member( flow_ts($op), $_ ) for @types;
      return 1;
    }
    my $users = $flow_native_users{ $n->{sym} } ||= [];
    push @$users, $op unless grep { $$_ == $$op } @$users;
    # outside of the array, and between its elements, it is undef
    flow_member( flow_ts($op), $_ )
      for $n->{elem}->members,
      ( $r->{lvalue} || ( $r->{proven} && !$n->{holes} ) ? () : FT_UNDEF );
  }
  elsif ( $role eq 'len' or $role eq 'count' ) {
    flow_member( flow_ts($op), FT_INT );
  }
  elsif ( $role eq 'push' ) {
    my @values = @$kids[ @$kids - $r->{count} .. $#$kids ];
    flow_native_store( $n, flow_ts($_)->members ) for @values;
    flow_member( flow_ts($op), FT_INT );
  }
  elsif ( $role eq 'assign' ) {
    flow_native_store( $n, flow_ts($_)->members ) for @{ $r->{values} };
    flow_member( flow_ts($op), FT_ANY );
  }
  else {
    return 0;
  }
  return 1;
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
  if ( $ipo_self and defined( my $arg = $ipo_param{$$op} ) ) {    # $_[N], shift
    flow_result( $op, ipo_param_types( $ipo_self, $arg ) );
  }
  elsif ( $ipo_self and $name eq 'aassign' and $ipo_assign{$$op} ) {
    my $ixs = $ipo_assign{$$op};
    for my $arg ( 0 .. $#$ixs ) {
      my $var = flow_var( $ixs->[$arg] );
      flow_member( $var, $_ ) for ipo_param_types( $ipo_self, $arg );
    }
    flow_result( $op, FT_ANY );
  }
  elsif ( $name eq 'entersub' and $ipo_call{$$op} ) {
    ipo_call( $op, @{ $ipo_call{$$op} } );
  }
  elsif ( $name eq 'aassign' and $flow_listassign{$$op} ) {
    # my ($x, $y) = ($v, $w): each lexical gets the types of its value
    my ( $ixs, $values ) = @{ $flow_listassign{$$op} };
    for my $i ( 0 .. $#$ixs ) {
      my $var = flow_var( $ixs->[$i] );
      flow_member( $var, $_ )
        for $i < @$values ? flow_ts( $values->[$i] )->members : (FT_UNDEF);
    }
    flow_member( flow_ts($op), FT_ANY );
  }
  elsif ( $name eq 'enteriter' and $flow_iter{$$op} ) {
    # for my $i ($from .. $to) over numbers: the integers of pp_iter
    my @ends = map { flow_ts($_)->members } @{ $flow_iter{$$op} };
    flow_member( flow_var( $op->targ ),
      ( grep { $_ != FT_INT and $_ != FT_NUM } @ends ) ? FT_ANY : FT_INT );
    flow_member( flow_ts($op), FT_ANY );
  }
  elsif ( $name eq 'gvsv' and $flow_range{$$op} ) {
    # $_ at the begin of an iteration over a range of numbers
    my @ends = map { flow_ts($_)->members } @{ $flow_range{$$op} };
    flow_member( flow_ts($op),
      ( grep { $_ != FT_INT and $_ != FT_NUM } @ends ) ? FT_ANY : FT_INT );
  }
  elsif ( %native_op and flow_native_op( $op, $kids ) ) {
  }
  elsif ( $name eq 'av2arylen' and !( $op->flags & ( OPf_MOD | OPf_REF ) ) ) {
    flow_member( flow_ts($op), FT_INT );    # $#a as rvalue
  }
  elsif ( $name eq 'null' ) {    # passes its only value
    my @real = flow_real_kids($op);
    @real == 1
      ? flow_subset( flow_ts( $real[0] ), flow_ts($op) )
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
    elsif ( $kid and $native = flow_native($kid) ) {
      # ++ of an element of a native array, or of a new one, which is 0
      my @types = $native->{elem}->members;
      @types = (FT_INT) unless @types;
      flow_native_store( $native, @types );
      flow_member( flow_ts($op), $_ ) for @types;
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

# The ends of a range, if they are computed without any call
sub flow_range_ends {
  my @ends = @_;
  return unless @ends == 2;
  my @todo = @ends;
  while ( my $op = pop @todo ) {
    return unless $flow_simple{ $op->name };
    return if $op->name eq 'padsv' and $op->private & OPpLVAL_INTRO;
    push @todo, @{ $flow_kids{$$op} || [] };
  }
  return \@ends;
}

# If the SV of a gvsv or gv op is the glob of $_
sub flow_defgv {
  my $op = shift;
  my $sv = flow_opsv( $op, \@flow_padsv );
  return ref $sv eq 'B::GV' && $sv->NAME eq '_' && $sv->STASH->NAME eq 'main';
}

# The single leaf op below the null ops
sub flow_leaf {
  my $op = shift;
  while ( $op and $op->name eq 'null' ) {
    my @real = flow_real_kids($op);
    return unless @real == 1;
    $op = $real[0];
  }
  return $op;
}

# foreach and map set $_ to a new integer for each iteration over a range of
# numbers. The reads of $_ at the begin of the body have this integer: up
# to the first op which may run other code, which may assign to $_, or
# which may bind $_ to another value. The declarations my $i = $_; and
# my ($i, $j) = ($_); only copy it. The temporaries of the former
# iteration are already freed, and the ends of the range create none.
sub flow_range_reads {
  my ( $start, $ends ) = @_;
  my ( %seen, %read );
  my $copied = sub {    # a constant or this $_
    my $leaf = flow_leaf(shift);
    return $leaf && ( $leaf->name eq 'const' or $read{$$leaf} );
  };
  for ( my $op = $start ; $op and $$op and !$seen{$$op}++ ; $op = $op->next ) {
    my $name = $op->name;
    my $kids = $flow_kids{$$op} || [];
    if ( $name eq 'gvsv' ) {
      last if $op->private & OPpLVAL_INTRO or !flow_opsv( $op, \@flow_padsv );    # local
      next unless flow_defgv($op);
      last if $op->flags & ( OPf_MOD | OPf_REF ) and !$ipo_arg{$$op};
      $flow_range{$$op} = $ends;
      $read{$$op}       = 1;
    }
    elsif ( $name eq 'aassign' ) {
      my $list = $flow_listassign{$$op} or last;
      last if grep { !$copied->($_) } @{ $list->[1] };
    }
    elsif ( $name eq 'padsv_store' ) {
      last unless $op->private & OPpLVAL_INTRO and !( $op->private & $OPpPAD_STATE )
        and @$kids and $copied->( $kids->[0] );
    }
    elsif ( $name eq 'sassign' ) {
      last unless @$kids == 2 and !( $op->private & OPpASSIGN_BACKWARDS )
        and $kids->[1]->name eq 'padsv' and $kids->[1]->private & OPpLVAL_INTRO
        and !( $kids->[1]->private & $OPpPAD_STATE ) and $copied->( $kids->[0] );
    }
    elsif ( $name eq 'multideref' ) {
      # $a[$_] of a candidate for a native array reads this $_. If it is
      # none, the element may be tied.
      my $r = $native_op{$$op};
      $flow_range{$$op} = $ends if $r and $r->{role} eq 'elem' and $r->{index}->[0] eq 'defsv';
      last;
    }
    elsif ( !$flow_pure{$name} ) {
      last;
    }
  }
}

# The assignments and loops with their own rules
sub flow_patterns {
  my $skip = sub {
    my $n = $_[0]->name;
    $n eq 'pushmark' or $n eq 'padrange' or ( $n eq 'null' and !( $_[0]->flags & OPf_KIDS ) );
  };
  my $items = sub {    # of an ex-list
    my $list = shift;
    return $list && $list->name eq 'null' ? grep { !$skip->($_) } @{ $flow_kids{$$list} || [] } : ();
  };
  my @binders;
  foreach my $op (@flow_ops) {
    my $name = $op->name;
    my $kids = $flow_kids{$$op} || [];
    if ( $name eq 'aassign' ) {
      # my ($x, $y) = ($v, $w); as statement, with one value per lexical
      next unless @$kids == 2 and ( $op->flags & OPf_WANT ) == OPf_WANT_VOID;
      my @values = $items->( $kids->[0] );
      my @lex    = $items->( $kids->[1] );
      next
        if !@values
        or !@lex
        or grep { $_->name ne 'padsv' or !( $_->private & OPpLVAL_INTRO )
                  or $_->private & $OPpPAD_STATE } @lex;
      next
        if grep { my $leaf = flow_leaf($_);
                  !$leaf or !$flow_scalar{ $leaf->name }
                    or ( $leaf->name eq 'padsv' and $leaf->private & OPpLVAL_INTRO ) } @values;
      $flow_listassign{$$op} = [ [ map { $_->targ } @lex ], \@values ];
      $flow_claim{$$_} = 1 for @lex;
    }
    elsif ( $name eq 'enteriter' ) {
      my $ix = $op->targ;
      $flow_itervar[$ix] = 1 if $ix;
      next unless $op->flags & OPf_STACKED;    # a range
      my ($list) = grep { $_->name eq 'null' and $_->flags & OPf_KIDS } @$kids;
      my $ends = flow_range_ends( $items->($list) ) or next;
      if ($ix) {
        $flow_iter{$$op} = $ends;
        # for my $i: all other ops with it only read it
        $flow_iterends[$ix] = $ends
          if $op->private & OPpLVAL_INTRO
          and !grep { $$_ != $$op
                        and ( $_->name ne 'padsv'
                              or ( $_->flags & ( OPf_MOD | OPf_REF ) and !$ipo_arg{$$_} ) ) }
                    @{ $flow_users[$ix] || [] };
        next;
      }
      # for (0 .. $n) with $_
      my $gv = flow_leaf( $kids->[-1] );
      next unless $gv and $gv->name eq 'gv' and flow_defgv($gv);
      my $loop = $flow_parent{$$op};
      my $body = $loop && flow_leaf( $flow_kids{$$loop}->[1] );
      next unless $body and $body->can('other');
      $flow_defiter{$$op} = $ends;
      my $first = $flow_kids{$$body}->[0];
      push @binders, [ $body->other, $ends ]
        if $body->name =~ /^iter/ or ( $body->name eq 'and' and $first and $first->name eq 'iter' );
    }
    elsif ( $name eq 'mapstart' or $name eq 'grepstart' ) {
      # map { } 0 .. $n: one range as list
      my $while = $flow_parent{$$op};
      my ( $mark, $code, @list ) = @$kids;
      next unless @list == 1 and $while and $while->can('other');
      my $flop  = flow_leaf( $list[0] );
      my $flip  = $flop && $flop->name eq 'flop' && $flow_kids{$$flop}->[0];
      my $range = $flip && $flip->name eq 'flip' && $flow_kids{$$flip}->[0];
      next unless $range and $range->name eq 'range';
      my $ends = flow_range_ends( @{ $flow_kids{$$range} || [] } ) or next;
      push @binders, [ $while->other, $ends ];
    }
  }
  # With all list assignments. A redo or a goto may enter the body with
  # the $_ which the body left.
  return if grep { $_->name eq 'redo' or $_->name eq 'goto' } @flow_ops;
  flow_range_reads(@$_) for @binders;
}

# Infers the type sets of the ops and lexicals of a function. Returns false
# if it does not know all accesses to its lexicals.
sub flow_solve {
  my ( $cv, $root, $namelistav, $valuelistav, $evals_known, $variant ) = @_;
  # Not for a sort block with the pad of its sub, with a string eval in the
  # sub or its inner subs, and with a lexical returned as lvalue. The native
  # analysis knows the string evals which run.
  return 0
    if !$cv
    or !$CVf_HASEVAL
    or ( !$evals_known and $cv->CvFLAGS & $CVf_HASEVAL )
    or $root->name eq 'leavesublv';

  $ipo_self    = $variant || $ipo{$$cv};
  $ipo_variant = $variant ? 1 : 0;
  ( %flow_ts, %flow_parent, %flow_kids, %flow_queued, %flow_unread ) = ();
  ( @flow_var, @flow_users, @flow_ops, @flow_stack ) = ();
  %flow_native_users = ();
  ( %flow_listassign, %flow_claim, %flow_iter, %flow_range, %flow_defiter ) = ();
  ( @flow_itervar, @flow_iterends ) = ();
  $flow_unknown = $flow_goto = 0;
  $flow_curcv   = $cv;
  @flow_padsv   = ref $valuelistav eq "ARRAY" ? @$valuelistav : $valuelistav->ARRAY;
  my @names = $namelistav->ARRAY;
  flow_member( flow_var($_), FT_ANY ) for flow_annotate($root);
  flow_patterns();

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
    # A named sub captured it at compile-time, or something else holds a
    # reference to it. It may assign any value to it.
    next unless $pv =~ /^\$/;
    my $sv = $flow_padsv[$ix];
    flow_member( flow_var($ix), FT_ANY )
      unless ref $sv and $$sv and ref $sv ne 'B::SPECIAL' and $sv->REFCNT == 1
      and !( $sv->FLAGS & ( SVs_GMG | SVs_SMG | SVs_RMG ) );
  }
  # a loop variable which other code may modify is no index within its range
  for my $ix ( grep { $flow_iterends[$_] } 1 .. $#flow_iterends ) {
    undef $flow_iterends[$ix] if $flow_var[$ix] and $flow_var[$ix]->has(FT_ANY);
  }

  do {
    $flow_again = 0;
    flow_push(@flow_ops);
    while ( my $op = pop @flow_stack ) {
      delete $flow_queued{$$op};
      flow_infer($op);
    }
    ipo_return($root) if $ipo_self;
  } while $flow_again;
  return !$flow_unknown;
}

=head2 native_analysis

With B<-ftype-infer> a lexical array whose elements all have the same type,
C<int> or C<num>, is compiled to a C array of C<IV> or C<NV>, as in the
Stalin Scheme compiler, which unboxes the vectors of a single type. The
elements are then read and written as C variables, with no SV and no pp
call.

The analysis is whole-program, over all functions which may run: main, the
subs of all packages, INIT and END blocks, and the closures and lexical subs
in their pads. A lexical array is native if:

=over

=item It holds only numbers at compile-time, set in a BEGIN block as with
C<my @xs; BEGIN { @xs = (...) }>, or it is empty at compile-time and
filled at run-time: a lexical of the main program, or of a sub. It has no
magic, and nothing else holds a reference to it or to its elements: Its
refcount is the number of the pads which hold it.

=item It is accessed at run-time only by

its declaration C<my @xs;>, as a statement of the main program, not in a
block or loop, or as a statement of any block of a sub,

an element with a constant or any other index, C<$xs[0]>, C<$xs[$i]>,
C<$xs[$_]>, C<$xs[$i + 1]>: read, passed to a closed sub which only reads
its arguments, assigned to (C<$xs[$i] = $x>), by a numeric assignment
operator (C<$xs[$i] -= $x * $y>), or by C<++$xs[$i]>, whose value is not
used,

C<$#xs>, and the array in scalar context, as in C<$i E<lt> @xs>,

C<push @xs, $x, $y> with scalar values,

C<@xs = ($x, $y);> and C<@xs = ($x) x $n;> as statements, also with its
declaration, C<my @xs = ...>.

Not by a slice, C<pop>, C<shift>, C<splice>, C<$#xs = $n>, as list or
sub argument, by a reference or a loop alias.

=item None of these functions has a string eval.

=item All values assigned to its elements have the same type, C<int>, or
C<int> and C<num>. The element type set is shared by all functions. The
values loaded from it have its types. The functions are inferred until no
element type set changes anymore.

=back

An array which is only stored into within its size at compile-time is a
static C array, C<static NV native1[5]>. Any other one is allocated and
extended at run-time, with its size in C<native1_n>.

The array of a sub is a new empty array with each run of its declaration,
as in perl: for each call, also of a recursive sub, and for each iteration
of a loop with the declaration in its body. It is local to the C function
of the sub: its elements are the buffer of an SV, C<native1_sv>, which is
freed at the end of the scope of the declaration, where perl clears the
lexical. So no closure may capture it, it may not be used in a sort block,
which is its own C function, its declaration may not be conditional, as
C<my @xs if $x;>, and the sub may have no C<goto>. The lexical arrays of a
closure are not native, its prototype has no pad values at compile-time,
and the ones of the subs of the compiler itself and of the modules it
uses are not analysed. In a direct sub, see L</direct_analysis>, the SV is
freed when the sub returns.

    sub dot { my $n = $_[0]; my (@x, @y); my $s = 0.0;
      for my $i (0 .. $n) { push @x, $i * 0.5; push @y, $i + 1 }
      for my $i (0 .. $#x) { $s += $x[$i] * $y[$i] }
      $s }

    static NV direct1_dot(pTHX_ IV a0)
    {
        SV *native6_sv = 0, *native7_sv = 0;
        ENTER;
        if (native6_sv) SvIV_set(native6_sv, 0); else native6_sv = cc_native_new(aTHX_ 8 * sizeof(NV));
        ...
            i5 = native6_n;
            cc_native_grow(aTHX_ native6_sv, NULL, i5 + 1, sizeof(NV));
            native6[i5 + 0] = n4;
        ...
            b16 = (i15 >= 0 && i15 < native7_n);
            n17 = native6[i14] * (b16 ? native7[i15] : 0);
            d4 = d4 + n17;
        ...
        LEAVE;
        return n18;
    }

The index of an element is not checked, if it is proven to be in the
array: a constant below the size of a static array, or the variable of
C<for my $i (0 .. $#xs)>, C<$_> of C<for (0 .. $#xs)> or of a C<map> over
such a range, with a first end which is not negative and a last end up to
C<$#xs> or C<@xs - 1> of an array which is never assigned to again. Any
other index is checked as by perl: A negative one counts from the end. An
element which is read outside of the array is undef. A store extends the
array, the new elements between are C<0> and marked in a map of the
undefined elements, C<native1_u>, which each load of this array checks
then. Read as a number an undefined element is C<0>, without the warning
of perl.

    $zs[$i] = $ys[$i] + 1;      # with any $i

    nix10 = i4_i;
    if (nix10 < 0) nix10 += native2_n;
    nok10 = nix10 >= 0 && nix10 < native2_n;
    rnv0 = 1;
    lnv0 = (nok10 ? (NV)native2[nix10] : 0.0);
    d12_tmp = lnv0 + rnv0;
    nix11 = i4_i;
    if (nix11 < 0) { nix11 += native3_n; if (nix11 < 0) DIE(aTHX_ PL_no_aelem, ...); }
    if (nix11 >= native3_n) native_grow_nv(aTHX_ &native3, &native3_u, &native3_n, &native3_max, nix11 + 1);
    native3_u[nix11] = 0;
    native3[nix11] = (NV)(d12_tmp);

C<-Dy> prints the native arrays, or why an array is none.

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
        my $cv = $gv->RV;
        $ipo_holders{$$cv}{"$$stash $key"} = 1;
        $add->( $cv, 1 );
        next;
      }
      next unless ref $gv eq 'B::GV' and !$gv->is_empty;
      $ipo_holders{ ${ $gv->CV } }{"$$stash $key"} = 1;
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
    my $cv      = $funcs[$i]->[0];
    my $outside = $cv->OUTSIDE;
    next unless ref $outside and $$outside and $outside->isa('B::CV');
    # A sub holds a refcount of its outer sub, as the saved BEGIN block of
    # a use in a sub. It cannot call it by that.
    $ipo_holders{$$outside}{"outside $$cv"} = 1 unless $cv->CvFLAGS & $CVf_WEAKOUTSIDE;
    $add->( $outside, 1 );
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

# The ops of a function, the kids in the order they are run, with their
# parents and kids
sub flow_optree {
  my $root = shift;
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
    push @todo, reverse @kids;
  }
  return ( \@ops, \%parent, \%kids );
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

# The assignment operators which B::CC compiles to C
my %native_assignop = map { $_ => 1 } qw(add subtract multiply divide modulo
  i_add i_subtract i_multiply i_divide i_modulo);

# Rules out the candidates with an other access than the ones with a role
# in %native_op. Returns false for unknown accesses.
sub native_check {
  my ( $func, $main ) = @_;
  my ( $cv, $root ) = @$func;
  my @values = @{ $func->[7] };
  my ( $ops, $parent, $kids ) = flow_optree($root);
  my %parent = %$parent;
  my %kids   = %$kids;
  my @ops    = @$ops;
  # The ops of the sort blocks, which are compiled to their own C function.
  # An array which is local to the sub is a C variable of its function.
  my ( %separate, $separate );
  foreach my $sort ( grep { $_->name eq 'sort' } @ops ) {
    my @todo = @{ $kids{$$sort} || [] };
    while ( my $o = pop @todo ) {
      $separate{$$o} = 1;
      push @todo, @{ $kids{$$o} || [] };
    }
  }
  my $cand = sub {
    my $ix = shift;
    my $av = $ix && $values[$ix];
    my $n  = ref $av && $$av && $native{$$av} or return;
    $n->{bad} ||= "sort block" if $separate and $n->{local};
    return $n;
  };
  # a declaration as statement of a block: it is run before all other ops
  # with the array, if the sub has no goto
  my $statement = sub {
    my $op = shift;
    return 0 unless ( $op->flags & OPf_WANT ) == OPf_WANT_VOID;
    my ($p) = native_parent( $op, \%parent );
    ($p) = native_parent( $p, \%parent ) if $p and $p->name eq 'list';    # my (@a, $x);
    return $p && $p->name =~ /^(?:lineseq|leave|scope|leavesub)\z/ ? 1 : 0;
  };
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
  my $role = sub {
    my ( $op, $n, $role, %more ) = @_;
    return $native_op{$$op} = { role => $role, n => $n, %more };
  };
  # the single op below the null ops
  my $leaf = sub {
    my $op = shift;
    while ( $op and $op->name eq 'null' ) {
      my @real = grep { $_->name ne 'null' or $_->flags & OPf_KIDS } @{ $kids{$$op} || [] };
      return unless @real == 1;
      $op = $real[0];
    }
    return $op;
  };
  my $scalar = sub {    # an op with one value
    my $op = $leaf->(shift);
    return $op && $flow_scalar{ $op->name }
      && !( $op->name eq 'padsv' and $op->private & OPpLVAL_INTRO );
  };
  # An element: read, or as argument of a closed sub which only reads it.
  # As lvalue only of an assignment, an assignment operator compiled by
  # B::CC or ++, whose value is not used, or copied as value of a statement.
  my $elem = sub {
    my ( $op, $n, $index ) = @_;
    my $r = $role->( $op, $n, 'elem', index => $index );
    push @{ $n->{ops} }, $r;
    return if $op->name eq 'aelemfastlex_store' and $r->{lvalue} = 1;
    return unless $op->flags & OPf_MOD;
    my ( $p, $kid ) = native_parent( $op, \%parent );
    my $pname = $p ? $p->name : '';
    my $pkids = $p ? $kids{$$p} : [];
    my $call  = $pname eq 'entersub' && $ipo_call{$$p};
    if ( $call and $call->[0]->{reads} ) {
      my %self = ( $$op => 1 );    # with the null ops around it
      for ( my $o = $parent{$$op} ; $o and $o->name eq 'null' ; $o = $parent{$$o} ) {
        $self{$$o} = 1;
      }
      return if grep { $self{$$_} } @{ $call->[1] };
    }
    $r->{lvalue} = 1;
    if ( $op->name ne 'aelemfast_lex' and $op->private & OPpLVAL_DEFER ) {
      $n->{bad} ||= "argument";
      return;
    }
    my ($user) = $p ? native_parent( $p, \%parent ) : ();
    my $ok = $p && ( ( $p->flags & OPf_WANT ) == OPf_WANT_VOID
      || ( $user && $user->name =~ /^(?:leavesub|return|lineseq|leave|scope)\z/ ) );
    if ( $ok and $pname eq 'sassign' ) {
      $ok = @$pkids == 2 && ${ $pkids->[1] } == $$kid
        && !( $p->private & OPpASSIGN_BACKWARDS );
    }
    elsif ( $ok and $native_assignop{$pname} and $p->flags & OPf_STACKED ) {
      $ok = @$pkids == 2 && ${ $pkids->[0] } == $$kid;
    }
    elsif ( $ok and $pname eq 'preinc' ) {
      $ok = @$pkids == 1;
    }
    else {
      $ok = 0;
    }
    # The op which stores into it. The lvalue is not pushed: a basic block
    # may end before this op, which writes back the stack.
    $r->{user} = $p if $ok;
    $n->{bad} ||= "lvalue in $pname" unless $ok;
  };
  foreach my $op (@ops) {
    my $name = $op->name;
    next if $name eq 'null';
    $separate = %separate && $separate{$$op};
    if ( $name eq 'aelemfast_lex' or $name eq 'aelemfastlex_store' ) {
      my $n = $cand->( $op->targ ) or next;
      $elem->( $op, $n, [ const => native_index($op) ] );
    }
    elsif ( $name eq 'padav' ) {
      my $n = $cand->( $op->targ ) or next;
      my $flags   = $op->flags;
      my $private = $op->private;
      if ( $n->{local} and $private & OPpLVAL_INTRO and $statement->($op) ) {    # my @a; in a sub
        my ($p) = native_parent( $op, \%parent );
        my $first = $p && $p->name eq 'list' ? $kids{$$p}->[0] : undef;
        unless ( $first and $first->name eq 'padrange' ) {    # which introduces it
          $role->( $op, $n, 'intro' );
          $n->{intros}++;
        }
        next;
      }
      next if !$n->{local} and $private & OPpLVAL_INTRO and $toplevel->($op);    # my @a;
      my ( $p, $kid ) = native_parent( $op, \%parent );
      my $pname = $p ? $p->name : '';
      my $pkids = $p ? $kids{$$p} : [];
      my $first = @$pkids && ${ $pkids->[0] } == $$kid;
      my $state = $private & $OPpPAD_STATE;
      my $intro = $private & OPpLVAL_INTRO;
      if ( $pname eq 'aelem' and $first and @$pkids == 2 and !$intro
           and !( $p->private & 0xf8 & ~OPpLVAL_DEFER )    # no local or vivify
           and ( $p->flags & OPf_MOD or !( $p->flags & OPf_REF ) ) ) {
        $role->( $op, $n, 'skip' );
        $elem->( $p, $n, ['stack'] );
      }
      elsif ( $pname eq 'av2arylen' and !$intro and !( $p->flags & ( OPf_MOD | OPf_REF ) ) ) {
        $role->( $op, $n, 'skip' );
        $role->( $p,  $n, 'len' );
      }
      elsif ( ( $flags & OPf_WANT ) == OPf_WANT_SCALAR
              and !( $flags & ( OPf_MOD | OPf_REF ) ) and !( $private & ( OPpLVAL_INTRO | 8 ) ) ) {
        $role->( $op, $n, 'count' );    # no OPpMAYBE_LVSUB
      }
      elsif ( $pname eq 'push' and !$intro and $p->flags & OPf_WANT
              and @$pkids >= 3 and $pkids->[0]->name eq 'pushmark' and ${ $pkids->[1] } == $$kid
              and !grep { !$scalar->($_) } @$pkids[ 2 .. $#$pkids ] ) {
        # push @a, scalars
        $role->( $pkids->[0], $n, 'skip' );
        $role->( $op,         $n, 'skip' );
        $role->( $p,          $n, 'push', count => @$pkids - 2 );
        $n->{resized} = 1;
      }
      elsif ( $pname eq 'aassign' and @$pkids == 2 and ${ $pkids->[1] } == $$kid
              and ( $p->flags & OPf_WANT ) == OPf_WANT_VOID and !$state
              and ( !$intro or ( $n->{local} ? $statement->($p) : $toplevel->($p) ) ) ) {
        # @a = (scalars); or @a = (scalar) x $count; as statement
        my ( $right, $left ) = @$pkids;
        my @left  = @{ $kids{$$left}  || [] };
        my @right = @{ $kids{$$right} || [] };
        my $ok = $left->name eq 'null' && $right->name eq 'null'
          && @left == 2 && $left[0]->name eq 'pushmark' && ${ $left[1] } == $$op
          && @right && $right[0]->name eq 'pushmark';
        my $mark   = shift @right;
        my @values = @right;
        my $repeat = @right == 1 ? $leaf->( $right[0] ) : undef;
        my $count;
        if ( $ok and $repeat and $repeat->name eq 'repeat' ) {
          my @operands = @{ $kids{$$repeat} || [] };
          my @list = @operands == 2 && $operands[0]->name eq 'null'
            ? @{ $kids{ ${ $operands[0] } } || [] } : ();
          $ok = $repeat->private & 0x40    # OPpREPEAT_DOLIST
            && @list == 2 && $list[0]->name eq 'pushmark'
            && $scalar->( $list[1] ) && $scalar->( $operands[1] );
          if ($ok) {
            $role->( $list[0], $n, 'skip' );
            $role->( $repeat,  $n, 'skip' );
            @values = ( $list[1] );
            $count  = $operands[1];
          }
        }
        else {
          undef $repeat;
          $ok &&= !grep { !$scalar->($_) } @values;
        }
        if ($ok) {
          $role->( $_, $n, 'skip' ) for $mark, $left[0], $op;
          $role->( $p, $n, 'assign', values => \@values, repeat => $repeat ? 1 : 0,
                   count => $count, intro => $intro ? 1 : 0 );
          $n->{assigned} = $n->{resized} = 1;
          $n->{shrinks} = 1 unless $intro;
          $n->{intros}++ if $intro;
        }
        else {
          $n->{bad} ||= "padav in aassign";
        }
      }
      else {
        $n->{bad} ||= $pname ? "padav in $pname" : "padav";
      }
    }
    elsif ( $name eq 'padrange' ) {
      my $lvintro = $op->private & OPpLVAL_INTRO;
      my $intro   = $lvintro && $toplevel->($op);
      my $local   = $lvintro && !( $op->flags & OPf_SPECIAL ) && $statement->($op);
      for my $ix ( $op->targ .. $op->targ + ( $op->private & 0x7f ) - 1 ) {
        my $n = $cand->($ix) or next;
        if ( $n->{local} and $local ) {
          # by the op: a closure is compiled with the pad of any of its clones
          $native_op{$$op} ||= { role => 'intros', n => $n, arrays => {} };
          $native_op{$$op}->{arrays}->{$ix} = $n;
          $n->{intros}++;
        }
        else {
          $n->{bad} ||= "padrange" unless !$n->{local} and $intro;
        }
      }
    }
    elsif ( $name eq 'multideref' or $name eq 'multiparam' ) {    # pad indices in aux
      my @items = $op->aux_list($cv);
      # $a[$i], $a[$_] or $a[const]: MDEREF_AV_padav_aelem with one index
      my $n = $name eq 'multideref' && @items == 3 && !ref $items[0]
        && ( $items[0] & 0xf ) == 5 && !ref $items[1] ? $cand->( $items[1] ) : undef;
      if ($n) {
        my $kind  = $items[0] & 0x30;    # MDEREF_INDEX_MASK
        my $index = $kind == 0x10 && !ref $items[2] ? [ const => $items[2] ]
                  : $kind == 0x20 && !ref $items[2] ? [ padsv => $items[2] ]
                  : $kind == 0x30 && ref $items[2] eq 'B::GV' && $items[2]->NAME eq '_'
                    && $items[2]->STASH->NAME eq 'main' ? ['defsv']
                  :                                       undef;
        # no local, exists or delete
        if ( $index
             and !grep( { $_->name ne 'null' or $_->flags & OPf_KIDS } @{ $kids{$$op} || [] } )
             and !( $op->private & 0xf8 & ~OPpLVAL_DEFER )
             and ( $op->flags & OPf_MOD or !( $op->flags & OPf_REF ) ) ) {
          $elem->( $op, $n, $index );
        }
        else {
          $n->{bad} ||= $name;
        }
        next;
      }
      for my $item (@items) {
        next if ref $item or !defined $item or $item !~ /^\d+$/;
        $n = $cand->($item) or next;
        $n->{bad} ||= $name;
      }
    }
    elsif ( !$flow_notarg{$name} and my $n = $cand->( $op->targ ) ) {
      $n->{bad} ||= $name;
    }
    return 0 if $name eq 'entereval';
    if ( $name eq 'goto' ) {    # may jump over a declaration
      $_->{bad} ||= "goto"
        for grep { $_ and $_->{local} } map { ref $_ && $$_ ? $native{$$_} : () } @values;
    }
  }
  return 1;
}

=head2 ipo_analysis

With B<-ftype-infer> the types of the arguments and of the return value of
a sub are inferred across the calls, as with the interprocedural flow
analysis of the Stalin Scheme compiler: The type set of a parameter is the
union of the types of this argument at all calls of the sub, the type set
of a call is the union of the types of all values the sub returns.

    sub advance { my $dt = $_[0]; ...; $x * $dt }
    my $e = advance(0.01);              # $dt and $e are num

This needs all callers of the sub. A sub is closed, if it is only called
by its name, C<f(...)>, from the functions which may run:

=over

=item These are the main program, the INIT and END blocks and all subs
with a name in upper case, as DESTROY or FETCH, which perl calls by itself.
Then all subs called or referenced by them, their closures, and all subs
whose name is a string constant or a method name in one of them.

=item None of them has a string eval, a C<require> or C<do FILE>, a
C<< ->can >>, a dynamic method call C<< $obj->$name >>, a symbol table
hash as C<%main::>, a C<\&$name>, a sort by a sub in a variable, or a
symbolic reference without C<strict refs>. With any of these every sub may
be called by its name, and no sub is closed.

=item The sub is referenced only as callee of a call with arguments:
no C<\&f>, C<&f;>, C<goto &f>, C<defined &f>, C<*f>, no reference to it from
a BEGIN block, other than as the outer sub of the BEGIN block of a C<use>
in it, no overloading in its package. Its name is neither a string
constant nor a method name, as with C<sort byname @list>,
C<$SIG{INT} = 'handler'> or C<< $obj->name >>.

=back

It is assumed that no XS function calls a sub by a name which the program
computes, and that no module keeps the name of a sub from a BEGIN block,
other than as signal handler. The packages of the compiler itself count
only if the program references them.

The arguments are aliases of the values of the caller. The parameters of a
closed sub are typed where it only copies them: by C<my (...) = @_>, or by
C<$_[N]> or C<shift> as the right side of an assignment or as operand of
an inlined operator, with C<shift> only in statements which are always
run. Not if it modifies C<@_> or passes it on. Then a lexical of the
caller passed to it keeps its type too. The types of an argument are only
known for a constant, a lexical, an element of an array or an inlined
numeric operator, a list has an unknown number of values. C<-Dy> prints
the closed subs with the type sets of their arguments and of their return
value.

Stalin clones a procedure which is called with different types
(polyvariance). Here a closed sub has a B<variant> for each combination of
the C types C<IV> and C<NV> of the arguments of its calls with numbers
only: C<sq(3)> and C<sq(1.5)> call different variants of C<sq>. Each
variant is inferred with the types of the arguments of its calls only,
and has its own return type. With one type set for all calls C<sq("7")>
would make the argument of C<sq> a C<str>, and no call could use a C
function. Only the direct subs use the variants, see L</direct_analysis>.
The sub compiled as every other sub has the types of all its calls.

=cut

# The SV of a SVOP or PADOP. With ithreads it is in the pad.
sub flow_opsv {
  my ( $op, $values ) = @_;
  my $sv = ref $op eq 'B::PADOP' ? $values->[ $op->padix ]
         : $op->can('sv')        ? $op->sv
         :                         undef;
  $sv = $values->[ $op->targ ] if ref $sv and !$$sv and $op->targ;
  return ref $sv && $$sv ? $sv : undef;
}

# The sub of a gv op: a glob, or since 5.22 a reference to the sub
sub ipo_cv {
  my $sv = shift;
  my $cv = ref $sv eq 'B::GV' ? $sv->CV
         : ref $sv && $sv->can('FLAGS') && $sv->FLAGS & SVf_ROK ? $sv->RV
         :                                                       undef;
  return ref $cv && $$cv && $cv->isa('B::CV') ? $cv : undef;
}

# The single op below the null ops of a callee or a reference
sub ipo_leaf {
  my ( $op, $kids ) = @_;
  $op = $kids->{$$op}->[-1]
    while $op and $op->name eq 'null' and @{ $kids->{$$op} || [] };
  return $op;
}

# The callee op and the arguments of an entersub
sub ipo_args {
  my ( $op, $kids ) = @_;
  my @args = @{ $kids->{$$op} || [] };
  @args = @{ $kids->{ ${ $args[0] } } || [] }
    if @args == 1 and $args[0]->name eq 'null';    # ex-list
  shift @args if @args and $args[0]->name eq 'pushmark';
  my $callee = pop @args;
  return ( $callee && ipo_leaf( $callee, $kids ), @args );
}

# The name of a named sub with a body, and its package
sub ipo_name {
  my $cv = shift;
  return if $cv->CvFLAGS & ( B::CVf_ANON() | 0x10000 );    # CVf_LEXICAL
  my $gv = $cv->GV;
  return unless ref $gv eq 'B::GV' and $$gv;
  my $stash = $gv->STASH;
  return unless ref $stash eq 'B::HV' and $$stash;
  return ( $gv->NAME, $stash->NAME );
}

# Scans a function for its direct calls, the subs and names it references,
# the reads of its arguments, and for the ops which may call any sub by its
# name.
sub ipo_scan {
  my $func = shift;
  my ( $cv, $root ) = @$func;
  my $values = $func->[7];
  my ( $ops, $parent, $kids ) = flow_optree($root);
  my %scan = ( calls => [], refs => {}, consts => {}, open => '',
               param => {}, assign => {}, claim => {} );
  my ( $strict, $dynamic, $complex, @reads, @shifts, @copies ) = (1);
  my $is_args = sub {    # the glob of @_
    my $sv = shift;
    return ref $sv eq 'B::GV' && $sv->NAME eq '_' && $sv->STASH->NAME eq 'main';
  };
  foreach my $op (@$ops) {
    my $name = $op->name;
    if ( ref $op eq 'B::COP' ) {
      $strict = 0 unless $op->can('hints') and $op->hints & 0x2;    # HINT_STRICT_REFS
      next;
    }
    next if $name eq 'null';
    if ( $name eq 'gv' ) {
      my $sv = flow_opsv( $op, $values );
      unless ($sv) {
        $scan{open} ||= 'gv';
        next;
      }
      my $p = $parent->{$$op};
      my $pname = $p ? $p->name : '';
      if ( $is_args->($sv) ) {
        if ( $pname eq 'rv2av' and !( $p->flags & ( OPf_MOD | OPf_REF ) ) ) {
          push @copies, $p;
        }
        elsif ( $pname eq 'rv2av' or $pname eq 'rv2gv' ) {
          $complex = 1;
        }
        next;
      }
      my $callee = ipo_cv($sv);
      $ipo_holders{$$callee}{$$sv} = 1 if $callee and ref $sv ne 'B::GV';
      my ($user) = native_parent( $op, $parent );
      if ( $user and $user->name eq 'entersub' and $user->flags & OPf_STACKED ) {
        my ( $leaf, @args ) = ipo_args( $user, $kids );
        if ( $leaf and $$leaf == $$op ) {
          # the lexicals and globals passed as arguments
          my @lex = grep { $_ and ( $_->name eq 'padsv' or $_->name eq 'gvsv' )
                             and !( $_->private & OPpLVAL_INTRO ) }
            map { ipo_leaf( $_, $kids ) } @args;
          my $mark = $kids->{$$user}->[0];
          $mark = $kids->{$$mark}->[0] if $mark->name eq 'null';    # ex-list
          push @{ $scan{calls} }, [ $user, $callee, \@args, \@lex, $mark ] if $callee;
          next;
        }
      }
      $scan{refs}{$$callee} = 1 if $callee;
      $scan{open} ||= 'stash' if ref $sv eq 'B::GV' and $sv->NAME =~ /::\z/;
    }
    elsif ( $name eq 'aelemfast' ) {
      my $sv = flow_opsv( $op, $values );
      next unless $sv and $is_args->($sv);
      if ( $op->flags & ( OPf_MOD | OPf_REF ) or native_index($op) < 0 ) {
        $complex = 1;
      }
      else {
        push @reads, $op;
      }
    }
    elsif ( $name eq 'shift' or $name eq 'pop' ) {
      next if $op->flags & OPf_KIDS;    # of an array, as with its gv
      if   ( $name eq 'pop' ) { $complex = 1 }
      else                    { push @shifts, $op }
    }
    elsif ( $name eq 'entersub' ) {
      $complex = 1 unless $op->flags & OPf_STACKED;    # &f; with our @_
      my ($leaf) = ipo_args( $op, $kids );
      $dynamic = 1 unless $leaf and $leaf->name =~ /^(?:gv|method\w*)\z/;
    }
    elsif ( $name eq 'goto' ) {    # goto &f with our @_
      $complex = 1;
    }
    elsif ( $name eq 'multideref' ) {    # $_[0]->[1], f($_[0]), $main::{name}
      foreach my $item ( $op->aux_list($cv) ) {
        next unless ref $item eq 'B::GV' and $$item;
        $complex = 1 if $is_args->($item);
        $scan{open} ||= 'stash' if $item->NAME =~ /::\z/;
      }
    }
    elsif ( $name eq 'rv2cv' or $name eq 'rv2gv' or $name eq 'rv2hv' ) {
      my $leaf = ipo_leaf( $kids->{$$op}->[-1], $kids );
      next if $leaf and $leaf->name eq 'gv';
      if   ( $name eq 'rv2cv' ) { $scan{open} ||= 'rv2cv' }    # \&$name
      else                      { $dynamic = 1 }
    }
    elsif ( $name =~ /^method/ ) {
      $scan{method} = 1;
      if ( $name eq 'method' ) {
        $scan{open} ||= 'method';
      }
      elsif ( !$ITHREADS ) {
        my $sv = $op->can('meth_sv') ? $op->meth_sv : $op->sv;
        if ( ref $sv and $$sv and $sv->can('PV') ) { $scan{consts}{ $sv->PV } = 1 }
        else                                       { $scan{open} ||= 'method' }
      }
    }
    elsif ( $name eq 'const' ) {
      my $sv = flow_opsv( $op, $values );
      $scan{consts}{ $sv->PV } = 1
        if $sv and ref $sv ne 'B::SPECIAL' and $sv->FLAGS & SVf_POK;
    }
    elsif ( $name eq 'entereval' or $name eq 'require' or $name eq 'dofile' ) {
      $scan{open} ||= $name;
    }
    elsif ( $name eq 'sort' and $op->flags & OPf_STACKED and !( $op->flags & OPf_SPECIAL ) ) {
      my $by = $kids->{$$op}->[1];    # sort $by @list
      $by &&= ipo_leaf( $by, $kids );
      $scan{open} ||= 'sort' unless $by and $by->name eq 'const';
    }
  }
  $scan{open} ||= 'symbolic reference' if $dynamic and !$strict;
  # with ithreads the constants and method names are in the pad
  if ( $ITHREADS and $func->[3] ) {
    foreach my $sv ( $func->[3]->ARRAY ) {
      $scan{consts}{ $sv->PV } = 1
        if ref $sv and $$sv and ref $sv ne 'B::SPECIAL' and $sv->can('PV')
        and $sv->FLAGS & SVf_POK;
    }
  }

  # The reads of the arguments. @_ in scalar context is its size.
  foreach my $copy (@copies) {
    next if ( $copy->flags & OPf_WANT ) == OPf_WANT_SCALAR;
    my ( $assign, $side ) = native_parent( $copy, $parent );
    my $sides = $assign && $assign->name eq 'aassign' ? $kids->{$$assign} : [];
    my $skip  = sub {
      my $n = $_[0]->name;
      $n eq 'pushmark' or $n eq 'padrange' or ( $n eq 'null' and !( $_[0]->flags & OPf_KIDS ) );
    };
    my @right = @$sides == 2 && ${ $sides->[0] } == $$side
      ? grep { !$skip->($_) } @{ $kids->{$$side} || [] } : ();
    unless ( @right == 1 and ${ $right[0] } == $$copy ) {    # not my (...) = @_
      $complex = 1;
      last;
    }
    next if @shifts;
    my @ixs;
    my $left = $sides->[1];
    foreach my $lex ( $left->name eq 'null' ? @{ $kids->{$$left} || [] } : $left ) {
      next if $skip->($lex);
      last unless $lex->name eq 'padsv' and $lex->private & OPpLVAL_INTRO
        and !( $lex->private & $OPpPAD_STATE );
      push @ixs, $lex->targ;
      $scan{claim}{$$lex} = 1;
    }
    $scan{assign}{$$assign} = \@ixs;
  }
  # An argument is an alias of the value of the caller. It is only read by
  # the ops which do not modify their operands, and copied by an assignment.
  foreach my $read ( @reads, @shifts ) {
    my ( $user, $kid ) = native_parent( $read, $parent );
    my $n     = $user ? $user->name : '';
    my $first = $user && ${ $kids->{$$user}->[0] } == $$kid;
    next
      if $n eq 'padsv_store'
      or ( $n eq 'sassign' and $first and !( $user->private & OPpASSIGN_BACKWARDS ) )
      or ( ( $flow_result{$n} or $flow_plain{$n} )
           and !( $first and $user->flags & OPf_STACKED ) );
    $complex = 1;
    last;
  }
  # shift only in statements which are always run
  foreach my $shift (@shifts) {
    for ( my $p = $parent->{$$shift} ; $p ; $p = $parent->{$$p} ) {
      my $n = $p->name;
      next if $n eq 'null' or $n eq 'lineseq' or $n eq 'leavesub'
        or $n eq 'sassign' or $n eq 'padsv_store'
        or ( ( $flow_result{$n} or $flow_plain{$n} ) and !( $p->flags & OPf_STACKED ) );
      $complex = 1;
      last;
    }
  }
  $scan{complex} = $complex;
  if ($complex) {
    ( %{ $scan{assign} }, %{ $scan{claim} } ) = ();
  }
  elsif ( @shifts and !@reads ) {
    $scan{param}{ ${ $shifts[$_] } } = $_ for 0 .. $#shifts;
  }
  elsif ( !@shifts ) {
    $scan{param}{$$_} = native_index($_) for @reads;
  }
  # the closures and lexical subs
  my @inner = map { grep { ref $_ and $$_ and $_->isa('B::CV') } $_->ARRAY } @{ $func->[4] };
  if ( ref $func->[2] and ${ $func->[2] } and $func->[2]->can('ARRAY') ) {
    foreach my $padname ( $func->[2]->ARRAY ) {
      my $proto = ref $padname && $padname->can('PROTOCV') && $padname->PROTOCV;
      push @inner, $proto if ref $proto and $$proto;
    }
  }
  $scan{inner} = \@inner;
  return \%scan;
}

# Finds the closed subs: all their callers are known, the direct calls from
# the functions which may run. Returns the functions with such a call, and
# the closed subs.
sub ipo_analysis {
  my @funcs = @_;
  my %func = map { ( ${ $_->[0] } => $_ ) } grep { $_->[5] } @funcs;
  # the references to a sub in the constants of the pads
  foreach my $func (@funcs) {
    foreach my $pad ( @{ $func->[4] } ) {
      foreach my $sv ( $pad->ARRAY ) {
        next unless ref $sv and $$sv and ref $sv ne 'B::SPECIAL' and $sv->FLAGS & SVf_ROK;
        my $cv = $sv->RV;
        $ipo_holders{$$cv}{$$sv} = 1 if ref $cv and $$cv and $cv->isa('B::CV');
      }
    }
  }
  # The named subs. Perl calls the ones in upper case by itself, and the
  # overloaded operators by their name.
  # The packages of the compiler itself are only used, if the program
  # references them.
  my ( %name, %pkg, %byname, @todo, %open, @implicit );
  foreach my $func (@funcs) {
    my $cv = $func->[0];
    next unless $func{$$cv};
    my ( $name, $pkg ) = ipo_name($cv) or next;
    no strict 'refs';
    my $implicit = $name =~ /^[A-Z][A-Z0-9_]*\z/ || exists ${"$pkg\::"}{'(('};
    $name{$$cv} = $pkg eq 'main' ? $name : "$pkg\::$name";
    $pkg{$$cv}  = $pkg;
    push @{ $byname{$_} }, $cv for $name, "$pkg\::$name", "::$name";
    next unless $implicit;
    $open{$$cv} = 1;
    if   ( $B::C::all_bc_deps{$pkg} ) { push @implicit, $cv }
    else                              { push @todo,     $cv }
  }
  unshift @todo, $funcs[0]->[0];    # main
  my ( %reach, %scan, %consts, %used, $method, $why );
  # the signal handlers set by their name at compile-time
  $consts{$_} = 1 for grep { defined $_ and !ref $_ } values %SIG;
  while (1) {
    while ( my $cv = shift @todo ) {
      my $func = $func{$$cv} or next;
      next if $reach{$$cv}++;
      $used{ $pkg{$$cv} } = 1 if $pkg{$$cv};
      my $scan = $scan{$$cv} = ipo_scan($func);
      if ( $scan->{open} ) {
        $why = sprintf( "%s in %s", $scan->{open}, $name{$$cv} || 'main or a closure' );
        last;
      }
      $method ||= $scan->{method};
      $consts{$_} = 1 for keys %{ $scan->{consts} };
      $open{$_} = 1 for keys %{ $scan->{refs} };
      push @todo, map( { $_->[1] } @{ $scan->{calls} } ), @{ $scan->{inner} },
        map { $func{$_} ? $func{$_}->[0] : () } keys %{ $scan->{refs} };
    }
    $why ||= '->can' if $method and $consts{can};
    last if $why;
    # called by a name in a string or as method
    foreach my $name ( sort keys %consts ) {
      foreach my $cv ( @{ delete $byname{$name} || [] } ) {
        $open{$$cv} = 1;
        push @todo, $cv unless $reach{$$cv};
      }
    }
    # the used packages, with their base classes
    my %isa;
    my @isa = ( keys %used, grep { /^\w+(?:::\w+)*\z/ } keys %consts );
    while ( defined( my $pkg = shift @isa ) ) {
      next if $isa{$pkg}++;
      my $stash = \%main::;    # does not create the globs of a string
      foreach my $part ( split /::/, $pkg ) {
        my $glob = $stash && \$stash->{"$part\::"};
        $stash = $glob && ref $glob eq 'GLOB' ? *{$glob}{HASH} : undef;
      }
      my $glob = $stash && exists $stash->{ISA} && \$stash->{ISA};
      push @isa, @{ *{$glob}{ARRAY} || [] } if $glob and ref $glob eq 'GLOB';
    }
    push @todo, grep { !$reach{$$_} and $isa{ $pkg{$$_} } } @implicit;
    last unless @todo;
  }
  if ($why) {
    debug "no closed subs: $why\n" if $debug{types};
    return;
  }

  my $lvalue = eval { B::CVf_LVALUE() } || 0;
  foreach my $func (@funcs) {
    my $cv = $func->[0];
    next unless $reach{$$cv} and $name{$$cv} and !$open{$$cv};
    next
      if $func->[1]->name ne 'leavesub'
      or $cv->CvFLAGS & $lvalue
      or $cv->REFCNT != keys %{ $ipo_holders{$$cv} || {} };
    my $scan = $scan{$$cv};
    my $nparams = 0;
    foreach my $n ( map( { $_ + 1 } values %{ $scan->{param} } ),
                    map { scalar @$_ } values %{ $scan->{assign} } ) {
      $nparams = $n if $n > $nparams;
    }
    $ipo{$$cv} = { name => $name{$$cv}, params => [], rest => 9**9**9, min => 9**9**9,
                   ret => B::CC::TypeSet->new('ret'), reads => !$scan->{complex},
                   nparams => $nparams };
    %ipo_param  = ( %ipo_param,  %{ $scan->{param} } );
    %ipo_assign = ( %ipo_assign, %{ $scan->{assign} } );
    %ipo_claim  = ( %ipo_claim,  %{ $scan->{claim} } );
  }
  my @solve;
  foreach my $func (@funcs) {
    my $cv   = $func->[0];
    my $scan = $scan{$$cv} or next;
    foreach my $call ( @{ $scan->{calls} } ) {
      my ( $op, $callee, $args, $lex, $mark ) = @$call;
      my $closed = $ipo{$$callee} or next;
      $ipo_call{$$op} = [ $closed, $args ];
      $ipo_mark{$$op} = [ $mark, $op ] if $mark and $mark->name eq 'pushmark';
      if ( $closed->{reads} ) {
        $ipo_arg{$$_} = 1 for @$lex;
      }
      push @{ $ipo_calls{$$cv} },   $closed;
      push @{ $ipo_callops{$$cv} }, $op;
    }
    push @solve, $func if $ipo{$$cv} or $ipo_calls{$$cv};
  }
  return @solve;
}

# The types of an argument of a closed sub. With less arguments at a call
# it is undef.
sub ipo_param_types {
  my ( $sub, $arg ) = @_;
  return (FT_ANY) if $arg >= $sub->{rest};
  my $set   = $sub->{params}->[$arg];
  my @types = $set ? $set->members : ();
  push @types, FT_UNDEF if $arg >= $sub->{min};
  return @types;
}

# The C types of the arguments of a call which the sub reads, if they are
# all numbers, with their types
sub ipo_signature {
  my ( $sub, $args ) = @_;
  my $n = $sub->{nparams};
  return unless $sub->{reads} and @$args >= $n;
  my ( @ctypes, @sets );
  foreach my $arg (@$args) {
    my $value = flow_leaf($arg);
    return
      unless $value and $flow_scalar{ $value->name }
      and !( $value->name eq 'padsv' and $value->private & OPpLVAL_INTRO );
    next if @sets >= $n;
    my @types = flow_ts($arg)->members;
    push @sets, \@types;
    push @ctypes, direct_ctype(@types) || return;
  }
  return ( join( ",", @ctypes ), \@sets );
}

# The variant of a closed sub for the calls with arguments of these C types.
# Its parameters have the types of the arguments of these calls only, and it
# has its own return types.
sub ipo_variant {
  my ( $sub, $sig, $sets, $create ) = @_;
  my $variant = $sub->{variants}->{$sig};
  return $variant unless $create;
  unless ($variant) {
    $variant = $sub->{variants}->{$sig} = {
      name => $sub->{name}, of => $sub, sig => $sig, nparams => $sub->{nparams},
      reads => 1, rest => 9**9**9, min => 9**9**9,
      params => [ map { B::CC::TypeSet->new('param') } 1 .. $sub->{nparams} ],
      ret    => B::CC::TypeSet->new('ret') };
    $variant->{ret}->insert(FT_ANY) if $sub->{failed};
    $flow_again = $native_changed = 1;
  }
  for my $i ( 0 .. $#$sets ) {
    foreach my $type ( @{ $sets->[$i] } ) {
      $flow_again = $native_changed = 1 if $variant->{params}->[$i]->insert($type);
    }
  }
  return $variant;
}

# A direct call of a closed sub: Its parameters get the types of the
# arguments which are a single scalar. A list has an unknown number of
# values. The value of the call has the types of its return values, with
# numbers as arguments the ones of the variant of the sub for their C types.
sub ipo_call {
  my ( $op, $sub, $args ) = @_;
  my ( $changed, $list );
  my $count = 0;
  foreach my $arg (@$args) {
    my $value = $arg;
    while ( $value->name eq 'null' ) {
      my @real = flow_real_kids($value);
      last unless @real == 1;
      $value = $real[0];
    }
    unless ( $flow_scalar{ $value->name }
             and !( $value->name eq 'padsv' and $value->private & OPpLVAL_INTRO ) ) {
      $list = 1;
      last;
    }
    my @types = flow_ts($arg)->members;
    if ( $count < $sub->{rest} ) {
      my $set = $sub->{params}->[$count] ||= B::CC::TypeSet->new('param');
      foreach my $type (@types) {
        last if $set->has(FT_ANY);
        $changed = 1 if $set->insert($type);
      }
    }
    # for the direct calls with an argument in a SV
    $ipo_argtype{$$arg} = $ipo_argtype{$$value} = direct_ctype(@types) unless $ipo_variant;
    $count++;
  }
  my $limit = $list ? 'rest' : 'min';
  if ( $count < $sub->{$limit} ) {
    $sub->{$limit} = $count;
    $changed = 1;
  }
  $flow_again = $native_changed = 1 if $changed;
  # not from a function with unknown types
  my $variant;
  unless ( $ipo_failed{$$flow_curcv} ) {
    my ( $sig, $sets ) = ipo_signature( $sub, $args );
    $variant = ipo_variant( $sub, $sig, $sets, 1 ) if defined $sig;
  }
  $ipo_variant_of{$$op} = $variant unless $ipo_variant;
  flow_result( $op,
    ( $op->flags & OPf_WANT ) == OPf_WANT_SCALAR
    ? ( $variant || $sub )->{ret}->members
    : FT_ANY );
}

# The types of the value of the last statement of a sub, or of a return, in
# scalar context
sub ipo_value {
  my $op   = shift;
  my $name = $op->name;
  my @kids = @{ $flow_kids{$$op} || [] };
  if ( $name eq 'null' ) {
    @kids = flow_real_kids($op);
    return @kids == 1 ? ipo_value( $kids[0] ) : (FT_ANY);
  }
  if ( $name eq 'leavesub' or $name eq 'lineseq' or $name eq 'leave' or $name eq 'scope' ) {
    my $last = $kids[-1];
    return $last && ref $last ne 'B::COP' ? ipo_value($last) : (FT_ANY);
  }
  if ( $name eq 'return' ) {
    shift @kids if @kids and $kids[0]->name eq 'pushmark';
    return !@kids ? (FT_UNDEF) : @kids == 1 ? ipo_value( $kids[0] ) : (FT_ANY);
  }
  if ( $name eq 'cond_expr' ) {
    return @kids == 3 ? map( { ipo_value($_) } @kids[ 1, 2 ] ) : (FT_ANY);
  }
  if ( $name eq 'and' or $name eq 'or' or $name eq 'dor' ) {
    return @kids == 2 ? ( flow_ts( $kids[0] )->members, ipo_value( $kids[1] ) ) : (FT_ANY);
  }
  # a tail call, in the context of our caller
  return $ipo_call{$$op}->[0]->{ret}->members if $name eq 'entersub' and $ipo_call{$$op};
  return $flow_scalar{$name} ? flow_ts($op)->members : (FT_ANY);
}

sub ipo_return {
  my $root = shift;
  my $ret  = $ipo_self->{ret};
  foreach my $type ( ipo_value($root), map { ipo_value($_) } grep { $_->name eq 'return' } @flow_ops ) {
    last if $ret->has(FT_ANY);
    $flow_again = $native_changed = 1 if $ret->insert($type);
  }
}

# A function whose types are not known: Unknown are the arguments of its
# calls, and its return value.
sub ipo_fail {
  my $cv = shift;
  foreach my $sub ( @{ $ipo_calls{$$cv} || [] } ) {
    next unless $sub->{rest};
    $sub->{rest}    = 0;
    $native_changed = 1;
  }
  $native_changed = 1 unless $ipo_failed{$$cv}++;
  delete $ipo_variant_of{$$_} for @{ $ipo_callops{$$cv} || [] };
  my $self = $ipo{$$cv} or return;
  $self->{failed} = 1;
  foreach my $sub ( $self, values %{ $self->{variants} || {} } ) {
    $native_changed = 1 if $sub->{ret}->insert(FT_ANY);
  }
}

=head2 direct_analysis

With B<-ftype-infer> a closed sub, see L</ipo_analysis>, which only computes
numbers is also compiled to a plain C function, with its arguments, its
return value and its lexicals as C variables: C<IV> for the type C<int>,
C<NV> for C<num>. Each variant of the sub is its own C function, with the
C types of its arguments in its name, if there are several:

    static NV direct1_advance(pTHX_ NV a0);
    static NV direct2_eval_A(pTHX_ IV a0, IV a1);
    static NV direct3_fib_IV(pTHX_ IV a0);
    static NV direct4_fib_NV(pTHX_ NV a0);

Its calls are compiled to calls of this C function, without the perl
stack, without a sub context, and without a write-back of the C variables
of the caller. Stalin calls all its procedures like this. The variant

=over

=item is called with at least the arguments the sub reads, which are all
numbers, never with a list, and returns a number,

=item has only lexicals which hold numbers, or which are declared but not
used,

=item computes with constants, its lexicals and arguments, elements of
native arrays, C<+>, C<->, C<*>, C</>, C<**>, C<%> of integers, the integer
ops of C<use integer>, C<sqrt>, the negation, C<++> and C<-->, the numeric
comparisons, C<!>, C<&&>, C<||>, C<?:>, assignments of these, C<$#xs>, the
size of a native array, C<push> and list assignments to one, also to its
own lexical arrays, and calls of such subs, also of itself: the recursive
subs are C functions too,

=item has only these statements: expressions, C<my> declarations, C<if>,
C<unless>, C<elsif>, C<else>, C<while>, C<until>, the C<for (;;)> loop,
C<for my $i ($from .. $to)> over a range of numbers, C<next> and C<last>
without a label, and C<return> with one value.

=back

The errors of perl are kept, with the line of their statement: the
integer division by zero, the modulus zero, the square root of a negative
number and a range outside of the integers. C</> by zero is infinite, as
with every C</> inlined by B::CC. A number is computed as in perl, as
C<NV> or as C<IV>, with the integer overflow of C<use integer>. But
integers beyond 2**53 in a lexical typed C<num> lose their precision, as
with every lexical typed by B<-ftype-infer>.

An element of a native array with an index which is not proven to be in
the array is checked as described in L</native_analysis>, but not with
C<$_> as index. A call in a direct sub with another call as argument is
not direct: a call returns a list there.

A recursive direct sub recurses on the C stack, as every sub compiled by
B::CC, which calls the C function of a sub from the C function of its
caller. Perl keeps its sub contexts on the heap. With the default stack of
8 MB on Linux a small sub overflows the C stack at about 130000 nested
calls, as a direct sub and as any other compiled sub.

The arguments of a direct call are numeric constants, typed lexicals,
elements of native arrays which are proven to be in the array, C<+>, C<->,
C<*>, C</> of them, and every other lexical or C<$_> which holds a number.
Any other call uses the sub compiled as every other sub. C<-Dy> prints
the variants and their C functions, or why a variant is none.

=cut

# The C functions of the ops of a direct sub which are not a C operator
my %direct_helper;
sub direct_helpers {
  my $c = '';
  $c .= <<'EOT' if $direct_helper{pow};

/* pp_pow of two integers: 0 with the NV *nv, 1 with the IV *iv, 2 with it as UV */
static int
direct_ipow(IV left, IV right, IV *iv, NV *nv)
{
    volatile NV nright = (NV)right;	/* pow at run-time */
    UV power = (UV)right;
    const bool baseuok = left >= 0;
    const UV baseuv = baseuok ? (UV)left : (UV)0 - (UV)left;

    if (right < 0) {
	*nv = Perl_pow((NV)left, nright);
	return 0;
    }
    if (!(baseuv & (baseuv - 1))) {	/* a power of 2 */
	NV result = 1.0;
	NV base = baseuok ? (NV)baseuv : -(NV)baseuv;
	if (power & 1)
	    result *= base;
	while (power >>= 1) {
	    base *= base;
	    if (power & 1)
		result *= base;
	}
	*nv = result;
	return 0;
    } else {
	unsigned int highbit = 8 * sizeof(UV);
	unsigned int diff = 8 * sizeof(UV);
	while (diff >>= 1) {
	    highbit -= diff;
	    if (baseuv >> highbit)
		highbit += diff;
	}
	if (power * highbit <= 8 * sizeof(UV)) {	/* fits in a UV */
	    UV result = 1;
	    UV base = baseuv;
	    const bool odd_power = cBOOL(power & 1);
	    if (odd_power)
		result *= base;
	    while (power >>= 1) {
		base *= base;
		if (power & 1)
		    result *= base;
	    }
	    if (baseuok || !odd_power) {
		*iv = (IV)result;
		return result <= (UV)IV_MAX ? 1 : 2;
	    }
	    if (result <= (UV)IV_MAX) {
		*iv = -(IV)result;
		return 1;
	    }
	    if (result == (UV)IV_MIN) {
		*iv = IV_MIN;
		return 1;
	    }
	    *nv = -(NV)result;
	    return 0;
	}
    }
    *nv = Perl_pow((NV)left, nright);
    return 0;
}

__attribute__unused__ static NV
direct_pow_nv(IV left, IV right)
{
    IV iv = 0;
    NV nv = 0.0;
    switch (direct_ipow(left, right, &iv, &nv)) {
    case 1: return (NV)iv;
    case 2: return (NV)(UV)iv;
    }
    return nv;
}

/* as SvIV of it */
__attribute__unused__ static IV
direct_pow_iv(IV left, IV right)
{
    IV iv = 0;
    NV nv = 0.0;
    return direct_ipow(left, right, &iv, &nv) ? iv : I_V(nv);
}

/* pp_pow of two numbers: the integers which a NV preserves as above */
__attribute__unused__ static NV
direct_pow(NV left, NV right)
{
    volatile NV nright = right;
    if (left > -9007199254740992.0 && left < 9007199254740992.0 && left == (NV)(IV)left
        && right > -9007199254740992.0 && right < 9007199254740992.0 && right == (NV)(IV)right)
	return direct_pow_nv((IV)left, (IV)right);
    return Perl_pow(left, nright);
}
EOT
  $c .= <<'EOT' if $direct_helper{mod};

/* pp_modulo of two integers, right is not 0: with the sign of right */
static IV
direct_mod(IV left, IV right)
{
    const bool left_neg = left < 0;
    const bool right_neg = right < 0;
    const UV l = left_neg ? (UV)0 - (UV)left : (UV)left;
    const UV r = right_neg ? (UV)0 - (UV)right : (UV)right;
    UV ans = l % r;
    if ((left_neg != right_neg) && ans)
	ans = r - ans;
    return right_neg ? (IV)((UV)0 - ans) : (IV)ans;
}
EOT
  return $c;
}

# The C type of the values of a type set: IV for integers only
sub direct_ctype {
  my @members = @_;
  return '' if !@members or grep { $_ != FT_INT and $_ != FT_NUM } @members;
  return grep( { $_ == FT_NUM } @members ) ? 'NV' : 'IV';
}

# The C expressions of a value [ expression, C type, constant ], converted
# as SvNV, SvIV and SvTRUE do. The C type bool is the result of a comparison.
sub direct_nv {
  my $v = shift;
  return $v->[1] eq 'NV' ? $v->[0] : "((NV)$v->[0])";
}

sub direct_iv {
  my $v = shift;
  return $v->[1] eq 'IV' ? $v->[0] : $v->[1] eq 'NV' ? "I_V($v->[0])" : "((IV)$v->[0])";
}

sub direct_bool {
  my $v = shift;
  return $v->[1] eq 'bool' ? $v->[0] : $v->[1] eq 'IV' ? "($v->[0] != 0)" : "($v->[0] != 0.0)";
}

sub direct_as {
  my ( $v, $ctype ) = @_;
  return $ctype eq 'IV' ? direct_iv($v) : $ctype eq 'NV' ? direct_nv($v) : direct_bool($v);
}

sub direct_literal {
  my ( $ctype, $value ) = @_;
  if ( $ctype eq 'IV' ) {
    my $c = sprintf( "%d", $value );
    return [ $c =~ /^-/ ? "($c)" : $c, 'IV', $value ];
  }
  my $c = sprintf( "%.17g", $value );
  die "const $c\n" unless $c =~ /^-?[0-9.]+(?:e[-+]?[0-9]+)?\z/;
  $c .= ".0" if $c =~ /^-?[0-9]+\z/;
  return [ "($c)", 'NV', $value ];
}

sub direct_line {
  my ( $c, @lines ) = @_;
  push @{ $c->{lines} }, map { ( "\t" x $c->{indent} ) . $_ } @lines;
}

# An error of perl, with the line of its statement. $croak are the arguments
# of Perl_croak.
sub direct_die {
  my ( $c, $cond, $croak ) = @_;
  push @{ $c->{lines} }, [ "\t" x $c->{indent}, $c->{cop}, $cond, $croak ];
  $c->{dies} = 1;
}

# A new C variable
sub direct_var {
  my ( $c, $ctype ) = @_;
  my $var = lc( substr( $ctype, 0, 1 ) ) . ++$c->{tmps};
  push @{ $c->{vars}->{$ctype} }, $var;
  return $var;
}

# The C variable of a lexical of a direct sub
sub direct_local {
  my ( $ix, $c ) = @_;
  unless ( $c->{locals}->{$ix} ) {
    my ( $pv, $outer ) = flow_padname( $c->{names}->[$ix] );
    my $var   = $flow_var[$ix];
    my $ctype = direct_ctype( $var ? $var->members : () );
    my $sv    = $flow_padsv[$ix];
    die "lexical " . ( defined $pv ? $pv : $ix ) . "\n"
      unless defined $pv and $pv =~ /^\$/ and !$outer and $ctype
      and ref $sv and $$sv and ref $sv ne 'B::SPECIAL' and $sv->REFCNT == 1
      and !( $sv->FLAGS & ( SVs_GMG | SVs_SMG | SVs_RMG ) );
    $c->{locals}->{$ix} = [ "d$ix", $ctype ];
    push @{ $c->{vars}->{$ctype} }, "d$ix";
  }
  return $c->{locals}->{$ix};
}

# A new C variable for a value. All values are computed in the order of
# perl, the lexicals and elements are read when they are used, as aliases.
sub direct_tmp {
  my ( $c, $ctype, $expr, $op ) = @_;
  # $x = $a + $b stores into the lexical as its target, OPpTARGET_MY
  my $ix = $op && $op->targ;
  if ( $ix and $ix <= $#flow_padsv and defined( ( flow_padname( $c->{names}->[$ix] ) )[0] ) ) {
    return direct_store( direct_local( $ix, $c ), [ $expr, $ctype ], $c );
  }
  my $var = direct_var( $c, $ctype );
  direct_line( $c, "$var = $expr;" );
  return [ $var, $ctype ];
}

# my $x; of a typed lexical, or of one which is not used
sub direct_intro {
  my ( $ix, $c ) = @_;
  my $av = $flow_padsv[$ix];
  if ( ref $av eq 'B::AV' and $$av ) {    # my @a; of a native array of this sub
    my $n = $native{$$av};
    die "array\n" unless $n and $n->{type} and $n->{local};
    return direct_array_intro( $n, $c );
  }
  my @users = grep {
    $_->name ne 'padrange'
      and !( $_->name eq 'padsv' and $_->private & OPpLVAL_INTRO
             and ( $_->flags & OPf_WANT ) == OPf_WANT_VOID )
  } @{ $flow_users[$ix] || [] };
  direct_local( $ix, $c ) if @users;
}

# The declaration of a native array which is local to the sub: a new empty
# array. The SV with its elements is freed when the direct sub returns,
# and is used again for the next declaration.
sub direct_array_intro {
  my ( $n, $c ) = @_;
  my $sym = $n->{sym};
  die "array of another sub\n" unless $c->{enter} and $n->{owner} == $c->{cv};
  push @{ $c->{vars}->{SV} }, "*${sym}_sv", $n->{holes} ? "*${sym}_usv" : ()
    unless $c->{arrays}->{$sym}++;
  direct_line( $c,
    "if (${sym}_sv) SvIV_set(${sym}_sv, 0); else ${sym}_sv = cc_native_new(aTHX_ 8 * sizeof($n->{type}));",
    $n->{holes} ? "if (!${sym}_usv) ${sym}_usv = cc_native_new(aTHX_ 8);" : () );
}

# A value in a new C variable of the element type of a native array
sub direct_element_value {
  my ( $op, $n, $c ) = @_;
  my $value = direct_expr( $op, $c );
  my $var   = direct_var( $c, $n->{type} );
  direct_line( $c, "$var = " . direct_as( $value, $n->{type} ) . ";" );
  return $var;
}

# The C lvalue of a lexical or of an element of a native array:
# [ lvalue, its C type ]
sub direct_lvalue {
  my ( $op, $c, $intro ) = @_;
  $op = flow_leaf($op) or die "lvalue\n";
  my $name = $op->name;
  if ( $name eq 'padsv' ) {
    my $private = $op->private;
    die "lvalue padsv\n"
      if $private & $OPpPAD_STATE or ( $private & OPpLVAL_INTRO and !$intro );
    return direct_local( $op->targ, $c );
  }
  if ( my $r = $native_op{$$op} ) {
    die "$name\n" unless $r->{role} eq 'elem' and $r->{n}->{type};
    return direct_elem( $op, $r, $c );
  }
  die "lvalue $name\n";
}

# The C lvalue or value of an element of a native array. An index which is
# not proven to be in the array is checked as in native_object. A value
# outside of the array is undef, here the 0 of all numeric ops. Its type
# keeps it from all others.
sub direct_elem {
  my ( $op, $r, $c ) = @_;
  my $n = $r->{n};
  my ( $type, $sym ) = ( $n->{type}, $n->{sym} );
  my ( $kind, $arg ) = @{ $r->{index} };
  my $index = $kind eq 'const' ? $arg
            : $kind eq 'padsv' ? direct_iv( direct_local( $arg, $c ) )
            : $kind eq 'stack' ? direct_iv( direct_expr( $flow_kids{$$op}->[1], $c ) )
            :                    die "index \$_\n";
  my $defines = $r->{lvalue} && $n->{holes};    # an undefined element
  return [ "$sym\[$index]", $type ] if $r->{proven} and !$defines and $index =~ /^\d+\z/;
  my $ix = direct_var( $c, 'IV' );
  direct_line( $c, "$ix = $index;" );
  unless ( $r->{proven} ) {
    my $size = native_size($n);
    direct_line( $c, "if ($ix < 0) $ix += $size;" );
    unless ( $r->{lvalue} ) {
      # an undefined element is 0 too
      my $ok = direct_var( $c, 'bool' );
      direct_line( $c, "$ok = ($ix >= 0 && $ix < $size);" );
      return [ "($ok ? $sym\[$ix] : 0)", $type ];
    }
    direct_die( $c, "$ix < 0", "PL_no_aelem, (int)($ix - $size)" );
    direct_line( $c, "if ($ix >= $size) " . native_grow( $n, "$ix + 1" ) );
  }
  direct_line( $c, "${sym}_u[$ix] = 0;" ) if $defines;
  return [ "$sym\[$ix]", $type ];
}

# The value of an assignment is its lvalue
sub direct_store {
  my ( $lvalue, $v, $c ) = @_;
  die "store of a num into an int\n" if $lvalue->[1] eq 'IV' and $v->[1] eq 'NV';
  direct_line( $c, "$lvalue->[0] = " . direct_as( $v, $lvalue->[1] ) . ";" );
  return $lvalue;
}

# If an op or its kids assign to a lexical or to an element
sub direct_writes {
  my @todo = (shift);
  while ( my $op = pop @todo ) {
    my $name = $op->name;
    return 1
      if $name =~ /^(?:sassign|padsv_store|aelemfastlex_store|entersub)\z/
      or $flow_incdec{$name}
      or ( $flow_assignop{$name} and $op->flags & OPf_STACKED );
    push @todo, @{ $flow_kids{$$op} || [] };
  }
  return 0;
}

# A logical op has one of its operands as value, in C a copy of it. No
# operand which is evaluated after it may then assign to it.
sub direct_copied {
  my $kid = shift;
  return if ( $kid->flags & OPf_WANT ) == OPf_WANT_VOID;
  while ( my $parent = $flow_parent{$$kid} ) {
    return if $flow_stmt{ $parent->name } or $flow_logop{ $parent->name };
    my $after = 0;
    foreach my $sibling ( @{ $flow_kids{$$parent} } ) {
      die "value of a logical op\n" if $after and direct_writes($sibling);
      $after = 1 if $$sibling == $$kid;
    }
    return if $parent->name ne 'null';
    $kid = $parent;
  }
}

my %direct_cmp = ( lt => '<', gt => '>', le => '<=', ge => '>=', eq => '==', ne => '!=' );

# The C expression of an arithmetic op of two values, as its pp function
# computes it
sub direct_binop {
  my ( $name, $l, $r, $c, $want ) = @_;
  my $nonzero = defined $r->[2] && $r->[2] != 0;
  if ( $name eq 'add' or $name eq 'subtract' or $name eq 'multiply' ) {
    my $operator = { add => '+', subtract => '-', multiply => '*' }->{$name};
    return [ sprintf( "%s %s %s", direct_nv($l), $operator, direct_nv($r) ), 'NV' ];
  }
  if ( $name eq 'divide' ) {
    # As the inlined / of B::CC with no error for 0: the same sub called by
    # any other call has the same result. The check costs 45% with nbody.
    return [ sprintf( "%s / %s", direct_nv($l), direct_nv($r) ), 'NV' ];
  }
  if ( $name eq 'pow' and !( $l->[1] eq 'IV' and $r->[1] eq 'IV' ) ) {
    $direct_helper{pow} = 1;
    return [ sprintf( "direct_pow(%s, %s)", direct_nv($l), direct_nv($r) ), 'NV' ];
  }
  # the integer ops
  die "$name of a num\n" if $name eq 'modulo' and ( $l->[1] ne 'IV' or $r->[1] ne 'IV' );
  my ( $left, $right ) = ( direct_iv($l), direct_iv($r) );
  if ( $name eq 'pow' or $name eq 'i_pow' ) {
    $direct_helper{pow} = 1;
    return $want && $want eq 'IV'
      ? [ "direct_pow_iv($left, $right)", 'IV' ]
      : [ "direct_pow_nv($left, $right)", 'NV' ];
  }
  if ( $name eq 'i_add' or $name eq 'i_subtract' or $name eq 'i_multiply' ) {
    my $operator = { i_add => '+', i_subtract => '-', i_multiply => '*' }->{$name};
    return [ "(IV)((UV)$left $operator (UV)$right)", 'IV' ];
  }
  if ( $name eq 'i_divide' ) {
    direct_die( $c, "$right == 0", '"Illegal division by zero"' ) unless $nonzero;
    return [ "($right == -1 ? (IV)(0 - (UV)$left) : $left / $right)", 'IV' ];
  }
  direct_die( $c, "$right == 0", '"Illegal modulus zero"' ) unless $nonzero;
  if ( $name eq 'i_modulo' ) {
    return [ "($right == -1 ? 0 : $left % $right)", 'IV' ];
  }
  $direct_helper{mod} = 1;
  return [ "direct_mod($left, $right)", 'IV' ];    # modulo
}

# The value of an op: [ C expression, C type ]. Dies with an op which is
# not computed in C.
sub direct_expr {
  my ( $op, $c, $want ) = @_;
  my $name = $op->name;
  my $kids = $flow_kids{$$op} || [];
  if ( $name eq 'null' or $name eq 'lineseq' or $name eq 'scope' ) {
    my @real = grep { ref $_ ne 'B::COP' } flow_real_kids($op);
    die "$name\n" unless @real == 1;
    return direct_expr( $real[0], $c, $want );
  }
  if ( $name eq 'const' ) {
    my $type = flow_const($op);
    die "const\n" unless $type == FT_INT or $type == FT_NUM;
    my $sv = $op->sv;
    $sv = $flow_padsv[ $op->targ ] unless $$sv;
    return $type == FT_INT
      ? direct_literal( 'IV', $sv->int_value )
      : direct_literal( 'NV', $sv->NV );
  }
  if ( defined $ipo_param{$$op} ) {
    return [ "a" . $ipo_param{$$op}, $c->{ptypes}->[ $ipo_param{$$op} ] ];
  }
  if ( my $r = $name ne 'aelemfastlex_store' && $native_op{$$op} ) {
    my $n = $r->{n};
    die "$name\n" unless $n->{type};
    # an operand, or an argument of a direct sub, which is passed by value
    return direct_elem( $op, $r, $c ) if $r->{role} eq 'elem';
    return direct_tmp( $c, 'IV', native_size($n) . ( $r->{role} eq 'len' ? " - 1" : "" ) )
      if $r->{role} eq 'len' or $r->{role} eq 'count';
    if ( $r->{role} eq 'push' ) {    # push @a, scalars: all values, then the stores
      my $sym  = $n->{sym};
      my @vals = map { direct_element_value( $_, $n, $c ) } @$kids[ @$kids - $r->{count} .. $#$kids ];
      my $base = direct_var( $c, 'IV' );
      direct_line( $c, "$base = ${sym}_n;", native_grow( $n, "$base + " . @vals ),
        map { ( "$sym\[$base + $_] = $vals[$_];", $n->{holes} ? "${sym}_u[$base + $_] = 0;" : () ) }
          0 .. $#vals );
      return direct_tmp( $c, 'IV', "${sym}_n" );
    }
    die "$name\n";
  }
  if ( $name eq 'padsv' ) {
    die "$name declaration\n" if $op->private & OPpLVAL_INTRO;
    return direct_lvalue( $op, $c );
  }
  if ( $name =~ /^(?:i_)?(?:add|subtract|multiply|divide|modulo|pow)\z/ and @$kids == 2 ) {
    if ( $op->flags & OPf_STACKED ) {
      my $lvalue = direct_lvalue( $kids->[0], $c );
      my $right  = direct_expr( $kids->[1], $c );
      return direct_store( $lvalue, direct_binop( $name, $lvalue, $right, $c, $lvalue->[1] ), $c );
    }
    my $int   = $name =~ /^i_/ ? 'IV' : undef;
    my $left  = direct_expr( $kids->[0], $c, $int );
    my $right = direct_expr( $kids->[1], $c, $int );
    my $value = direct_binop( $name, $left, $right, $c, $want );
    return direct_tmp( $c, $value->[1], $value->[0], $op );
  }
  if ( $name =~ /^(i_)?(lt|gt|le|ge|eq|ne)\z/ and @$kids == 2 ) {
    my ( $int, $cmp ) = ( $1, $direct_cmp{$2} );
    my $left  = direct_expr( $kids->[0], $c, $int && 'IV' );
    my $right = direct_expr( $kids->[1], $c, $int && 'IV' );
    my $conv  = $int || ( $left->[1] eq 'IV' and $right->[1] eq 'IV' ) ? \&direct_iv : \&direct_nv;
    return direct_tmp( $c, 'bool', sprintf( "(%s %s %s)", $conv->($left), $cmp, $conv->($right) ) );
  }
  if ( ( $name eq 'ncmp' or $name eq 'i_ncmp' ) and @$kids == 2 ) {
    my $left  = direct_expr( $kids->[0], $c, 'IV' );
    my $right = direct_expr( $kids->[1], $c, 'IV' );
    # <=> of a nan is undef
    die "$name of a num\n" if $name eq 'ncmp' and ( $left->[1] ne 'IV' or $right->[1] ne 'IV' );
    my ( $l, $r ) = ( direct_iv($left), direct_iv($right) );
    return direct_tmp( $c, 'IV', "(($l > $r) - ($l < $r))", $op );
  }
  if ( $name eq 'not' and @$kids == 1 ) {
    return direct_tmp( $c, 'bool', "!" . direct_bool( direct_expr( $kids->[0], $c ) ) );
  }
  if ( ( $name eq 'negate' or $name eq 'i_negate' ) and @$kids == 1 ) {
    my $value = direct_expr( $kids->[0], $c, $name eq 'i_negate' ? 'IV' : $want );
    if ( $name eq 'i_negate' or $value->[1] eq 'IV' ) {
      return direct_tmp( $c, 'IV', "(IV)(0 - (UV)" . direct_iv($value) . ")", $op );
    }
    # - of the integer 0 is 0, not -0.0
    my @types = flow_ts( $kids->[0] )->members;
    die "negate\n" unless @types == 1 and $types[0] == FT_NUM;
    return direct_tmp( $c, 'NV', "-" . direct_nv($value), $op );
  }
  if ( $name eq 'sqrt' and @$kids == 1 ) {
    my $arg = direct_tmp( $c, 'NV', direct_nv( direct_expr( $kids->[0], $c ) ) )->[0];
    direct_die( $c, "$arg < 0.0", "\"Can't take %s of %\" NVgf, \"sqrt\", $arg" );
    return direct_tmp( $c, 'NV', "Perl_sqrt($arg)", $op );
  }
  if ( $flow_incdec{$name} and @$kids == 1 ) {
    my $lvalue = direct_lvalue( $kids->[0], $c );
    my $old;
    if ( $name =~ /post/ and ( $op->flags & OPf_WANT ) != OPf_WANT_VOID ) {
      $old = [ direct_var( $c, $lvalue->[1] ), $lvalue->[1] ];
      direct_line( $c, "$old->[0] = $lvalue->[0];" );
    }
    my $operator = $name =~ /inc/ ? '+' : '-';
    direct_line( $c, $lvalue->[1] eq 'IV'
      ? "$lvalue->[0] = (IV)((UV)$lvalue->[0] $operator 1);"
      : "$lvalue->[0] $operator= 1.0;" );
    return $old || $lvalue;
  }
  if ( $flow_logop{$name} and @$kids == ( $name eq 'cond_expr' ? 3 : 2 ) ) {
    direct_copied($op);
    my @operands = @$kids;
    my $first = direct_expr( shift @operands, $c, $name eq 'cond_expr' ? undef : $want );
    die "$name\n" if $name eq 'dor';
    # the branches with their own lines
    my ( @values, @lines );
    foreach my $branch (@operands) {
      my $outer = $c->{lines};
      $c->{lines} = [];
      $c->{indent}++;
      my $value = eval { direct_expr( $branch, $c, $want ) };
      $c->{indent}--;
      push @lines, $c->{lines};
      $c->{lines} = $outer;
      die $@ unless $value;
      push @values, $value;
    }
    my @all   = ( $name eq 'cond_expr' ? () : $first, @values );
    my $bools = grep { $_->[1] eq 'bool' } @all;
    die "$name of a bool and a number\n" if $bools and $bools != @all;
    my $ctype = $bools ? 'bool' : grep( { $_->[1] eq 'NV' } @all ) ? 'NV' : 'IV';
    my $var   = direct_var( $c, $ctype );
    my $set   = sub { ( "\t" x ( $c->{indent} + 1 ) ) . "$var = " . direct_as( shift, $ctype ) . ";" };
    if ( $name eq 'cond_expr' ) {
      direct_line( $c, sprintf( "if (%s) {", direct_bool($first) ) );
      push @{ $c->{lines} }, @{ $lines[0] }, $set->( $values[0] );
      direct_line( $c, "} else {" );
      push @{ $c->{lines} }, @{ $lines[1] }, $set->( $values[1] );
    }
    else {
      direct_line( $c, "$var = " . direct_as( $first, $ctype ) . ";",
        sprintf( "if (%s%s) {", $name eq 'and' ? '' : '!', direct_bool( [ $var, $ctype ] ) ) );
      push @{ $c->{lines} }, @{ $lines[0] }, $set->( $values[0] );
    }
    direct_line( $c, "}" );
    return [ $var, $ctype ];
  }
  if ( $name eq 'sassign' and @$kids == 2 and !( $op->private & OPpASSIGN_BACKWARDS ) ) {
    my $right = direct_expr( $kids->[0], $c );
    return direct_store( direct_lvalue( $kids->[1], $c, 1 ), $right, $c );
  }
  if ( $name eq 'padsv_store' and @$kids and !( $op->private & $OPpPAD_STATE ) ) {
    my $right = direct_expr( $kids->[0], $c );
    return direct_store( direct_local( $op->targ, $c ), $right, $c );
  }
  if ( $name eq 'aelemfastlex_store' and @$kids ) {
    my $right = direct_expr( $kids->[0], $c );
    return direct_store( direct_lvalue( $op, $c ), $right, $c );
  }
  if ( $name eq 'entersub' and $ipo_call{$$op} ) {
    my ( $callee, $args ) = @{ $ipo_call{$$op} };
    # the variant of the sub for the C types of these arguments
    my ($sig) = ipo_signature( $callee, $args );
    my $sub = defined $sig ? ipo_variant( $callee, $sig ) : undef;
    die "call of $callee->{name}\n" unless $sub and direct_candidate($sub);
    my @values = map { direct_expr( $_, $c ) } @$args;
    my @args   = map { direct_as( $values[$_], $sub->{ptypes}->[$_] ) } 0 .. $sub->{nparams} - 1;
    $c->{deps}->{ $sub->{direct} } = $sub;
    return direct_tmp( $c, $sub->{rtype}, direct_call_expr( $sub, @args ) );
  }
  die "$name\n";
}

sub direct_call_expr {
  my ( $sub, @args ) = @_;
  return sprintf( "%s(%s)", $sub->{direct}, join( ", ", @args ? "aTHX_ $args[0]" : "aTHX", @args[ 1 .. $#args ] ) );
}

# The statements of a block. With $tail the last one is the value of the sub.
sub direct_block {
  my ( $op, $c, $tail ) = @_;
  my @stmts = grep { $_->name ne 'enter' and ( $_->name ne 'null' or $_->flags & OPf_KIDS ) }
    @{ $flow_kids{$$op} || [] };
  die "no value\n" if $tail and ( !@stmts or ref $stmts[-1] eq 'B::COP' );
  for my $i ( 0 .. $#stmts ) {
    my $stmt = $stmts[$i];
    if ( ref $stmt eq 'B::COP' ) {
      $c->{cop} = $stmt;
    }
    elsif ( $stmt->name eq 'unstack' ) {    # after the first part of for (;;)
      die "unstack\n" unless $stmt->flags & OPf_SPECIAL;
    }
    else {
      direct_stmt( $stmt, $c, $tail && $i == $#stmts );
    }
  }
}

# The body of a loop, a lineseq. next continues with the third part of
# for (;;) or with a continue block.
sub direct_body {
  my ( $block, $enter, $c ) = @_;
  die "loop body\n" unless $block and $block->name eq 'lineseq';
  my @stmts  = grep { $_->name ne 'null' or $_->flags & OPf_KIDS } @{ $flow_kids{$$block} };
  my $nextop = $enter->nextop;
  my $target;
  foreach my $i ( 0 .. $#stmts ) {
    my @todo = ( $stmts[$i] );
    while ( my $op = pop @todo ) {
      $target = $i if $$op == $$nextop;
      push @todo, @{ $flow_kids{$$op} || [] };
    }
    last if defined $target;
  }
  die "next\n" unless defined $target and @stmts and $stmts[-1]->name eq 'unstack';
  my $loop = { label => $target < $#stmts ? "next" . ++$c->{labels} : '', used => 0 };
  my $at;
  push @{ $c->{loops} }, $loop;
  for my $i ( 0 .. $#stmts - 1 ) {
    my $stmt = $stmts[$i];
    $at = @{ $c->{lines} } if $i == $target;
    if ( ref $stmt eq 'B::COP' ) {
      $c->{cop} = $stmt;
    }
    elsif ( $stmt->name eq 'unstack' ) {    # after the first part of a for (;;) in the body
      die "unstack\n" unless $stmt->flags & OPf_SPECIAL;
    }
    else {
      direct_stmt( $stmt, $c, 0 );
    }
  }
  pop @{ $c->{loops} };
  splice( @{ $c->{lines} }, $at, 0, ( "\t" x $c->{indent} ) . "$loop->{label}: ;" )
    if $loop->{used};
}

sub direct_loop {
  my ( $op, $c ) = @_;
  my ( $enter, $rest ) = @{ $flow_kids{$$op} };
  my $body = $rest && flow_leaf($rest);
  die "loop\n" unless $body;
  my $kids = $flow_kids{$$body} || [];
  if ( $enter->name eq 'enterloop' ) {
    direct_line( $c, "while (1) {" );
    $c->{indent}++;
    if ( $body->name eq 'lineseq' ) {    # while (1)
      direct_body( $body, $enter, $c );
    }
    else {                               # while, until, for (;;)
      die "loop\n" unless ( $body->name eq 'and' or $body->name eq 'or' ) and @$kids == 2;
      my $cond = direct_bool( direct_expr( $kids->[0], $c ) );
      direct_line( $c, sprintf( "if (%s%s) break;", $body->name eq 'and' ? '!' : '', $cond ) );
      direct_body( $kids->[1], $enter, $c );
    }
    $c->{indent}--;
    direct_line( $c, "}" );
    return;
  }
  # for my $i ($from .. $to): the integers of pp_enteriter and pp_iter. Any
  # other lexical has its former value after the loop.
  my $ends = $enter->name eq 'enteriter' && $flow_iter{$$enter};
  die "foreach\n"
    unless $ends and $enter->private & OPpLVAL_INTRO
    and ( $body->name eq 'and' or $body->name =~ /^iter/ );
  my ( $cur, $end ) = map { direct_var( $c, 'IV' ) } 1 .. 2;
  my @ends = map { direct_expr( $_, $c ) } @$ends;
  foreach my $value ( grep { !defined $_->[2] } @ends ) {
    my $v = $value->[0];
    direct_die( $c,
      $value->[1] eq 'IV'
      ? "$v == IV_MIN"
      : "!($v > (NV)IV_MIN && $v < (NV)(IV_MAX / 2 + 1) * 2.0)",
      '"Range iterator outside integer range"' );
  }
  direct_line( $c, "$cur = " . direct_iv( $ends[0] ) . ";", "$end = " . direct_iv( $ends[1] ) . ";",
    "while ($cur <= $end) {" );
  $c->{indent}++;
  direct_store( direct_local( $enter->targ, $c ), [ $cur, 'IV' ], $c );
  direct_line( $c, "if ($cur == IV_MAX) $end = IV_MIN; else $cur++;" );
  direct_body( $kids->[-1], $enter, $c );
  $c->{indent}--;
  direct_line( $c, "}" );
}

sub direct_stmt {
  my ( $op, $c, $tail ) = @_;
  my $name = $op->name;
  my $kids = $flow_kids{$$op} || [];
  my $void = ( $op->flags & OPf_WANT ) == OPf_WANT_VOID;
  if ( $name eq 'null' ) {
    my @real = flow_real_kids($op);
    die "null statement\n" if @real > 1 or ( $tail and !@real );
    direct_stmt( $real[0], $c, $tail ) if @real;
  }
  elsif ( $name eq 'scope' or $name eq 'leave' or $name eq 'lineseq' or $name eq 'leavesub' ) {
    direct_block( $op, $c, $tail );
  }
  elsif ( $name eq 'return' ) {
    my @values = grep { $_->name ne 'pushmark' } @$kids;
    die "return\n" unless @values == 1;
    direct_return( direct_expr( $values[0], $c, $c->{rtype} ), $c );
  }
  elsif ( $name eq 'cond_expr' and @$kids == 3 and ( $tail or $void ) ) {    # if else
    my $cond = direct_bool( direct_expr( $kids->[0], $c ) );
    direct_line( $c, "if ($cond) {" );
    $c->{indent}++;
    direct_stmt( $kids->[1], $c, $tail );
    $c->{indent}--;
    direct_line( $c, "} else {" );
    $c->{indent}++;
    direct_stmt( $kids->[2], $c, $tail );
    $c->{indent}--;
    direct_line( $c, "}" );
  }
  elsif ( ( $name eq 'and' or $name eq 'or' ) and @$kids == 2 and $void and !$tail ) {    # if, unless
    my $cond = direct_bool( direct_expr( $kids->[0], $c ) );
    direct_line( $c, sprintf( "if (%s%s) {", $name eq 'and' ? '' : '!', $cond ) );
    $c->{indent}++;
    direct_stmt( $kids->[1], $c, 0 );
    $c->{indent}--;
    direct_line( $c, "}" );
  }
  elsif ( $tail and $name =~ /^(?:leaveloop|next|last|padrange|list|aassign)\z/ ) {
    die "no value\n";
  }
  elsif ( $name eq 'leaveloop' ) {
    direct_loop( $op, $c );
  }
  elsif ( $name eq 'next' or $name eq 'last' ) {
    my $loop = $c->{loops}->[-1];
    die "$name\n" unless $loop and ref $op eq 'B::OP';    # no label
    if    ( $name eq 'last' )  { direct_line( $c, "break;" ) }
    elsif ( $loop->{label} ) { $loop->{used} = 1; direct_line( $c, "goto $loop->{label};" ) }
    else                     { direct_line( $c, "continue;" ) }
  }
  elsif ( $name eq 'padrange' ) {
    die "padrange\n"
      unless $void
      and !( $op->flags & OPf_SPECIAL )
      and $op->private & OPpLVAL_INTRO;
    direct_intro( $_, $c ) for $op->targ .. $op->targ + ( $op->private & 0x7f ) - 1;
  }
  elsif ( $name eq 'list' and $void ) {
    # my ($x, $y); the padrange and the lexicals it replaces
    foreach my $kid (@$kids) {
      my $n = $kid->name;
      next if $n eq 'pushmark' or $n eq 'padrange' and $kid->private & OPpLVAL_INTRO
        and !( $kid->flags & OPf_SPECIAL );
      die "list of $n\n"
        unless ( $n eq 'padsv' or $n eq 'padav' ) and $kid->private & OPpLVAL_INTRO
        and !( $kid->private & $OPpPAD_STATE );
      direct_intro( $kid->targ, $c );
    }
  }
  elsif ( $name eq 'padav' and $void and $native_op{$$op} and $native_op{$$op}->{role} eq 'intro' ) {
    direct_intro( $op->targ, $c );    # my @a;
  }
  elsif ( $name eq 'aassign' and $native_op{$$op} ) {    # @a = (...); @a = ($x) x $n;
    my $r = $native_op{$$op};
    my $n = $r->{n};
    die "aassign\n" unless $r->{role} eq 'assign' and $n->{type};
    my $sym = $n->{sym};
    my @store;
    if ( $r->{repeat} ) {
      my $value = direct_element_value( $r->{values}->[0], $n, $c );
      my $count = direct_var( $c, 'IV' );
      direct_line( $c, "$count = " . direct_iv( direct_expr( $r->{count}, $c ) ) . ";" );
      @store = ( native_grow( $n, $count ),
                 "for ($count = 0; $count < ${sym}_n; $count++) $sym\[$count] = $value;" );
    }
    else {
      my @vals = map { direct_element_value( $_, $n, $c ) } @{ $r->{values} };
      @store = ( native_grow( $n, scalar @vals ), map { "$sym\[$_] = $vals[$_];" } 0 .. $#vals );
    }
    direct_array_intro( $n, $c ) if $r->{intro} and $n->{local};
    direct_line( $c, "${sym}_n = 0;", @store,
      $n->{holes} ? "if (${sym}_n > 0) Zero(${sym}_u, ${sym}_n, char);" : () );
  }
  elsif ( $name eq 'padsv' and $op->private & OPpLVAL_INTRO and $void ) {
    die "state\n" if $op->private & $OPpPAD_STATE;
    direct_intro( $op->targ, $c );
  }
  elsif ( $name eq 'aassign' and $ipo_assign{$$op} ) {    # my (...) = @_
    my $ixs = $ipo_assign{$$op};
    direct_store( direct_local( $ixs->[$_], $c ), [ "a$_", $c->{ptypes}->[$_] ], $c ) for 0 .. $#$ixs;
  }
  elsif ( $name eq 'aassign' and $flow_listassign{$$op} ) {    # my (...) = (...)
    my ( $ixs, $values ) = @{ $flow_listassign{$$op} };
    die "aassign\n" if @$values < @$ixs;
    # all values, then all lexicals
    my @copies = map {
      my $value = direct_expr( $_, $c );
      my $copy  = [ direct_var( $c, $value->[1] ), $value->[1] ];
      direct_line( $c, "$copy->[0] = $value->[0];" );
      $copy;
    } @$values;
    direct_store( direct_local( $ixs->[$_], $c ), $copies[$_], $c ) for 0 .. $#$ixs;
  }
  else {
    my $value = direct_expr( $op, $c, $tail ? $c->{rtype} : undef );
    direct_return( $value, $c ) if $tail;
  }
}

sub direct_return {
  my ( $value, $c ) = @_;
  die "return of a $value->[1] as $c->{rtype}\n"
    if $value->[1] eq 'bool' or ( $value->[1] eq 'NV' and $c->{rtype} eq 'IV' );
  my $expr = direct_as( $value, $c->{rtype} );
  if ( $c->{enter} ) {    # frees its native arrays
    my $var = direct_var( $c, $c->{rtype} );
    direct_line( $c, "$var = $expr;", "LEAVE;", "return $var;" );
  }
  else {
    direct_line( $c, "return $expr;" );
  }
}

# The C types of the arguments and of the return value of a closed sub, if
# it is called with numbers only and returns a number. Else why not.
sub direct_signature {
  my $sub = shift;
  return "arguments" if $sub->{rest} < 9**9**9 or $sub->{min} < $sub->{nparams};
  my @ptypes = map { direct_ctype( ipo_param_types( $sub, $_ ) ) } 0 .. $sub->{nparams} - 1;
  my $rtype  = direct_ctype( $sub->{ret}->members );
  return "argument types" if grep { !$_ } @ptypes;
  return "return type" unless $rtype;
  $sub->{ptypes} = \@ptypes;
  $sub->{rtype}  = $rtype;
  return;
}

# If the variant of a closed sub is a candidate for a C function, with its
# C name. It is compiled later: it may call itself and the other candidates.
my ( @direct_todo, $direct_count );
sub direct_candidate {
  my $sub = shift;
  unless ( $sub->{checked}++ ) {
    if ( defined( my $why = direct_signature($sub) ) ) {
      $sub->{why} = $why;
    }
    else {
      ( my $cname = $sub->{name} ) =~ s/\W+/_/g;
      $cname = join( "_", $cname, @{ $sub->{ptypes} } )
        if keys %{ $sub->{of}->{variants} } > 1;
      $sub->{direct} = sprintf( "direct%d_%s", ++$direct_count, $cname );
      push @direct_todo, $sub;
    }
  }
  return $sub->{direct};
}

# Compiles a variant of a closed sub to the body of a C function, if it only
# computes numbers. Else returns why not.
sub direct_compile {
  my ( $func, $sub ) = @_;
  my ( $cv, $root, $names ) = @$func;
  return "unknown ops"
    unless ref $names and $$names and flow_solve( $cv, $root, $names, $func->[7], 1, $sub );
  # with a native array which is local to the sub: in its own scope
  my $enter = grep { $_->{type} and $_->{local} and $_->{owner} == $$cv } values %native;
  my %c = ( lines => [], locals => {}, vars => {}, tmps => 0, indent => 1, loops => [],
            labels => 0, ptypes => $sub->{ptypes}, rtype => $sub->{rtype}, deps => {},
            names => [ $names->ARRAY ], cv => $$cv, enter => $enter, arrays => {} );
  my $why;
  eval { direct_stmt( $root, \%c, 1 ); 1 } or chomp( $why = $@ );
  return $why if defined $why;
  $sub->{dies} = $c{dies};    # with an error of perl
  $sub->{deps} = $c{deps};    # the direct subs it calls
  $sub->{body} = [ $c{vars}, $c{lines}, $c{enter} ];
  return;
}

# An argument of a direct call, which is computed without the perl stack:
# [ C expression, C type ]. With $check only if it is one.
sub direct_arg {
  my ( $op, $check, $operand ) = @_;
  my $name = $op->name;
  my @kids;
  if ( $op->flags & OPf_KIDS ) {
    for ( my $kid = $op->first ; $$kid ; $kid = $kid->sibling ) {
      push @kids, $kid unless $kid->name eq 'null' and !( $kid->flags & OPf_KIDS );
    }
  }
  if ( $name eq 'null' ) {
    return @kids == 1 ? direct_arg( $kids[0], $check, $operand ) : undef;
  }
  if ( $name eq 'const' ) {
    my $sv = flow_opsv( $op, \@padvalues );
    return unless $sv and ref $sv ne 'B::SPECIAL';
    my $flags = $sv->FLAGS;
    return if $flags & ( SVf_POK | SVf_ROK ) or !( $flags & ( SVf_IOK | SVf_NOK ) );
    my $nv = $flags & SVf_IOK ? $sv->int_value : $sv->NV;
    return unless $nv * 0 == 0 and abs($nv) < 1e15;
    return direct_literal( $flags & SVf_IOK ? 'IV' : 'NV', $nv );
  }
  if ( $name eq 'padsv' ) {
    my $lex = $pad[ $op->targ ];
    return if $op->private & OPpLVAL_INTRO or !$lex;
    my $ctype = $lex->{type} == T_INT ? 'IV' : $lex->{type} == T_NUM ? 'NV' : '';
    return 1 if $check and $ctype;
    return [ $ctype eq 'IV' ? $lex->as_int : $lex->as_double, $ctype ] if $ctype;
    # with its number in the SV, after a pending store of its C variable
    $ctype = $ipo_argtype{$$op};
    if ($ctype) {
      return 1 if $check;
      return [ sprintf( "%s(%s)", $ctype eq 'IV' ? 'SvIV' : 'SvNV', $lex->as_sv ), $ctype ];
    }
    # Any other lexical as operand of + - * /, which B::CC always computes
    # with its double, as in fib($n - 1)
    return unless $operand;
    return 1 if $check;
    return [ $lex->as_double, 'NV' ];
  }
  if ( $name eq 'gvsv' ) {    # $_ of a range
    my $ctype = $ipo_argtype{$$op} or return;
    my $sv = flow_opsv( $op, \@padvalues );
    return
      unless !( $op->private & OPpLVAL_INTRO )
      and ref $sv eq 'B::GV' and $sv->NAME eq '_' and $sv->STASH->NAME eq 'main';
    return [ ( $ctype eq 'IV' ? 'SvIV' : 'SvNV' ) . "(DEFSV)", $ctype ];
  }
  if ( my $r = native_role($op) ) {
    # an element which is proven to be in its native array
    my $n = $r->{n};
    return unless $r->{role} eq 'elem' and $r->{proven} and !$r->{lvalue} and !$n->{holes};
    my ( $kind, $arg ) = @{ $r->{index} };
    return [ "$n->{sym}\[$arg]", $n->{type} ] if $kind eq 'const';
    return unless $kind eq 'padsv' and $pad[$arg];
    return 1 if $check;
    return [ sprintf( "%s[%s]", $n->{sym}, $pad[$arg]->as_int ), $n->{type} ];
  }
  if ( $name =~ /^(?:add|subtract|multiply|divide)\z/ ) {
    return if $op->flags & OPf_STACKED or @kids != 2;
    my @values = map { direct_arg( $_, $check, 1 ) or return } @kids;
    return 1 if $check;
    my $operator = { add => '+', subtract => '-', multiply => '*', divide => '/' }->{$name};
    return [ sprintf( "(%s %s %s)", direct_nv( $values[0] ), $operator, direct_nv( $values[1] ) ), 'NV' ];
  }
  return;
}

# A call of a direct sub, at its pushmark. Returns the op after the call,
# or nothing for a call with other arguments.
my $direct_calls = 0;
sub direct_call {
  my ( $op, $sub, $args ) = @_;
  return if @$args < $sub->{nparams} or grep { !direct_arg( $_, 1 ) } @$args;
  my @args = map { direct_as( direct_arg( $args->[$_] ), $sub->{ptypes}->[$_] ) }
    0 .. $sub->{nparams} - 1;
  my $call = direct_call_expr( $sub, @args );
  # An eval which catches its error continues with the lexicals in their SVs
  write_back_lexicals( REGISTER | TEMPORARY ) if $sub->{dies};
  if ( ( $op->flags & OPf_WANT ) == OPf_WANT_VOID ) {
    runtime("(void)$call;\t/* $sub->{name} */");
  }
  else {
    my $var = ( $sub->{rtype} eq 'IV' ? "icall" : "ncall" ) . ++$direct_calls;
    declare( $sub->{rtype}, $var );
    runtime("$var = $call;\t/* $sub->{name} */");
    push @stack, B::Stackobj::Native->new( $sub->{rtype}, $var, undef, 0 );
  }
  return $op->next;
}

# The closed subs which are compiled to C functions, and their calls
sub direct_analysis {
  my @subs = @_;    # [ func, sub ]
  # The variants of the subs which are called with numbers, and then the
  # ones they call
  my %seen;
  direct_candidate($_)
    for sort { $a->{name} cmp $b->{name} or $a->{sig} cmp $b->{sig} }
        grep { $_ and !$seen{$_}++ } values %ipo_variant_of;
  my %func = map { ( $_->[1] => $_->[0] ) } @subs;
  my @cand;
  while ( my $sub = shift @direct_todo ) {
    push @cand, $sub;
    my $why = direct_compile( $func{ $sub->{of} }, $sub );
    next unless defined $why;
    $sub->{why} = $why;
    delete $sub->{direct};
  }
  # A sub which calls a sub which is not direct is not direct. One which
  # calls a sub with an error of perl may die.
  my $again = 1;
  while ($again) {
    $again = 0;
    foreach my $sub ( grep { $_->{direct} } @cand ) {
      my @deps = map { $sub->{deps}->{$_} } sort keys %{ $sub->{deps} };
      if ( my ($failed) = grep { !$_->{direct} } @deps ) {
        $sub->{why} = "call of $failed->{name}";
        delete $sub->{direct};
        $again = 1;
      }
      elsif ( !$sub->{dies} and grep { $_->{dies} } @deps ) {
        $sub->{dies} = $again = 1;
      }
    }
  }
  foreach my $sub ( grep { $_->{direct} } @cand ) {
    my @ptypes = @{ $sub->{ptypes} };
    my $proto = sprintf( "static %s %s(%s)", $sub->{rtype}, $sub->{direct},
      join( ", ", @ptypes ? "pTHX_ $ptypes[0] a0" : "pTHX", map { "$ptypes[$_] a$_" } 1 .. $#ptypes ) );
    $decl->add("$proto;");
    push @direct, [ $proto, @{ $sub->{body} } ];
  }
  # the calls from the functions which are not direct subs
  foreach my $key ( keys %ipo_variant_of ) {
    my $sub = $ipo_variant_of{$key};
    next unless $sub and $sub->{direct};
    my ( $mark, $op ) = @{ $ipo_mark{$key} || [] } or next;
    $direct_mark{$$mark} = [ $op, $sub, $ipo_call{$key}->[1] ];
  }
  if ( $debug{types} ) {
    foreach my $sub ( map { $_->[1] } @subs ) {
      my @variants = grep { $_->{checked} }
        map { $sub->{variants}->{$_} } sort keys %{ $sub->{variants} || {} };
      debug sprintf( "direct sub %s: no, %s\n", $sub->{name},
        direct_signature($sub) || "no call with numbers" )
        unless @variants;
      foreach my $variant (@variants) {
        debug sprintf( "direct sub %s%s: %s\n", $sub->{name},
          @variants > 1 ? "($variant->{sig})" : "",
          $variant->{direct} ? "$variant->{direct}()" : "no, $variant->{why}" );
      }
    }
  }
}

# Decides which lexical arrays are native, and infers the types of the
# arguments and return values of the closed subs, once for the whole program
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
      my ( $pv, $outer ) = flow_padname( $names[$ix] ) or next;
      next unless $pv =~ /^@\w/;
      $native{$$av} = undef;    # seen
      next if $av->REFCNT != $holders{$$av} or $av->MAGICAL or $av->FLAGS & SVf_READONLY;
      my @elems = $av->ARRAY;
      # Empty only as lexical which is filled at run-time: of the main
      # program, or local to a sub, with a new array for each call.
      next unless @elems or !$outer;
      my $local = !@elems && $func != $funcs[0];
      if ($local) {    # not of the subs of the compiler itself
        next unless $func->[1] and ${ $func->[1] } and $func->[1]->name eq 'leavesub';
        my $stash = $func->[0]->STASH;
        my $pkg = ref $stash eq 'B::HV' && $$stash ? $stash->NAME : 'main';
        next if $pkg ne 'main' and ( $B::C::all_bc_deps{$pkg} or $pkg =~ /^(?:B|O)(?:::|\z)/ );
      }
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
                        elem => $elem, local => $local, owner => ${ $func->[0] } };
    }
  }
  delete $native{$_} for grep { !$native{$_} } keys %native;
  # After the candidates: It runs subs of the compiler the first time, which
  # replaces referenced lexical arrays in their pads.
  my %ipo_solve = map { ( ${ $_->[0] } => $_ ) } ipo_analysis(@funcs);
  return unless %native or %ipo_solve;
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
    $native{$_}{holders}++ for keys %in;
    push @uses, [ $func, [ keys %in ] ] if %in or $ipo_solve{ ${ $func->[0] } };
  }
  # An array which is local to a sub is a C variable of its function. No
  # closure may capture it, and it has one declaration.
  foreach my $n ( grep { $_->{local} } values %native ) {
    $n->{bad} ||= "captured"    if ( $n->{holders} || 0 ) != 1;
    $n->{bad} ||= "declaration" if ( $n->{intros} || 0 ) != 1;
  }

  # the types of the elements, arguments and return values, until no type
  # set changes
  do {
    $native_changed = 0;
    foreach my $use (@uses) {
      my ( $func, $in ) = @$use;
      my ( $cv, $root, $names, $values ) = @$func;
      my $ipo = $ipo_solve{$$cv};
      next unless $ipo or grep { !$native{$_}{bad} } @$in;
      unless ( ref $names and $$names
               and flow_solve( $cv, $root, $names, $func->[7], 1 ) ) {
        for (@$in) {
          $native_changed = 1 unless $native{$_}{bad}; $native{$_}{bad} ||= "unknown ops";
        }
        ipo_fail($cv) if $ipo;
        next;
      }
      # the variants of a closed sub, with the types of their arguments
      my $sub = $ipo{$$cv} or next;
      foreach my $sig ( sort keys %{ $sub->{variants} || {} } ) {
        flow_solve( $cv, $root, $names, $func->[7], 1, $sub->{variants}->{$sig} );
      }
    }
  } while $native_changed;
  ( %flow_ts, %flow_parent, %flow_kids, %flow_queued, %flow_unread ) = ();
  ( @flow_var, @flow_users, @flow_ops, @flow_stack ) = ();
  $ipo_self = undef;
  $ipo_variant = 0;

  if ( $debug{types} ) {
    my $types = sub { "{" . join( ",", map { $flow_types[$_] } @_ ) . "}" };
    foreach my $sub ( sort { $a->{name} cmp $b->{name} } values %ipo ) {
      my $last = $#{ $sub->{params} };
      $last = $sub->{rest} - 1 if $sub->{rest} <= $last;
      debug sprintf( "closed sub %s(%s%s): %s\n", $sub->{name},
        join( ", ", map { $types->( ipo_param_types( $sub, $_ ) ) } 0 .. $last ),
        $sub->{rest} < 9**9**9 ? ( $last < 0 ? "..." : ", ..." ) : "",
        $types->( $sub->{ret}->members ) );
    }
  }

  foreach my $key ( sort { $native{$a}{id} <=> $native{$b}{id} } keys %native ) {
    my $n       = $native{$key};
    my @members = $n->{elem}->members;
    my $type    = !$n->{bad} && @members
      && !grep( { $_ != FT_INT and $_ != FT_NUM } @members )
      ? ( @members == 1 && $members[0] == FT_INT ? 'IV' : 'NV' ) : '';
    # Its size is dynamic with an assignment, a push, or a store which is
    # not proven to be in the array
    $n->{dynamic} = 1
      if $n->{local} or $n->{resized}
      or grep { $_->{lvalue} and !$_->{proven} } @{ $n->{ops} || [] };
    debug sprintf( "native array %s: {%s}%s\n", $n->{name},
      join( ",", map { $flow_types[$_] } @members ),
      $type ? sprintf( " => %s[%s]", $type, $n->{dynamic} ? "" : $n->{size} )
            : $n->{bad} ? " ($n->{bad})" : "" )
      if $debug{types};
    unless ($type) {
      $n->{bad} ||= "types";
      delete $native{$key};
      next;
    }
    $n->{type} = $type;
    my $sym    = $n->{sym};
    my $values = join( ", ", map { $type eq 'IV' ? sprintf( "%d", $_ ) : sprintf( "%.17g", $_ ) }
                       @{ $n->{values} } );
    if ( !$n->{dynamic} ) {
      $decl->add( sprintf( "static %s %s[%d] = { %s };", $type, $sym, $n->{size}, $values ) );
      next;
    }
    if ( $n->{local} ) {
      # The array of a sub: the C variable of its function is an SV with the
      # elements as buffer. No C variable is changed after an eval is entered.
      $decl->add(<<'EOT') unless $native_grow{local}++;

/* A native array which is local to a sub: Its elements are the buffer of an
   SV, which is freed at the end of the scope of its declaration, as the
   lexical array is cleared there. SvIVX is the number of its elements. */
static SV *
cc_native_new(pTHX_ STRLEN len)
{
    SV *sv = newSV(len);
    sv_upgrade(sv, SVt_PVIV);
    SvIV_set(sv, 0);
    SAVEFREESV(sv);
    return sv;
}

/* Extends it to need elements. The new ones are 0, and undefined in the map
   of the undefined elements, if it has one. */
static void
cc_native_grow(pTHX_ SV *sv, SV *undefined, IV need, STRLEN size)
{
    const IV count = SvIVX(sv);
    if (need <= count)
	return;
    if ((STRLEN)need * size > SvLEN(sv)) {
	STRLEN len = SvLEN(sv) * 2;
	if (len < (STRLEN)need * size)
	    len = (STRLEN)need * size;
	SvGROW(sv, len);
    }
    Zero(SvPVX(sv) + count * size, (need - count) * size, char);
    if (undefined) {
	if ((STRLEN)need > SvLEN(undefined)) {
	    STRLEN len = SvLEN(undefined) * 2;
	    if (len < (STRLEN)need)
		len = (STRLEN)need;
	    SvGROW(undefined, len);
	}
	memset(SvPVX(undefined) + count, 1, need - count);
    }
    SvIV_set(sv, need);
}
EOT
      $decl->add( "#define $sym (($type*)SvPVX(${sym}_sv))", "#define ${sym}_n SvIVX(${sym}_sv)" );
      $decl->add("#define ${sym}_u SvPVX(${sym}_usv)") if $n->{holes};
      next;
    }
    my $grow = "native_grow_" . lc $type;
    $decl->add( sprintf( <<'EOT', $type, $grow, ($type) x 3 ) ) unless $native_grow{$type}++;

/* Extends a native array of %s to need elements. The new ones are 0, and
   undefined in the map of the undefined elements, if it has one. */
static void
%s(pTHX_ %s **array, char **undefined, IV *count, IV *max, IV need)
{
    if (need <= *count)
	return;
    if (need > *max) {
	IV newmax = *max < 4 ? 8 : *max * 2;
	if (newmax < need)
	    newmax = need;
	Renew(*array, newmax, %s);
	if (undefined)
	    Renew(*undefined, newmax, char);
	*max = newmax;
    }
    Zero(*array + *count, need - *count, %s);
    if (undefined)
	memset(*undefined + *count, 1, need - *count);
    *count = need;
}
EOT
    $decl->add("static $type *$sym; static IV ${sym}_n, ${sym}_max;");
    $decl->add("static char *${sym}_u;") if $n->{holes};
    if ( $n->{size} ) {
      $decl->add( sprintf( "static const %s %s_init[%d] = { %s };", $type, $sym, $n->{size}, $values ) );
      $init->add( native_grow( $n, $n->{size} ),
                  sprintf( "Copy(%s_init, %s, %d, %s);", $sym, $sym, $n->{size}, $type ),
                  $n->{holes} ? sprintf( "Zero(%s_u, %d, char);", $sym, $n->{size} ) : () );
    }
  }

  direct_analysis( map { [ $ipo_solve{$_}, $ipo{$_} ] }
                   sort { $ipo{$a}->{name} cmp $ipo{$b}->{name} } keys %ipo );
  ( %flow_ts, %flow_parent, %flow_kids, %flow_queued, %flow_unread ) = ();
  ( @flow_var, @flow_users, @flow_ops, @flow_stack ) = ();
  $ipo_self = undef;
  $ipo_variant = 0;
}

# for my $i ($from .. $to) over integers, whose variable is only read, is
# compiled to a C loop with the variable as IV, if its ends are numbers: no
# SV is created for each iteration. The loop context is the one of a while
# loop, for next, last and redo.
#
# for ($from .. $to) over $_ keeps the loop context of perl, which saves and
# restores $_, and its SV, which anything called may see. But its range is
# in C variables, and pp_iter is inlined.
sub flow_cloop {
  my $op = shift;    # enteriter
  my $ix   = $op->targ;
  my $def  = !$ix && $flow_defiter{$$op};
  my $ends = $def || ( $ix && $flow_iterends[$ix] ) or return;
  return if $flow_goto or !( $op->flags & OPf_STACKED );
  return if $op->private != ( $def ? B::OPpITER_DEF() : OPpLVAL_INTRO );
  my @ctypes = map { direct_ctype( flow_ts($_)->members ) } @$ends;
  return if grep { !$_ } @ctypes;
  my $iter = $op->next;
  return unless $$iter and $iter->name =~ /^iter/ and !$iter->targ;
  my $and;
  if ( ref $iter ne 'B::LOGOP' ) {    # with cperl iter is the LOGOP
    $and = $iter->next;
    return unless $$and and $and->name eq 'and' and ref $and eq 'B::LOGOP';
  }
  my ($list) = grep { $_->name eq 'null' and $_->flags & OPf_KIDS } @{ $flow_kids{$$op} || [] };
  my $mark = $list && $flow_kids{$$list}->[0];
  return unless $mark and $mark->name eq 'pushmark';
  my $id = ++$native_tmps;
  return { ix => $ix, ctypes => \@ctypes, iter => $iter, and => $and, mark => $mark,
           cur => "ncur$id", end => "nend$id", def => $def ? 1 : 0 };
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
  # the loops with a C variable
  my @cloop;
  foreach my $op ( grep { $_->name eq 'enteriter' } @flow_ops ) {
    my $loop = flow_cloop($op) or next;
    if ( $loop->{def} ) {    # the mark and the ends are for pp_enteriter
      $cloop{$$op} = $cloop_iter{ ${ $loop->{iter} } } = $loop;
      debug "flow type \$_: C loop\n" if $debug{types};
      next;
    }
    $cloop[ $loop->{ix} ] = [ $op, $loop ];
  }
  my @types;
  for my $ix ( 1 .. $#names ) {
    my ( $pv, $outer ) = flow_padname( $names[$ix] ) or next;
    my $var = $flow_var[$ix];
    # the variable of any other foreach is an alias in the pad
    next unless $var and $pv =~ /^\$/ and ( !$flow_itervar[$ix] or $cloop[$ix] );
    my @members = $var->members;
    my $sv      = $flow_padsv[$ix];
    $types[$ix] = @members == 1 && $members[0] == FT_INT ? T_INT : T_NUM
      if  !$outer
      and ( $numeric[$ix] or $cloop[$ix] )
      and @members
      and !grep( { $_ != FT_INT and $_ != FT_NUM } @members )
      and ref $sv
      and $$sv
      and ref $sv ne 'B::SPECIAL'
      and $sv->REFCNT == 1
      and !( $sv->FLAGS & ( SVs_GMG | SVs_SMG | SVs_RMG ) );
    if ( $cloop[$ix] ) {
      if ( $types[$ix] and $types[$ix] == T_INT ) {
        my ( $op, $loop ) = @{ $cloop[$ix] };
        $cloop{$$op} = $cloop_iter{ ${ $loop->{iter} } } = $cloop_mark{ ${ $loop->{mark} } } = $loop;
      }
      else {
        $types[$ix] = undef;
      }
    }
    debug sprintf( "flow type %s: {%s}%s%s\n",
      $pv, join( ",", map { $flow_types[$_] } @members ),
      !$types[$ix] ? "" : $types[$ix] == T_INT ? " => int" : " => num",
      $types[$ix] && $cloop[$ix] ? ", C loop" : "" )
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
    if ( !defined($namesv) || $class eq "SPECIAL"
         || ( $class eq "PADNAME" && !length( $namesv->PV // '' ) ) ) {
      # temporaries have &PL_sv_undef instead of a PVNV for a name, since
      # 5.22 a PADNAME without a name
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
    $name =~ s/\W/_/g;    # as the $_[0] of a sub inlined by cperl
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
  return cloop_iter( $op, $cloop_iter{$$op} ) if %cloop_iter and $cloop_iter{$$op};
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

# The enteriter of a C loop, see flow_cloop: The ends of the range are
# integers as in pp_enteriter, the context is the one of pp_enterloop.
sub cloop_enter {
  my ( $op, $loop ) = @_;
  my ( $cur, $end ) = @$loop{qw(cur end)};
  unless ( $loop->{declared}++ ) {    # it may be compiled once for each branch of a ?: before
    declare( "IV", $cur );
    declare( "IV", $end );
  }
  if ( $loop->{def} ) {
    # pp_enteriter with the range as CXt_LOOP_LAZYIV: its ends are numbers
    default_pp($op);
    runtime(
      "cx = &cxstack[cxstack_ix];",
      "$cur = cx->blk_loop.state_u.lazyiv.cur;",
      "$end = cx->blk_loop.state_u.lazyiv.end;" );
    return $op->next;
  }
  $curcop->write_back if $curcop;
  foreach my $i ( 1, 0 ) {    # the last end is on top
    my $var = $i ? $end : $cur;
    if ( $loop->{ctypes}->[$i] eq 'IV' ) {
      my $int = pop_int();
      runtime("$var = $int;");
      runtime("if ($var == IV_MIN) DIE(aTHX_ \"Range iterator outside integer range\");")
        unless $int =~ /^-?\d{1,15}\z/;
    }
    else {
      my $nv = "nnv" . ++$native_tmps;
      declare( "NV", $nv );
      runtime(
        sprintf( "%s = %s;", $nv, pop_double() ),
        "if (!($nv > (NV)IV_MIN && $nv < (NV)(IV_MAX / 2 + 1) * 2.0))",
        "\tDIE(aTHX_ \"Range iterator outside integer range\");",
        "$var = (IV)$nv;" );
    }
  }
  write_back_stack();
  loadop($op);
  runtime("PUTBACK; (void)PL_ppaddr[OP_ENTERLOOP](aTHX); SPAGAIN;");
  $know_op = 0;
  # its SV is not valid at the begin of an iteration
  $pad[ $loop->{ix} ]->set_int($cur);
  return $op->next;
}

# The iter and the and of a C loop
sub cloop_iter {
  my ( $op, $loop ) = @_;
  my ( $cur, $end ) = @$loop{qw(cur end)};
  my $logop = $loop->{and} || $op;
  my $next  = $logop->next;
  my $lex   = $pad[ $loop->{ix} ];
  reload_lexicals();
  write_back_stack();
  unshift( @bblock_todo, $next );
  save_or_restore_lexical_state($$next);
  if ( $loop->{def} ) {
    # As pp_iter: the SV of $_ is reused, if nothing else holds it
    $decl->add(<<'EOT') unless $cloop_def++;

/* The next integer of a range as $_, as pp_iter with CXt_LOOP_LAZYIV */
PERL_STATIC_INLINE void
cc_iter_defsv(pTHX_ IV cur)
{
    SV * const oldsv = GvSV(PL_defgv);
    if (LIKELY(oldsv && SvREFCNT(oldsv) == 1 && !SvMAGICAL(oldsv))) {
	if (LIKELY((SvFLAGS(oldsv) & (SVTYPEMASK|SVf_THINKFIRST|SVf_IVisUV)) == SVt_IV)) {
	    SvFLAGS(oldsv) |= (SVf_IOK|SVp_IOK);
	    SvIV_set(oldsv, cur);
	}
	else
	    sv_setiv(oldsv, cur);
    }
    else {
	GvSV(PL_defgv) = newSViv(cur);
	SvREFCNT_dec(oldsv);
    }
}
EOT
    runtime(
      sprintf( "if (%s > %s) goto %s;", $cur, $end, label($next) ),
      "cc_iter_defsv(aTHX_ $cur);",
      "if ($cur == IV_MAX) $end = IV_MIN; else $cur++;" );
    return $logop->other;
  }
  runtime(
    sprintf( "if (%s > %s) goto %s;", $cur, $end, label($next) ),
    "$lex->{iv} = $cur;",
    "if ($cur == IV_MAX) $end = IV_MIN; else $cur++;" );
  $lex->{flags} = ( $lex->{flags} & ~( VALID_SV | VALID_NUM | VALID_STR ) ) | VALID_INT;
  return $logop->other;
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
# The SV of a lexical typed by -ftype-infer is not cleared at the end of its
# scope. It is assigned to before it is read, nothing else sees it, and its
# value is a number in a C variable.
sub intro_lexical {
  my $ix = shift;
  runtime("SAVECLEARSV(PL_curpad[$ix]);") unless $flow_types and $flow_types->[$ix];
}

# my ($x, $y); as statement only introduces the lexicals
sub pp_padrange {
  my $op = shift;
  my $first = $op->targ;
  my @range = ( $first .. $first + ( $op->private & 0x7f ) - 1 );    # OPpPADRANGE_COUNTMASK
  my $intro = ( $op->flags & OPf_WANT ) == OPf_WANT_VOID
    && !( $op->flags & OPf_SPECIAL )
    && $op->private & OPpLVAL_INTRO;
  # my (@a, $x); with native arrays which are local to the sub
  my $r = $intro && %native_op && $native_op{$$op};
  my %local = $r ? %{ $r->{arrays} } : ();
  delete $local{$_} for grep { !$local{$_}->{type} } keys %local;
  unless ( $flow_types and $intro ) {
    default_pp($op);
    native_intro( $local{$_} ) for sort { $a <=> $b } keys %local;
    return $op->next;
  }
  foreach my $ix (@range) {
    if   ( $local{$ix} ) { native_intro( $local{$ix} ) }
    else                 { intro_lexical($ix) }
  }
  return $op->next;
}

sub pp_padsv {
  my $op = shift;
  my $ix = $op->targ;
  push( @stack, $pad[$ix] ) if $pad[$ix];
  if ( $op->flags & OPf_MOD ) {
    my $private = $op->private;
    if ( $private & OPpLVAL_INTRO ) {
      # coverage: 9,10,12,17,18,19,20,22,27,28,31,32
      # state vars keep their value
      intro_lexical($ix) unless $private & $OPpPAD_STATE;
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
  my $ix   = $] >= 5.016 ? native_index($op) : $op->private;    # $_[-1]: the key is an I8
  my $lval = $op->flags & OPf_MOD;
  my $vivify = !$rmg ? autovivification() : 1; # no need to call if $rmg
  debug "aelemfast: vivify=$vivify, rmg=$rmg, lval=$lval, -fautovivify=$opt_autovivify -faelem=$opt_aelem\n" if $debug{pad};
  return _aelem($op, $av, $ix, $lval, $rmg, $vivify);
}

# The role of an op of a native array, see native_check
sub native_role {
  my $op = shift;
  my $r = %native_op && $native_op{$$op};
  return $r && $r->{n}->{type} ? $r : undef;
}

# The C expression of the number of elements
sub native_size {
  my $n = shift;
  return $n->{dynamic} ? "$n->{sym}_n" : $n->{size};
}

sub native_grow {
  my ( $n, $need ) = @_;
  my $sym = $n->{sym};
  return sprintf( "cc_native_grow(aTHX_ %s_sv, %s, %s, sizeof(%s));", $sym,
    $n->{holes} ? "${sym}_usv" : "NULL", $need, $n->{type} )
    if $n->{local};
  return sprintf( "native_grow_%s(aTHX_ &%s, %s, &%s_n, &%s_max, %s);", lc $n->{type}, $sym,
    $n->{holes} ? "&${sym}_u" : "NULL", $sym, $sym, $need );
}

# The declaration of a native array which is local to a sub: a new empty
# array, until the end of this scope
sub native_intro {
  my $n   = shift;
  my $sym = $n->{sym};
  unless ( $n->{declared}++ ) {
    declare( "SV", "*${sym}_sv = NULL" );
    declare( "SV", "*${sym}_usv = NULL" ) if $n->{holes};
  }
  runtime("${sym}_sv = cc_native_new(aTHX_ 8 * sizeof($n->{type}));");
  runtime("${sym}_usv = cc_native_new(aTHX_ 8);") if $n->{holes};
}

# The stack object of an element of a native array, with the C expression
# of its index. An index which is not proven to be in the array is checked:
# As rvalue the element is then undef. As lvalue the array is extended, as
# av_fetch does it. The new elements between are 0 and marked as undefined
# in the map of the array, which each store clears and each load checks.
sub native_object {
  my ( $r, $index ) = @_;
  my $n = $r->{n};
  my ( $type, $sym, $lvalue ) = ( $n->{type}, $n->{sym}, $r->{lvalue} ? 1 : 0 );
  my $holes = $n->{holes};
  return B::Stackobj::Native->new( $type, $sym, $index, $lvalue )
    if $r->{proven} and !$holes and $index =~ /^\d+\z/;
  # One C variable for this op: After a ?: the following ops are compiled
  # once for each branch, up to the next leader of a basic block. The op
  # which stores into this element may be compiled only once then.
  my $id = $r->{id} ||= ++$native_tmps;
  my $ix = "nix$id";
  my $declared = $r->{declared}++;
  declare( "IV", $ix ) unless $declared;
  runtime("$ix = $index;");
  my $size = native_size($n);
  if ($lvalue) {
    unless ( $r->{proven} ) {
      $curcop->write_back if $curcop;    # for the line number of the error
      runtime(
        "if ($ix < 0) { $ix += $size; if ($ix < 0) DIE(aTHX_ PL_no_aelem, (int)($ix - $size)); }",
        "if ($ix >= $size) " . native_grow( $n, "$ix + 1" ) );
    }
    runtime("${sym}_u[$ix] = 0;") if $holes;
    return B::Stackobj::Native->new( $type, $sym, $ix, 1 );
  }
  return B::Stackobj::Native->new( $type, $sym, $ix, 0 ) if $r->{proven} and !$holes;
  my $ok = "nok$id";
  declare( "int", $ok ) unless $declared;
  if ( $r->{proven} ) {
    runtime("$ok = !${sym}_u[$ix];");
  }
  else {
    runtime( "if ($ix < 0) $ix += $size;",
      "$ok = $ix >= 0 && $ix < $size" . ( $holes ? " && !${sym}_u[$ix];" : ";" ) );
  }
  return B::Stackobj::Native->new( $type, $sym, $ix, 0, $ok );
}

# Pushes the element, or keeps it for the assignment operator which stores
# into it after its right side
sub native_element {
  my ( $op, $r, $index ) = @_;
  my $obj = native_object( $r, $index );
  if   ( $r->{user} ) { $native_pending{ ${ $r->{user} } } = $obj }
  else                { push @stack, $obj }
  return $op->next;
}

# Pushes a copy of an integer, as $#a
sub native_scalar {
  my ( $op, $expr ) = @_;
  my $var = "nix" . ++$native_tmps;
  declare( "IV", $var );
  runtime("$var = $expr;");
  push @stack, B::Stackobj::Native->new( 'IV', $var, undef, 0 );
  return $op->next;
}

# Pops the values of a list into C variables of the element type
sub native_pop {
  my ( $n, $count ) = @_;
  my @vars;
  for ( 1 .. $count ) {
    my $var = "nval" . ++$native_tmps;
    declare( $n->{type}, $var );
    runtime( sprintf( "%s = %s;", $var, $n->{type} eq 'IV' ? pop_int() : pop_double() ) );
    unshift @vars, $var;
  }
  return @vars;
}

# $lex[$i], $lex[$_] or $lex[const] of a native array
sub pp_multideref {
  my $op = shift;
  my $r  = native_role($op);
  unless ($r) {
    my $index = %args_elem && $flow_types && $args_elem{$$op} or return default_pp($op);
    return args_element( $op, @$index );
  }
  my ( $kind, $arg ) = @{ $r->{index} };
  my $index = $kind eq 'const' ? $arg : $kind eq 'padsv' ? $pad[$arg]->as_int : "SvIV(DEFSV)";
  return native_element( $op, $r, $index );
}

# The array of an element, of $#a and of an assignment is not pushed. In
# scalar context it is its size.
sub pp_padav {
  my $op = shift;
  my $r  = native_role($op) or return default_pp($op);
  native_intro( $r->{n} ) if $r->{role} eq 'intro';    # my @a; in a sub
  return $r->{role} eq 'count' ? native_scalar( $op, native_size( $r->{n} ) ) : $op->next;
}

sub pp_av2arylen {
  my $op = shift;
  my $r  = native_role($op) or return default_pp($op);
  return native_scalar( $op, native_size( $r->{n} ) . " - 1" );
}

# (value) x $count of an assignment to a native array keeps both
sub pp_repeat {
  my $op = shift;
  return native_role($op) ? $op->next : default_pp($op);
}

# push @a, scalars
sub pp_push {
  my $op = shift;
  my $r  = native_role($op) or return default_pp($op);
  my $n  = $r->{n};
  my @values = native_pop( $n, $r->{count} );
  my $base   = "nix" . ++$native_tmps;
  declare( "IV", $base );
  runtime( "$base = $n->{sym}_n;", native_grow( $n, "$base + " . @values ),
           map { ( "$n->{sym}\[$base + $_] = $values[$_];",
                   $n->{holes} ? "$n->{sym}_u[$base + $_] = 0;" : () ) } 0 .. $#values );
  return ( $op->flags & OPf_WANT ) == OPf_WANT_VOID
    ? $op->next
    : native_scalar( $op, "$n->{sym}_n" );
}

# @a = (scalars); and @a = (scalar) x $count;
sub pp_aassign {
  my $op = shift;
  my $r  = native_role($op) or return default_pp($op);
  my $n   = $r->{n};
  my $sym = $n->{sym};
  my @intro = $r->{intro} && $n->{local} ? $n : ();    # my @a = (...); in a sub
  if ( $r->{repeat} ) {
    my $count = "nix" . ++$native_tmps;
    declare( "IV", $count );
    runtime( sprintf( "%s = %s;", $count, pop_int() ) );
    my ($value) = native_pop( $n, 1 );
    native_intro($_) for @intro;
    runtime( "${sym}_n = 0;", native_grow( $n, $count ),
             "for ($count = 0; $count < ${sym}_n; $count++) $sym\[$count] = $value;" );
  }
  else {
    my @values = native_pop( $n, scalar @{ $r->{values} } );
    native_intro($_) for @intro;
    runtime( "${sym}_n = 0;", native_grow( $n, scalar @values ),
             map { "$sym\[$_] = $values[$_];" } 0 .. $#values );
  }
  runtime("if (${sym}_n > 0) Zero(${sym}_u, ${sym}_n, char);") if $n->{holes};
  return $op->next;
}

# $_[$i], $_[$_] and $_[const] as rvalue, see flow_multideref: The element
# of @_ as pp_multideref does, but inlined. So the other values of the
# expression stay in their C variables, and need no SV on the perl stack.
sub args_element {
  my ( $op, $kind, $arg ) = @_;
  $decl->add(<<'EOT') unless $args_tmps;

/* The index of an array element, as pp_multideref with PL_op */
static IV
cc_args_index(pTHX_ SV *elemsv)
{
    if (UNLIKELY(SvROK(elemsv) && !SvGAMAGIC(elemsv) && ckWARN(WARN_MISC)))
	Perl_warner(aTHX_ packWARN(WARN_MISC),
		    "Use of reference \"%" SVf "\" as array index", SVfARG(elemsv));
    PL_multideref_pc = cUNOP_AUXx(PL_op)->op_aux + 2;
    return SvIV(elemsv);
}

/* $_[elem] as rvalue, as pp_multideref */
static SV *
cc_args_elem(pTHX_ IV elem)
{
    AV * const av = GvAVn(PL_defgv);
    SV **svp;
    SV *sv;
    if (LIKELY(!SvRMAGICAL(av) && elem >= 0 && elem <= AvFILLp(av))) {
	sv = AvARRAY(av)[elem];
	return sv ? sv : &PL_sv_undef;
    }
    svp = av_fetch(av, elem, 0);
    sv = svp ? *svp : &PL_sv_undef;
    if (SvRMAGICAL(av) && SvGMAGICAL(sv))
	mg_get(sv);
    return sv;
}
EOT
  my $var = "argelem" . ++$args_tmps;
  declare( "SV", "*$var" );
  my $index;
  if ( $kind eq 'const' ) {
    $index = $arg;
  }
  elsif ( $kind eq 'padsv' and $pad[$arg]->{type} == T_INT ) {
    $index = $pad[$arg]->as_int;
  }
  else {    # any SV: may be a reference or undef, with a warning of this op
    my $sv = $kind eq 'padsv' ? $pad[$arg]->as_sv : "GvSVn(PL_defgv)";
    $curcop->write_back if $curcop;
    loadop($op);
    $index = "cc_args_index(aTHX_ $sv)";
  }
  runtime("$var = cc_args_elem(aTHX_ $index);");
  $know_op = 0;
  push @stack, B::Stackobj::Aelem->element($var);
  return $op->next;
}

# $lex[const]. As pp_aelemfast_lex, but inlined, or the C variable of an
# element of a native array.
sub pp_aelemfast_lex {
  my $op   = shift;
  my $ix   = native_index($op);
  my $lval = $op->flags & OPf_MOD ? 1 : 0;
  if ( my $r = native_role($op) ) {
    return native_element( $op, $r, $ix );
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
  my $r  = native_role($op) or return default_pp($op);
  return native_store( $op, native_object( $r, native_index($op) ) );
}

# Stores the top of the stack into an element of a native array. A value
# which is not typed is in its C variable, if its SV is not valid: the
# result of an inlined op.
sub native_store {
  my ( $op, $dst ) = @_;
  if (@stack) {
    my $src   = pop @stack;
    my $flags = $src->{flags};
    my $c     = !( $flags & ( VALID_SV | VALID_UNSIGNED ) );
    if    ( $src->{type} == T_INT )     { $dst->set_int( $src->as_int ) }
    elsif ( $src->{type} == T_NUM )     { $dst->set_double( $src->as_double ) }
    elsif ( $c and $flags & VALID_INT ) { $dst->set_int( $src->as_int ) }
    elsif ( $c and $flags & VALID_NUM ) { $dst->set_double( $src->as_double ) }
    else                                { $dst->set_sv( $src->as_sv ) }
  }
  else {
    runtime("sv = POPs;");
    $dst->set_sv("sv");
  }
  push @stack, $dst;    # now an rvalue
  native_void( $op, $dst );
  return $op->next;
}

# The value of an assignment to an element of a native array in void
# context is not used. It is not left on the stack, where the end of a
# basic block would create an SV for it.
sub native_void {
  my ( $op, $native ) = @_;
  pop @stack
    if $native and @stack and $stack[-1] == $native
    and ( $op->flags & OPf_WANT ) == OPf_WANT_VOID;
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
  if ( my $r = native_role($op) ) {    # its array was not pushed
    return native_element( $op, $r, pop_int() );
  }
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
    # the element of a native array, which was not pushed
    my $native = %native_pending && delete $native_pending{$$op};
    push @stack, $native if $native;
    if ( @stack >= 1 ) {
      my $left = top_int();
      $stack[-1]->set_int( &$operator( $left, $right ), $unsigned );
    }
    else {
      my $sv_setxv = $unsigned ? 'sv_setuv' : 'sv_setiv';
      runtime_store( sprintf( "$sv_setxv(TOPs, %s);", &$operator( "TOPi", $right ) ) );
    }
    native_void( $op, $native );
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
    # the element of a native array, which was not pushed
    my $native = %native_pending && delete $native_pending{$$op};
    push @stack, $native if $native;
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
    native_void( $op, $native );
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
  intro_lexical($ix)
    if ( $op->private & ( OPpLVAL_INTRO | $OPpPAD_STATE ) ) == OPpLVAL_INTRO;
  push @stack, $pad[$ix];
  return sassign( $op, 0 );
}

sub sassign {
  my ( $op, $backwards ) = @_;
  debug( sprintf( "sassign->private=0x%x\n", $op->private ) ) if $debug{op};
  my ( $dst, $src );
  runtime("/* pp_sassign */") if $verbose;
  # into the element of a native array, which was not pushed
  return native_store( $op, delete $native_pending{$$op} )
    if %native_pending and $native_pending{$$op};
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
  # the element of a native array, which was not pushed
  my $native = %native_pending && delete $native_pending{$$op};
  push @stack, $native if $native;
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
  native_void( $op, $native );
  return $op->next;
}

# coverage: 1-32,35
sub pp_pushmark {
  my $op = shift;
  if ( my $call = $direct_mark{$$op} ) {
    my $next = direct_call(@$call);
    return $next if $next;
  }
  return $op->next if native_role($op);    # of the list of a native array
  return $op->next if %cloop_mark and $cloop_mark{$$op};    # of the range of a C loop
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
  # Not the temporaries, which are only read from the stack, and not the
  # lexicals typed by -ftype-infer, which are not seen after their scope.
  # The returned values are written back from the stack.
  foreach my $lex (@pad) {
    next unless ref $lex;
    next if $lex->{flags} & TEMPORARY
      or $flow_types and defined $lex->{targ} and $flow_types->[ $lex->{targ} ];
    $lex->write_back;
  }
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
  } elsif ( %cloop and $cloop{$$op} ) {
    return cloop_enter( $op, $cloop{$$op} );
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
  # the ops which are only compiled here for a native array
  if ( defined(&$ppname) and ( %native_op or %args_elem or !$native_pp{$ppname} ) ) {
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
  # The next statement resets the stack: the value of this one is not used
  if ( $opt_type_infer and defined $op and $$op and $op->name =~ /^(?:nextstate|dbstate|unstack)\z/ ) {
    @stack = ();
  }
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
  local $B::Bblock::expr_roots = $opt_type_infer;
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
  # with -m all other packages are extern
  B::C::module($module) if $module;
  B::C::init_extern_pkgs();
  my @comppadlist = comppadlist->ARRAY;
  my $curpad_nam  = $comppadlist[0]->save('curpad_name');
  my $curpad_sym  = $comppadlist[1]->save('curpad_syms');;
  # It is too late for the INIT blocks of a module
  my $init_av     = defined($module) ? undef : init_av->save('INIT');
  set_curcv B::main_cv;
  my $start = cc_recurse( "pp_main", main_root, main_start, @comppadlist );

  # Do save_unused_subs before saving inc_hv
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
  my (@deps, @end_cvs);
  {
    # >=5.10 needs to defer nullifying of all vars in END, not only new ones.
    local ($B::C::const_strings);
    $B::C::in_endav = 1;
    if ( defined($module) ) {
      @end_cvs = B::C::module_end_cvs();
      @deps    = B::C::module_deps();
    } else {
      $end_av  = end_av->save('END');
    }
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
      "PL_endav = (AV*)$end_av;",
      B::C::extern_phase_avs());
    if ($] < 5.017) {
      my $amagic_generate = B::amagic_generation;
      $init->add("PL_amagic_generation = $amagic_generate;");
    };
  }

  seek( STDOUT, 0, 0 );   #prevent print statements from BEGIN{} into the output
  fixup_ppaddr();
  print "/* using B::CC $B::CC::VERSION backend */\n";
  my $cmodule = defined($module) ? $module : 'main';
  $cmodule =~ s/::/__/g;
  output_boilerplate($cmodule);
  print "\n";
  output_all("perl_init");
  output_runtime();
  print "\n";

  if ( defined($module) ) {
    # as with B::C, the run-loop enters pp_main via the ppaddr of $start
    $curpad_sym = "(AV*)$curpad_sym" if index($curpad_sym, '(AV*)') < 0;
    B::C::save_destruct($cmodule);
    B::C::output_module_boot($cmodule, "(OP*)$start", $curpad_sym, undef, \@deps, \@end_cvs);
  } else {
    output_main_rest();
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
  # A -m module is loaded by any perl, which hides its pp functions since 5.37.1
  $inline_ops = 0 if defined $module and $] >= 5.037001;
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
  B::C::start_inc();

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
