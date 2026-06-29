package Market::Overlays::StructureOverlay;

use strict;
use warnings;

sub new {
    my ($class, %args) = @_;
    my $self = {
        data     => undef,
        canvas   => $args{canvas},
        scale    => $args{scale},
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
    return unless $data && ref($data) eq 'HASH';

    $self->clear($canvas);

    my $swings  = $data->{swings}  || [];
    my $breaks  = ref($data->{breaks})  eq 'ARRAY' ? $data->{breaks}  : [];
    my $changes = ref($data->{changes}) eq 'ARRAY' ? $data->{changes} : [];
    my @points  = (@$breaks, @$changes);

    my $swing_rendered = 0;
    my $event_rendered = 0;
    my $discarded_viewport = 0;
    my $discarded_invalid  = 0;

    # 1) Etiquetas HH/HL/LH/LL primero (debajo de BOS/CHoCH en z-order del canvas).
    for my $swing (@$swings) {
        next unless $swing && ref($swing) eq 'HASH';
        my $abbr = $swing->{label} || _swing_abbr($swing->{type});
        next if $abbr eq '';

        my $idx = $swing->{index};
        next unless defined $idx;
        if (defined $start_idx && $idx < $start_idx) { $discarded_viewport++; next; }
        if (defined $end_idx   && $idx > $end_idx)   { $discarded_viewport++; next; }

        my $price = $swing->{price};
        next unless defined $price;

        my $x = $scale->index_to_center_x($idx);
        my $y = $scale->value_to_y($price);
        my ($fg, $bg) = _swing_colors($abbr);
        my $dy = ($swing->{kind} // '') eq 'high' ? -14 : 14;
        my $ty = $y + $dy;
        next unless _y_in_clip($ty, $clip_y_top, $clip_y_bottom);

        _draw_tag($canvas, $x, $ty, $abbr, $fg, $bg);
        $swing_rendered++;
    }

    # 2) BOS / CHoCH encima.
    for my $point (@points) {
        next unless $point && ref($point) eq 'HASH';

        my $price = defined $point->{price} ? $point->{price}
                  : defined $point->{level} ? $point->{level}
                  : defined $point->{value} ? $point->{value}
                  : undef;
        unless (defined $price) { $discarded_invalid++; next; }

        my $idx = _event_index($point);
        $idx //= _infer_index_from_swings($price, $swings);
        unless (defined $idx) { $discarded_invalid++; next; }

        if (defined $start_idx && $idx < $start_idx) { $discarded_viewport++; next; }
        if (defined $end_idx   && $idx > $end_idx)   { $discarded_viewport++; next; }

        my $label = _event_label($point);
        my ($fg, $bg) = _event_style($point);

        my $x = $scale->index_to_center_x($idx);
        my $y = $scale->value_to_y($price);
        next unless _y_in_clip($y, $clip_y_top, $clip_y_bottom);

        _draw_tag($canvas, $x, $y, $label, $fg, $bg);
        $event_rendered++;
    }

    $self->{smc_audit} = {
        total_received        => scalar(@points) + scalar(@$swings),
        swing_labels_rendered => $swing_rendered,
        event_labels_rendered => $event_rendered,
        discarded_by_viewport => $discarded_viewport,
        discarded_invalid     => $discarded_invalid,
        rendered              => $swing_rendered + $event_rendered,
    };

    return $self;
}

sub _swing_abbr {
    my ($stype) = @_;
    return 'HH'  if $stype eq 'Higher High';
    return 'HL'  if $stype eq 'Higher Low';
    return 'LH'  if $stype eq 'Lower High';
    return 'LL'  if $stype eq 'Lower Low';
    return 'EQH' if $stype eq 'Equal High';
    return 'EQL' if $stype eq 'Equal Low';
    return '';
}

sub _swing_colors {
    my ($abbr) = @_;
    return ('#81c784', '#1b3a1f') if $abbr eq 'HH' || $abbr eq 'HL';
    return ('#ef9a9a', '#3a1b1b') if $abbr eq 'LH' || $abbr eq 'LL';
    return ('#ffd54f', '#3a3218') if $abbr eq 'EQH' || $abbr eq 'EQL';
    return ('#b0bec5', '#263238');
}

sub _event_style {
    my ($point) = @_;
    if ($point->{type} && $point->{type} eq 'BOS') {
        my $bear = lc($point->{direction} // '') eq 'bearish';
        return $bear ? ('#ff5252', '#3a1515') : ('#69f0ae', '#153a22');
    }
    if (($point->{type} || '') =~ /CHoCH/i || defined $point->{new_trend}) {
        my $bear = lc($point->{direction} // $point->{new_trend} // '') eq 'bearish';
        return $bear ? ('#ff9800', '#3a2a10') : ('#40c4ff', '#102a3a');
    }
    return ('#ff9800', '#3a2a10');
}

sub _draw_tag {
    my ($canvas, $x, $y, $text, $fg, $bg) = @_;
    return unless $canvas && defined $x && defined $y && defined $text;

    my $pad_x = 4;
    my $pad_y = 2;
    my $w = length($text) * 6 + $pad_x * 2;
    my $h = 12 + $pad_y * 2;

    $canvas->createRectangle(
        $x - $w / 2, $y - $h / 2, $x + $w / 2, $y + $h / 2,
        -fill => $bg, -outline => $fg, -width => 1,
        -tags => ['overlay_structure'],
    );
    $canvas->createText($x, $y,
        -text   => $text,
        -anchor => 'c',
        -fill   => $fg,
        -font   => 'Helvetica 8 bold',
        -tags   => ['overlay_structure'],
    );
}

sub _event_index {
    my ($point) = @_;
    return $point->{index} if defined $point->{index};
    return $point->{break_index} if defined $point->{break_index};
    return $point->{confirmation_index} if defined $point->{confirmation_index};
    return $point->{event_index} if defined $point->{event_index};
    return undef;
}

sub _infer_index_from_swings {
    my ($price, $swings) = @_;
    return undef unless defined $price && ref($swings) eq 'ARRAY';

    for my $swing (reverse @$swings) {
        next unless $swing && ref($swing) eq 'HASH';
        next unless defined $swing->{index} && defined $swing->{price};
        return $swing->{index} if abs($swing->{price} - $price) < 1e-6;
    }
    return undef;
}

sub _event_label {
    my ($point) = @_;
    return 'BOS' if $point->{type} && $point->{type} eq 'BOS' && !defined $point->{direction};

    if ($point->{type} && $point->{type} eq 'BOS') {
        my $dir = lc($point->{direction} // '');
        return $dir eq 'bullish' ? 'BOS ↑'
             : $dir eq 'bearish' ? 'BOS ↓'
             : 'BOS';
    }

    if ($point->{type} && $point->{type} =~ /CHoCH/i) {
        my $dir = lc($point->{direction} // $point->{new_trend} // '');
        return $dir eq 'bullish' ? 'CHoCH ↑'
             : $dir eq 'bearish' ? 'CHoCH ↓'
             : 'CHoCH';
    }

    if (defined $point->{previous_trend} || defined $point->{new_trend}) {
        my $new_trend = lc($point->{new_trend} // '');
        return $new_trend eq 'bullish' ? 'CHoCH ↑'
             : $new_trend eq 'bearish' ? 'CHoCH ↓'
             : 'CHoCH';
    }

    return defined $point->{type} ? uc($point->{type}) : 'STRUCT';
}

sub _y_in_clip {
    my ($y, $top, $bottom) = @_;
    return 1 unless defined $y;
    return 0 if defined $top    && $y < $top - 8;
    return 0 if defined $bottom && $y > $bottom + 4;
    return 1;
}

sub clear {
    my ($self, $canvas) = @_;
    $canvas ||= $self->{canvas};
    $canvas->delete('overlay_structure') if $canvas && $canvas->can('delete');
    $self->{elements} = [];
    return $self;
}

1;
