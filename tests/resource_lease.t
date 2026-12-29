use strict;
use warnings;
use FindBin;
use Test::More;
use lib "$FindBin::Bin/..";
require Plugins::BlissGuidance::ResourceLease;

my $registry = Plugins::BlissGuidance::ResourceLease->new;
{
    my $prelaunch = Plugins::BlissGuidance::ResourceLease->new;
    my ($first,$second,$fail) = (0,0,1);
    ok($prelaunch->hold('first',{durable=>1,guard=>{},resources=>[],artifacts=>[],release=>sub {$first++}},[],[]),
        'first pre-launch lease held');
    ok($prelaunch->hold('second',{durable=>1,guard=>{},resources=>[],artifacts=>[],release=>sub {die 'temporary' if $fail; $second++}},[],[]),
        'second pre-launch lease held');
    my $method = $prelaunch->can('settle_all_unstarted');
    ok($method && !$method->($prelaunch), 'pre-launch cleanup reports an individual release failure');
    is($first,1,'confirmed unstarted lease releases exactly once');
    is($second,0,'failed provider release remains retained');
    $fail=0;
    ok($method && $method->($prelaunch), 'failed unstarted lease can be retried');
    is($first,1,'successful release is not repeated on retry');
    is($second,1,'remaining lease releases after retry');
}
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

my $settle_result = sub {
    return 0 unless $registry->can('settle_from_optimizer');
    return $registry->settle_from_optimizer(@_);
};
my $binding = {job_id=>'job-4', request_sha256=>'a' x 64, provider_id=>'reader'};
my $artifact = {schema_version=>1, artifact_kind=>'contextual-bridge-analysis-v1',
    job_id=>'job-4', request_sha256=>'a' x 64,
    guidance_reader_lifecycle=>[{provider_id=>'reader',state=>'reaped'}]};
ok($registry->hold('job-4', {durable=>1, guard=>{}, resources=>[], artifacts=>[], release=>sub {$released++}}, [], [], $binding),
    'optimizer fixture lease is retained');
ok(!$settle_result->('job-4', $binding, {%$artifact, job_id=>'other'}), 'another job cannot release this lease');
ok(!$settle_result->('job-4', $binding, {%$artifact, request_sha256=>'b' x 64}), 'another request cannot release this lease');
ok(!$settle_result->('job-4', {%$binding, request_sha256=>'b' x 64}, {%$artifact, request_sha256=>'b' x 64}), 'the acquisition binding cannot be replaced');
ok(!$settle_result->('job-4', $binding, {%$artifact, artifact_kind=>'error'}), 'failure artifacts cannot assert reader proof');
ok(!$settle_result->('job-4', $binding, {%$artifact, guidance_reader_lifecycle=>[{provider_id=>'reader',state=>'timed_out'}]}), 'unsupported evidence is not inferred as safe');
ok(!$settle_result->('job-4', $binding, {%$artifact, guidance_reader_lifecycle=>[{provider_id=>'reader',state=>'unconfirmed'}]}), 'unconfirmed exit cannot release');
ok(!$settle_result->('job-4', $binding, {%$artifact, guidance_reader_lifecycle=>[{provider_id=>'reader',state=>'reaped'}, {provider_id=>'reader',state=>'reaped'}]}), 'duplicate reader evidence is ambiguous');
ok(!$settle_result->('job-4', $binding, {%$artifact, guidance_reader_lifecycle=>[{provider_id=>'different',state=>'reaped'}]}), 'another provider cannot release the lease');
is($released, 2, 'invalid evidence never released the resource');
ok($settle_result->('job-4', $binding, $artifact), 'the exact result and confirmed reader release the lease');
is($released, 3, 'the trusted result releases the resource exactly once');
my $bind_result = sub { return 0 unless $registry->can('bind_optimizer'); return $registry->bind_optimizer(@_) };
ok($registry->hold('job-5', {durable=>1, guard=>{}, resources=>[], artifacts=>[], release=>sub {$released++}}, [], []),
    'lease can be acquired before the final request hash exists');
ok(!$settle_result->('job-5', $binding, $artifact), 'unbound lease cannot accept result evidence');
ok($bind_result->('job-5', $binding), 'final request can be bound before native launch');
ok(!$bind_result->('job-5', {%$binding, job_id=>'other'}), 'binding cannot be replaced');
ok(!$bind_result->('missing', $binding), 'an unknown lease cannot be bound');
my $not_started = {%$artifact, guidance_reader_lifecycle=>[{provider_id=>'reader',state=>'not_started'}]};
ok(!$settle_result->('job-5', $binding, {%$not_started,request_sha256=>'b' x 64}), 'never-started proof must match the request');
ok($settle_result->('job-5', $binding, $not_started), 'the subsequently bound result proves the reader never started');
ok(!$settle_result->('job-5', $binding, $not_started), 'never-started proof cannot release twice');
is($released, 4, 'late binding does not lose the lease');

# A restarted host can reconstruct a trusted provider lease, but may release
# it only after the same request-bound optimizer lifecycle proof as before.
my $restarted = Plugins::BlissGuidance::ResourceLease->new;
my $recovery_release = 0;
my $recovery_lease = {durable=>1, guard=>{}, resources=>[$resource], artifacts=>[],
    release=>sub {$recovery_release++}};
my $saved_binding = {job_id=>'job-recovered', provider_id=>'reader', request_sha256=>'c' x 64};
my $saved_result = {schema_version=>1, artifact_kind=>'adaptive-route-v1',
    job_id=>'job-recovered', request_sha256=>'c' x 64,
    guidance_reader_lifecycle=>[{provider_id=>'reader',state=>'reaped'}]};
ok(!$restarted->can('recover_optimizer') || !$restarted->recover_optimizer(
    'recover-1', $recovery_lease, [$resource], [], $saved_binding,
    {%$saved_result, guidance_reader_lifecycle=>[{provider_id=>'reader',state=>'unconfirmed'}]}),
    'recovery never releases a reader with unconfirmed status');
is($recovery_release, 0, 'unconfirmed recovery preserves the resource');
ok(!$restarted->recover_optimizer('recover-1', $recovery_lease, [$resource], [],
    {%$saved_binding, request_sha256=>'d' x 64}, {%$saved_result, request_sha256=>'d' x 64}),
    'a recovered lease cannot replace its original request binding');
ok(!$restarted->recover_optimizer('recover-1', $recovery_lease,
    [{%$resource, consistency=>{kind=>'snapshot',generation=>'other'}}], [], $saved_binding, $saved_result),
    'a recovered lease cannot substitute a different resource generation');
is($recovery_release, 0, 'mismatched recovery evidence cannot release the resource');
ok($restarted->can('recover_optimizer') && $restarted->recover_optimizer(
    'recover-1', $recovery_lease, [$resource], [], $saved_binding, $saved_result),
    'a recovered lease accepts the exact confirmed optimizer result');
is($recovery_release, 1, 'recovered confirmed lease releases exactly once');
ok(!$restarted->recover_optimizer('recover-1', $recovery_lease, [$resource], [], $saved_binding, $saved_result),
    'duplicate recovery cannot release the same lease twice in one registry');
is($recovery_release, 1, 'duplicate recovery does not repeat the provider callback');
done_testing();
