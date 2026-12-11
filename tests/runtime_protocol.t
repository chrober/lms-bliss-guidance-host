use strict;
use warnings;
use FindBin;
use Test::More;
use lib "$FindBin::Bin/..";

require Plugins::BlissGuidance::Runtime;

my $result = Plugins::BlissGuidance::Runtime::score_batch({
    id => 'example', spi_version => 3,
}, {});
ok(!$result->{valid}, 'Perl runtime does not run a v3 provider as v2');
like($result->{diagnostic}, qr/SPI v3.*v3-capable native host/i,
    'diagnostic identifies the unsupported protocol and a suitable host');
is_deeply($result->{signals}, [], 'unsupported protocol contributes no signals');

done_testing();
