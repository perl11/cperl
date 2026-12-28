#!./perl
# $obj->field of a typed lexical is folded to an oelemfast of the field

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
    skip_all_if_miniperl("needs B");
}
use strict;
use warnings;
no warnings 'once';
use B ();

plan(tests => 31);

class GA { has $a = 1; has @l = (1, 2); has $z; method geta { $a } }
class GB { has $b = 2; }
class GD is GA is GB { has $d = 3 }        # GB is not at its indices
class GE is GA { has $e = 5 }
class GOwn { has $a = 1; method a { 'own' } }
role GR { has $r = 9 }
class GDoes is GA does GR { has $x = 4 }

# the names of the ops of a sub, in execution order
sub ops {
    my $o = B::svref_2object($_[0])->START;
    my @ops;
    for (; $$o; $o = $o->next) {
        push @ops, $o->name;
    }
    join ' ', @ops;
}
sub folded   { like(ops($_[0]), qr/\boelemfast\b/, "$_[1]: oelemfast");
               unlike(ops($_[0]), qr/\bentersub\b/, "$_[1]: no call") }
sub unfolded { unlike(ops($_[0]), qr/\boelemfast\b/, "$_[1]: no oelemfast") }

my GA $o = GA->new(11);
folded(sub { my $x = $o->a }, 'declared type');
is($o->a, 11, 'value');
is($o->a + 1, 12, 'in an expression');
is($o->z, undef, 'undefined field');
my $sum = 0;
$sum += $o->a for 1 .. 3;
is($sum, 33, 'in a loop');
is(sub { $o->a }->(), 11, 'in a closure');
is(sub { my GA $p = shift; $p->a }->(GA->new), 1, 'typed lexical of a sub');
$o->a = 12;
is($o->a, 12, 'after an assignment');

unfolded(sub { $o->a = 1 }, 'assignment');
unfolded(sub { my @x = $o->l }, 'array field');
unfolded(sub { my $x = \$o->a }, 'reference');
unfolded(sub { for ($o->a) { $_++ } }, 'foreach alias');
my $inferred = GA->new;
unfolded(sub { my $x = $inferred->a }, 'inferred type');
my GOwn $own = GOwn->new;
unfolded(sub { my $x = $own->a }, 'own method');
is($own->a, 'own', 'own method called');
my GR $role = GDoes->new;
unfolded(sub { my $x = $role->r }, 'role type');
is($role->r, 9, 'field of a role');

# subclasses
my GA $e = GE->new;
is($e->a, 1, 'object of a subclass');
my GB $b = GD->new;
folded(sub { my $x = $b->b }, 'second parent');
is($b->b, 2, 'field of a second parent class, found by name');
my GA $ad = GD->new;
is($ad->a, 1, 'field of the first parent class');
my GD $d = GD->new;
is($d->a . $d->b . $d->d, '123', 'all fields of the class');
my GA $does = GDoes->new;
is($does->a, 1, 'class with a role');

# invalid objects, as the method call
my GA $u;
like(eval { $u->a } // $@,
     qr/^Can't call method "a" on an undefined value at /, 'undefined');
$u = [];
like(eval { $u->a } // $@,
     qr/^Can't call method "a" on unblessed reference at /, 'unblessed');
$u = 'GA';
like(eval { $u->a } // $@,
     qr/^Can't call method "a" without a package or object reference at /,
     'not a reference');
$u = bless {}, 'GNone';
like(eval { $u->a } // $@, qr/^Invalid object at /, 'not an object of a class');
$u = GA->new(7);
is($u->a, 7, 'valid again');

SKIP: {
    skip_if_miniperl("needs B::Deparse", 1);
    require B::Deparse;
    like(B::Deparse->new->coderef2text(sub { my $x = $o->z }),
         qr/\$o->z;/, 'deparsed');
}
