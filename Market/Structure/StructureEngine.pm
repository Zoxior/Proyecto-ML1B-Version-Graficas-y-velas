package Market::Structure::StructureEngine;

use strict;
use warnings;

use FindBin qw($Bin);
use lib "$Bin/../..";

use Market::Indicators::Liquidity;
use Market::Structure::BOSDetector;
use Market::Structure::CHOCHDetector;

sub new {
    my ($class, %args) = @_;
    my $self = {
        liquidity => $args{liquidity} || Market::Indicators::Liquidity->new(),
        bos_detector => $args{bos_detector} || Market::Structure::BOSDetector->new(),
        choch_detector => $args{choch_detector} || Market::Structure::CHOCHDetector->new(),
        swings => [],
        trend => 'neutral',
        breaks => [],
        changes => [],
        metadata => {},
        %args,
    };
    bless $self, $class;
    return $self;
}

sub reset {
    my ($self) = @_;
    $self->{swings} = [];
    $self->{trend} = 'neutral';
    $self->{breaks} = [];
    $self->{changes} = [];
    $self->{metadata} = {};
    $self->{liquidity}->reset() if $self->{liquidity} && $self->{liquidity}->can('reset');
    $self->{bos_detector}->reset() if $self->{bos_detector} && $self->{bos_detector}->can('reset');
    $self->{choch_detector}->reset() if $self->{choch_detector} && $self->{choch_detector}->can('reset');
    return $self;
}

sub calculate {
    my ($self, $market_data, %args) = @_;
    return {} unless $market_data;

    my $replay_controller = $args{replay_controller};
    my $liquidity_result  = $args{liquidity_result};
    if ($liquidity_result && ref $liquidity_result eq 'HASH') {
        # Reutiliza el calculo de liquidez ya hecho por ChartEngine (evita O(N) duplicado).
    }
    else {
        $liquidity_result = $self->{liquidity}->calculate($market_data, %args);
    }
    my $total = $market_data->size();
    my $visible_limit = defined $replay_controller && $replay_controller->can('visible_limit')
        ? $replay_controller->visible_limit($total)
        : undef;
    # Ultimo indice analizable: respeta el puntero de Replay (no mira el futuro).
    my $last_index = (defined $visible_limit && $visible_limit >= 0 && $visible_limit < $total)
        ? $visible_limit : ($total - 1);

    my $candles = [];
    for (my $i = 0; $i <= $last_index; $i++) {
        my $c = $market_data->get_candle($i);
        push @$candles, $c if $c;
    }

    my $source_swings = $liquidity_result->{swings} || [];
    my $swings = [];
    for my $swing (@$source_swings) {
        next if defined $visible_limit && $swing->{index} > $visible_limit;
        my $st = $swing->{type} || '';
        my $class = $self->_classify_swing($swings, $swing);
        push @$swings, {
            index       => $swing->{index},
            price       => $swing->{price},
            previous    => $swing->{previous},
            source_type => $st,
            kind        => ($st eq 'swing_high' ? 'high' : 'low'),
            type        => $class,
            label       => $self->_swing_label($class),
        };
    }

    $self->{swings} = $swings;
    $self->{trend}  = $self->_derive_trend($swings);

    # Escaneo unificado: produce la secuencia de rupturas (BOS/CHoCH) ancladas en
    # el tiempo. Cada detector filtra/formatea su tipo desde la misma secuencia.
    my $break_seq = $self->_scan_structure_breaks($swings, $candles, $last_index);
    $self->{breaks}  = $self->{bos_detector}->detect($break_seq);
    $self->{changes} = $self->{choch_detector}->detect($break_seq);

    $self->{metadata} = {
        timeframe     => $args{timeframe} || $market_data->active_tf(),
        swing_count   => scalar(@$swings),
        visible_limit => $visible_limit,
        bos_count     => scalar(@{ $self->{breaks} }),
        choch_count   => scalar(@{ $self->{changes} }),
    };

    return {
        swings   => $self->{swings},
        trend    => $self->{trend},
        breaks   => $self->{breaks},
        changes  => $self->{changes},
        metadata => $self->{metadata},
    };
}

# _scan_structure_breaks($swings, $candles, $last_index) -> \@events
# Algoritmo SMC canonico de estructura de mercado:
#   - Mantiene el ultimo swing high (resistencia) y swing low (soporte) ya
#     confirmados como niveles de referencia, y la tendencia vigente.
#   - Un cierre por ENCIMA del swing high de referencia = ruptura alcista; si la
#     tendencia previa era bajista es CHoCH (cambio de caracter), de lo contrario
#     es BOS (continuacion). Simetrico para cierres por DEBAJO del swing low.
#   - Cada evento queda anclado a la vela EXACTA (indice) donde el cierre
#     confirma la ruptura, para etiquetarlo en su posicion temporal.
sub _scan_structure_breaks {
    my ($self, $swings, $candles, $last_index) = @_;
    my @events;
    return \@events unless $swings && @$swings && $candles && @$candles;

    my @sorted = sort { $a->{index} <=> $b->{index} } @$swings;
    my $si = 0;
    my ($rh, $rhi, $rl, $rli);    # referencia high/low (precio e indice)
    my $trend = 0;                # 0 neutral, 1 alcista, -1 bajista
    my $id = 0;

    for (my $i = 0; $i <= $last_index; $i++) {
        # Incorpora como referencia los swings ya confirmados (indice <= i).
        while ($si <= $#sorted && $sorted[$si]{index} <= $i) {
            my $s = $sorted[$si];
            if ($s->{kind} eq 'high') { $rh = $s->{price}; $rhi = $s->{index}; }
            else                      { $rl = $s->{price}; $rli = $s->{index}; }
            $si++;
        }
        my $c = $candles->[$i];
        next unless $c;
        my $close = $c->{close};
        next unless defined $close;

        if (defined $rh && defined $rhi && $rhi < $i && $close > $rh) {
            my $kind = ($trend < 0) ? 'CHoCH' : 'BOS';
            push @events, {
                event_id     => ++$id,
                kind         => $kind,
                direction    => 'bullish',
                trend_before => $trend,
                level        => $rh,
                index        => $i,
                swing_index  => $rhi,
            };
            $trend = 1;
            $rh = undef; $rhi = undef;   # consumido hasta el proximo swing high
        }
        elsif (defined $rl && defined $rli && $rli < $i && $close < $rl) {
            my $kind = ($trend > 0) ? 'CHoCH' : 'BOS';
            push @events, {
                event_id     => ++$id,
                kind         => $kind,
                direction    => 'bearish',
                trend_before => $trend,
                level        => $rl,
                index        => $i,
                swing_index  => $rli,
            };
            $trend = -1;
            $rl = undef; $rli = undef;   # consumido hasta el proximo swing low
        }
    }
    return \@events;
}

sub structure { my ($self) = @_; return { swings => $self->{swings}, trend => $self->{trend}, breaks => $self->{breaks}, changes => $self->{changes}, metadata => $self->{metadata} }; }
sub events { my ($self) = @_; return [ @{ $self->{breaks} }, @{ $self->{changes} } ]; }

sub _classify_swing {
    my ($self, $current, $swing) = @_;
    my $source_type = $swing->{type} || '';
    return 'swing' unless $source_type eq 'swing_high' || $source_type eq 'swing_low';

    # Comparar solo con el swing ANTERIOR del mismo tipo (high vs high, low vs low).
    my $prev_same;
    for my $s (reverse @$current) {
        next unless ($s->{source_type} || '') eq $source_type;
        $prev_same = $s;
        last;
    }
    return 'swing' unless $prev_same;

    my $prev_price = $prev_same->{price};
    my $curr_price = $swing->{price};
    my $eps = 1e-6;

    if ($source_type eq 'swing_high') {
        return 'Higher High' if $curr_price > $prev_price + $eps;
        return 'Lower High'  if $curr_price < $prev_price - $eps;
        return 'Equal High';
    }
    return 'Higher Low' if $curr_price > $prev_price + $eps;
    return 'Lower Low'  if $curr_price < $prev_price - $eps;
    return 'Equal Low';
}

sub _swing_label {
    my ($self, $type) = @_;
    return '' unless defined $type;
    return 'HH'  if $type eq 'Higher High';
    return 'HL'  if $type eq 'Higher Low';
    return 'LH'  if $type eq 'Lower High';
    return 'LL'  if $type eq 'Lower Low';
    return 'EQH' if $type eq 'Equal High';
    return 'EQL' if $type eq 'Equal Low';
    return '';
}

sub _derive_trend {
    my ($self, $swings) = @_;
    return 'neutral' unless $swings && @$swings;

    my @classified = grep {
        my $lbl = $_->{label} || $self->_swing_label($_->{type} || '');
        $lbl ne '';
    } @$swings;
    return 'neutral' unless @classified;

    my ($bull, $bear) = (0, 0);
    my $from = @classified > 4 ? @classified - 4 : 0;
    for my $s (@classified[$from .. $#classified]) {
        my $lbl = $s->{label} || $self->_swing_label($s->{type} || '');
        $bull++ if $lbl =~ /^H[HL]$/ || $lbl eq 'EQH';
        $bear++ if $lbl =~ /^L[HL]$/ || $lbl eq 'EQL';
    }
    return 'bullish' if $bull > $bear;
    return 'bearish' if $bear > $bull;

    my $last_lbl = $classified[-1]{label}
        || $self->_swing_label($classified[-1]{type} || '');
    return 'bullish' if $last_lbl =~ /^H[HL]$/;
    return 'bearish' if $last_lbl =~ /^L[HL]$/;
    return 'neutral';
}

1;
