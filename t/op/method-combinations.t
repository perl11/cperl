#!./perl
# method combinations :before :after :around [cperl #98]
# See perlclass "METHOD COMBINATIONS".

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    skip_all_if_miniperl("no XS mro with miniperl");
}
use strict;
plan(tests => 67);

our @log;
sub logged { my $l = join " ", @log; @log = (); $l }

# --- order, args and return values in one class

class A {
  method m ($x) { push @main::log, "A::m($x)"; "A$x" }
  method m ($x) :before { push @main::log, "A:before($x)"; "ignored" }
  method m ($x) :after  { push @main::log, "A:after($x)"; "ignored" }
}
is(A->new->m(1), "A1", 'return value of the primary method');
is logged(), "A:before(1) A::m(1) A:after(1)", 'before, primary, after';

# the primary method is declared after the combinations
class A2 {
  method m :before { push @main::log, "b" }
  method m { push @main::log, "p"; "A2" }
}
is(A2->new->m, "A2", 'primary declared after a combination');
is logged(), "b p", 'order with a later primary';

# --- inheritance: before most specific first, after least specific first

class B is A {
  method m ($x) :before { push @main::log, "B:before($x)" }
  method m ($x) :after  { push @main::log, "B:after($x)" }
  method m ($x) :around {
    push @main::log, "B:around>";
    my $r = "[" . $self->next::method($x) . "]";
    push @main::log, "B:around<";
    $r
  }
}
is(B->new->m(2), "[A2]", 'around wraps the result');
is logged(), "B:around> B:before(2) A:before(2) A::m(2) A:after(2) B:after(2) B:around<",
   'around outermost, inherited combinations';

class C is B {
  method m ($x) { push @main::log, "C::m"; "C" . $self->next::method($x) }
}
is(C->new->m(3), "[CA3]", 'next::method in the primary continues with the next primary');
is logged(), "B:around> B:before(3) A:before(3) C::m A::m(3) A:after(3) B:after(3) B:around<",
   'combinations run once around a next::method chain';

# --- C3 diamond

class DA {
  method m { push @main::log, "DA"; "DA" }
  method m :before { push @main::log, "DA:b" }
  method m :after  { push @main::log, "DA:a" }
  method m :around { push @main::log, "DA:r"; $self->next::method }
}
class DB is DA {
  method m :before { push @main::log, "DB:b" }
  method m :after  { push @main::log, "DB:a" }
  method m :around { push @main::log, "DB:r"; $self->next::method }
}
class DC is DA {
  method m { push @main::log, "DC"; "DC" . $self->next::method }
  method m :before { push @main::log, "DC:b" }
  method m :around { push @main::log, "DC:r"; $self->next::method }
}
class DD is DB is DC {
  method m :after { push @main::log, "DD:a" }
}
is(join(",", @{mro::get_linear_isa("DD")}), "DD,DB,DC,DA,Mu", 'C3 mro');
is(DD->new->m, "DCDA", 'diamond result');
is logged(), "DB:r DC:r DA:r DB:b DC:b DA:b DC DA DA:a DB:a DD:a",
   'diamond: arounds and befores in mro order, afters reversed';
is(DB->new->m, "DA", 'the parent alone');
is logged(), "DB:r DA:r DB:b DA:b DA DA:a DB:a", 'the parent has its own effective method';
is(DD->new->m, "DCDA", 'cache per invocant class');
is logged(), "DB:r DC:r DA:r DB:b DC:b DA:b DC DA DA:a DB:a DD:a", 'cache switched back';

# a plain method in the diamond does not hide the combinations
class PX { method m { push @main::log, "PX"; "PX" } }
class PY { method m :before { push @main::log, "PY:b" } method m { "PY" } }
class PZ is PX is PY { }
is(PZ->new->m, "PX", 'the first primary method in the mro');
is logged(), "PY:b PX", 'combination of a later class in the mro';

# --- context

class CX {
  method m { wantarray ? "list" : defined(wantarray) ? "scalar" : "void" }
  method m :before { push @main::log, defined(wantarray) ? "def" : "void" }
}
{
  my @l = CX->new->m;
  my $s = CX->new->m;
  is "@l $s", "list scalar", 'context of the primary method';
  is logged(), "void void", 'before methods in void context';
}
class CY {
  method m { return (1, 2, 3) }
  method m :around {
    my @r = $self->next::method;
    my $n = $self->next::method;
    (@r, "n=$n")
  }
}
is(join(",", CY->new->m), "1,2,3,n=3", 'context through next::method of an around');
{
  my $s = CY->new->m;
  is $s, "n=3", 'scalar context of the around';
}

# --- exceptions

class EX {
  method m { push @main::log, "prim"; 1 }
  method m :before { die "before died\n" }
  method m :after { push @main::log, "after" }
}
ok(!eval { EX->new->m; 1 }, 'die in before');
is $@, "before died\n", 'exception of the before method';
is logged(), "", 'neither primary nor after method called';
class EY {
  method m { die "prim died\n" }
  method m :after { push @main::log, "after" }
}
ok(!eval { EY->new->m; 1 }, 'die in the primary');
is logged(), "", 'no after method';

# --- around without next::method

class AN {
  method m { "prim" }
  method m :around { "short" }
  method m :before { push @main::log, "b" }
}
is(AN->new->m, "short", 'around without next::method');
is logged(), "", 'short circuits the before method';

# --- arguments

class AR {
  method m ($a, $b) { "$a+$b" }
  method m ($a, $b) :before { push @main::log, "b($a,$b)" }
  method m ($a, $b) :around { $self->next::method($a * 10, $b * 10) }
}
is(AR->new->m(1, 2), "10+20", 'around changes the args');
is logged(), "b(10,20)", 'before gets the args of next::method';

# --- caller, can, next::can, recursion

class CL {
  method m { (caller(0))[3] . "/" . (caller(1))[3] }
  method m :before { push @main::log, (caller(0))[3] . "/" . (caller(1))[3] }
}
sub outer { CL->new->m }
is(outer(), "CL::m/main::outer", 'caller in the primary method');
is logged(), "CL::m:before/main::outer", 'caller in the before method, no combinator frame';
is(ref(CL->can("m")), "CODE", 'can');
is(CL->can("m")->(CL->new), "CL::m/", 'calling the result of can applies the combinations');
is logged(), "CL::m:before/", 'combinations via can';

class NC {
  method m { "nc" }
  method m :around { my $c = $self->next::can; ref($c) . ":" . $self->$c() }
}
is(NC->new->m, "CODE:nc", 'next::can from an around');

class RR {
  method m ($n) { $n ? $n + $self->m($n - 1) : 0 }
  method m ($n) :before { push @main::log, $n }
}
is(RR->new->m(3), 6, 'recursion');
is logged(), "3 2 1 0", 'combinations on each recursion';

# goto &NAME continues with the primary method, as next::method
class GA {
  method m ($x) { "GA($x)" }
  method m ($x) :before { push @main::log, "b" }
  method g ($x) { goto &m }
}
is(GA->new->g(5), "GA(5)", 'goto &method');
is logged(), "", 'goto calls only the primary method';

# --- errors

ok(!eval { class NP { method nn :before { 1 } } NP->new->nn; 1 }, 'no primary method');
like $@, qr/^Can't locate object method "nn" via package "NP"/, 'no primary method error';
ok !eval { class NB { method m { 1 } method m :before { $self->next::method } }
           NB->new->m; 1 }, 'next::method from a before method';
like $@, qr/^next::method cannot be called from the :before method NB::m:before/,
   'next::method from a before method error';
eval q{ sub foo :before { 1 } };
like $@, qr/^The :before attribute is only allowed for named methods in a class or role/,
   ':before outside a class';
eval q{ package PK; sub foo :method :after { 1 } };
like $@, qr/^The :after attribute is only allowed for named methods/, ':after in a package';
eval q{ class E1 { method m :before :after { 1 } } };
like $@, qr/^Too many method combination attributes for E1::m/, 'two kinds';
eval q{ class E2 { multi method m (Int $x) :around { 1 } } };
like $@, qr/^A multi method cannot have the :around attribute/, 'multi method combination';

# --- redefinition replaces the combination of the class

{
  no warnings 'redefine';
  class RD {
    method m { "1" }
    method m :before { push @main::log, "b1" }
    method m :before { push @main::log, "b2" }
    method m { "2" }
  }
}
is(RD->new->m, "2", 'redefined primary method');
is logged(), "b2", 'redefined before method';

# --- roles

role R {
  method m :before { push @main::log, "R:b" }
  method m :after  { push @main::log, "R:a" }
}
class RC does R { method m { push @main::log, "RC"; "RC" } }
is(RC->new->m, "RC", 'role combinations');
is logged(), "R:b RC R:a", 'role combinations order';
role R2 { method m { push @main::log, "R2"; "R2" } }
class RE does R2 { method m :before { push @main::log, "RE:b" } }
is(RE->new->m, "R2", 'role method as primary of the class combination');
is logged(), "RE:b R2", 'role primary order';
role R3 { method m { "R3" } method m :around { "<" . $self->next::method . ">" } }
class RF does R3 { method m { "RF" } }
is(RF->new->m, "<RF>", 'the primary method of the class wins over the role');

# --- multi methods: the combinations apply around the selected candidate

class MA {
  multi method m (Int $x) { push @main::log, "Int"; "Int" }
  multi method m (Str $x) { push @main::log, "Str"; "Str" }
  method m ($x) :before { push @main::log, "b($x)" }
}
is(MA->new->m(1) . MA->new->m("a"), "IntStr", 'multi with combinations');
is logged(), "b(1) Int b(a) Str", 'before each candidate';
class MB is MA {
  method m ($x) :around { "[" . $self->next::method($x) . "]" }
  multi method m (Num $x) { "Num" }
}
is(MB->new->m(1.5) . MB->new->m("a"), "[Num][Str]", 'subclass candidate and around');
is logged(), "b(1.5) b(a) Str", 'inherited before with a subclass candidate';

# a field accessor as primary method
class FA { has $x = 5; method x :before { push @main::log, "x:b" } }
is(FA->new->x, 5, 'field accessor as primary');
is logged(), "x:b", 'before a field accessor';

# a plain package inheriting from a class
{ package PP; our @ISA = ('MA'); }
is(PP->new->m(1), "Int", 'subclass package');
is logged(), "b(1) Int", 'combinations for a subclass package';

# --- B::Deparse

{
  my $prog = runperl(
      switches => [ '-MO=Deparse', '-Ilib' ],
      prog => 'class DP { method m ($x) { 1 } method m ($x) :before { 2 } '
            . 'method m ($x) :around { 3 } }',
      stderr => 1,
  );
  like $prog, qr/sub m \(\$self, \$x\) :method\s*\{\s*1;/, 'deparse primary method';
  like $prog, qr/sub m \(\$self, \$x\) :method :before\s*\{\s*2;/, 'deparse :before';
  like $prog, qr/sub m \(\$self, \$x\) :method :around\s*\{\s*3;/, 'deparse :around';
}

# --- threads

SKIP: {
  require Config;
  skip "no threads", 1 unless $Config::Config{useithreads};
  my $out = runperl(
      switches => [ '-Ilib' ],
      prog => 'use threads; our @l; class TA { method m { push @main::l, q(p); q(r) } '
            . 'method m :before { push @main::l, q(b) } method m :around { '
            . 'q(<) . $self->next::method . q(>) } } '
            . 'my $t = threads->create(sub { my $r = TA->new->m; $r . join(q(), @main::l) }); '
            . 'print $t->join, TA->new->m',
      stderr => 1,
  );
  # class+threads may warn during global destruction, see multi.t
  like $out, qr/^<r>bp<r>/, 'method combinations in a thread';
}
