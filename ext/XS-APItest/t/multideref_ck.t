#!perl
# A custom helem checker (as installed by autovivification) must abandon
# the multideref optimization, as in perl5. [cperl #471]
use warnings;
use strict;

use Test::More tests => 2;
use XS::APItest ();
use B ();

sub has_multideref {
    my $o = B::svref_2object(shift)->START;
    for (; $$o; $o = $o->next) {
        return 1 if $o->name eq 'multideref';
    }
    return 0;
}

my $code = q{ sub { my (%h, $i); $h{foo}[$i+1] = 1 } };
ok has_multideref(eval $code), 'multideref with the default helem checker';
XS::APItest::setup_helem_checker();
ok !has_multideref(eval $code), 'no multideref with a custom helem checker';
