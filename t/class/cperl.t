#!./perl
# The perl5 class syntax in cperl classes, without use feature 'class'.

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use strict;
use warnings;

# has and field in one class, with the fields of the parent first
{
    my $adjusted = "";
    class Testcase1A {
        has $a = 1;
        field $p = 10;
        method geta { $a }
        method getp { $p }
        ADJUST { $adjusted .= "A" }
    }
    class Testcase1B is Testcase1A {
        has $b = 2;
        field $x :param :reader = 5;
        field @l :reader = (1, 2, 3);
        field $y :reader :writer = $x + 1;
        ADJUST { $adjusted .= "B" }
        method getb { $b }
        method sum { my $s = $x + $b; $s += $_ for @l; $s }
        method anon { return method { $x * 2 } }
        my method priv ($n) { $x * $n }
        method pub { $self->&priv(3) }
        method classname { __CLASS__ }
        method closure { sub { $x++ } }
        method default ($v = $x) { $v }
    }

    my $obj = Testcase1B->new(x => 7);
    is($adjusted, "AB", 'ADJUST blocks of the parent first');
    is($obj->geta, 1, 'has field of the parent in its method');
    is($obj->getp, 10, 'field of the parent in its method');
    is($obj->getb, 2, 'has field after the fields of the parent');
    is($obj->x, 7, ':param field with :reader');
    is(scalar $obj->l, 3, 'array field with :reader');
    is($obj->y, 8, 'field initialized from a field before');
    is($obj->sum, 15, 'scalar, array and has fields in a method');
    is($obj->set_y(9)->y, 9, ':writer returns the object');
    is($obj->pub, 21, 'lexical method called with ->&');
    is($obj->classname, "Testcase1B", '__CLASS__');
    my $anon = $obj->anon;
    is($obj->$anon, 14, 'anonymous method');
    my $closure = $obj->closure;
    $closure->(); $closure->();
    is($obj->x, 9, 'closure in a method changes the field of the object');
    is($obj->default, 9, 'field as default value of a signature');
    is(Testcase1B->new->x, 5, 'field of another object');
    is(ref $obj, "Testcase1B", 'the class');
    like("$obj", qr/^Testcase1B=ARRAY\(0x/, 'not opaque');
    ok($obj->isa("Mu"), 'inherits from Mu');
    $obj->b = 5;
    is($obj->getb, 5, 'lvalue accessor of the has field');

    ok(!eval { Testcase1B->new(z => 1) }, 'unknown named parameter');
    like($@, qr/^Unrecognised parameters for "Testcase1B" constructor: z at /,
         'error of the unknown parameter');
    ok(!eval { $obj->getb(1) }, 'method without signature takes no args');
}

# positional args of the has fields, the ones of the parent first
{
    class Testcase2A { has $a = 1; has $b = 2; method ab { "$a$b" } }
    class Testcase2B is Testcase2A { has $c = 3; method abc { $self->ab . $c } }

    is(Testcase2A->new(3, 4)->ab, "34", 'positional args');
    is(Testcase2B->new->abc, "123", 'defaults of the inherited fields');
    is(Testcase2B->new(7, 8, 9)->abc, "789", 'positional args of the parent first');
}

# :isa with a version
{
    class Testcase3A 1.5 { }
    class Testcase3B :isa(Testcase3A 1.0) { }

    ok(Testcase3B->new->isa("Testcase3A"), ':isa as is');
    is($Testcase3A::VERSION, 1.5, 'class NAME VERSION');
    ok(!eval q{ class Testcase3C :isa(Testcase3A 2.0) { } 1 }, ':isa version check');
    like($@, qr/^Testcase3A version 2\.0 required--this is only version 1\.5 at /,
         'error of the :isa version');
}

# objects are freed
{
    my $destroyed = 0;
    class Testcase4 { method DESTROY { $destroyed++ } }

    { my $obj = Testcase4->new; }
    is($destroyed, 1, 'DESTROY called at the end of the scope');
}

# a lexical sub with a signature in a class
{
    class Testcase5 {
        my sub double ($n) { $n * 2 }
        method m { double(21) }
    }

    is(Testcase5->new->m, 42, 'lexical sub with signature in a class');
}

# a field without the ending semicolon
{
    class Testcase6 { field $x :reader = 4 }

    is(Testcase6->new->x, 4, ':reader of the last statement of the block');
}

# errors
{
    ok(!eval q{ role Testcase7R { field $x; } 1 }, 'field in a role');
    like($@, qr/^Cannot declare the field \$x in a role, use has at /,
         'error of the field in a role');
    ok(!eval q{ class Testcase7A { field $x; sub f { $x } } 1 },
       'field in a sub');
    like($@, qr/^Field \$x is not accessible outside a method at /,
         'error of the field in a sub');
    ok(!eval q{ class Testcase7B { field $x = return 1; } 1 },
       'return in a field initializer');
    like($@, qr/^Can't "return" out of field initialiser expression at /,
         'error of the return in a field initializer');
}

done_testing;
