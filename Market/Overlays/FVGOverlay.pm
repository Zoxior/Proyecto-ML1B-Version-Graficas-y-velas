package Market::Overlays::FVGOverlay;

use strict;
use warnings;

sub new {
    my ($class, %args) = @_;
    my $self = {
        data => undef,
        canvas => $args{canvas},
        scale => $args{scale},
        elements => [],
        %args,
    };
    bless $self, $class;
    return $self;
}

sub set_data {
    my ($self, $data) = @_;
    $self->{data} = $data;
    return $self;
}

sub draw {
    my ($self, %args) = @_;
    my $canvas    = $args{canvas} || $self->{canvas};
    my $scale     = $args{scale}  || $self->{scale};
    my $data      = $args{data}   || $self->{data};
    my $start_idx = $args{start_idx};
    my $end_idx   = $args{end_idx};
    my $clip_y_top    = $args{clip_y_top};
    my $clip_y_bottom = $args{clip_y_bottom};
    return unless $canvas && $scale;
    return unless $data;

    $self->clear($canvas);
    my $gaps = $data->{gaps} || [];
    return $self unless ref($gaps) eq 'ARRAY';

    my $total_received = scalar(@$gaps);
    my $discarded_invalid = 0;
    my $discarded_viewport = 0;
    my $rendered = 0;

    # Ancho de vela (para dar grosor horizontal a la caja).
    my $cw = $scale->index_to_center_x(1) - $scale->index_to_center_x(0);
    my $half = $cw > 0 ? $cw / 2 : 2;

    for my $gap (@$gaps) {
        next unless $gap && ref($gap) eq 'HASH';
        my $ci   = $gap->{created_index} // $gap->{index};
        my $ei   = $gap->{extend_to}     // $ci;
        my $type = $gap->{type};
        my $top    = $gap->{top};
        my $bottom = $gap->{bottom};
        unless (defined $ci && defined $type && defined $top && defined $bottom) {
            $discarded_invalid++;
            next;
        }
        # Culling: descartar solo si TODO el span de la caja queda fuera de vista.
        if (defined $end_idx && $ci > $end_idx) { $discarded_viewport++; next; }
        if (defined $start_idx && $ei < $start_idx) { $discarded_viewport++; next; }

        my $s = defined $gap->{strength} ? $gap->{strength} : 1;
        # Color base por direccion, atenuado hacia el fondo segun la fuerza (fade).
        my $base = $type eq 'bearish' ? [0xef, 0x53, 0x50]   # rojo
                 :                        [0x26, 0xa6, 0x9a]; # verde-azulado
        my $fill = _fade_hex($base, $s);

        # Stipple por edad: mas denso cuando es fresca, mas ralo al envejecer
        # (simula transparencia creciente sobre el canvas de Tk, sin canal alfa).
        my $stip = $s >= 0.66 ? 'gray50'
                 : $s >= 0.40 ? 'gray25'
                 :              'gray12';

        my $x1 = $scale->index_to_center_x($ci) - $half;
        my $x2 = $scale->index_to_center_x($ei) + $half;
        my $y1 = $scale->value_to_y($top);
        my $y2 = $scale->value_to_y($bottom);
        ($y1, $y2) = ($y2, $y1) if $y1 > $y2;
        next if defined $clip_y_bottom && $y1 > $clip_y_bottom;
        $y2 = $clip_y_bottom if defined $clip_y_bottom && $y2 > $clip_y_bottom;
        next if $y2 <= $y1;

        $canvas->createRectangle($x1, $y1, $x2, $y2,
            -fill    => $fill,
            -stipple => $stip,
            -outline => $fill,
            -width   => 1,
            -tags    => ['overlay_fvg'],
        );

        # Etiqueta solo en gaps frescos para no saturar (la caja ya comunica).
        if ($s > 0.45) {
            my $label = $type eq 'bullish' ? 'FVG+' : 'FVG-';
            my $lx = $scale->index_to_center_x($ci) + 2;
            my $ly = ($y1 + $y2) / 2;
            $canvas->createText($lx, $ly,
                -text   => $label,
                -anchor => 'w',
                -fill   => $fill,
                -font   => 'Helvetica 7 bold',
                -tags   => ['overlay_fvg'],
            );
        }
        $rendered++;
    }

    $self->{smc_audit} = {
        total_received      => $total_received,
        discarded_by_viewport => $discarded_viewport,
        discarded_invalid   => $discarded_invalid,
        rendered            => $rendered,
    };

    return $self;
}

# _fade_hex([$r,$g,$b], $strength) -> '#rrggbb'
# Interpola el color base hacia el fondo del canvas (#131722) segun la fuerza:
# strength=1 -> color pleno; strength=0 -> fondo (invisible). Da el efecto de
# desvanecimiento progresivo de la zona FVG en el tiempo.
sub _fade_hex {
    my ($rgb, $s) = @_;
    $s = 0 if !defined $s || $s < 0;
    $s = 1 if $s > 1;
    my @bg = (0x13, 0x17, 0x22);
    my @o;
    for my $k (0 .. 2) {
        push @o, int($rgb->[$k] * $s + $bg[$k] * (1 - $s));
    }
    return sprintf('#%02x%02x%02x', @o);
}

sub clear {
    my ($self, $canvas) = @_;
    $canvas ||= $self->{canvas};
    $canvas->delete('overlay_fvg') if $canvas && $canvas->can('delete');
    $self->{elements} = [];
    return $self;
}

1;
