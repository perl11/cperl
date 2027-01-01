package jit::bbv;
our $VERSION = '0.01c';
$VERSION =~ s/c$//;

require XSLoader;
XSLoader::load('jit::bbv', $VERSION);

1;
__END__

=head1 NAME

jit::bbv - the basic block versioning jit for perl -jb

=head1 SYNOPSIS

    perl script.pl                  # the default on x86-64 and arm64
    perl -jb script.pl              # compile the subs when called
    perl -jb10 script.pl            # compile them after 10 calls
    PERL_JIT=bbv perl script.pl     # the same as -jb
    perl -j0 script.pl              # no jit

=head1 DESCRIPTION

This is the second backend of the jit, besides the LLVM jit L<jit>:
a jit with lazy basic block versioning, as YJIT for ruby. It is loaded
by C<perl -jb>, and by perl on x86-64, also without the switch C<-j>,
with the environment variable C<PERL_JIT=bbv>, or when perl was built
without the LLVM jit. C<perl -j0> and C<PERL_JIT=0> turn the jit off.
There is nothing to import.

It emits the x86-64 or arm64 code itself and needs no library, so it
is built with every perl on x86-64 with the SysV ABI (Linux, the BSDs,
macOS on Intel) and on arm64 Linux, with 64-bit IVs and doubles as NV.
On other platforms the module loads, but C<jit::bbv::supported()> is
false and C<perl -jb> dies with
L<perldiag/"This perl was not built with the bbv jit, which needs x86-64 or arm64">.

=head2 How it works

The unit is not the sub, but the I<block>: a sequence of ops in their
order of execution, compiled for a I<context>, the types which are
known for some lexicals at its first op. The same block compiled for
another context is another I<version> of it.

A version is compiled when it is run for the first time. A branch to a
version which does not exist yet jumps to a stub, which calls the
compiler and is then patched to jump to the new code. So only the code
which is run is compiled, and the compiler sees the values of the
lexicals with which it is run. It specializes the ops for their types,
integer or floating point, behind a I<guard> for each type which is not
known from the context. After the guard the type is known, also in all
blocks which follow, so in a loop the guards are only in the version of
its first iteration.

A guard which fails is a I<side exit> to another version of the block
starting at this op, which calls the function of the op, as the
interpreter.

A specialized op does exactly what the fast path of the function of the
op does, and exits for everything else: an integer overflow, a target
which is not a plain integer or number, a pending signal, temporaries
to free. The values, their flags and their body types are the same as
in the interpreter, and so are the warnings and errors.

These ops are specialized:

=over 4

=item *

C<padsv> and C<const>: their values are not pushed on the perl stack,
but stay in the compiler until a function needs them there.

=item *

C<add>, C<subtract>, C<multiply> of two integers without overflow, or
of two floating point numbers which are not both integers. C<modulo>
of an integer which is not negative and a positive one.

=item *

C<padav> and C<padhv> of an array or hash which is not put on the perl
stack as list.

=item *

The native ops of the lexicals with a native type C<int>, C<uint> or
C<num>, declared or inferred by L<types::infer>, which C<-j> loads
for all code. They pass raw values, so their code has no type guards,
besides the ops which read a lexical. All but C<**>, C<sin>, C<cos>,
C<exp> and C<log>, the shifts by a variable, and the ops of the native
C<str>. The elements of the native arrays
(C<my int @a>) are read and set without a call when the index is in
the array.

=item *

C<lt>, C<gt>, C<le>, C<ge>, C<eq>, C<ne> of two integers. With a
following C<and>, C<or> or C<cond_expr>, as in C<if> and C<while>, both
ops are one compare and jump.

=item *

C<and>, C<or>, C<cond_expr> of a plain integer.

=item *

C<preinc>, C<predec>, C<postinc>, C<postdec> of a plain integer.

=item *

C<sassign> of a plain integer or number to a scalar of the same type,
or of an integer to a new scalar.

=item *

C<nextstate> and C<unstack>, the ops of each statement and of each loop
iteration, without the calls to free the temporaries, leave the scope
and dispatch the signals when there are none.

=back

All other ops are called as their functions, without the dispatch of
the run loop, as the LLVM jit does. The comparison of floating point
numbers without a native type is not specialized yet, as it caches the
integer in the scalar.

The run loop enters the jitted code at the start of a sub, after each
sub call and at the loop ops. All other ops are still interpreted when
the run loop gets there in another way, as with C<goto> or after a
C<die>.

Without the specialized ops, with taint checks (C<-T>), the code is
only call-threaded.

=head2 Performance

The cpu time of a warm call in ms, of F<ext/jit/bench.pl --bbv> with an
optimized perl (C<-O2>, no C<-DDEBUGGING>, gcc 16, AMD Ryzen 5 PRO
3350G), the median of 5 runs. The noise between two runs is up to 10%.
C<no infer> is C<PERL_JIT_INFER=0 perl -jb>, without the native ops:

    benchmark   perl  no infer  perl -jb
    collatz     1238       350       354
    intloop      232        56        27
    loop         206        50        51
    nbody        371       175       203
    sieve         47        29         9
    concat       121        87        88
    fib           47        40        37
    sort         178       102       103
    regex        190       166       181
    method       187       178       189
    hash         201       193       209

Loops with integer and floating point arithmetic on lexicals are 2 to 4
times faster, with inferred native types 5 to 8 times: C<intloop> and
C<sieve>, which uses a native array. C<collatz> and C<loop> get no
native types, as their integers may overflow. With
C<PERL_JIT_INFER=7>, which also infers C<num>, C<nbody> needs 84 ms.
Code which is mostly sub calls, hash and array accesses,
string ops or regexes only saves the dispatch of the run loop, as with
the LLVM jit. The warm-up, the time of the first call more than a warm
call, is within the noise for all of them.

=head2 Functions

=over 4

=item jit::bbv::supported()

True if this perl has the bbv jit.

=item jit::bbv::stats()

Returns a hash ref with the counters of the jit: the C<regions>
(optrees), C<entries>, compiled C<versions>, C<stubs> and their
C<hits>, the side C<exits>, the C<inline> ops and the C<calls> of ops,
the C<bytes> of code, the bytes C<freed> with their optrees, and the
C<used> size of the executable memory.

=back

=head1 ENVIRONMENT

=over 4

=item PERL_JIT

C<bbv> selects this jit, C<llvm> the LLVM jit, C<0> none. Without
it perl uses this jit on x86-64, elsewhere the LLVM jit when
perl was built with it.

=item PERL_JIT_MEM

The size of the executable memory in MB, by default 16, on arm64 at
most 128. When it is full no new code is compiled, and the ops without
code are interpreted.

=item PERL_JIT_INFER

The options of L<types::infer> to infer the native types of all code
first, see L<perlrun/"-j[b][number]">. By default 3, 0 turns it off.

=back

=head1 DIAGNOSTICS

On a C<-DDEBUGGING> perl B<-Dk> traces the compiled versions with their
contexts, B<-Dkv> also dumps their code as hex.

=head1 SECURITY

The code is in memory which is writable and executable, as it is
patched while it runs.

=head1 SEE ALSO

L<jit>, L<perlrun/"-j[b][number]">

Maxime Chevalier-Boisvert, Marc Feeley: I<Simple and Effective Type
Check Removal through Lazy Basic Block Versioning>, ECOOP 2015.

=head1 AUTHOR

Reini Urban

=cut
