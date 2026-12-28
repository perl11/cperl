#!./perl
# The fields of the other parent classes of a class, and of its roles,
# are not at the indices of the parent: its methods find them at run-time

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}
use strict;
use warnings;
no warnings 'once';

plan(tests => 50);

my @adjust;

class MA {
    has $fa = 'a';
    method geta { $fa }
    ADJUST { push @adjust, 'MA' }
}
class MB {
    has $fb = 'b';
    has $fb2 = 'b2';
    has @list = (1, 2);
    has $adj;
    method getb     { $fb }
    method getb2    { $fb2 }
    method selfb    { $self->fb . $self->fb2 }
    method setb($v) { $fb = $v }
    method setb2    { $self->fb2 = 'B2' }
    method elem     { $self->list[1] }
    method blocks   { join ',', (map { $fb2 . $_ } 1, 2),
                                sort { $fb2 cmp $fb or $a <=> $b } 2, 1 }
    ADJUST { push @adjust, 'MB'; $adj = $fb2 }
}
class MD is MA is MB {
    has $fd = 'd';
    method getd { $fd }
    method getb { 'D' . $self->SUPER::getb() }
    method parent { $self->MB::fb2 }
    ADJUST { push @adjust, 'MD' }
}

my $d = MD->new;
is(join(',', map { $_->name } MD->fields), '$fa,$fd,$fb,$fb2,@list,$adj',
   'the fields of the first parent, the class, the second parent');
is("@adjust", 'MA MB MD', 'the ADJUST blocks of both parents, then of the class');
is($d->geta, 'a', 'method of the first parent');
is($d->getd, 'd', 'method of the class');
is($d->getb2, 'b2', 'field in a method of the second parent');
is($d->selfb, 'bb2', '$self->field in a method of the second parent');
is($d->getb, 'Db', 'SUPER method of the second parent');
is($d->fb . $d->fb2, 'bb2', 'accessors of the class');
is($d->MB::fb, 'b', 'accessor of the second parent');
is($d->parent, 'b2', 'accessor of the second parent in a method');
is(join(',', $d->MB::list), '1,2', 'array accessor of the second parent');
is($d->elem, 2, 'element of an array field in a method of the second parent');
is($d->blocks, 'b21,b22,1,2', 'fields in map and sort blocks of such a method');
is($d->adj, 'b2', 'field set by the ADJUST block of the second parent');
is(MB->can('getb2')->($d), 'b2', 'method of the second parent as sub');

$d->setb('B');
$d->setb2;
is(join(',', $d->fa, $d->fd, $d->fb, $d->fb2), 'a,d,B,B2',
   'fields set in the methods of the second parent');
$d->MB::fb = 'x';
is($d->fb, 'x', 'lvalue accessor of the second parent');

# the parents themselves
@adjust = ();
my $b = MB->new;
$b->setb('B');
$b->setb2;
is(join(',', $b->getb, $b->getb2, $b->selfb, $b->adj), 'B,B2,BB2,b2',
   'object of the second parent class');
is("@adjust", 'MB', 'its ADJUST block');
is(MA->new->geta, 'a', 'object of the first parent class');
is(MD->new->getb2, 'b2', 'new object, not changed by the other');

# a subclass of it
class ME is MD { has $fe = 'e'; method gete { $fe } }
my $e = ME->new;
is(join(',', $e->geta, $e->getd, $e->getb, $e->getb2, $e->gete), 'a,d,Db,b2,e',
   'subclass of a class with two parents');
$e->setb2;
is($e->fb2, 'B2', 'field set in a method of the second parent of the parent');

# three parents
class MC { has $fc = 'c'; has $fc2 = 'c2'; method getc { $fc . $fc2 } }
class M3 is MA is MB is MC { has $f3 = 3 }
my $m3 = M3->new;
is(join(',', $m3->geta, $m3->getb, $m3->getb2, $m3->getc), 'a,b,b2,cc2',
   'three parents');

# a common parent
@adjust = ();
my $base = 0;
class Base  { has $fbase = 'base'; method getbase { $fbase }
              method setbase($v) { $fbase = $v }
              ADJUST { push @adjust, 'Base' } }
class Left  is Base { has $fl = 'l'; method getl { $fl }
                      ADJUST { push @adjust, 'Left' } }
class Right is Base { has $fr = 'r'; method getr { $fr }
                      ADJUST { push @adjust, 'Right' } }
class Both  is Left is Right { has $fx = 'x' }
my $both = Both->new;
is(join(',', map { $_->name } Both->fields), '$fbase,$fl,$fx,$fr',
   'the fields of a common parent once');
is("@adjust", 'Base Left Right', 'its ADJUST block once');
is(join(',', $both->getbase, $both->getl, $both->getr), 'base,l,r',
   'methods of both parents and the common parent');
$both->setbase('BASE');
is($both->Right::getbase, 'BASE', 'one field of the common parent');
is($both->fbase, 'BASE', 'and its accessor');
class Sub is Both { has $fs = 's'; method gets { $fs } }
is(join(',', map { Sub->new->$_ } qw(getbase getl getr gets)), 'base,l,r,s',
   'subclass of it');

# a field of the same name in two parents is one field
class NA { has $name = 'A'; method namea { $name } }
class NB { has $other = 'o'; has $name = 'B'; method nameb { $name }
           method otherb { $other } }
class ND is NA is NB { }
my $nd = ND->new;
is(join(',', map { $_->name } ND->fields), '$name,$other',
   'field of the same name in two parents');
is(join(',', $nd->namea, $nd->nameb, $nd->otherb), 'A,A,o',
   'is the field of the first parent');

# a first parent without fields
class Empty { method hello { 'hello' } }
class WithFields { has $w = 'w'; has $w2 = 'w2'; method getw { $w . $w2 } }
class EW is Empty is WithFields { has $own = 'own'; method getown { $own } }
my $ew = EW->new;
is(join(',', $ew->hello, $ew->getw, $ew->getown), 'hello,ww2,own',
   'first parent without fields');

# roles: the methods are copied with the indices of the class
role R3 {
    has $r1 = 'r1';
    has $r2 = 'r2';
    has $r3 = 'r3';
    method getr  { $r1 . $r2 . $r3 }
    method getr1 { $r1 }
    method setr3 { $r3 = 'R3' }
}
class C1 does R3 { has $x = 'x'; method getx { $x } }
class C2 does R3 { has $x = 'x'; has $y = 'y'; method getx { $x . $y } }
class C4 does R3 { has $x = 'x'; has $y = 'y'; has $z = 'z'; has $u = 'u';
                   method getx { $x . $y . $z . $u } }
for my $class (qw(C1 C2 C4)) {
    my $c = $class->new;
    is($c->getr, 'r1r2r3', "$class: three fields of a role");
    is($c->getr1, 'r1', "$class: first field of the role");
    $c->setr3;
    is(join(',', $c->getx, $c->r1, $c->r2, $c->r3),
       join(',', substr('xyzu', 0, $class eq 'C1' ? 1 : $class eq 'C2' ? 2 : 4),
            'r1', 'r2', 'R3'),
       "$class: field of the role set, not of the class");
}

# a role of the second parent
class RB does R3 { has $q = 'q'; method getq { $q } }
class RD is MA is RB { }
class RD2 is MA is RB { has $own = 'own' }
is(join(',', map { $_->name } RD->fields), '$fa,$q,$r1,$r2,$r3',
   'fields of the role of the second parent');
for my $class (qw(RD RD2)) {
    my $rd = $class->new;
    is(join(',', $rd->geta, $rd->getq, $rd->getr), 'a,q,r1r2r3',
       "$class: methods of the role of the second parent");
    $rd->setr3;
    is($rd->r3, 'R3', "$class: field of the role set");
}

# the fields of a role at small pad offsets, the field of the class at a
# large one, as with ithreads in a large file
{
    my $code = 'role PR { has $pr1 = 1; has $pr2 = 2;
                          method getpr { $pr1 . $pr2 } }
                my (' . join(',', map { "\$v$_" } 1 .. 300) . ');
                class PC does PR { has $pc = 3; method getpc { $pc } }
                my $o = PC->new;
                join(",", $o->getpc, $o->getpr, $o->pc)';
    is(eval($code) // $@, '3,12,3', 'field after 300 lexicals with a role');
}

# objects of both layouts in the same methods
{
    my @objs = (MB->new, MD->new, ME->new, M3->new, MB->new);
    $_->setb2 for @objs;
    is(join(',', map { $_->getb2 } @objs), join(',', ('B2') x 5),
       'methods with objects of the parent and its subclasses');
    is(join(',', map { $_->can('fd') ? $_->fd : '-' } @objs), '-,d,d,-,-',
       'the other fields are unchanged');
}
