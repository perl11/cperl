#!./perl
# mpb -Dx t/op/class.t 2>&1 | grep -A1 Foo::
BEGIN {
    #chdir 't' if -d 't';
    #require './test.pl';
}
local($\, $", $,) = (undef, ' ', '');
print "1..124\n";
my $test = 1;

# allow has hash fields (YAML::Mo)
my %h=(has,1);

class Foo {
  has $a = 0;
  has $b = 1;
  #method new         { bless [$a,$b], ref $self ? ref $self : $self }

  method meth1 {
    print "ok $test # Foo->meth1 w/ $self\n"; $test++; 
    $a + 1
  }
  multi method mul1 (Foo $self, Int $a) {
    print "ok $test # Foo->mul1\n"; $test++;
    $a * $b
  }
  # no multi dispatch yet
  #multi method mul1 (Int $a) { print "ok $test\n"; $test++; $self->a * $a }
  #multi method mul1 (Num $a) { $self->a * $a; print "ok $test\n"; $test++ }
  #multi method mul1 (Str $a) { $self->a . $a; print "ok $test\n"; $test++ }

  sub sub1 ($c)              { print "ok $test # Foo::sub1\n"; $test++; $a - $c }
}
print __PACKAGE__ ne 'main' ? "not " : "", "ok ", $test++," # curstash\n";

my $c = new Foo;
print ref $c ne "Foo" ? "not " : "", "ok ", $test++, " # ref \$c\n";
print ref Foo->new ne "Foo" ? "not " : "", "ok ", $test++, " # readonly name\n";
my $m = $c->meth1;
print $m != 1 ? "not " : "", "ok ", $test++, " # \$c->meth1\n";
$m = $c->mul1(0);
print $m != 0 ? "not " : "", "ok ", $test++, " # \$c->mul1\n";
print Foo::sub1(1) != -1 ? "not " : "", "ok ", $test++, " # sub1\n";
eval "Foo->sub1(1);";
print $@ =~ /Invalid method/ ? "" : "not ",
  "ok $test # class sub as method should error\n"; $test++;
eval "Foo::meth1('Foo');";
print $@ =~ /Invalid subroutine/ ? "" : "not ",
  "ok $test # class method as sub should error also\n"; $test++;

# created accessors
print $c->a != 0 ? "not " : "", "ok ", $test++, " # \$c->a read\n";
$c->a = 1;
print $c->a != 1 ? "not " : "", "ok ", $test++, " # \$c->a :lvalue write\n";

# allow class as methodname (B), deal with reserved names: method, class, multi
package Baz;
sub class { print "ok $test # Baz::class\n"; $test++ }
sub meth ($self) :method { print "ok $test # :method w/ self \n"; $test++ }
package main;
sub Bar::class { print "ok $test # Bar::class\n"; $test++ }
Bar::class();
Baz->class();
Bar->class();
Baz->meth();

# code compiled later in a closed class: the lookup of an overridable
# builtin or of the sort vars must not die with a restricted hash error.
# Before the lexical $b below.
class EvalM { has $s = 5; has %h = (k => 1); has @a = (3,1,2);
  sub helper { "h@_" }
  method builtins { eval q{ join("-", uc("a"), lc "B", sprintf("%d", $s),
                                 keys %h, helper(1)) } // $@ }
  method sorted { eval q{ join ",", sort { $a <=> $b } @a } // $@ }
  method newsub { eval q{ sub added { 1 } 1 } ? "added" : $@ }
}
{
  my $o = EvalM->new;
  my $r = $o->builtins;
  print $r eq "A-b-5-k-h1" ? "" : "not ",
    "ok $test # builtins in a string eval in a method # $r\n"; $test++;
  $r = $o->sorted;
  print $r eq "1,2,3" ? "" : "not ",
    "ok $test # sort block in a string eval in a method # $r\n"; $test++;
  $r = $o->newsub;
  chomp $r;
  print $r =~ /^Attempt to access disallowed key 'added' in the restricted hash '%EvalM::'/
    && !exists $EvalM::{join} && !exists $EvalM::{uc} ? "" : "not ",
    "ok $test # a closed class still rejects new subs # $r\n"; $test++;
  $r = eval q{ package EvalM; join "", reverse(split //, "ab"), ucfirst "c" }
       // $@;
  print $r eq "baC" ? "" : "not ",
    "ok $test # builtins in the package of a closed class # $r\n"; $test++;
}

# methods can only be deleted from a class :open
class ClosedD { sub helper { 1 } method m { 2 } }
class OpenD :open { sub helper { 1 } method m { 2 } }
{
  my @r = map { eval $_ ? "ok" : $@ }
    'undef &ClosedD::helper; 1', 'undef &ClosedD::m; 1',
    'delete $ClosedD::{helper}; 1', 'delete $ClosedD::{m}; 1';
  tr/\n//d for @r;  # t/TEST rejects multi-line output
  print $r[0] =~ /^Cannot undef a method of the closed class ClosedD /
    && $r[1] =~ /^Cannot undef a method of the closed class ClosedD /
    && ClosedD->new->m == 2 && ClosedD::helper() == 1 ? "" : "not ",
    "ok $test # no undef of a method of a closed class # @r[0,1]\n"; $test++;
  print $r[2] =~ /^Attempt to delete readonly key 'helper' from a restricted hash/
    && $r[3] =~ /^Attempt to delete readonly key 'm' from a restricted hash/
    && ClosedD->can("m") && ClosedD->can("helper") ? "" : "not ",
    "ok $test # no delete of a method of a closed class # @r[2,3]\n"; $test++;
  @r = map { eval $_ ? "ok" : $@ }
    'undef &OpenD::helper; 1', 'delete $OpenD::{m}; 1';
  print "@r" eq "ok ok" && !OpenD->can("m") ? "" : "not ",
    "ok $test # methods of a class :open can be deleted # @r\n"; $test++;
}

# a const array or hash field is constant with its elements
class ConstE { has @ca :const = (1,2); has %ch :const = (k => 1);
  has @a = (1); has %h = (k => 1);
  method wr { join "", map { eval { $_->(); 1 } ? "changed " : "" }
      sub { $ca[0] = 9 }, sub { $_++ for @ca }, sub { push @ca, 3 },
      sub { $ch{k} = 2 }, sub { delete $ch{k} }, sub { $ch{n} = 1 } }
  method rd { "@ca $ch{k} " . join(",", map { $_ * 2 } @ca) }
  method plain { $a[0] = 5; $h{k} = 6; delete $h{k}; push @a, 7;
                 "@a " . keys %h }
}
{
  my $o = ConstE->new;
  my $r = $o->wr . (eval { $o->ca[1] = 8; 1 } ? "changed " : "")
                 . (eval { $o->ch{k} = 8; 1 } ? "changed " : "");
  print $r eq "" && $o->rd eq "1 2 1 2,4"
    && ConstE->new([4,5])->rd eq "4 5 1 8,10" ? "" : "not ",
    "ok $test # elements of const array and hash fields # $r\n"; $test++;
  $r = $o->plain;
  print $r eq "5 7 0" ? "" : "not ",
    "ok $test # elements of the other fields may change # $r\n"; $test++;
}

# a string eval in a method binds the fields of the object
class EvalF { has $s = 1; has @a = (1); has %h = (k => 1); has $c :const = 3;
  method rd { eval q{ "$s @a $h{k} $c" } // $@ }
  method direct { "$s @a $h{k} $c" }
  method wr { eval q{ push @a, 9; $h{k} = 9; $s = $s + 1; $s .= "x"; 1 }
              or $@ }
  method wc { eval q{ $c = 4; 1 } ? "changed" : "died" }
  method shadow { my $s = "my"; eval q{ $s } }
  method nested { eval q{ eval q{ $s } } }
  method inner { eval q{ my $f = sub { $s . @a }; $f->() } }
  method closure { my $f = sub { eval q{ $s } }; $f->() }
  method sig ($x) { eval q{ "$s$x" } }
  method twice { join "", map { eval q{ $s++ } } 1, 2 }
  method later { sub { eval q{ "$s @a $h{k}" } } }
  method setter { sub { eval q{ $s = $_[0]; push @a, $_[0]; 1 } or $@ } }
  method deep { sub { sub { eval q{ eval q{ $s } } } } }
}
class EvalG is EvalF { has $t = 2; method tt { eval q{ $t . $self->s } } }
role EvalR { has $r = 3; has @ra = (1); method rm { eval q{ "$r @ra" } } }
class EvalC does EvalR { has $x = 0;
  method lr { sub { eval q{ "$r $x @ra" } } }
  method cm { eval q{ "$r $x @ra" } }
  method shadow { my $r = "my"; eval q{ $r } } }
{
  my $o = EvalF->new(8, [5,6], {k => 7});
  my $r = $o->rd;
  print $r eq "8 5 6 7 3" && $r eq $o->direct ? "" : "not ",
    "ok $test # fields in a string eval in a method # $r\n"; $test++;
  $r = $o->wr . " " . $o->direct . " " . $o->wc . " " . EvalF->new->direct;
  print $r eq "1 9x 5 6 9 9 3 died 1 1 1 3" ? "" : "not ",
    "ok $test # the eval changes the fields of the object, not the defaults"
    . " # $r\n"; $test++;
  $r = join " ", $o->shadow, $o->nested, $o->inner, $o->closure,
                 $o->sig("z");
  print $r eq "my 9x 9x3 9x 9xz" ? "" : "not ",
    "ok $test # shadowed field, nested eval, closures and the eval # $r\n";
  $test++;
  $o = EvalF->new(5);
  $r = $o->twice . $o->s;
  print $r eq "567" ? "" : "not ",
    "ok $test # the eval is bound for each call # $r\n"; $test++;
  $r = EvalG->new(4, [1], {k => 1}, 3, 6)->tt;
  print $r eq "64" ? "" : "not ",
    "ok $test # inherited method and field in an eval # $r\n"; $test++;
  $o = EvalC->new(5, 7, [8]);
  $r = join "|", $o->rm, $o->cm, $o->shadow;
  print $r eq "7 8|7 5 8|my" ? "" : "not ",
    "ok $test # fields of a role in an eval # $r\n"; $test++;
  # an eval in a closure, called after its method returned
  my ($f, $g, $d, $l) = ($o->lr);
  { my $p = EvalF->new(4, [1,2], {k => 3});
    ($g, $d, $l) = ($p->setter, $p->deep, $p->later);
    $r = $l->();
  }
  $r .= "|" . $f->() . "|" . $g->(6) . "|" . $l->() . "|" . $d->()->()
      . "|" . EvalF->new->direct;
  print $r eq "4 1 2 3|7 5 8|1|6 1 2 6 3|6|1 1 1 3" ? "" : "not ",
    "ok $test # eval in a closure called after its method # $r\n"; $test++;
  my @w;
  { local $SIG{__WARN__} = sub { push @w, @_ };
    $r = eval q{ class EvalN { has $s = 1;
                   method m { sub EvalN::nm { eval q{ 1 + 1 } } nm() } }
                 EvalN->new->m }; }
  print $r == 2 && !@w ? "" : "not ",
    "ok $test # eval in a named sub in a method # $r @w\n"; $test++;
  # the closure holds the object
  { package EvalD; our $d = 0; }
  class EvalK { has $s = 1; method later { sub { eval q{ $s } } }
                method DESTROY { $EvalD::d++ } }
  $f = EvalK->new(2)->later;
  $r = $EvalD::d . $f->();
  undef $f;
  print $r eq "02" && $EvalD::d == 1 ? "" : "not ",
    "ok $test # the closure with an eval keeps its object # $r $EvalD::d\n";
  $test++;
}

# custom new
class Baz1 is Foo {}
print scalar @Baz1::ISA != 2 ? "not " : "", "ok ", $test++, " # \@Baz1::ISA\n";
print $Baz1::ISA[0] ne "Foo" ? "not " : "", "ok ", $test++, " # Foo\n";
print $Baz1::ISA[1] ne "Mu"  ? "not " : "", "ok ", $test++, " # Mu\n";
my $b = new Baz1;
print ref $b ne "Baz1" ? "not " : "", "ok ", $test++, " # ref \$b=",ref $b,"\n";
# compose fields
print !defined $b->a ? "not " : "", "ok ", $test++, " # \$b->a copied class w/ custom new\n";
$b->a = 1;
print $b->a != 1 ? "not " : "", "ok ", $test++, " # \$b->a = 1 copied\n";

# defaults. skipping over Foo1::new
role Foo1 { has $a = 0 }
class Baz2 is Foo1 {}
my $b1 = new Baz2;
# compose fields
print $b1->a != 0 ? "not " : "", "ok ", $test++, " # \$b1->a copied role\n";
$b1->a = 1;
print $b1->a != 1 ? "not " : "", "ok ", $test++, " # \$b1->a = 1 copied role\n";

class Baz3 { has @a; has %h; }
my Baz3 $b3 = new Baz3; # b3 must be typed, not inferred yet
$b3->a = (0,1);
print scalar $b3->a != 2 ? "not " : "", "ok ", $test++, " # array field\n";
#print $b3->a;
$b3->h = (has => "field");
print $b3->h != 1 ? "not " : "", "ok ", $test++, " # hash field\n";
#print scalar $b3->h, $b3->h;

# compose role methods #311
role Foo2 {
  has $a = 1;
  method foo2 {
    print "ok $test # copied method\n"; $test++;
    print $a != 1       ? "not " : "", "ok ", $test++, " # role lex field\n";
    print $self->a != 1 ? "not " : "", "ok ", $test++, " # role meth field\n";
  }
}
class Baz4 does Foo2 {
  method test {
    $self->foo2;
    # no lex field here
    print $self->a != 1 ? "not " : "", "ok ", $test++, " # class meth field\n";
  }
}
print "ok $test # parsed role composition\n"; $test++;
my $b4 = new Baz4;
if (1) {
  $b4->test; # type adjustment for does (copied roles)
  $b4->foo2;
} else {
  print "ok $test # TODO type adjustment for does (copied roles)\n"; $test++;
  print "ok $test #  -\"-\n"; $test++;
}

class Baz5 {
  has int $i;
}
use types 'strict'; # for easier $@ catching
my $b5;
eval { $b5 = new Baz5("wrong") };
my $typeerr = qr/^Type of arg \$i to Baz5 must be int \(not Str\)/;
my $typewarn = qr/^Type of arg \$i to Baz5 should be int \(not Str\)/;
print $@ =~ $typewarn ? "" : "not ", "ok ", $test++,
  " # compile-time typecheck Mu::new fields\n";
print $b5 && $b5->i ? "not " : "", "ok ", $test++, " # value\n";

eval { $b5 = new Baz5(1, "wrong"); }; #  arity check
print $@ =~ /Too many arguments for method / ? "" : "not ", "ok ", $test++,
  " # arity check Mu::new fields\n";
$@ = '';

my $xx = "wrong";
eval { $b5 = new Baz5($xx) };
print $@ =~ $typewarn ? "" : "not ", "ok ", $test++,
  " # run-time typecheck Mu::new fields\n";
print $b5 && $b5->i ? "not " : "", "ok ", $test++, " # value\n";

# used to crash with wrong padoffset [cperl #311]
role Foo3 {
  has $a3 = 2;
  has $b3 = 2;
}
class Bar3 does Foo3 does Foo2 { #a3 b3 a
  method test {
    $self->foo2;
    print $self->a  != 1 ? "not " : "", "ok ", $test++, " # copied role lex field\n";
    print $self->b3 != 2 ? "not " : "", "ok ", $test++, " # copied role meth field\n";
  }
}

my $b_3 = new Bar3;
my @b_f = $b_3->fields;
print @b_f == 3 ? "" : "not ", "ok $test # 3 fields composed\n"; $test++;
print $b_f[0]->name eq '$a3' ? "" : "not ", "ok $test # \$a3\n"; $test++;
print $b_f[1]->name eq '$b3' ? "" : "not ", "ok $test # \$b3\n"; $test++;
#print $b_f[2]->name eq '$a'  ? "" : "not ", "ok $test # \$a\n"; $test++;
# print "'",$_->name,",'" for @b_f;
$b_3->test;

# A role method with a shifted field index gets its own deep copy of the
# optree: regex, s///e, tr, split, sort, loop labels, multideref.
our $g = "G";
role R5 {
  has $f = 7;
  method m {
    my ($x, $y) = (3, $main::g);
    my %h = (k => [10, 20]);
    my $s = "a1b2c3";
    my @d = $s =~ /(\d)/g;
    (my $t = $s) =~ s/(\d)/$1*2/ge;
    (my $u = $s) =~ tr/a-c/A-C/;
    my @sp = split /\d/, $s;
    my @o = reverse sort @d;
    my $n = 0;
  OUTER: for my $i (1..5) { next OUTER if $i == 2; last if $i == 4; $n += $i }
    "f=$f x=$x y=$y d=@d t=$t u=$u sp=@sp o=@o n=$n h=$h{k}[1]";
  }
}
role P5 { has $p1 = 1; has $p2 = 2; }
class Plain5 does R5 { }
class Shifted5 does P5 does R5 { }
my $want = "f=7 x=3 y=G d=1 2 3 t=a2b4c6 u=A1B2C3 sp=a b c o=3 2 1 n=4 h=20";
print Plain5->new->m eq $want ? "" : "not ", "ok $test # shared role method\n"; $test++;
print Shifted5->new->m eq $want ? "" : "not ", "ok $test # cloned role method\n"; $test++;

# Mu::new uses the field defaults of the class block, not the current pad
class Def6 { has $x = 1; has @a = (1,2); has $s = "s"; }
sub new_def6 { my ($p, $q, $r, $t) = (7, 8, 9, 10); Def6->new }
my $d6 = new_def6();
print $d6->x." ".scalar($d6->a)." ".$d6->s eq "1 2 s" ? "" : "not ",
  "ok $test # Mu::new defaults in a sub\n"; $test++;
$d6->x = 5;
print Def6->new->x == 1 ? "" : "not ", "ok $test # defaults not shared\n"; $test++;
my $v6 = 3;
my $a6 = Def6->new($v6);
$v6 = 4;
print $a6->x == 3 ? "" : "not ", "ok $test # new copies the args\n"; $test++;
$a6 = Def6->new(1);
eval { $a6->x = 2 };
print !$@ && $a6->x == 2 ? "" : "not ", "ok $test # new arg not readonly $@\n"; $test++;
# a class in a string eval: its pad is gone at run-time
eval 'class Eval6 { has $v = 42; } 1' or print "# $@";
sub new_eval6 { my @x = (1..20); Eval6->new }
print new_eval6()->v == 42 ? "" : "not ", "ok $test # class from eval\n"; $test++;
# unknown field type is a compile error, not a crash
eval 'class Bad6 { has NoSuchClass6 $x; } 1';
print $@ =~ /^No such class NoSuchClass6/ ? "" : "not ",
  "ok $test # has with unknown type\n"; $test++;

# classes use the C3 mro, with next::method [cperl #312]
# miniperl cannot load mro.so, classes stay dfs there
if (!defined &DynaLoader::boot_DynaLoader) {
  print "ok $_ # skip miniperl has no mro\n" for $test .. $test+2;
  $test += 3;
} else {
  eval q{
class A7 { method m7 { "A" } }
class B7 is A7 { method m7 { "B" . $self->next::method } }
class C7 is A7 { method m7 { "C" . $self->next::method } }
class D7 is B7 is C7 { method m7 { "D" . $self->next::method } }
print mro::get_mro("D7") eq "c3" ? "" : "not ", "ok $test # class mro is c3\n"; $test++;
print D7->new->m7 eq "DBCA" ? "" : "not ", "ok $test # next::method in classes\n"; $test++;
class E7 is B7 is C7 { use mro 'dfs'; }
print "@{mro::get_linear_isa('E7')}" eq "E7 B7 A7 Mu C7" ? "" : "not ",
  "ok $test # use mro dfs in a class\n"; $test++;
    1;
  } or die $@;
}

# an empty method signature () with the { on the next line counted
# the line twice [cperl #453]
eval q{
class L8 {
  method m8 ()
  { __LINE__ }
  method n8 ()
  {
    __LINE__ }
}
print L8->new->m8 . " " . L8->new->n8 eq "4 7" ? "" : "not ",
  "ok $test # method () line numbers\n"; $test++;
1;
} or die $@;

# class and role without a name are plain words, e.g. a -role import
# argument.  This was a syntax error [cperl #472]
eval q{
my @a = (-role, -class);
print "@a" eq "-role -class" ? "" : "not ",
  "ok $test # -role -class barewords\n"; $test++;
sub role { "r9" }
print role() eq "r9" ? "" : "not ",
  "ok $test # role() user sub\n"; $test++;
1;
} or print "not ok $test # $@\n", "not ok ", $test+1, "\n";

# class :open is not closed: subs may be added and replaced at run-time,
# and its accessors are not folded [cperl #315]
eval q{
class Open1 :open { has $f = 1; method m { "m" . $self->f } }
class Open2 is Open1 :open { has $g = 2 }
class Closed1 { has $f = 1 }
my $o = Open1->new;
eval q{ sub Open1::added { "added" . $_[0]->f } };
print !$@ && $o->added eq "added1" ? "" : "not ",
  "ok $test # sub added to a class :open $@\n"; $test++;
my Open1 $t = Open1->new;
my $before = $t->m . $t->f;
{ no warnings; eval q{ *Open1::m = sub { "patched" }; *Open1::f = sub { "F" } }; }
print $before eq "m11" && $t->m . $t->f eq "patchedF" ? "" : "not ",
  "ok $test # method and accessor of a class :open replaced\n"; $test++;
eval q{ sub Closed1::added { 1 } };
print $@ =~ /Closed1/ ? "" : "not ",
  "ok $test # a class is closed by default\n"; $test++;
eval { push @Open1::ISA, "Closed1" };
print $@ =~ /read-only/ ? "" : "not ",
  "ok $test # \@ISA of a class :open is read-only\n"; $test++;
my $s = Open2->new;
eval q{ sub Open2::x { "x" . $_[0]->g } };
print !$@ && $s->x eq "x2" && $s->added eq "added1" ? "" : "not ",
  "ok $test # is PARENT :open $@\n"; $test++;
eval q{ class Open3 :opened { } };
print $@ =~ /Invalid class declaration/ ? "" : "not ",
  "ok $test # no class :opened\n"; $test++;
1;
} or print "not ok $test # $@\n" x 6;

# an op with a target must not take a field as its target lexical, it
# wrote to the default value of the class, not to the object
eval q{
no types; # int * int is not an int with strict types
class Targ {
  has $x = 1; has $s = "a"; has int $n = 1; has str $t = "a";
  method add  { $x = $x + 1; $x }
  method cat  { $s .= "y"; $s }
  method cat2 { my $o = "z"; $s = "x$o"; $s }
  method spf  { $s = sprintf("%s:%s", $x, $s); $s }
  method nadd { $n += 2; $n = $n * 3; $n }
  method napp { $t .= "b"; $t }
}
for (['add', 2, 'x'], ['cat', 'ay', 's'], ['cat2', 'xz', 's'],
     ['spf', '1:a', 's'], ['nadd', 9, 'n'], ['napp', 'ab', 't']) {
  my ($m, $exp, $f) = @$_;
  my $o = Targ->new;
  my $def = Targ->new->$f;
  my $got = $o->$m;
  print $got eq $exp && $o->$f eq $exp && Targ->new->$f eq $def ? "" : "not ",
    "ok $test # field as target lexical: $m\n"; $test++;
}
1;
} or print "not ok $test # $@\n" x 6;

# a closure in a method uses the fields of the object, not the default
# values of the class
eval q{
no types;
class Clos {
  has $x = 1; has $s = "a";
  method rd     { my $f = sub { $x }; $x = 3; $f->() }
  method wr     { my $f = sub { $x = 9 }; $f->(); $x }
  method targ   { my $f = sub { $x = $x + 5; $s .= "b"; "$x$s" }; $f->() }
  method nested { my $f = sub { my $g = sub { $x = $x * 2; $x }; $g->() + 1 };
                  $x = 4; $f->() }
  method shadow { my $s = "my"; my $f = sub { "$s$x" }; $f->() }
  method acc    { my $f = sub { $self->x . $s }; $x = 2; $f->() }
  method sig ($a) { my $f = sub { $x += $a; $x }; $f->() }
  method counter { sub { ++$x } }
}
for (['rd', 3, 3, 'a'], ['wr', 9, 9, 'a'], ['targ', '6ab', 6, 'ab'],
     ['nested', 9, 8, 'a'], ['shadow', 'my1', 1, 'a'], ['acc', '2a', 2, 'a'],
     ['sig', 11, 11, 'a']) {
  my ($m, $exp, $x, $s) = @$_;
  my $o = Clos->new;
  my $got = $m eq 'sig' ? $o->$m(10) : $o->$m;
  my $d = Clos->new;
  print $got eq $exp && $o->x eq $x && $o->s eq $s && $d->x == 1 && $d->s eq 'a'
    ? "" : "not ", "ok $test # field in a closure in a method: $m\n"; $test++;
}
my ($o, $p) = (Clos->new, Clos->new);
my ($f, $g) = ($o->counter, $p->counter);
$f->(); $f->(); $g->();
print $o->x == 3 && $p->x == 2 && Clos->new->x == 1 ? "" : "not ",
  "ok $test # each closure has its object\n"; $test++;

role ClosR { has $r1 = 1; has $r2 = 2;
  method rr { my $f = sub { $r2 = $r2 + 1; "$r1 $r2" }; $f->() } }
class ClosD does ClosR { has $d = 0 }
class ClosE does ClosR { has $e1 = 5; has $e2 = 6; has $e3 = 7 }
my ($d, $e) = (ClosD->new, ClosE->new);
print $d->rr eq "1 3" && $d->r2 == 3 && $d->d == 0
  && $e->rr eq "1 3" && $e->r2 == 3 && $e->e1 . $e->e2 . $e->e3 eq "567"
  && ClosE->new->r2 == 2 ? "" : "not ",
  "ok $test # field in a closure in a method of a role\n"; $test++;
1;
} or print "not ok $test # $@\n" x 9;

# the scalar fields of a role are lexicals in the methods of the
# composing class, as its own fields
eval q{
no types;
use strict;
role RLex1 { has $r1 = 1; has $r2 = 2; method rr { "$r1 $r2" } }
role RLex2 { has int $n = 1; has $c :const = 5; has $s = "a" }
role RLex3 does RLex1 { has $r3 = 3; method r3m { "$r2 $r3" } }
class RLexD does RLex1 { has $d = 0;
  method get { "$d $r2" }
  method set { $r2 = 7; $r1 . $r2 } }
class RLexE does RLex2 does RLex1 { has $e = 9;
  method targ { $n += 2; $s .= "b"; $s = "x$s"; "$n $s $c $r1 $e" }
  method clos { my $f = sub { $s = $s . "z"; $r2++; "$s $r2" }; $f->() } }
class RLexF does RLex2 {
  method only { my $f = sub { $s }; $s = "q"; $f->() } }
class RLexG does RLex3 { method g { $r1 . $r2 . $r3 } }
my $o = RLexD->new;
print $o->get eq "0 2" && $o->set eq "17" && $o->r2 == 7 && $o->rr eq "1 7"
  && RLexD->new->r2 == 2 ? "" : "not ",
  "ok $test # field of a role in a method of the class\n"; $test++;
$o = RLexE->new;
print $o->targ eq "3 xab 5 1 9" && $o->n == 3 && $o->s eq "xab"
  && RLexE->new->s eq "a" && RLexE->new->n == 1 ? "" : "not ",
  "ok $test # field of a role as target lexical\n"; $test++;
print $o->clos eq "xabz 3" && $o->r2 == 3 && RLexE->new->r2 == 2 ? "" : "not ",
  "ok $test # field of a role in a closure\n"; $test++;
print RLexF->new->only eq "q" && RLexF->new->s eq "a" ? "" : "not ",
  "ok $test # class with only the fields of a role\n"; $test++;
$o = RLexG->new;
print $o->g eq "123" && $o->r3m eq "2 3" ? "" : "not ",
  "ok $test # field of a role of a role\n"; $test++;
eval q{ class RLexH does RLex2 { method w { $c = 1 } } };
print $@ =~ /Can't modify const field \$c of class RLexH/ ? "" : "not ",
  "ok $test # const field of a role\n"; $test++;
1;
} or print "not ok $test # $@\n" x 6;

# the array and hash fields are lexicals in the methods too, also the
# ones of a role: bound to the fields of the object by methstart
eval q{
no types;
use strict;
class AggC {
  has @a = (1,2);
  has %h = (k => 1);
  has $n = 0;
  ADJUST { push @a, 3 }
  method add { push @a, 4; $h{z} = 9; $n = @a; "$n $#a $a[0] $h{k}" }
  method loop { my $s = 0; $s += $_ for @a; $_ *= 2 for @a; "$s:@a" }
  method set { @a = (7,8); %h = (x => 1); delete $h{x}; scalar(@a) . keys %h }
  method gen { sub { push @a, 10; scalar @a } }
  method rec ($d) { push @a, $d; $d ? $self->rec($d-1) : scalar @a }
  method ref { \@a }
  my method priv { scalar @a }
  method viapriv { push @a, 0; $self->&priv }
}
my ($o, $p) = (AggC->new, AggC->new);
print $o->add eq "4 3 1 1" && join(",", $o->a) eq "1,2,3,4"
  && join(",", sort $o->h) eq "1,9,k,z" && join(",", $p->a) eq "1,2,3"
  && join(",", $p->h) eq "k,1" ? "" : "not ",
  "ok $test # array and hash field in a method\n"; $test++;
print $p->loop eq "6:2 4 6" && join(",", AggC->new->a) eq "1,2,3" ? "" : "not ",
  "ok $test # foreach aliases the array field\n"; $test++;
print $p->set eq "20" && join(",", $p->a) eq "7,8" && !$p->h ? "" : "not ",
  "ok $test # assign to the array and hash field\n"; $test++;
my ($g, $g2) = ($o->gen, $p->gen);
print $g->() == 5 && $g->() == 6 && $g2->() == 3 && scalar($o->a) == 6
  ? "" : "not ",
  "ok $test # array field in a closure\n"; $test++;
print $p->rec(2) == 6 && $p->viapriv == 7 ? "" : "not ",
  "ok $test # array field with recursion, in a lexical method\n"; $test++;
push @{$p->ref}, 99;
print +($p->a)[-1] == 99 && !eval { AggC->add; 1 }
  && $@ =~ /^Cannot invoke method "add" on a non-instance/ ? "" : "not ",
  "ok $test # ref of the array field, class as invocant\n"; $test++;

role AggR { has @ra = (1); has %rh = (a => 1);
  method radd { push @ra, 5; $rh{b} = 2; scalar(@ra) . keys %rh } }
class AggD does AggR { has $d = 0; has @own = (5);
  method both { push @ra, 9; push @own, 6; $rh{c} = 3;
                "@ra|@own|" . join(",", sort keys %rh) }
  method clos { my $f = sub { push @ra, 7; scalar @ra }; $f->() } }
class AggE does AggR { method cnt { scalar(@ra) . keys %rh } }
$o = AggD->new;
print $o->radd eq "22" && $o->both eq "1 5 9|5 6|a,b,c" && $o->clos == 4
  && join(",", $o->ra) eq "1,5,9,7" && AggD->new->both eq "1 9|5 6|a,c"
  ? "" : "not ",
  "ok $test # array and hash field of a role\n"; $test++;
$o = AggE->new;
print $o->radd eq "22" && $o->cnt eq "22" && AggE->new->cnt eq "11"
  ? "" : "not ",
  "ok $test # class with only the fields of a role\n"; $test++;

class AggP1 { has $p = 1; has @pa = (1); method pp { push @pa, 2; "@pa" } }
class AggP2 { has $q = 1; has @qa = (3); method qq { push @qa, 4; "@qa" } }
class AggM is AggP1 is AggP2 { has @ma = (8); method mm { push @ma, 9; "@ma" } }
$o = AggM->new;
print $o->pp eq "1 2" && $o->qq eq "3 4" && $o->mm eq "8 9"
  && join(",", $o->qa) eq "3,4" && join(",", AggM->new->qa) eq "3"
  ? "" : "not ",
  "ok $test # array field in the method of the second parent\n"; $test++;
1;
} or print "not ok $test # $@\n" x 9;

# the scalar fields in lexical and anonymous methods, which are not in
# the stash
eval q{
no types;
use strict;
my @w; local $SIG{__WARN__} = sub { push @w, @_ };
class LexM { has $s = 1; has $c :const = 4;
  my method priv { $s }
  my method setp ($v) { $s = $v; $s + $c }
  my method clo { my $f = sub { $s .= "x"; $s }; $f->() }
  method n { $s = 5; $self->&priv }
  method w ($v) { $self->&setp($v) }
  method cl { $self->&clo }
  method anon { my $m = method { $s * 2 }; $self->$m }
  method anon2 { my $m = method ($k) { $s = $k; $s }; $self->$m(11) }
  method shadow { my $s = 8; my $m = method { $s }; $self->$m }
  method nest { my $f = sub { my $m = method { $s = $s + 1 }; $self->$m };
                $f->() }
}
my $o = LexM->new;
print $o->n == 5 && $o->w(7) == 11 && $o->s == 7 && LexM->new->s == 1
  ? "" : "not ",
  "ok $test # field in a lexical method\n"; $test++;
print $o->cl eq "7x" && $o->s eq "7x" && LexM->new->s == 1 ? "" : "not ",
  "ok $test # field in a closure in a lexical method\n"; $test++;
print $o->anon2 == 11 && $o->anon == 22 && $o->s == 11 && LexM->new->s == 1
  ? "" : "not ",
  "ok $test # field in an anonymous method\n"; $test++;
print $o->shadow == 8 && $o->nest == 12 && $o->s == 12 && LexM->new->s == 1
  ? "" : "not ",
  "ok $test # shadowed field, anonymous method in a closure\n"; $test++;

role LexR { has $r = 3;
  my method rp { $r }
  method pub { $r = $r + 1; $self->&rp }
  method am { my $m = method { ++$r }; $self->$m } }
class LexD does LexR { has $x = 0; has $y = 0;
  my method dp { "$r$x" }
  method both { $x = 2; $self->&dp } }
class LexE does LexR { }
my $d = LexD->new;
print $d->pub == 4 && $d->both eq "42" && $d->am == 5 && $d->x == 2
  && LexE->new->am == 4 && LexD->new->r == 3 ? "" : "not ",
  "ok $test # field of a role in lexical and anonymous methods\n"; $test++;
print !@w ? "" : "not ",
  "ok $test # the object of a class is of the type of its role # @w\n";
$test++;

# a refaliased scalar has field is the alias for the rest of the call,
# also in the closures of the method; the field of the object is kept
{ use feature 'refaliasing'; no warnings 'experimental::refaliasing';
  role RefR { has $rs = 5; method rm { \$rs = \6; $rs } method rg { $rs } }
  class RefA does RefR { has $s = 1; has $t = 2;
    method m { \$s = \7; $s }
    method v { my $x = 5; \$s = \$x; $x = 6; $s }
    method w { \$s = \my $y; $s = 3; "$y" . $self->g }
    method l ($v) { \($s, $t) = (\$v, \$v); $v++; "$s$t" }
    method c { \$s = \8; my $f = sub { $s }; $f->() }
    method d { \$s = \9; die "d\n" }
    method dm { \$rs = \9; $rs . $self->rg }
    method g { $s } }
  my $a = RefA->new;
  my $e = eval { $a->d } // $@;
  chomp $e; # no multi-line test output
  my $r = join "|", $a->m, $a->g, $a->v, $a->w, $a->l(4), $a->c,
               $e, $a->g, $a->rm, $a->rg, $a->dm, $a->rg;
  print $r eq "7|1|6|31|55|8|d|1|6|5|95|5" ? "" : "not ",
    "ok $test # refaliased scalar has fields # $r\n"; $test++;
}

# classes and roles nested in the block of a class
{ class NestA { has $x = 1;
    class NestB { has $y = 2; method yy { $y } }
    role NestR { has $r = 3; method rr { $r } }
    method xx { $x }
    class NestC is NestA does NestR { has $z = 4;
      class NestD { method dd { "d" } }
      method zz { $z . $self->xx . $self->rr } }
    method after { "a$x" } }
  my $r = join "|", NestA->new->xx, NestB->new->yy, NestC->new->zz,
               NestD->new->dd, NestC->new->after, NestC->new(5)->x;
  print $r eq "1|2|413|d|a1|5" ? "" : "not ",
    "ok $test # nested classes # $r\n"; $test++;
}
1;
} or print "not ok $test # $@\n" x 8;
