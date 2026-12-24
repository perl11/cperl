package types::infer;
our $VERSION = '0.01';
require XSLoader;
XSLoader::load('types::infer', $VERSION);

my %opt = (arrays => 2, float => 4);

sub _bits {
    my $bits = 0;
    for (@_) {
        my $bit = $opt{$_}
            or do { require Carp;
                    Carp::croak("Unknown types::infer option '$_'") };
        $bits |= $bit;
    }
    $bits;
}

sub import {
    shift;
    _enable();
    $^H{'types::infer'} = ($^H{'types::infer'} || 0) | 1 | 2 | _bits(@_);
    $^H |= 0x20000;    # HINT_LOCALIZE_HH
}

sub unimport {
    shift;
    $^H{'types::infer'} = @_ ? ($^H{'types::infer'} || 0) & ~_bits(@_) : 0;
    $^H |= 0x20000;
}

1;
__END__

=head1 NAME

types::infer - infer the native types of untyped lexicals

=head1 SYNOPSIS

    use types::infer;

    my $count = 0;                      # int
    my @primes = (2, 3, 5, 7, 11);      # native int array
    for my $i (0 .. $#primes) {         # int
        $count++ if $primes[$i] > 4;    # int_gt(int_aelem), int_preinc
    }
    my $r = sqrt($count * 0.5);         # num: num_sqrt(...)

    no types::infer;                    # off for the rest of the block
    use types::infer 'float';           # num arithmetic as with my num
    no types::infer 'arrays';           # no native arrays

=head1 DESCRIPTION

cperl compiles expressions with typed lexicals, C<my int $i>, C<my num
$x>, C<my str $s> and C<my int @a>, to native ops, which pass raw
values to each other, see L<perltypes/"native types">.  Nobody writes
these types.  With this pragma the compiler infers them, for the
lexicals declared in its scope.  The pragma is lexically scoped, off by
default, and only from cperl 5.32 onwards.

It is the type-set flow analysis of the Stalin Scheme compiler, as
done for the compiled code of L<B::CC> C<-O2>, here for the
interpreter: each op and each lexical of a sub gets the set of the
types its values can have.  A lexical whose set is a single type gets
this type.  See L<perltypes/"Type inference"> for the analysis, its
rules and the proofs.

An inferred type is not a declared type.  A declared C<int> wraps
around on overflow and converts whatever is assigned to it.  With an
inferred type B<the program behaves as without the pragma>: the same
values, in the same representation as integer, float or string, the
same warnings and the same errors.  So a lexical is only typed, and an
op is only converted, where this is proven:

=over

=item int

All assigned values are integers (IV).  C<+>, C<->, C<*>, C<++>, C<-->
and unary C<-> overflow to a float in perl, so their operands must be
in a range which cannot overflow, e.g. C<$i * 2> with the variable of
C<for my $i (0 .. $#a)>, or the C<$i++> of a loop C<while ($i E<lt>
$n)> with an integer C<$n>.  The ops of C<use integer> wrap around as
the native ones, they are always converted.

=item num

All assigned values are floats (NV), without a cached integer.  perl
adds, subtracts and multiplies two floats with integer values as
integers, C<2.0 * 3.0> is the integer 6, and C<1e15 + 1.0> prints as
C<1000000000000001>, not as C<1e+15>.  So only C<sqrt>, C<sin>,
C<cos>, C<exp>, C<log>, and arithmetic and comparisons with a
constant with a fraction, as C<$x * 0.5>, are converted, and unary
C<->, C</> and the comparison of two such lexicals when no other op
depends on the integer which perl caches in a float when it compares
it.  See the option C<float>.

=item str

All assigned values are strings without a cached number.  Converted
are C<eq>, C<ne>, C<lt>, C<gt>, C<le>, C<ge>, C<cmp>, C<length> and
C<ord>.

=item arrays

A lexical array is a native C<int> or C<num> array, if all values
stored into it are, and if all ops with it are known: its
declaration, the assignment of a list of scalars or of C<(LIST) x N>,
C<push>, C<$#a>, its size, its elements, and its list of values as
argument of C<print>, C<join>, C<return>, C<[ ]>, or assigned to
another array.  The index of each element must be proven to be within
the array, as a native array has no undefined elements: a constant
below the size of the declaration, the variable of C<for my $i (0 ..
$#a)>, or of C<while ($i E<lt> @a) { ... $i++ }>.  The bound may also
be a constant, C<$#a - 1>, a lexical which is only assigned such
values, as C<my $n = @a>, or the size of another array which always
has the size of its declaration.  Integer arithmetic with elements is
only converted when the values stored into the array are in a range
which cannot overflow, or with C<use integer>.

=back

Never typed are lexicals which are not always assigned to before they
are read (C<my $x;> is fine when the next statement with C<$x>
assigns to it), which may be changed elsewhere, or by an op which is
not known to only read its arguments: passed to a sub (aliased in
C<@_>), referenced, tied, the variable of a C<foreach> over a list,
captured by a closure, a named sub or a format, used in a C<sort>
block, declared with C<our>, C<state> or with a type, or set in a
C<BEGIN> block.  Nothing is typed in a sub with a string C<eval>, also
in its inner subs, a run-time regex code block, a C<goto>, in lvalue
subs, under the debugger and under taint mode.

=head2 Options

=over

=item arrays

Native arrays.  On by default, C<no types::infer 'arrays'> turns
them off.

=item float

Types a lexical which only holds floats and small integers as C<num>,
and converts all arithmetic of the C<num> lexicals to the native
ops, as with a declared C<my num>.  This is B<not> the same as without
the pragma: the result of an operation on two floats with integer
values is a float, where perl has an integer.  It prints differently
from 1e15 on, C<1e+15> instead of C<1000000000000000>, loses
precision above 2**53, where perl continues with 64-bit integers, and
modules which look at the representation, as L<Data::Dumper> and the
JSON encoders, see a float.  Integers assigned to such a lexical are
converted to a float.  Without large integers in floats this is safe,
and much more is typed.

=back

=head2 What was typed?

C<perl -Dk> prints the type set of each lexical, its type or the
reason why it has none (needs a perl compiled with C<-DDEBUGGING>),
and C<-Dx> the native ops:

    $ perl -Dk -e 'use types::infer; my $x = sqrt(2.0); my @a = (1, 2);
                   for my $i (0 .. $#a) { $x = $a[$i] * 0.5 }'
    infer: main program
    infer: flow type $x: {num} => num
    infer: native array @a: {int} => int
    infer: flow type $i: {int} => int

    infer: flow type $n: {any} (may overflow in add)
    infer: flow type $s: {int,num}
    infer: native array @b: {int} (index not proven)

C<types::infer::trace(1)> collects these messages instead, also
without C<-DDEBUGGING>, and C<types::infer::trace()> returns and
clears them.  C<trace(0)> stops it.

=head1 LIMITATIONS

The analysis is per sub and flow-insensitive, with one type set per
lexical.  C<$n = $n + 1> in straight-line code is not known to run
only once, so it may overflow.  The calls are not followed: arguments
and return values are C<any>, a lexical passed to a sub is C<any>.
Lexicals captured by a sub are C<any>, so the file-scoped lexicals
which the subs of a script use as globals are not typed.

In recursive calls a native array of a sub is a normal array, as with
a declared C<my int @a>.  The native ops convert its elements.  The
arrays of closures are never native.

Step d of cperl #488, the types of arguments and return values across
calls, is not done: a named sub can be redefined or called from an
eval at any time in the interpreter, and lexical subs are compiled
before their callers.  Step e, dead stores, does not apply: the
interpreter has no copies of the lexicals in registers which were to
be written back.

The environment variable C<PERL_TYPES_INFER_ALL=3> turns the pragma on
for all code, once the module is loaded.  This is for testing the
inferer with existing code only.

=head1 SEE ALSO

L<perltypes/"Type inference">, L<perltypes/"native types">,
L<perltypes/"Native arrays">, L<B::CC/flow_analysis>,
L<https://codeberg.org/Bunny351/stalin/src/branch/master/doc/03-flow-analysis.md>

=cut
