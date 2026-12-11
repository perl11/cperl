package jit;
our $VERSION = '0.01c';
$VERSION =~ s/c$//;

require XSLoader;
XSLoader::load('jit', $VERSION);

# PERL_JIT_INLINE=N inlines the pp functions with up to N instructions
if (my $max = $ENV{PERL_JIT_INLINE}) {
    $max = 100 if $max !~ /^\d+$/ or $max == 1;
    for (@INC) {
        next if ref;
        if (-f "$_/auto/jit/pp.bc") {
            _bitcode("$_/auto/jit/pp.bc", $max);
            last;
        }
    }
}

1;
__END__

=head1 NAME

jit - the LLVM jit for perl -j

=head1 SYNOPSIS

    perl -j script.pl       # compile the subs on their first call
    perl -j10 script.pl     # compile the subs after 10 calls
    PERL5OPT=-j make test   # run everything jitted
    PERL_JIT_INLINE=1 perl -j script.pl  # inline the small pp functions

=head1 DESCRIPTION

With a perl configured with C<-Dusellvmjit>, the switch C<-j[N]>
compiles the main program before it runs, and the subroutines after I<N>
calls, by default on their first call, with the LLVM ORC jit in this
module, see L<perlrun/"-j[number]">. It is loaded by the first compile.
A loop iteration counts as 1/16 call, so a sub called once with a hot
loop is compiled too, and continues jitted at the next iteration.

The jitted code calls the same functions for each op as the
interpreter, but without the dispatch of the run loop, and branches
directly to the next op, so it does not change the behaviour. The ops
run by nested run loops, sort blocks and regex code blocks, are compiled
with their sub. The code is freed with the sub.

The run loop enters the jitted code at the start of a sub, after a call
returned, and at the loop heads and loop exits. Recursive calls and the
returns from them stay in the jitted code. Other ops, as the targets of
goto or of a die caught by eval, run in the interpreter up to the next
entry.

Loading this module with C<use jit;> without C<-j> has no effect.

libLLVM is only loaded with C<-j>, as dependency of this module, so it
does not slow down the start of perl nor interpose the symbols of other
extensions.

On a C<-DDEBUGGING> perl C<-Dk> traces the compiled subroutines and
C<-Dkv> dumps their LLVM IR.

This is a cperl extension.

=head2 Inlining

If clang of the same LLVM was found, F<auto/jit/pp.bc> holds the LLVM
bitcode of F<pp_hot.c> and F<pp.c>. With C<PERL_JIT_INLINE=1> in the
environment the jit calls the pp functions with up to 100 LLVM
instructions by name and LLVM inlines them, with C<PERL_JIT_INLINE=N>
the ones with up to I<N> instructions. The others are called as without
inlining. Loading the bitcode and compiling the bigger code take time,
so it is not the default.

=head2 Performance

The jit removes the dispatch of the run loop, the indirect call per op,
but not the work of the ops, which still handle all types of values. On
current CPUs, which predict the indirect calls of the run loop well,
this does not make perl faster. The inlined pp functions are not
specialized either, only the call is saved. A faster jit would need to
specialize the ops on the types of their values, as the tracing jit of
cperl #220.

The cpu times in seconds of F<ext/jit/bench.pl>, the median of 5 runs,
with an optimized perl (C<-O2>, without C<-DDEBUGGING>), gcc 16 and LLVM
22 on an AMD Ryzen 5 PRO 3350G:

    benchmark  perl  perl -j  PERL_JIT_INLINE=1
    concat     0.48  0.53     0.72
    fib        0.42  0.45     0.58
    hash       0.82  0.86     0.95
    loop       1.06  1.09     1.29
    method     0.75  0.80     0.95
    regex      0.68  0.69     0.83
    sort       0.92  0.85     0.97
    startup    0.01  0.03     0.07

The times include loading libLLVM, about 0.02s, the bitcode, about
0.04s, and compiling: 5 to 15ms per sub, and 20 to 100ms with inlining.
Only the sort block, run by a nested run loop for each comparison, is
faster with the jit. Without the compile time inlining saves 0 to 10%
in long runs, which is in the noise of these measurements.

=cut
