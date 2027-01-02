#!./perl

BEGIN {
    chdir 't' if -d 't';
    require './test.pl';
    set_up_inc('../lib');
    require Config;
}

use v5.32; use warnings; # cperl is not v5.36
use feature 'class';
no warnings 'experimental::class';

# $self in method
{
    class Testcase1 {
        method retself { return $self }
    }

    my $obj = Testcase1->new;
    is($obj->retself, $obj, '$self inside method');
}

# methods have signatures
{
    # Turn off the 'signatures' feature to prove that 'method' is always
    # signatured even without it
    no feature 'signatures';
    no warnings 'experimental::signature_named_parameters';

    class Testcase2 {
        method retfirst ( $x = 123 ) { return $x; }
        method retnamed ( :$named = 456 ) { return $named; }
    }

    my $obj = Testcase2->new;
    is($obj->retfirst,      123, 'method signature params work');
    is($obj->retfirst(456), 456, 'method signature params skip $self');

    is($obj->retnamed(named => 789), 789, 'method signature supports named parameters');
    is($obj->retnamed, 456, '... with a default');

    # argument counts take account of implicit $self
    my $e = eval { $obj->retfirst(1, 2) } ? undef : $@;
    # cperl: the wording of the signature errors
    like($e, qr/^Too many arguments for method Testcase2::retfirst\. Want: 1-2, but got: 3 /,
        'method signature fails with too many arguments');
}

# methods can still capture regular package lexicals
{
    class Testcase3 {
        my $count;
        method inc { return $count++ }
    }

    my $obj1 = Testcase3->new;
    $obj1->inc;

    is($obj1->inc, 1, '$obj1->inc sees 1');

    my $obj2 = Testcase3->new;
    is($obj2->inc, 2, '$obj2->inc sees 2');
}

# $self is shifted from @_
{
    class Testcase4 {
        method args { return @_ }
    }

    my $obj = Testcase4->new;
    ok(eq_array([$obj->args("a", "b")], ["a", "b"]), '$self is shifted from @_');
}

# anon methods
{
    class Testcase5 {
        method anonmeth {
            return method {
                return "Result";
            }
        }
    }

    my $obj = Testcase5->new;
    my $mref = $obj->anonmeth;

    is($obj->$mref, "Result", 'anon method can be invoked');
}

# methods can be forward declared without a body
{
    class Testcase6 {
        method forwarded;

        method forwarded { return "OK" }
    }

    is(Testcase6->new->forwarded, "OK", 'forward-declared method works');
}

# methods can be declared lexically
{
    class Testcase7 {
        my method priv {
            return "private-result";
        }

        method m { return priv($self); }
    }

    is(Testcase7->new->m, "private-result", 'lexical method can be declared and called');
    ok(!Testcase7->can("priv"), 'lexical method does not appear in the symbol table');
}

# ->& operator can invoke methods with lexical scope
{
    class Testcase8 {
        field $f = "private-result";

        my method priv {
            return $f;
        }

        method notpriv {
            return "pkg-result";
        }

        method lexm_paren { return $self->&priv(); }
        method lexm_plain { return $self->&priv; }

        method pkgm       { return $self->&notpriv; }
    }

    is(Testcase8->new->lexm_paren, "private-result", 'lexical method can be invoked with ->&m()');
    is(Testcase8->new->lexm_plain, "private-result", 'lexical method can be invoked with ->&m');
    is(Testcase8->new->pkgm,       "pkg-result",     'package method can be invoked with ->&m');

    class Testcase8Derived :isa(Testcase8) {
        method notpriv {
            return "different result";
        }
    }

    is(Testcase8Derived->new->pkgm, "pkg-result",
        '->&m operator does not follow inheritance');
}

# lexical methods with signatures work correctly (GH#23030)
{
    class Testcase9 {
        field $x = 123;

        my method priv ( $y ) {
            return "X is $x and Y is $y for $self";
        }

        method test {
            $self->&priv(456);
        }
    }

    like(Testcase9->new->test, qr/^X is 123 and Y is 456 for Testcase9=OBJECT\(0x.*\)$/,
        'lexical method with signature counts $self correctly');
}

{ # came up during GH #24187 review
    # https://github.com/Perl/perl5/pull/24187#discussion_r2814795858
    fresh_perl_is(<<'CODE', "OK", {}, "clear the right SV");
use feature 'class', 'refaliasing';
no warnings 'experimental::class';
no warnings 'experimental::refaliasing';

class TestCase10 {
    field %x : reader;
    method magic {
        # this doesn't modify the field itself, just the
        # lexical slot in the method's pad
        \%x = \%ENV;
        $self;
    }
}

my $c = TestCase10->new;
$c->magic;
# the reference to $x would crash/assert
$c->x;
print "OK\n";
CODE
}

# cperl: refaliasing a field binds the lexical of this call only, the
# field of the object is kept
{
    use feature 'refaliasing';
    no warnings 'experimental::refaliasing';

    class Testcase11 {
        field $s = 1;
        field @a = (5);
        field %h = (k => 2);

        method alias {
            \$s = \7; \@a = [1, 2]; \%h = {a => 1};
            return "$s @a " . join(",", %h);
        }
        method loop { my @r; for \%h ({a => 1}, {b => 2}) { push @r, %h } "@r" }
        method fail { \@a = [3]; die "failed\n" }
        method get { return "$s @a " . join(",", %h); }
    }

    my $obj = Testcase11->new;
    is($obj->alias, "7 1 2 a,1", 'refaliased fields in the method');
    is($obj->get, "1 5 k,2", '... the fields of the object are kept');
    is($obj->alias, "7 1 2 a,1", '... and can be aliased again');
    is($obj->loop, "a 1 b 2", 'field as refaliasing loop variable');
    ok(!eval { $obj->fail }, 'method dies after refaliasing a field');
    is($obj->get, "1 5 k,2", '... the fields of the object are kept');
}

# cperl: a string eval in a method sees the fields of the object, also
# when the method does not use them itself
{
    class Testcase10 {
        field $x :param;
        field @l = (1, 2);
        field %m;

        method get { eval q{ "$x @l" } }
        method set { eval q{ $x++; push @l, 3; $m{a} = 1 }; $x . "@l" . keys %m }
        method later { sub { eval q{ "$x @l" } } }
    }

    my $obj = Testcase10->new(x => 1);
    is($obj->get, "1 1 2", 'fields in a string eval in a method');
    is($obj->set, "21 2 31", 'fields changed in a string eval');
    is(Testcase10->new(x => 5)->get, "5 1 2", '... of this object only');
    my $later = Testcase10->new(x => 7)->later;
    is($later->(), "7 1 2",
       'fields in a string eval in a closure, after the method returned');
}

done_testing;
