package jit;
our $VERSION = '0.01c';
$VERSION =~ s/c$//;

require XSLoader;
XSLoader::load('jit', $VERSION);

1;
__END__

=head1 NAME

jit - the LLVM jit for perl -j

=head1 SYNOPSIS

    perl -j script.pl       # compile the subs on their first call
    perl -j10 script.pl     # compile the subs after 10 calls
    PERL5OPT=-j make test   # run everything jitted

=head1 DESCRIPTION

With a perl configured with C<-Dusellvmjit>, the switch C<-j[N]>
compiles the main program before it runs, and the subroutines after I<N>
calls, by default on their first call, with the LLVM ORC jit in this
module, see L<perlrun/"-j[number]">. It is loaded by the first compile.

The jitted code calls the same functions for each op as the
interpreter, but without the dispatch of the run loop, and branches
directly to the next op. So it runs faster without changing the
behaviour. Sort blocks and regex code blocks are not jitted.

Loading this module with C<use jit;> without C<-j> has no effect.

libLLVM is only loaded with C<-j>, as dependency of this module, so it
does not slow down the start of perl nor interpose the symbols of other
extensions.

On a C<-DDEBUGGING> perl C<-Dk> traces the compiled subroutines and
C<-Dkv> dumps their LLVM IR.

This is a cperl extension.

=cut
