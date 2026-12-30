#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
}

use v5.32; use warnings; # cperl is not v5.36

# The roles of the Corinna design, which perl5 does not have yet:
# class NAME :does(ROLE), and the fields of a role are private to it.

# :does and the private fields of a role
{
    role Counter {
        field $count = 0;
        field @log;
        field $x :param = 5;
        method inc { push @log, ++$count; $count }
        method log { "@log" }
        method rx { $x }
    }
    class Testcase1 :does(Counter) { }

    my $o = Testcase1->new;
    $o->inc; $o->inc;
    is($o->inc, 3, 'scalar field of a role');
    is($o->log, "1 2 3", 'array field of a role');
    is($o->rx, 5, 'initializer of the :param field of a role');
    is(Testcase1->new(x => 6)->rx, 6, ':param field of a role');
    is(Testcase1->new->inc, 1, 'the field of the role is per object');
    ok($o->DOES('Counter'), 'the object DOES the role');
    ok(Testcase1->DOES('Counter'), 'the class DOES the role');
    ok(!$o->isa('Counter'), 'but it is not a Counter');
}

# the fields of the role, of another role and of the class with the
# same name are different fields
{
    role Named { field $x = "named"; has $pub = 1; method name { $x } }
    class Testcase2 :does(Counter, Named) {
        field $x = "own";
        field $count = 77;
        has $h = 2;
        method own { "$x $count" }
    }
    class Testcase2A :does(Counter) :does(Named) {
        field $z = 9;
        method z { $z }
    }

    my $o = Testcase2->new(x => 8);
    $o->inc;
    is($o->own, "own 77", 'the fields of the class');
    is($o->inc, 2, 'the field of the role with the name of a field of the class');
    is($o->rx, 8, 'the :param field of the first role');
    is($o->name, "named", 'the field of the second role with this name');
    is($o->pub, 1, 'the has field of a role is public');
    ok($o->DOES('Named') && $o->DOES('Counter'), 'DOES both roles');
    ok(!Testcase1->new->DOES('Named'), 'DOES not another role');

    $o = Testcase2A->new;
    is($o->inc . $o->z . $o->name . $o->rx, "19named5", 'two :does attributes');

    ok(!eval q{ class Testcase2B :does(Counter) { method m { $count } } 1 },
       'the field of a role is not visible in the class');
    like($@, qr/^Global symbol "\$count" requires explicit package name/,
         'error of the field of a role in the class');
}

# the methods of a role which are not copied to the class: lexical and
# anonymous methods, closures, field initializers and ADJUST blocks
{
    role Shared {
        field $a;
        field @l = (1, 2);
        field $b = @l + 1;
        ADJUST { $a = 3; push @l, $a }
        my method priv { $a * 10 }
        method viapriv { $self->&priv }
        method anon { my $m = method { $a + 100 }; $self->$m }
        method clos { my $f = sub { ++$a }; $f->() }
        method state { "$a $b @l" }
    }
    class Testcase3 :does(Shared) {
        field $first = 1;
        field $own = 1;
        ADJUST { $own++ }
        method own { $own }
    }

    my $o = Testcase3->new;
    is($o->state, "3 3 1 2 3", 'initializer and ADJUST block of a role');
    is($o->own, 2, 'the ADJUST block of the class');
    is($o->viapriv, 30, 'lexical method of a role');
    is($o->anon, 103, 'anonymous method of a role');
    is($o->clos . $o->clos, "45", 'closure in a method of a role');
    is(Testcase3->new->state, "3 3 1 2 3", 'another object');
}

# a role of a role, and a subclass
{
    role Deep :does(Counter) {
        field $deep = "d";
        method deep { $deep . $self->inc }
    }
    class Testcase4 :does(Deep) { field $count = "c"; method c { $count } }
    class Testcase4A :isa(Testcase2) {
        field $x = "kid";
        method kid { $x . $self->rx . $self->name . $self->inc }
    }

    my $o = Testcase4->new;
    is($o->deep . $o->deep . $o->c, "d1d2c", 'role of a role');
    ok($o->DOES('Counter') && $o->DOES('Deep'), 'DOES the role of the role');
    is(Testcase4A->new->kid, "kid5named1", 'the roles of the parent class');
    ok(Testcase4A->new->DOES('Named'), 'DOES the role of the parent class');
}

# with the cperl syntax
{
    class Testcase5 does Counter is Testcase1 { has $y = 4 }
    my $o = Testcase5->new;
    is($o->inc . $o->inc . $o->y, "124", 'does ROLE with a field');
}

# errors
{
    ok(!eval q{ class Testcase6 :does(NoSuchRole) { } 1 }, 'unknown role');
    like($@, qr/^No such class NoSuchRole at /, 'error of the unknown role');
    ok(!eval q{ class Testcase6A :does() { } 1 }, ':does without a role');
    like($@, qr/^Class attribute does requires a value at /,
         'error of :does without a role');
    my $inc = Testcase1->can('inc');
    ok(!eval { $inc->(bless [], 'Testcase6B'); 1 },
       'method of a role with another object');
    like($@, qr/^Cannot invoke method "inc" on a non-instance at /,
         'error of the method with another object');
    {
        my @w; local $SIG{__WARN__} = sub { push @w, @_ };
        eval q{
            use warnings;
            { role Testcase6R { field $c = 0; method inc { ++$c } } }
            { role Testcase6S :does(Testcase6R) { field $d = 1 } }
            { class Testcase6C :does(Testcase6S) { field $e = 1 } }
            Testcase6C->new->inc;
        };
        is("@w", "", 'no warnings of the role composition');
    }
}

# the required methods of a role
{
    role Required { method need; method have { $self->need . "!" } }
    class Testcase7 :does(Required) { method need { "n" } }
    class Testcase7P { method need { "p" } }
    class Testcase7A :isa(Testcase7P) :does(Required) { }
    class Testcase7B :does(Required) { has $need = "h" }
    role Provider { method need { "r" } }
    class Testcase7C :does(Required, Provider) { }
    role Passes :does(Required) { method more { 1 } }
    class Testcase7D :does(Passes) { method need { "d" } }

    is(Testcase7->new->have, "n!", 'required method of the class');
    is(Testcase7A->new->have, "p!", 'required method of the parent class');
    is(Testcase7B->new->have, "h!", 'required method as accessor');
    is(Testcase7C->new->have, "r!", 'required method of another role');
    is(Testcase7D->new->have, "d!", 'required method of a role of a role');

    ok(!eval q{ class Testcase7E :does(Required) { method other { 1 } } 1 },
       'missing required method');
    like($@, qr/^Class Testcase7E does not provide the method need required by the role Required at /,
         'error of the missing required method');
    ok(!eval q{ class Testcase7F :does(Passes) { } 1 },
       'missing required method of a role of a role');
    like($@, qr/^Class Testcase7F does not provide the method need required by the role Passes at /,
         'error of the missing required method of a role of a role');
    ok(!eval q{ class Testcase7G :does(Required) { method need; } 1 },
       'a declaration is no required method');
}

done_testing;
