use strict;
use warnings;
use FindBin;
use Test::More;
use lib "$FindBin::Bin/..";
require Plugins::BlissGuidance::ResourceLease;

my $registry = Plugins::BlissGuidance::ResourceLease->new;
my ($released, $fail) = (0, 0);
my $lease = {durable=>1, guard=>{}, resources=>[], artifacts=>[], release=>sub { die 'temporary failure' if $fail; $released++ }};
ok($registry->hold('job-1', $lease, [], []), 'durable provider lease is retained');
ok(!$registry->settle('job-1', 'unconfirmed'), 'unconfirmed reader state never releases the lease');
is($released, 0, 'timeout or transport failure leaves the resource pinned');
ok(!$registry->settle('job-1', undef), 'missing lifecycle proof cannot release the lease');
$fail = 1;
ok(!$registry->settle('job-1', 'reaped'), 'release failure is reported');
$fail = 0;
ok($registry->settle('job-1', 'reaped'), 'a later confirmed reap safely releases the lease');
is($released, 1, 'release callback succeeds exactly once');
ok(!$registry->settle('job-1', 'reaped'), 'duplicate completion cannot release twice');
ok(!$registry->hold('job-2', {guard=>{}, release=>sub {}}, [], []), 'non-durable lease is rejected');
ok($registry->hold('job-2', {durable=>1, guard=>{}, resources=>[], artifacts=>[], release=>sub { $released++ }}, [], []), 'another durable lease is accepted');
ok($registry->settle('job-2', 'not_started'), 'confirmed absence of a reader permits release');
is($released, 2, 'not-started releases the resource');
my ($reentered, $calls);
ok($registry->hold('job-3', {durable=>1, guard=>{}, resources=>[], artifacts=>[], release=>sub {
    die 'duplicate callback' if ++$calls > 1;
    $reentered = $registry->settle('job-3', 'reaped');
}}, [], []), 'reentrant release fixture is retained');
ok($registry->settle('job-3', 'reaped'), 'outer release succeeds');
ok(!$reentered, 'a reentrant callback cannot release the same lease twice');
is($calls, 1, 'release callback is invoked only once under reentrancy');
my $resource = {kind=>'features', path=>'/trusted/features', access=>'read_only',
    consistency=>{kind=>'snapshot', generation=>'digest-a'}};
my $bound = {durable=>1, guard=>{}, release=>sub {}, resources=>[$resource], artifacts=>[]};
ok(!$registry->hold('bound-bad', $bound, [{%$resource, consistency=>{kind=>'snapshot',generation=>'digest-b'}}], []),
    'a lease bound to a different generation is rejected');
ok(!$registry->hold('bound-artifact', $bound, [$resource], [{kind=>'identity',path=>'/private/id',sha256=>'a' x 64}]),
    'a lease that does not cover the exact private artifact is rejected');
ok($registry->hold('bound-good', $bound, [$resource], []), 'exact resource and artifact bindings are accepted');
ok($registry->matches('bound-good', [$resource], []), 'held lease verifies the exact launch inputs');
ok(!$registry->matches('bound-good', [{%$resource, path=>'/other'}], []), 'launch cannot substitute another resource after acquiring the lease');
ok(!$registry->matches('missing', [$resource], []), 'an unknown lease cannot authorize a launch');
$resource->{path} = '/mutated-after-hold';
ok(!$registry->matches('bound-good', [$resource], []), 'mutating the provider input after acquisition cannot retarget the lease');
done_testing();
