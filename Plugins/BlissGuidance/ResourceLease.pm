package Plugins::BlissGuidance::ResourceLease;
use strict;
use warnings;

sub new { return bless {pending=>{}}, shift }

# The provider owns durable storage and must not remove it on process exit.
# This registry only invokes its release callback after explicit reader proof.
sub hold {
    my ($self, $id, $lease) = @_;
    return 0 unless defined($id) && !ref($id) && $id =~ /\A[A-Za-z0-9._-]{1,128}\z/
        && ref($lease) eq 'HASH' && defined($lease->{durable}) && !ref($lease->{durable})
        && "$lease->{durable}" eq '1' && ref($lease->{guard})
        && ref($lease->{release}) eq 'CODE' && !exists($self->{pending}{$id});
    $self->{pending}{$id} = $lease;
    return 1;
}

sub settle {
    my ($self, $id, $lifecycle) = @_;
    return 0 unless defined($id) && exists($self->{pending}{$id})
        && defined($lifecycle) && !ref($lifecycle)
        && ($lifecycle eq 'reaped' || $lifecycle eq 'not_started');
    my $lease = $self->{pending}{$id};
    return 0 if $self->{settling}{$id};
    $self->{settling}{$id} = 1;
    my $ok = eval { $lease->{release}->(); 1 };
    delete $self->{settling}{$id};
    return 0 unless $ok;
    delete $self->{pending}{$id};
    return 1;
}

1;
