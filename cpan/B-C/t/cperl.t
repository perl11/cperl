#! /usr/bin/env perl
# cperl specific features: native types, typed arrays, sized arrays,
# typed signatures, classes, roles, native classes and large hashes
use strict;
BEGIN {
  unshift @INC, 't';
  require TestBC;
}
use Test::More;
use Config;
if (!$Config{usecperl}) {
  plan skip_all => "cperl only";
  exit;
}
my @backends = ('C', 'C,-O3');
my @scripts = (
  ['native scalar types', <<'EOF1'],
my int $i = 40; my num $n = 1.5; my str $s = "ab";
$i += 2; $s .= "c";
print "ok\n" if $i == 42 and $n * 2 == 3 and $s eq "abc";
EOF1
  ['typed arrays', <<'EOF2'],
my int @a = (1,2,3); my num @b = (1.5,2.5);
push @a, 4; $a[0] = 10; my int @e; $e[2] = 3;
print "ok\n" if "@a" eq "10 2 3 4" and scalar(@a) == 4
  and $b[1] == 2.5 and scalar(@e) == 3 and $e[2] == 3;
EOF2
  ['sized arrays', <<'EOF3'],
my int @a[5]; $a[4] = 9;
my num @b[3] = (1.5,2.5,3.5);
print "ok\n" if scalar(@a) == 5 and $a[4] == 9 and "@b" eq "1.5 2.5 3.5";
EOF3
  ['sized array bounds', <<'EOF4'],
my int @a[5]; my $i = 5;
eval { $a[$i] = 1 };
print "ok\n" if $@ =~ /out of bounds/;
EOF4
  ['shaped arrays', <<'EOF13'],
my int @a[5]; $a[1] = 2;
my uint @u[3] = (1,2,3);
my num @n[4]; $n[0] = 1.5;
my $s = join(",", scalar(@a), $#a, $a[1], $a[4], scalar(@n), $n[0], $n[3], "@u");
my $i = 3; eval { $u[$i] = 1 }; $s .= $@ =~ /out of bounds/ ? ",B" : ",b";
# the fixed size: splice and push die at compile-time, or at run-time
eval q{my @x = splice(@a, 0, 1); 1};
$s .= $@ =~ /^Invalid modification of shaped array: splice \@a/ ? ",S" : ",s";
my $l = 1; eval { my @x = splice(@a, 0, $l) };
$s .= $@ =~ /^Invalid modification of shaped array: splice/ ? ",S" : ",s";
eval q{push @a, 1; 1}; $s .= $@ =~ /^Invalid modification of shaped array: push \@a/ ? ",P" : ",p";
eval q{my @r; push @r, "@u"; 1}; $s .= $@ =~ /^Invalid modification of shaped array/ ? ",R" : ",r";
print "ok\n" if $s eq "5,4,2,0,4,1.5,0,1 2 3,B,S,S,P,R" and scalar(@a) == 5;
EOF13
  ['typed signatures', <<'EOF5'],
sub add(int $x, int $y) :int { $x + $y }
sub rep(str $x, Int $y = 2) { $x x $y }
print "ok\n" if add(3,4) == 7 and rep("ab") eq "abab" and rep("a",3) eq "aaa";
EOF5
  ['signatures', <<'EOF6'],
sub f($x, int $y = 5, @r) { "$x $y @r" }
sub g($h, %o) { join ",", $h, map {"$_=$o{$_}"} sort keys %o }
sub h(str $s) :str { $s . "!" }
print "ok\n" if f(1) eq "1 5 " and f(1,2,3,4) eq "1 2 3 4"
  and g(1,k=>2) eq "1,k=2" and h("a") eq "a!";
EOF6
  ['signature arg count', <<'EOF7'],
sub h(str $s) :str { $s . "!" }
my $c = \&h; eval { $c->(1,2) };
print "ok\n" if $@ =~ /Too many arguments/;
EOF7
  ['large hashes', <<'EOF8'],
my %h; $h{$_} = $_*2 for 1..1000; delete $h{$_} for 1..500;
my %s = map { ("k$_" => $_) } 1..50;
print "ok\n" if scalar(keys %h) == 500 and $h{900} == 1800 and !exists $h{3}
  and join(",", map {$s{"k$_"}} 1..5) eq "1,2,3,4,5" and scalar(keys %s) == 50;
EOF8
  ['class, inheritance, fields', <<'EOF9'],
class Point { has $x = 1; has $y = 2; method sum { $self->x + $self->y } }
class Point3 is Point { method all { $self->sum } }
my Point $p = Point->new;
my $q = Point3->new;
print "ok\n" if $p->sum == 3 and $q->all == 3 and $q->isa('Point');
EOF9
  ['inherited and overridden methods', <<'EOF10'],
class Base { has $v = 1; method get { $self->v } method who { ref $self } }
class Mid is Base { }
class Leaf is Mid { method get { "L".$self->SUPER::get } }
my ($a, $b, $c) = (Base->new, Mid->new, Leaf->new);
print "ok\n" if $a->get == 1 and $b->get == 1 and $c->get eq "L1"
  and $b->who eq "Mid" and $c->who eq "Leaf";
EOF10
  ['role', <<'EOF11'],
role Greet { method hi { "hi" } }
class Person does Greet { has $v = 1; method get { $self->v } }
my $o = Person->new;
print "ok\n" if $o->hi eq "hi" and $o->get == 1;
EOF11
  ['native class', <<'EOF12'],
class Nat :native { has int $a = 3; has int $b = 4; }
my $n = Nat->new;
print "ok\n" if $n->a + $n->b == 7;
EOF12
);
# multi subs and methods, dispatched at run-time by the types of the
# signature of the candidates [cperl #456]. New with cperl 5.32.
push @scripts, ['multi dispatch', <<'EOF13'] if eval q{multi sub __multi_t(Int $x) {1} 1};
multi sub f(Int $x) { "i" }
multi sub f(Str $x) { "s" }
multi sub f(Num $x) { "n" }
class Sh { multi method m(Int $x) { "I" } multi method m(Str $x) { "S" } }
class Sq is Sh { multi method m(Num $x) { "N" } }
my @v = (1, "a", 1.5);
my ($s, $q) = (Sh->new, Sq->new);
my $r = join("", map { f($_) } @v) . join("", map { $s->m($_) } 1, "a")
  . join("", map { $q->m($_) } @v);
print $r eq "isnISNSN" ? "ok\n" : "$r\n";
EOF13

plan tests => @scripts * @backends;
my $num = 0;
for my $s (@scripts) {
  my ($name, $code) = @$s;
  for my $b (@backends) {
    ctestok(++$num, $b, 'ccode_cperl', $code, "$b $name");
  }
}
