use strict;
use warnings;
use FindBin;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP ();
use lib "$FindBin::Bin/..";
require Plugins::BlissGuidance::LeaseJournal;

my $dir = tempdir(CLEANUP=>1);
my $journal = Plugins::BlissGuidance::LeaseJournal->new($dir);
my $record = {
    provider_id=>'third-party', native_provider_id=>'third-party-native',
    resources=>[], artifacts=>[{kind=>'fixture',path=>'/private/artifact',sha256=>'a' x 64}],
    binding=>{job_id=>'job-1',provider_id=>'third-party-native',request_sha256=>'b' x 64},
};
ok($journal->create('lease-1', $record), 'a recovery record is persisted before launch');
open my $raw, '<:raw', "$dir/lease-1.json" or die $!;
my $envelope = JSON::PP->new->utf8->decode(do { local $/; <$raw> });
close $raw;
is($envelope->{version}, 1, 'journal format is explicitly versioned');
ok(!$journal->create('lease-1', $record), 'a duplicate ID cannot overwrite a pending record');
my $restarted = Plugins::BlissGuidance::LeaseJournal->new($dir);
is_deeply(scalar($restarted->read('lease-1')), $record, 'a new process can read the original record');
ok(!$restarted->read('../escape'), 'untrusted IDs cannot escape the journal directory');
ok(!$restarted->create('../escape', $record), 'untrusted IDs cannot create records outside the journal');
ok(!$restarted->create('secret', {%$record, api_key=>'never-store'}), 'unexpected credential fields are rejected');
ok(!$restarted->create('wrong-binding', {%$record, binding=>{%{$record->{binding}},provider_id=>'other'}}),
    'the binding must name the exact native provider');
ok(!$restarted->create('artifact-secret', {%$record, artifacts=>[{%{$record->{artifacts}[0]}, token=>'secret'}]}),
    'unexpected artifact fields cannot persist credentials');
open my $partial, '>', "$dir/partial.json" or die $!;
print {$partial} '{"provider_id":';
close $partial;
ok(!$restarted->read('partial'), 'a partially written record cannot be replayed');
my $ids = $restarted->can('ids') ? $restarted->ids : [];
is_deeply($ids, ['lease-1', 'partial'], 'journal exposes incomplete records so callers retain them');
SKIP: {
    skip 'symlinks are unavailable', 2 unless eval { symlink("$dir/lease-1.json", "$dir/link.json") }
        && -l "$dir/link.json";
    ok(!$restarted->read('link'), 'journal does not read a symlink');
    ok(!$restarted->remove('link'), 'journal does not unlink a symlink');
}
ok($restarted->remove('lease-1'), 'a completed recovery record can be removed');
ok(!$restarted->read('lease-1'), 'the removed record cannot be replayed');
{
    my $path = "$dir/result";
    open my $writer, '>:raw', $path or die $!;
    print {$writer} 'complete';
    $writer->flush or die $!;
    if ($^O ne 'MSWin32') {
        require Fcntl;
        flock($writer, Fcntl::LOCK_EX() | Fcntl::LOCK_NB()) or die $!;
    }
    my $open = $journal->can('open_completed_output');
    ok($open, 'journal provides protected recovery reads');
    if ($open) {
        ok(!$journal->open_completed_output($path, 8), 'active writer prevents reconciliation');
        close $writer or die $!;
        ok(!$journal->open_completed_output($path, 7), 'oversized output is rejected');
        my $reader = $journal->open_completed_output($path, 8);
        ok($reader, 'completed output is available after writer exit');
        ok(!$journal->open_completed_output($path, 8), 'concurrent recovery cannot enter');
        is(scalar <$reader>, 'complete', 'reads bytes through the protected handle');
        close $reader;
        ok($journal->open_completed_output($path, 8), 'closing the handle permits another recovery');
    }
}
done_testing();
