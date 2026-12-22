#!./perl -w

#
# test method calls and autoloading.
#

BEGIN {
    chdir 't' if -d 't';
    require "./test.pl";
    set_up_inc( qw(. ../lib lib ../dist/base/lib) );
}

use strict;
no warnings 'once';

plan(tests => 207);

{
    # RT #126042 &{1==1} * &{1==1} would crash
    # There are two issues here.  Method lookup yields a fake method for
    # ->import or ->unimport if there's no actual method, for historical
    # reasons so that "use" doesn't barf if there's no import method.
    # The first bug, the one which caused the crash, is that the fake
    # method was broken in scalar context, messing up the stack.  We test
    # for that on its own.
    foreach my $meth (qw(import unimport)) {
	is join(",", map { $_ // "u" } "a", "b", "Unknown"->$meth, "c", "d"), "a,b,c,d", "Unknown->$meth in list context";
	is join(",", map { $_ // "u" } "a", "b", scalar("Unknown"->$meth), "c", "d"), "a,b,u,c,d", "Unknown->$meth in scalar context";
    }
    # The second issue is that the fake method wasn't actually a CV or
    # anything referencing a CV, but was &PL_sv_yes being used as a magic
    # placeholder.  That's inconsistent with &PL_sv_yes being a string,
    # which we'd expect to serve as a symbolic CV ref.  This test must
    # come before AUTOLOAD gets set up below.
    foreach my $one (1, !!1) {
	my @res = eval { no strict "refs"; &$one() };
	like $@, qr/\AUndefined subroutine \&main::1 called at /;
	@res = eval { no strict "refs"; local *1 = sub { 123 }; &$one() };
	is $@, "";
	is "@res", "123";
	@res = eval { &$one() };
	like $@, qr/\ACan't use string \("1"\) as a subroutine ref while "strict refs" in use at /;
    }
}

@A::ISA = 'BB';
@BB::ISA = 'C';

sub C::d {"C::d"}
sub D::d {"D::d"}

# First, some basic checks of method-calling syntax:
my $obj = bless [], "Pack";
sub Pack::meth { shift; join(",", "meth", @_) }
my $mname = "meth";

is(Pack->meth("a","b","c"), "meth,a,b,c");
is(Pack->$mname("a","b","c"), "meth,a,b,c");
is(meth Pack ("a","b","c"), "meth,a,b,c");
is((meth Pack "a","b","c"), "meth,a,b,c");

is(Pack->meth(), "meth");
is(Pack->$mname(), "meth");
is(meth Pack (), "meth");
is(Pack->meth, "meth");
is(Pack->$mname, "meth");
is(meth Pack, "meth");

is($obj->meth("a","b","c"), "meth,a,b,c");
is($obj->$mname("a","b","c"), "meth,a,b,c");
is((meth $obj ("a","b","c")), "meth,a,b,c");
is((meth $obj "a","b","c"), "meth,a,b,c");

is($obj->meth(0), "meth,0");
is($obj->meth(1), "meth,1");

is($obj->meth(), "meth");
is($obj->$mname(), "meth");
is((meth $obj ()), "meth");
is($obj->meth, "meth");
is($obj->$mname, "meth");
is(meth $obj, "meth");

is( A->d, "C::d");		# Update hash table;

*BB::d = \&D::d;			# Import now.
is(A->d, "D::d");		# Update hash table;

{
    local @A::ISA = qw(C);	# Update hash table with split() assignment
    is(A->d, "C::d");
    $#A::ISA = -1;
    is(eval { A->d } || "fail", "fail");
}
is(A->d, "D::d");

{
    local *BB::d;
    eval 'sub BB::d {"BB::d1"}';	# Import now.
    is(A->d, "BB::d1");	# Update hash table;
    undef &BB::d;
    is((eval { A->d }, ($@ =~ /Undefined subroutine/)), 1);
}

is(A->d, "D::d");		# Back to previous state

eval 'no warnings "redefine"; sub BB::d {"BB::d2"}';	# Import now.
is(A->d, "BB::d2");		# Update hash table;

# What follows is hardly guarantied to work, since the names in scripts
# are already linked to "pruned" globs. Say, 'undef &BB::d' if it were
# after 'delete $BB::{d}; sub BB::d {}' would reach an old subroutine.

undef &BB::d;
delete $BB::{d};
is(A->d, "C::d");

eval 'sub BB::d {"BB::d2.5"}';
A->d;				# Update hash table;
my $glob = \delete $BB::{d};	# non-void context; hang on to the glob
is(A->d, "C::d");		# Update hash table;

eval 'sub BB::d {"BB::d3"}';	# Import now.
is(A->d, "BB::d3");		# Update hash table;

delete $BB::{d};
*dummy::dummy = sub {};		# Mark as updated
is(A->d, "C::d");

eval 'sub BB::d {"BB::d4"}';	# Import now.
is(A->d, "BB::d4");		# Update hash table;

delete $BB::{d};			# Should work without any help too
is(A->d, "C::d");

{
    local *C::d;
    is(eval { A->d } || "nope", "nope");
}
is(A->d, "C::d");

*A::x = *A::d;
A->d;
is(eval { A->x } || "nope", "nope", 'cache should not follow synonyms');

my $counter;

eval <<'EOF';
sub C::e;
BEGIN { *BB::e = \&C::e }	# Shouldn't prevent AUTOLOAD in original pkg
sub Y::f;
$counter = 0;

@X::ISA = 'Y';
@Y::ISA = 'BB';

sub BB::AUTOLOAD {
  my $c = ++$counter;
  my $meth = $BB::AUTOLOAD; 
  my $msg = "BB: In $meth, $c";
  eval "sub $meth { \$msg }";
  goto &$meth;
}
sub C::AUTOLOAD {
  my $c = ++$counter;
  my $meth = $C::AUTOLOAD; 
  my $msg = "C: In $meth, $c";
  eval "sub $meth { \$msg }";
  goto &$meth;
}
EOF

is(A->e(), "C: In C::e, 1");	# We get a correct autoload
is(A->e(), "C: In C::e, 1");	# Which sticks

is(A->ee(), "BB: In A::ee, 2"); # We get a generic autoload, method in top
is(A->ee(), "BB: In A::ee, 2"); # Which sticks

is(Y->f(), "BB: In Y::f, 3");	# We vivify a correct method
is(Y->f(), "BB: In Y::f, 3");	# Which sticks

# This test is not intended to be reasonable. It is here just to let you
# know that you broke some old construction. Feel free to rewrite the test
# if your patch breaks it.

{
no warnings 'redefine';
*BB::AUTOLOAD = sub {
  use warnings;
  my $c = ++$counter;
  my $meth = $::AUTOLOAD; 
  no strict 'refs';
  *$::AUTOLOAD = sub { "new BB: In $meth, $c" };
  goto &$::AUTOLOAD;
};
}

is(A->eee(), "new BB: In A::eee, 4");	# We get a correct $autoload
is(A->eee(), "new BB: In A::eee, 4");	# Which sticks

# test that failed subroutine calls don't affect method calls
{
    package A1;
    sub foo { "foo" }
    package A2;
    @A2::ISA = 'A1';
    package main;
    is(A2->foo(), "foo");
    is(do { eval 'A2::foo()'; $@ ? 1 : 0}, 1);
    is(A2->foo(), "foo");
}

## This test was totally misguided.  It passed before only because the
## code to determine if a package was loaded used to look for the hash
## %Foo::Bar instead of the package Foo::Bar:: -- and Config.pm just
## happens to export %Config.
#  {
#      is(do { use Config; eval 'Config->foo()';
#  	      $@ =~ /^\QCan't locate object method "foo" via package "Config" at/ ? 1 : $@}, 1);
#      is(do { use Config; eval '$d = bless {}, "Config"; $d->foo()';
#  	      $@ =~ /^\QCan't locate object method "foo" via package "Config" at/ ? 1 : $@}, 1);
#  }

# test error messages if method loading fails
my $e;

eval '$e = bless {}, "E::A"; E::A->foo()';
like ($@, qr/^\QCan't locate object method "foo" via package "E::A" at/);
eval '$e = bless {}, "E::B"; $e->foo()';
like ($@, qr/^\QCan't locate object method "foo" via package "E::B" at/);
eval 'E::C->foo()';
like ($@, qr/^\QCan't locate object method "foo" via package "E::C" (perhaps /);

eval 'UNIVERSAL->E::D::foo()';
like ($@, qr/^\QCan't locate object method "foo" via package "E::D" (perhaps /);
eval 'my $e = bless {}, "UNIVERSAL"; $e->E::E::foo()';
like ($@, qr/^\QCan't locate object method "foo" via package "E::E" (perhaps /);

$e = bless {}, "E::F";  # force package to exist
eval 'UNIVERSAL->E::F::foo()';
like ($@, qr/^\QCan't locate object method "foo" via package "E::F" at/);
eval '$e = bless {}, "UNIVERSAL"; $e->E::F::foo()';
like ($@, qr/^\QCan't locate object method "foo" via package "E::F" at/);

# SUPER:: pseudoclass
@Saab::ISA = "Souper";
sub Souper::meth { @_ }
@OtherSaab::ISA = "OtherSouper";
sub OtherSouper::meth { "Isidore Ropen, Draft Manager" }
{
   my $o = bless [], "Saab";
   package Saab;
   my @ret = $o->SUPER::meth('whatever');
   ::is $ret[0], $o, 'object passed to SUPER::meth';
   ::is $ret[1], 'whatever', 'argument passed to SUPER::meth';
   @ret = Saab->SUPER::meth;
   ::is $ret[0], 'Saab', "package name passed to SUPER::meth";
   @ret = OtherSaab->SUPER::meth;
   ::is $ret[0], 'OtherSaab',
      "->SUPER::meth uses current package, not invocant";
}  
() = *SUPER::;
{
   local our @ISA = "Souper";
   is eval { (main->SUPER::meth)[0] }, 'main',
      'Mentioning *SUPER:: does not stop ->SUPER from working in main';
}
{
    BEGIN {
        *Mover:: = *Mover2::;
        *Mover2:: = *foo;
    }
    package Mover;
    no strict;
    # Not our(@ISA), because the bug we are testing for interacts with an
    # our() bug that cancels this bug out.
    @ISA = 'door';
    sub door::dohtem { 'dohtem' }
    ::is eval { Mover->SUPER::dohtem; }, 'dohtem',
        'SUPER inside moved package';
    undef *door::dohtem;
    *door::dohtem = sub { 'meth' };
    ::is eval { Mover->SUPER::dohtem; }, 'meth',
        'SUPER inside moved package respects method changes';
}

package foo120694 {
    BEGIN { our @ISA = qw(bar120694) }

    sub AUTOLOAD {
        my $self = shift;
        local our $recursive = $recursive;
        return "recursive" if $recursive++;
        return if our $AUTOLOAD eq 'DESTROY';
        $AUTOLOAD = "SUPER:" . substr $AUTOLOAD, rindex($AUTOLOAD, ':');
        return $self->$AUTOLOAD(@_);
    }
}
package bar120694 {
    sub AUTOLOAD {
        return "xyzzy";
    }
}
is bless( [] => "foo120694" )->plugh, 'xyzzy',
    '->SUPER::meth autoloading uses parent of current pkg';


# failed method call or UNIVERSAL::can() should not autovivify packages
is( $::{"Foo::"} || "none", "none");  # sanity check 1
is( $::{"Foo::"} || "none", "none");  # sanity check 2

is( UNIVERSAL::can("Foo", "boogie") ? "yes":"no", "no" );
is( $::{"Foo::"} || "none", "none");  # still missing?

is( Foo->UNIVERSAL::can("boogie")   ? "yes":"no", "no" );
is( $::{"Foo::"} || "none", "none");  # still missing?

is( Foo->can("boogie")              ? "yes":"no", "no" );
is( $::{"Foo::"} || "none", "none");  # still missing?

is( eval 'Foo->boogie(); 1'         ? "yes":"no", "no" );
is( $::{"Foo::"} || "none", "none");  # still missing?

is(do { eval 'Foo->boogie()';
	  $@ =~ /^\QCan't locate object method "boogie" via package "Foo" (perhaps / ? 1 : $@}, 1);

eval 'sub Foo::boogie { "yes, sir!" }';
is( $::{"Foo::"} ? "ok" : "none", "ok");  # should exist now
is( Foo->boogie(), "yes, sir!");

# TODO: universal.t should test NoSuchPackage->isa()/can()

# This is actually testing parsing of indirect objects and undefined subs
#   print foo("bar") where foo does not exist is not an indirect object.
#   print foo "bar"  where foo does not exist is an indirect object.
eval 'sub AUTOLOAD { "ok ", shift, "\n"; }';
ok(1);

# Bug ID 20010902.002 (#7609)
is(
    eval q[
	my $x = 'x'; # Lexical or package variable, 5.6.1 panics.
	sub Foo::x : lvalue { $x }
	Foo->$x = 'ok';
    ] || $@, 'ok'
);

# An autoloaded, inherited DESTROY may be invoked differently than normal
# methods, and has been known to give rise to spurious warnings
# eg <200203121600.QAA11064@gizmo.fdgroup.co.uk>

{
    use warnings;
    my $w = '';
    local $SIG{__WARN__} = sub { $w = $_[0] };

    sub AutoDest::Base::AUTOLOAD {}
    @AutoDest::ISA = qw(AutoDest::Base);
    { my $x = bless {}, 'AutoDest'; }
    $w =~ s/\n//g;
    is($w, '');
}

# [ID 20020305.025 (#8788)] PACKAGE::SUPER doesn't work anymore

package main;
our @X;
package Amajor;
sub test {
    push @main::X, 'Amajor', @_;
}
package Bminor;
use base qw(Amajor);
package main;
sub Bminor::test {
    $_[0]->Bminor::SUPER::test('x', 'y');
    push @main::X, 'Bminor', @_;
}
Bminor->test('y', 'z');
is("@X", "Amajor Bminor x y Bminor Bminor y z");

package main;
for my $meth (['Bar', 'Foo::Bar'],
	      ['SUPER::Bar', 'main::SUPER::Bar'],
	      ['Xyz::SUPER::Bar', 'Xyz::SUPER::Bar'])
{
    fresh_perl_is(<<EOT,
package UNIVERSAL; sub AUTOLOAD { my \$c = shift; print "\$c \$AUTOLOAD\\n" }
sub DESTROY {} # prevent AUTOLOAD being called on DESTROY
package Xyz;
package main; Foo->$meth->[0]();
EOT
	"Foo $meth->[1]",
	{ switches => [ '-w' ] },
	"check if UNIVERSAL::AUTOLOAD works",
    );
}

# Test for #71952: crash when looking for a nonexistent destructor
# Regression introduced by fbb3ee5af3d4
{
    fresh_perl_is(<<'EOT',
sub M::DESTROY; bless {}, "M" ; print "survived\n";
EOT
    "survived",
    {},
	"no crash with a declared but missing DESTROY method"
    );
}

# Test for calling a method on a packag name return by a magic variable
sub TIESCALAR{bless[]}
sub FETCH{"main"}
my $kalled;
sub bolgy { ++$kalled; }
tie my $a, "";
$a->bolgy;
is $kalled, 1, 'calling a class method via a magic variable';

{
    package NulTest;
    sub meth { 1 }

    package main;
    eval {
        NulTest->${ \"meth\0Whoops" };
    };
    like $@, qr/Can't locate object method "meth\0Whoops" via package "NulTest" at/,
            "method lookup is nul-clean";

    *NulTest::AUTOLOAD = sub { our $AUTOLOAD; return $AUTOLOAD };

    like(NulTest->${ \"nul\0test" }, qr/nul\0test/, "AUTOLOAD is nul-clean");
}


{
    fresh_perl_is(
    q! sub T::DESTROY { $x = $_[0]; } bless [], "T";!,
    "DESTROY created new reference to dead object 'T' during global destruction.",
    {},
	"DESTROY creating a new reference to the object generates a warning."
    );
}

# [perl #43663]
{
    $::{"Just"} = \1;
    sub Just::a_japh { return "$_[0] another Perl hacker," }
    is eval { "Just"->a_japh }, "Just another Perl hacker,",
	'constants do not interfere with class methods';
}

# [perl #109264]
{
    no strict 'vars';
    sub bliggles { 1 }
    sub lbiggles :lvalue { index "foo", "f" }
    ok eval { main->bliggles(my($foo,$bar)) },
      'foo->bar(my($foo,$bar)) is not called in lvalue context';
    ok eval { main->bliggles(our($foo,$bar)) },
      'foo->bar(our($foo,$bar)) is not called in lvalue context';
    ok eval { main->bliggles(local($foo,$bar)) },
      'foo->bar(local($foo,$bar)) is not called in lvalue context';
    ok eval { () = main->lbiggles(my($foo,$bar)); 1 },
      'foo->lv(my($foo,$bar)) is not called in lvalue context';
    ok eval { () = main->lbiggles(our($foo,$bar)); 1 },
      'foo->lv(our($foo,$bar)) is not called in lvalue context';
    ok eval { () = main->lbiggles(local($foo,$bar)); 1 },
      'foo->lv(local($foo,$bar)) is not called in lvalue context';
}

{
   # AUTOLOAD and DESTROY can be declared without a leading sub,
   # like BEGIN and friends.
   package NoSub;

   eval 'AUTOLOAD { our $AUTOLOAD; return $AUTOLOAD }';
   ::ok( !$@, "AUTOLOAD without a leading sub is legal" );

   eval "DESTROY { ::pass( q!DESTROY without a leading sub is legal and gets called! ) }";
   {
      ::ok( NoSub->can("AUTOLOAD"), "...and sets up an AUTOLOAD normally" );
      ::is( eval { NoSub->bluh }, "NoSub::bluh", "...which works as expected" );
   }
   { bless {}, "NoSub"; }
}

{
    # [perl #124387]
    my $autoloaded;
    package AutoloadDestroy;
    sub AUTOLOAD { $autoloaded = 1 }
    package main;
    bless {}, "AutoloadDestroy";
    ok($autoloaded, "AUTOLOAD called for DESTROY");

    # 127494 - AUTOLOAD for DESTROY was called without setting $AUTOLOAD
    my %methods;
    package AutoloadDestroy2;
    sub AUTOLOAD {
        our $AUTOLOAD;
        (my $method = $AUTOLOAD) =~ s/.*:://;
        ++$methods{$method};
    }
    package main;
    # this cached AUTOLOAD as the DESTROY method
    bless {}, "AutoloadDestroy2";
    %methods = ();
    my $o = bless {}, "AutoloadDestroy2";
    # this sets $AUTOLOAD to "AutoloadDestroy2::foo"
    $o->foo;
    # this would call AUTOLOAD without setting $AUTOLOAD
    undef $o;
    ok($methods{DESTROY}, "\$AUTOLOAD set correctly for DESTROY");
}

eval { () = 3; new {} };
like $@,
     qr/^Can't call method "new" without a package or object reference/,
    'Err msg from new{} when stack contains a number';
eval { () = "foo"; new {} };
like $@,
     qr/^Can't call method "new" without a package or object reference/,
    'Err msg from new{} when stack contains a word';
eval { () = undef; new {} };
like $@,
     qr/^Can't call method "new" without a package or object reference/,
    'Err msg from new{} when stack contains undef';

package egakacp {
  our @ISA = 'ASI';
  sub ASI::m { shift; "@_" };
  my @a = (bless([]), 'arg');
  my $r = SUPER::m{@a};
  ::is $r, 'arg', 'meth{@array}';
  $r = SUPER::m{}@a;
  ::is $r, 'arg', 'meth{}@array';
  $r = SUPER::m{@a}"b";
  ::is $r, 'arg b', 'meth{@array}$more_args';
}

# [perl #114924] SUPER->meth
@SUPER::ISA = "SUPPER";
sub SUPPER::foo { "supper" }
is "SUPER"->foo, 'supper', 'SUPER->meth';

sub flomp { "flimp" }
sub main::::flomp { "flump" }
is "::"->flomp, 'flump', 'method call on ::';
is "::main"->flomp, 'flimp', 'method call on ::main';
eval { ""->flomp };
like $@,
     qr/^Can't call method "flomp" without a package or object reference/,
    'method call on empty string';
is "3foo"->CORE::uc, '3FOO', '"3foo"->CORE::uc';
{ no strict; @{"3foo::ISA"} = "CORE"; }
is "3foo"->uc, '3FOO', '"3foo"->uc (autobox style!)';

# *foo vs (\*foo)
sub myclass::squeak { 'eek' }
eval { *myclass->squeak };
like $@,
     qr/^Can't call method "squeak" without a package or object reference/,
    'method call on typeglob ignores package';
eval { (\*myclass)->squeak };
like $@,
     qr/^Can't call method "squeak" on unblessed reference/,
    'method call on \*typeglob';
*stdout2 = *STDOUT;  # stdout2 now stringifies as *main::STDOUT
 sub IO::Handle::self { $_[0] }
# This used to stringify the glob:
is *stdout2->self, (\*stdout2)->self,
  '*glob->meth is equiv to (\*glob)->meth';
sub { $_[0] = *STDOUT; is $_[0]->self, \$::h{k}, '$pvlv_glob->meth' }
 ->($::h{k});

# Test that PL_stashcache doesn't change the resolution behaviour for file
# handles and package names.
SKIP: {
    skip_if_miniperl('file handles as methods requires loading IO::File', 26);
    require Fcntl;

    foreach (qw (Count::DATA Count Colour::H1 Color::H1 C3::H1)) {
	eval qq{
            package $_;

            sub getline {
                return "method in $_";
            }

            1;
        } or die $@;
    }

    BEGIN {
	*The::Count:: = \*Count::;
    }

    is(Count::DATA->getline(), 'method in Count::DATA',
       'initial resolution is a method');
    is(The::Count::DATA->getline(), 'method in Count::DATA',
       'initial resolution is a method in aliased classes');

    require Count;

    is(Count::DATA->getline(), "one! ha ha ha\n", 'file handles take priority');
    is(The::Count::DATA->getline(), "two! ha ha ha\n",
       'file handles take priority in aliased classes');

    eval q{close Count::DATA} or die $!;

    {
	no warnings 'io';
	is(Count::DATA->getline(), undef,
	   "closing a file handle doesn't change object resolution");
	is(The::Count::DATA->getline(), undef,
	   "closing a file handle doesn't change object resolution in aliased classes");
}

    undef *Count::DATA;
    is(Count::DATA->getline(), 'method in Count::DATA',
       'undefining the typeglob does change object resolution');
    is(The::Count::DATA->getline(), 'method in Count::DATA',
       'undefining the typeglob does change object resolution in aliased classes');

    is(Count->getline(), 'method in Count',
       'initial resolution is a method');
    is(The::Count->getline(), 'method in Count',
       'initial resolution is a method in aliased classes');

    eval q{
        open Count, '<', $INC{'Count.pm'}
            or die "Can't open $INC{'Count.pm'}: $!";
1;
    } or die $@;

    is(Count->getline(), "# zero! ha ha ha\n", 'file handles take priority');
    is(The::Count->getline(), 'method in Count', 'but not in an aliased class');

    eval q{close Count} or die $!;

    {
	no warnings 'io';
	is(Count->getline(), undef,
	   "closing a file handle doesn't change object resolution");
    }

    undef *Count;
    is(Count->getline(), 'method in Count',
       'undefining the typeglob does change object resolution');

    open Colour::H1, 'op/method.t' or die $!;
    while (<Colour::H1>) {
	last if /^__END__/;
    }
    open CLOSED, 'TEST' or die $!;
    close CLOSED or die $!;

    my $fh_start = tell Colour::H1;
    my $data_start = tell DATA;
    is(Colour::H1->getline(), <DATA>, 'read from a file');
    is(Color::H1->getline(), 'method in Color::H1',
       'initial resolution is a method');

    *Color::H1 = *Colour::H1{IO};

    is(Colour::H1->getline(), <DATA>, 'read from a file');
    is(Color::H1->getline(), <DATA>,
       'file handles take priority after io-to-typeglob assignment');

    *Color::H1 = *CLOSED{IO};
    {
	no warnings 'io';
	is(Color::H1->getline(), undef,
	   "assigning a closed a file handle doesn't change object resolution");
    }

    undef *Color::H1;
    is(Color::H1->getline(), 'method in Color::H1',
       'undefining the typeglob does change object resolution');

    *Color::H1 = *Colour::H1;

    is(Color::H1->getline(), <DATA>,
       'file handles take priority after typeglob-to-typeglob assignment');

    seek Colour::H1, $fh_start, Fcntl::SEEK_SET() or die $!;
    seek DATA, $data_start, Fcntl::SEEK_SET() or die $!;

    is(Colour::H1->getline(), <DATA>, 'read from a file');
    is(C3::H1->getline(), 'method in C3::H1', 'initial resolution is a method');

    *Copy:: = \*C3::;
    *C3:: = \*Colour::;

    is(Colour::H1->getline(), <DATA>, 'read from a file');
    is(C3::H1->getline(), <DATA>,
       'file handles take priority after stash aliasing');

    *C3:: = \*Copy::;

    is(C3::H1->getline(), 'method in C3::H1',
       'restoring the stash returns to a method');
}

# RT #123619 constant class name should be read-only

{
    sub RT123619::f { chop $_[0] }
    eval { 'RT123619'->f(); };
    like ($@, qr/Modification of a read-only value attempted/, 'RT #123619');
}

# RT#130496: assertion failure when looking for a method of undefined name
# on an unblessed reference
fresh_perl_is('eval { {}->$x }; print $@;',
              "Can't call method \"\" on unblessed reference at - line 1.",
              {},
              "no crash with undef method name on unblessed ref");

# cperl #444: a static method call, bound at compile-time to the sub of
# the class [cperl #329], does the method resolution when the sub was
# removed later.
{
    package GH444::Base;
    sub new { bless {base => 1}, shift }
    sub hi { "Base::hi" }
    package GH444::Kid;
    our @ISA = ('GH444::Base');
    sub new { bless {kid => 1}, shift }
    sub hi { "Kid::hi" }
    sub ho { "Kid::ho" }
    package GH444::Auto;
    our @ISA = ('GH444::Base');
    our $AUTOLOAD;
    sub gone { "Auto::gone" }
    sub AUTOLOAD { "AUTOLOAD $AUTOLOAD" }
    package GH444::XSBase;
    sub SvREFCNT { "XSBase::SvREFCNT" }
    package main;
    sub gh444_new  { GH444::Kid->new() }
    # the plain static calls, the others are inlined with a cvcheck guard
    sub gh444_hi   { no inline; GH444::Kid->hi }
    sub gh444_ho   { no inline; GH444::Kid->ho }
    sub gh444_gone { GH444::Auto->gone }
    sub gh444_xs   { Internals->SvREFCNT }

    is(gh444_hi(), 'Kid::hi', 'static method call');
    {
        no warnings 'redefine';
        local *GH444::Kid::hi = sub { "local hi" };
        is(gh444_hi(), 'local hi', 'static method call with local *name = sub');
    }
    is(gh444_hi(), 'Kid::hi', 'static method call after local *name = sub');
    {
        local *GH444::Kid::hi;
        is(gh444_hi(), 'Base::hi', 'static method call with local *name');
    }
    is(gh444_hi(), 'Kid::hi', 'static method call after local *name');
    {
        no warnings 'redefine';
        *GH444::Kid::hi = sub { "new hi" };
    }
    is(gh444_hi(), 'new hi', 'static method call of a redefined sub');
    undef *GH444::Kid::hi;
    is(gh444_hi(), 'Base::hi', 'static method call after undef *name');
    is(gh444_hi(), 'Base::hi', 'static method call after undef *name, cached');
    {
        no warnings 'redefine';
        *GH444::Kid::hi = sub { "again hi" };
    }
    is(gh444_hi(), 'again hi', 'static method call of a sub defined again');

    undef *GH444::Kid::new;
    delete $GH444::Kid::{new};
    my $o = gh444_new();
    is(ref $o, 'GH444::Kid', 'static method call after delete $Class::{name}');
    ok($o->{base}, 'static method call of the inherited method');

    undef *GH444::Kid::ho;
    eval { gh444_ho() };
    like($@, qr/^Can't locate object method "ho" via package "GH444::Kid" /,
         'static method call of a removed sub without inherited method');
    undef *GH444::Kid::hi;
    delete $GH444::Base::{hi};
    eval { gh444_hi() };
    like($@, qr/^Can't locate object method "hi" via package "GH444::Kid" /,
         'static method call after the inherited method was deleted');

    undef *GH444::Auto::gone;
    is(gh444_gone(), 'AUTOLOAD GH444::Auto::gone',
       'static method call after undef *name with AUTOLOAD');

    {
        local @Internals::ISA = ('GH444::XSBase');
        local *Internals::SvREFCNT;
        is(gh444_xs(), 'XSBase::SvREFCNT',
           'static XS method call with local *name');
    }

    class GH444::CP { method hi { "CP::hi" } }
    class GH444::CC is GH444::CP { method hi { "CC::hi" } }
    sub gh444_class { GH444::CC->hi }
    is(gh444_class(), 'CC::hi', 'static class method call');
    {
        local *GH444::CC::hi;
        is(gh444_class(), 'CP::hi', 'static class method call with local *name');
    }
    is(gh444_class(), 'CC::hi', 'static class method call after local *name');
    undef *GH444::CC::hi;
    is(gh444_class(), 'CP::hi', 'static class method call after undef *name');
}

# cperl #464: a constant object as invocant is not bound at compile-time
# by its stringification, its overloading needs no ""
{
    package GH464; use overload '+' => sub { 42 };
    sub m464 { "m464:" . ref $_[0] }
    package GH464::Sub; our @ISA = ('GH464');
    package main;
    use constant GH464_O => bless [], 'GH464';
    use constant GH464_S => bless {}, 'GH464::Sub';
    is(GH464_O->m464, 'm464:GH464', 'method call on a constant object');
    is(GH464_S->m464, 'm464:GH464::Sub', 'inherited method call on a constant object');
}

# cperl #458: a static method call does the method resolution when the
# GV it is bound to was removed from the stash: by delete, by clearing
# the stash (Class::Unload) or when the stash was freed.
{
    package GH458::Base;
    sub new { "Base::new" }
    sub hi { "Base::hi" }
    package GH458::Kid;
    our @ISA;
    sub new { "Kid::new" }
    sub hi { "Kid::hi" }
    sub ho { "Kid::ho" }
    sub he { "Kid::he" }
    package GH458::Unl;
    sub m1 { "Unl::m1" }
    sub m2 { "Unl::m2" }
    package GH458::Clr;
    sub m1 { "Clr::m1" }
    package GH458::Und;
    sub m1 { "Und::m1" }
    package GH458::Gone;
    sub m1 { "Gone::m1" }
    package GH458::XSBase;
    sub SvREADONLY { "XSBase::SvREADONLY" }
    package main;
    # the plain static calls, the others are inlined with a cvcheck guard
    sub gh458_new { GH458::Kid->new }
    sub gh458_hi  { GH458::Kid->hi }
    sub gh458_ho  { no inline; GH458::Kid->ho }
    sub gh458_he  { GH458::Kid->he }
    sub gh458_u1  { GH458::Unl->m1 }
    sub gh458_u2  { no inline; GH458::Unl->m2 }
    sub gh458_clr { GH458::Clr->m1 }
    sub gh458_und { GH458::Und->m1 }
    sub gh458_gone { GH458::Gone->m1 }
    sub gh458_xs  { Internals->SvREADONLY }
    my $call = sub {
        my $r = eval { $_[0]->() };
        defined $r ? $r : $@ =~ s/ at .*//sr;
    };
    my $nometh = qr/^Can't locate object method "(\w+)" via package "GH458::\w+"/;

    is($call->(\&gh458_hi), 'Kid::hi', 'static method call');
    delete $GH458::Kid::{hi};
    like($call->(\&gh458_hi), $nometh, 'inlined static method call after delete $Class::{name}');
    delete $GH458::Kid::{ho};
    like($call->(\&gh458_ho), $nometh, 'static method call after delete $Class::{name}');
    @GH458::Kid::ISA = ('GH458::Base');
    is($call->(\&gh458_hi), 'Base::hi', 'deleted static method: inherited after @ISA change');
    like($call->(\&gh458_ho), $nometh, 'deleted static method: not inherited');

    # Moo extends replacing new
    delete $GH458::Kid::{new};
    is($call->(\&gh458_new), 'Base::new', 'deleted static method: inherited new');
    { no strict 'refs'; *{"GH458::Kid::new"} = sub { "Kid::new2" } }
    is($call->(\&gh458_new), 'Kid::new2', 'static method call of a new sub');

    my $gv = delete $GH458::Kid::{he};
    like($call->(\&gh458_he), $nometh, 'static method call after delete');
    $GH458::Kid::{he} = $gv;
    is($call->(\&gh458_he), 'Kid::he', 'static method call after the GV is back');

    # Class::Unload: delete all symbols
    for my $sym (keys %GH458::Unl::) { delete $GH458::Unl::{$sym} }
    like($call->(\&gh458_u1), $nometh, 'inlined static method call after unload');
    like($call->(\&gh458_u2), $nometh, 'static method call after unload');
    eval 'package GH458::Unl; sub m1 { "Unl::m1 again" } sub m2 { "Unl::m2 again" } 1'
      or die $@;
    is($call->(\&gh458_u1), 'Unl::m1 again', 'inlined static method call after reload');
    is($call->(\&gh458_u2), 'Unl::m2 again', 'static method call after reload');

    %GH458::Clr:: = ();
    like($call->(\&gh458_clr), $nometh, 'static method call after %Class:: = ()');
    undef %GH458::Und::;
    like($call->(\&gh458_und), $nometh, 'static method call after undef %Class::');
    delete $GH458::{"Gone::"};
    like($call->(\&gh458_gone), qr/^Can't locate object method "m1" via package "GH458::Gone" \(perhaps/,
         'static method call after the stash was deleted');

    {
        local @Internals::ISA = ('GH458::XSBase');
        delete local $Internals::{SvREADONLY};
        is($call->(\&gh458_xs), 'XSBase::SvREADONLY',
           'static XS method call after delete $Class::{name}');
    }
    like($call->(\&gh458_xs), qr/^Usage: Internals::SvREADONLY/,
         'static XS method call after the GV is back');

    # the stash is deleted or replaced, but kept alive by an object
    package GH458::Kept { sub m1 { "Kept::m1" } }
    package GH458::Old  { sub m1 { "Old::m1" } }
    package GH458::New  { sub m1 { "New::m1" } }
    sub gh458_kept { GH458::Kept->m1 }
    sub gh458_old  { GH458::Old->m1 }
    my $kept = bless {}, 'GH458::Kept';
    my $old  = bless {}, 'GH458::Old';
    delete $GH458::{"Kept::"};
    like($call->(\&gh458_kept), qr/^Can't locate object method "m1" via package "GH458::Kept" \(perhaps/,
         'static method call after the stash was deleted, kept alive');
    *GH458::Old:: = *GH458::New::;
    is($call->(\&gh458_old), 'New::m1', 'static method call after the stash was replaced');

    # the same GV back in its stash is bound again
    package GH458::Back { sub m1 { "Back::m1" } }
    sub gh458_back  { GH458::Back->m1 }
    sub gh458_backn { no inline; GH458::Back->m1 }
    {
        delete local $GH458::Back::{m1};
        like($call->(\&gh458_back), $nometh, 'static method call with delete local');
    }
    is($call->(\&gh458_back), 'Back::m1', 'inlined static method call after delete local');
    is($call->(\&gh458_backn), 'Back::m1', 'static method call after delete local');
    SKIP: {
        skip_if_miniperl("no B with miniperl", 1);
        require B;
        ok(!(B::svref_2object(\*GH458::Back::m1)->GvFLAGS & 0x200),
           'the GV back in its stash is bound again (no GVf_REMOVED)');
    }
}

# numeric constant invocants keep their type, they are no class names. [cperl #470]
{
    sub UNIVERSAL::cperl_selfxor { $_[0] ^ $_[0] }
    is(42->cperl_selfxor, 0, "IV const invocant is not stringified");
    is(42.5->cperl_selfxor, 0, "NV const invocant is not stringified");
}

__END__
#FF9900
#F78C08
#FFA500
#FF4D00
#FC5100
#FF5D00
