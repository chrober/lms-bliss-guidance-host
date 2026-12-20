use strict;
use warnings;
use FindBin;
use Test::More;

my $node = $ENV{NODE} || 'node';
my $available = system($node, '--version') == 0;
plan skip_all => 'Node.js is required for the provider-controls behavior test'
    unless $available;

is(system($node, "$FindBin::Bin/settings_controls.test.cjs"), 0,
    'shared controls handle enablement, override, and inherited reset');
done_testing();
