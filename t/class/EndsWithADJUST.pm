# An empty class file to test GH#23758; namely, that ending on an ADJUST
# phaser block does not break the `module_true` feature.
# cperl: there is no module_true, so a true value follows the block.

use v5.32;
use feature 'class';
no warnings 'experimental::class';

class EndsWithADJUST;

ADJUST { }

1;
