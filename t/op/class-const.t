#!./perl
# :const fields of a class: constant for each object, set by its
# constructor. Writes are compile-time errors where the field is known.

BEGIN {
    chdir 't' if -d 't';
    @INC = '../lib';
    require './test.pl';
}
use strict;
use warnings;

plan(tests => 29);

class Const {
    has $x :const = 42;
    has $y = 1;
    has @a :const = (1, 2);
    has %h :const = (k => 'v');
    method plus  { $x + 1 }         # was folded to the default of the class
    method cat   { "$x" . $self->x }
    method plain { $x }
    method copy  { $y = $x; $y }
    method ref   { \$x }
}
class ConstNative {
    has int $n :const = 7;          # died with the native assignment
    has num $f :const = 1.5;
    has str $s :const = "a";
    method sum { $n + $f }
}
class ConstOwn {
    has $x :const = 1;
    has $y = 2;
    method x :lvalue { $y }
}

sub obj { $_[0] }       # the class of its value is not known

my $def = Const->new;
my $arg = Const->new(5);
is($def->x, 42, 'the default of a const field');
is($arg->x, 5, 'set by the constructor');
is($def->plain, 42, 'the lexical in a method');
is($arg->plain, 5, 'is the field of the object');
is($def->plus, 43, 'in an expression');
is($arg->plus, 6, 'in an expression, with the value of the object');
is($arg->cat, '55', 'in a string and via $self');
is($arg->copy, 5, 'copied to another field');
is(${$arg->ref}, 5, 'a reference to it');
is(Const->new(8)->plus, 9, 'another object');
is($def->plus, 43, 'the first object again');

my $n = ConstNative->new;
is($n->n, 7, 'native int const field');
is($n->f, 1.5, 'native num const field');
is($n->s, 'a', 'native str const field');
is($n->sum, 8.5, 'used in a method');

# writes
like(eval { obj($def)->x = 3; 1 } // $@,
     qr/^Can't modify non-lvalue method call of Const->x at /,
     'run-time error with an untyped object');
eval q{ my Const $t = Const->new; $t->x = 3; };
like($@, qr/^Can't modify const field \$x of class Const in scalar assignment at /,
     'compile-time error with a declared type');
eval q{ my Const $t = Const->new; $t->x++; };
like($@, qr/^Can't modify const field \$x of class Const in postincrement \(\+\+\) at /,
     'for any modification');
eval q{ my Const $t = Const->new; $t->a = (3); };
like($@, qr/^Can't modify const field \@a of class Const in list assignment at /,
     'of an array field');
is(eval q{ my Const $t = Const->new; $t->y = 3; my $r = \$t->x; $t->y + $t->x },
   45, 'no error for other fields and uses') or diag($@);
is(eval q{ my $t = Const->new; $t = ConstOwn->new; $t->x = 3; $t->x }, 3,
   'not with an inferred type') or diag($@);
is(eval q{ my ConstOwn $t = ConstOwn->new; $t->x = 3; $t->x }, 3,
   'nor with an own lvalue method of this name') or diag($@);

for (['$x = 3', 'scalar assignment'],
     ['$x++', 'postincrement \(\+\+\)'],
     ['$x .= "a"', 'concatenation \(\.\) or string'],
     ['$self->x = 3', 'scalar assignment'],
     ['use feature q(refaliasing); no warnings; \$x = \3', 'lvalue ref assignment'],
     ['use feature q(refaliasing); no warnings; \($x) = (\3)', 'list assignment']) {
    my ($code, $op) = @$_;
    fresh_perl_like(
        "class CM { has \$x :const = 42; method m { $code } } print qq(run\\n);",
        qr/^Can't modify const field \$x of class CM in $op at - line 1, near .*\nExecution of - aborted due to compilation errors\.$/s,
        {}, "compile-time error in a method: $code");
}
# with DEBUGGING an assertion failed: the list of the attributes was not freed
fresh_perl_is('my $c :const = 42; sub f { 1 = 2 }',
    qq[Can't modify constant item in scalar assignment at - line 1, near "2 }"\n]
    . 'Execution of - aborted due to compilation errors.',
    {}, 'compile error after a :const declaration');
