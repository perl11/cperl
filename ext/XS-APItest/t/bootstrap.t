#!perl -w
#
# check that .bs files are loaded and executed.
# During build of  XS::APItest, the presence of APItest_BS should
# cause a non-empty APItest.bs file to auto-generated. When loading
# APItest.so, the .bs should be automatically executed, which should
# set $::bs_file_got_executed.

use strict;

use Test::More;
use Config;
use XS::APItest;

if ($Config{usecperl}) {
    is $::bs_file_got_executed, undef, "BS file was not executed under cperl";
} else {
    is $::bs_file_got_executed, 1, "BS file was executed";
}

# BOOT runs with the default warnings, not with the lexical warnings
# of the XSLoader::load caller: no "used only once" warning for a
# variable created by BOOT with GV_ADD. [cperl #451]
{
    my $out = `"$^X" @{[ map "-I$_", @INC ]} -e "BEGIN { \\\$XS::APItest::WARNINGS_ON_BOOTSTRAP = 1 } use XS::APItest; 1" 2>&1`;
    unlike $out, qr/boot_once/, "BOOT runs without the warnings of the caller";
}

done_testing();

