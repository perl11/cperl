#!./perl
# The elements of array and hash fields: $obj->field[i], $obj->field{key}
# [cperl #316]

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}
use strict;
use warnings;

plan(tests => 46);

class Elem {
    has @a = (1, 2, 3);
    has %h = (k => 'v', 0 => 'zero');
    has $s = 5;
    has @empty;
    has %none;
    method first  { $self->a[0] }
    method lookup ($key) { $self->h{$key} }
    method store  ($i, $v) { $self->a[$i] = $v; $self }
}
class ElemSub is Elem { has @more; }

sub obj { $_[0] }        # the class of its value is not known

my $o = Elem->new;       # with an inferred type
is($o->a[0], 1, 'array field element');
is($o->a[-1], 3, 'negative index');
my $i = 1;
is($o->a[$i], 2, 'variable index');
is($o->a[$o->s - 3], 3, 'method call in the index');
is($o->h{k}, 'v', 'hash field element, bareword key');
is($o->h{0}, 'zero', 'numeric key');
my $k = 'k';
is($o->h{$k}, 'v', 'variable key');
is($o->a [0], 1, 'space before the subscript');
is(obj($o)->a[1], 2, 'element of an untyped object');
is(obj($o)->h{k}, 'v', 'hash element of an untyped object');
is(Elem->new->a[2], 3, 'element of a new object');

$o->a[1] = 7;
is(join(',', $o->a), '1,7,3', 'assign to an element');
$o->h{new} = 'n';
is(join(',', sort keys %{{$o->h}}), '0,k,new', 'assign to a new key');
$o->a[4]++;
is(join(',', map $_ // 'u', $o->a), '1,7,3,u,1',
   'extends the array, the accessor returns undef for the hole');
$o->h{deep}{er}[2] = 'x';
is($o->h{deep}{er}[2], 'x', 'autovivifies below the element');
is($o->h{deep}->{er}->[2], 'x', 'with arrows');
ok(exists $o->h{new}, 'exists');
is(delete $o->h{new}, 'n', 'delete');
ok(!exists $o->h{new}, 'deleted');
{
    local $o->h{k} = 'local';
    is($o->h{k}, 'local', 'local');
}
is($o->h{k}, 'v', 'restored');
my $ref = \$o->a[0];
$$ref = 'r';
is($o->a[0], 'r', 'reference to an element');
is("@{[ $o->a[2] ]}", '3', 'in a list');

is($o->first, 'r', '$self->field[i] in a method');
is($o->lookup('k'), 'v', '$self->field{key} in a method');
is($o->store(2, 's')->a[2], 's', 'assignment in a method');

is($o->empty[0], undef, 'no element of an empty array field');
is($o->none{x}, undef, 'nor of an empty hash field');
is(scalar(my @e = $o->empty), 0, 'which does not extend it');
$o->empty[1] = 1;
$o->none{x} = 2;
is(join(',', map $_ // 'u', $o->empty, $o->none), 'u,1,x,2',
   'store into empty fields');

my $p = Elem->new;
is($p->a[0], 1, 'the fields of another object are not changed');

my $sub = ElemSub->new;
$sub->more[2] = 'm';
$sub->a[0] = 'i';
is(scalar(my @m = $sub->more), 3, 'field of the subclass');
is($sub->a[0], 'i', 'inherited field');
my Elem $typed = $sub;
is($typed->a[0], 'i', 'inherited field via the type of the parent');
is(obj($typed)->more[2], 'm', 'the field is found in the class of the object');

# the accessors
my %copy = $o->h;
is(join(',', map "$_=" . (ref $copy{$_} ? 'ref' : $copy{$_}), sort keys %copy),
   '0=zero,deep=ref,k=v', 'the hash accessor returns all pairs');
is(join(',', map $_ * 2, $p->a), '2,4,6', 'array accessor as map argument');
$_++ for $p->a;
is(join(',', $p->a), '2,3,4', 'aliased by foreach');

# errors
like(eval { obj($o)->s[0] } // $@,
     qr/^Field s of class Elem is not an array at /, 'scalar field as array');
like(eval { obj($o)->a{0} } // $@,
     qr/^Field a of class Elem is not a hash at /, 'array field as hash');
like(eval { obj($o)->nope[0] } // $@,
     qr/^Object field nope in class Elem not found at /, 'no such field');
like(eval { obj({})->a[0] } // $@, qr/^Invalid object at /, 'not an object');
eval q{ my Elem $t = Elem->new; $t->h[0] };
like($@, qr/^Field h of class Elem is not an array at /,
     'compile-time error with a typed object');
{
    # an inferred type is not enough for the compile-time error
    class ElemOther { has @h = ('other') }
    my $any = Elem->new;
    $any = ElemOther->new;
    is($any->h[0], 'other', 'another class in a lexical with an inferred type');
    is(sub { $any->h[0] }->(), 'other', 'also in a closure');
}
{
    # was a SEGV in ck_subr: the field was looked up in the wrong pad
    my Elem $t = Elem->new;
    is($t->s, 5, 'scalar field after array and hash fields, typed');
}
