#!/usr/bin/perl -w
#
# Test Pod::Text and its subclasses with a margin as wide as the output
# width, which made the wrapping loop forever.  CVE-2026-82560
#
# This program is free software; you may redistribute it and/or modify it
# under the same terms as Perl itself.
#
# SPDX-License-Identifier: GPL-1.0-or-later OR Artistic-1.0-Perl

BEGIN {
    chdir 't' if -d 't';
    if ($ENV{PERL_CORE}) {
        @INC = '../lib';
    }
    unshift (@INC, '../blib/lib');
    $| = 1;
}

use strict;

use Test::More tests => 8;

# =over 72 on top of the default indent 4 drives the margin to the width 76.
my $pod = <<'EOP';
=pod

=over 72

Some text that needs to be wrapped, wrapped and wrapped again.

=back

=cut
EOP

for my $class (qw(Pod::Text Pod::Text::Color Pod::Text::Overstrike
                  Pod::Text::Termcap))
{
  SKIP: {
        skip "$class cannot be loaded", 2
            unless eval "require $class; 1";
        local $ENV{TERM} = 'xterm';
        my $parser = $class->new (width => 76);
        my $output;
        $parser->output_string (\$output);
        local $SIG{ALRM} = sub { die "timeout\n" };
        alarm 10;
        my $ok = eval { $parser->parse_string_document ($pod); 1 };
        alarm 0;
        ok ($ok, "$class: margin wider than the width terminates")
            or diag $@;
        like ($output, qr{Margin is wider than the output width},
              "$class: ...and reports an error");
    }
}
