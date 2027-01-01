package types::infer;
our $VERSION = '0.04';
require XSLoader;
XSLoader::load('types::infer', $VERSION);

my %opt = (arrays => 2, float => 4, subs => 8);

# Loaded by the jit for every program: no other packages are used here,
# which a program may test for, as B or Carp.

sub _bits {
    my $bits = 0;
    for (@_) {
        my $bit = $opt{$_}
            or do { my (undef, $file, $line) = caller(1);
                    die "Unknown types::infer option '$_' at $file"
                      . " line $line.\n" };
        $bits |= $bit;
    }
    $bits;
}

# Without the pragma in scope the options for all code apply, of the jit
# or PERL_TYPES_INFER_ALL. The pragma overrides them.
sub import {
    shift;
    _enable();
    $^H{'types::infer'} = ($^H{'types::infer'} // _all()) | 1 | 2 | _bits(@_);
    $^H |= 0x20000;    # HINT_LOCALIZE_HH
}

sub unimport {
    shift;
    $^H{'types::infer'} = @_ ? ($^H{'types::infer'} // _all()) & ~_bits(@_) : 0;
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

    use types::infer 'subs';            # across the calls of the subs
    my sub gcd ($a, $b) {               # int $a, $b: int args
        while ($b > 0) { my $t = $a % $b; $a = $b; $b = $t }
        $a
    }
    my $max = 0;
    for my $n (1 .. 100) {              # gcd only reads $n
        my $g = gcd($n, 12);            # int, the return value of gcd
        $max = $g if $g > $max;         # int_gt
    }

=head1 DESCRIPTION

cperl compiles expressions with typed lexicals, C<my int $i>, C<my num
$x>, C<my str $s> and C<my int @a>, to native ops, which pass raw
values to each other, see L<perltypes/"native types">.  Nobody writes
these types.  With this pragma the compiler infers them, for the
lexicals declared in its scope, and with the option C<subs> also for
the params and the return values of the subs, across their calls.  The
pragma is lexically scoped, off by default, and only from cperl 5.32
onwards.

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

=item subs

Only with the option C<subs>, see L</Options>.  The params of a sub,
the lexicals of its signature, of C<my ($x, $y) = @_;> or of C<my $x =
shift;> at its start, are typed if the args of all its calls have
this type: all calls are known for a lexical sub which nothing else
can call, and the args of each call are checked for any other sub.  A
lexical assigned from the call of such a lexical sub is typed if all
its return values have this type.  A lexical passed to such a lexical
sub stays typed, if the sub only copies or reads its args.  C<$_[0]>
in the body has the type of its arg as well, and the ops with it are
native ops, if the sub only reads it.

=back

Never typed are lexicals which are not always assigned to before they
are read (C<my $x;> is fine when the next statement with C<$x>
assigns to it), which may be changed elsewhere, or by an op which is
not known to only read its arguments: passed to a sub (aliased in
C<@_>, but see the option C<subs>), referenced, tied, the variable of
a C<foreach> over a list, captured by a closure, a named sub or a
format, used in a C<sort> block, declared with C<our>, C<state> or
with a type, or set in a C<BEGIN> block.  Nothing is typed in a sub
with a string C<eval>, also in its inner subs, a run-time regex code
block, a C<goto>, in lvalue subs, under the debugger and under taint
mode.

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

=item subs

The types of the args and of the return values of the subs, across
their calls.  Off by default, as it costs compile-time: the subs of a
compilation unit, a file or a string C<eval>, which are compiled with
this option, are analyzed again together at its end, when all their
calls are known.  A sub whose lexicals get more types is then
optimized again, from a copy of its pristine optree.

The params are the lexicals of a signature, or of C<my ($x, $y) =
@_;> or C<my $x = shift;> at the start of the body.  Their types are
the union of the types of the args of all calls in the unit, with the
types of the return values of the other subs.  As long as @_ is only
copied to them, the lexicals passed to a I<closed> sub are only read
by the call, and stay typed in the caller.

A lexical sub, C<my sub> or C<state sub>, is closed if it is only
called with parens by the subs of the unit which are compiled with the
option: not referenced with C<\&f>, not called as C<&f;>, by
C<__SUB__>, as C<sort> block or by a sub without the option, and
without a string C<eval> in the unit, which may call it by name.
Nothing else can call it, nor redefine it.  So its params get the
union of the types of the args, and its calls the types of its return
values in scalar context.

Any other sub, a named sub or a lexical sub which is not closed, may
be called with other args by code compiled later, by a reference, a
string C<eval> or the symbol table.  So the params of such a sub only
get a type when it is checked: it gets a guard op C<infer_guard> at
its start, which checks the args of each call.  If they have the types
of the calls in the unit, without magic, the optimized body runs,
else the generic one, as without this option.  The return values of
such a sub are always C<any>, as the sub may be redefined.

C<$_[N]> with a constant index is the arg itself, not a copy.  It has
the types of the arg, counted after the C<shift>s of the params, if
C<@_> is only read: by the params, by C<$_[N]> as value, as number of
args, C<scalar(@_)>, or as C<$#_>.  Any other use of C<@_> or of its
elements, as an assignment to C<$_[0]>, C<\$_[0]>, C<$_[$i]>, C<pop>,
C<unshift>, C<@_> as a list, C<&f;> or C<goto &f>, leaves them
C<any>.  Ops with an int or num C<$_[N]> are native ops, which unbox
it, as C<int_multiply> for C<$_[0] * $_[0]>, if the native op is the
same: a native num op does not cache the integer of the variable of
the caller, as perl does, so only those which never do are converted.

In a closed sub nothing else can change the variable of the caller
which is the arg.  In any other sub the guard only checks the args
when the sub is entered, and other code could change such a variable
while the sub runs.  So there C<$_[N]> only has a type in a I<quiet>
sub, in which no other code can run: one which only computes numbers,
from args which are all numbers, numeric constants and its own
lexicals, declared as statement C<my $x = ...;>, by arithmetic,
comparisons other than C<E<lt>=E<gt>>, C<!>, C<defined>, C<?:>,
C<&&>, C<||> and C<//>, without a loop, a call, a global, or an op
which may warn.  Its guard defers the signal handlers until the sub
returns.

C<-Dk> shows the args of each sub of the unit, the return values of a
closed one, and the args read as C<$_[N]>, or why they have no type:

    infer: sub gcd: args {int}, {int}, returns {int}, closed
    infer: sub main::add: args {int}, {int}, guarded
    infer: flow type $_[0]: {int}
    infer: flow type $_[0]: {any} (op print)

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
only once, so it may overflow.  Without the option C<subs> the calls
are not followed: arguments and return values are C<any>, a lexical
passed to a sub is C<any>.  Lexicals captured by a sub are C<any>, so
the file-scoped lexicals which the subs of a script use as globals are
not typed.

In recursive calls a native array of a sub is a normal array, as with
a declared C<my int @a>.  The native ops convert its elements.  The
arrays of closures are never native.

With the option C<subs> the args of a sub are the union over all its
calls, it is not specialized for each call: one call with a string
leaves an int param untyped.  The calls of a named sub by a reference, a
method call or code compiled later are not seen, they get the generic
body by the guard.  Only the params at the start of the body are
known, and C<$_[N]> with a constant index when C<@_> is only read,
in a sub which is not closed only in a quiet one.  A string
C<$_[N]> has its type, but no native ops.  Recursion is not followed: the
types of the args of a recursive call are unknown when its sub is
analyzed, so their union is C<any>.  The analysis runs again at the end
of each compilation unit, until the types do not change anymore, at
most 16 times; and the subs which gain from it are optimized again,
but not with FATAL warnings, as C<use warnings FATAL =E<gt> 'all'>:
the optimizers might give a warning the first time.  A lexical sub
declared before the pragma was loaded is never closed.

A lexical which is passed to a closed sub stays typed, as the sub and
its callees cannot reach it.  Code in the package C<DB> can: C<caller>
sets C<@DB::args> to the args of a caller, the variables themselves.
Assigning to its elements changes a typed lexical of a caller behind
the back of the inferer, as XS code like L<PadWalker> does.

Step e of cperl #488, dead stores, does not apply: the interpreter has
no copies of the lexicals in registers which were to be written back.

The environment variable C<PERL_TYPES_INFER_ALL=3> turns the pragma on
for all code, once the module is loaded, C<11> also with C<subs>.
This is for testing the
inferer with existing code.  The pragma in a lexical scope overrides
these options: C<no types::infer> turns it off there.

The jit, which is on by default, loads the module and turns the pragma
on for all code, with the options of C<PERL_TYPES_INFER_ALL=3>, so that
it compiles the native ops.  See L<perlrun/"-j[b][number]"> and
C<PERL_JIT_INFER> there.

=head1 SEE ALSO

L<perltypes/"Type inference">, L<perltypes/"native types">,
L<perltypes/"Native arrays">, L<B::CC/flow_analysis>,
L<https://codeberg.org/Bunny351/stalin/src/branch/master/doc/03-flow-analysis.md>

=cut
