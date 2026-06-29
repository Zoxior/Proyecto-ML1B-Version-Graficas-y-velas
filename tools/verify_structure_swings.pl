#!/usr/bin/env perl
use strict;
use warnings;
use lib '.';

use Market::Indicators::Liquidity;
use Market::Structure::StructureEngine;

# Patron claro: dos maximos ascendentes (HH) y dos minimos (HL luego LL)
my @closes = (10, 12, 14, 12, 10, 11, 13, 15, 13, 11,  9, 10, 12, 14, 12, 10,  8,  9, 11, 13);
my @candles;
for my $i (0 .. $#closes) {
    my $c = $closes[$i];
    push @candles, {
        timestamp => 1700000000 + $i * 60,
        open  => $i ? $closes[$i-1] : $c - 1,
        high  => $c + 1,
        low   => $c - 1,
        close => $c,
        volume => 10,
    };
}

{
  package _FakeMD;
  sub new { my ($class, $c) = @_; bless { candles => $c }, $class; }
  sub size { scalar @{ shift->{candles} } }
  sub get_candle { my ($s, $i) = @_; return $s->{candles}[$i]; }
  sub active_tf { '1m' }
}

my $md = _FakeMD->new(\@candles);
my $liq = Market::Indicators::Liquidity->new(k => 1);
my $eng = Market::Structure::StructureEngine->new(liquidity => $liq);

my $lq = $liq->calculate($md);
die "no swings detected\n" unless $lq->{swings} && @{ $lq->{swings} };

my $res = $eng->calculate($md, liquidity_result => $lq);
my $swings = $res->{swings} || [];

my @labels = map { $_->{label} || '' } grep { ($_->{label} || '') ne '' } @$swings;
die "no swing labels classified (raw swings=@{[scalar @$swings]})\n" unless @labels >= 2;

my %have;
$have{$_}++ for @labels;
die "missing HH in labels: @labels\n" unless $have{HH};

for my $s (@$swings) {
    next unless $s->{label};
    if ($s->{source_type} eq 'swing_high') {
        die "swing_high got invalid label $s->{label}\n"
            if $s->{label} =~ /^(HL|LL|EQL)$/;
    }
    if ($s->{source_type} eq 'swing_low') {
        die "swing_low got invalid label $s->{label}\n"
            if $s->{label} =~ /^(HH|LH|EQH)$/;
    }
}

print "OK structure swings: @labels\n";
exit 0;
