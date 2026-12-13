#!perl
# T_STDIO/T_IN/T_OUT/T_INOUT output typemaps: the returned handles must
# not close or free the FILE* still owned by the original handle.
# [cperl #357]
use strict;
use warnings;
use Test::More;
use XS::APItest;

my $file = "stdio_typemap.$$";
END { unlink $file if defined $file }
# binary: PerlIO_exportFILE pushes a :stdio layer, which bypasses :crlf
open my $w, '>:raw', $file or die "open $file: $!";
print $w "line$_\n" for 1..3;
close $w;

open my $fh, '<:raw', $file or die "open $file: $!";
for (1..3) {
    my $h = XS::APItest::PerlIO_exportFILE($fh, "");
    ok defined $h, "exportFILE returned a handle ($_)";
}
ok defined fileno($fh), 'original handle still open after freeing the copies';
is scalar(<$fh>), "line1\n", 'original handle still readable';
ok close($fh), 'original handle closes cleanly';

for (1..2) {
    my ($i, $o, $e) = (XS::APItest::PerlIO_stdin(),
                       XS::APItest::PerlIO_stdout(),
                       XS::APItest::PerlIO_stderr());
}
ok defined fileno(STDIN),  'STDIN still open';
ok defined fileno(STDOUT), 'STDOUT still open';
ok defined fileno(STDERR), 'STDERR still open';

done_testing;
