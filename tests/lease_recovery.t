use strict;
use warnings;
use FindBin;
use Test::More;
use File::Temp qw(tempdir);
use Digest::SHA qw(sha256_hex);
use lib "$FindBin::Bin/..";
BEGIN { package Slim::Utils::PluginManager; sub enabledPlugins { () }; $INC{'Slim/Utils/PluginManager.pm'}=__FILE__ }
require Plugins::BlissGuidance::LeaseJournal;
require Plugins::BlissGuidance::ResourceLease;
require Plugins::BlissGuidance::Discovery;

my $dir = tempdir(CLEANUP=>1);
my $artifact_path = "$dir/fixture.json";
open my $fh, '>:raw', $artifact_path or die $!;
print {$fh} 'fixture'; close $fh;
my $artifact = {kind=>'fixture',path=>$artifact_path,sha256=>sha256_hex('fixture')};
my $binding = {job_id=>'job-1',provider_id=>'fixture-native',request_sha256=>'b' x 64};
my $record = {provider_id=>'fixture-provider',native_provider_id=>'fixture-native',resources=>[],artifacts=>[$artifact],binding=>$binding};
my $journal = Plugins::BlissGuidance::LeaseJournal->new($dir);
ok($journal->create('lease-1',$record), 'host persists the lease before native launch');
undef $journal;
my $restarted = Plugins::BlissGuidance::LeaseJournal->new($dir);
my $saved = $restarted->read('lease-1');
{
    package Plugins::RecoveryFixture::Plugin;
    sub guidance_provider_recover_artifact_lease_v1 {
        my ($class,$artifacts)=@_;
        return {durable=>1,guard=>{},resources=>[],artifacts=>$artifacts,release=>sub {
            unlink($artifacts->[0]{path}) or die 'artifact could not be released';
            return 1;
        }};
    }
}
my $lease = Plugins::BlissGuidance::Discovery::recover_artifact_lease(
    {available=>1,module=>'Plugins::RecoveryFixture::Plugin'},$saved->{artifacts});
my $registry = Plugins::BlissGuidance::ResourceLease->new;
my $result = {schema_version=>1,artifact_kind=>'adaptive-route-v1',job_id=>'job-1',request_sha256=>'b' x 64,
    guidance_reader_lifecycle=>[{provider_id=>'fixture-native',state=>'unconfirmed'}]};
ok(!$registry->recover_optimizer('lease-1',$lease,$saved->{resources},$saved->{artifacts},$saved->{binding},$result),
    'unconfirmed reader does not release a recovered lease');
ok(-f $artifact_path && $restarted->read('lease-1'), 'artifact and record survive an unconfirmed reader');
$result->{guidance_reader_lifecycle}[0]{state}='reaped';
ok($registry->recover_optimizer('lease-1',$lease,$saved->{resources},$saved->{artifacts},$saved->{binding},$result),
    'matching durable reader proof permits provider-owned release');
ok(!-e $artifact_path, 'provider release removes the artifact after confirmed exit');
ok($restarted->remove('lease-1'), 'host removes journal record after successful release');
done_testing();
