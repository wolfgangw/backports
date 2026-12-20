# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../lib/dcp_inspect/inspection/open_captions'

class OpenCaptionsTest < Minitest::Test
  OpenCaptions = DcpInspect::Inspection::OpenCaptions

  def track(reel, seconds, texts: seconds.size, origin: Rational(10) * (reel - 1), entry: 0, duration: 240)
    track = OpenCaptions::Track.new(reel: reel, origin: origin, edit_rate: Rational(24), entry_point: entry, duration: duration)
    seconds.each { |s| track.record("[sound #{s}]", Rational(s), Rational(s) + 1, 0) }
    (texts - seconds.size).times { track.record("Dialogue", 0, 1, 0) }
    track.inspected!
    track
  end

  def test_fewer_than_three_bracketed_texts_is_not_a_finding
    assert_nil OpenCaptions.finding([], Rational(24))
    assert_nil OpenCaptions.finding([nil], Rational(24))
    assert_nil OpenCaptions.finding([track(1, [1]), track(2, [1])], Rational(24))
  end

  def test_ratio_and_samples_follow_composition_order
    finding = OpenCaptions.finding([track(1, [3, 1], texts: 10), track(2, [2, '1/2'], texts: 10)], Rational(24))
    assert_equal [4, 20], finding.values_at(:bracketed, :texts)
    assert_includes finding[:message], '4 of 20 Text elements (20.0%)'
    assert_equal [[1, '3/1', '3/1'], [2, '1/2', '21/2'], [2, '2/1', '12/1']],
      finding[:samples].map { |sample| sample.values_at(:reel, :reel_seconds, :seconds) }
    assert_includes finding[:message], '50%: reel 2 at 00:00:00:12, composition position 00:00:10:12: "[sound 1/2]"'
  end

  def test_entry_point_trims_and_unknown_timelines
    assert_nil OpenCaptions.finding([track(1, [1, 6, 7], entry: 120, duration: 48)], Rational(24))
    # Window [5,7). One cue ends at 5, another starts at 7. Neither counts.
    trimmed = track(1, [4, '9/2', 6, '13/2', 7], entry: 120, duration: 48)
    100.times { trimmed.record('Dialogue', 7, 8, 0) }
    trimmed.record('Dialogue', 4, 6, 0)
    trimmed.record('[untimed]', nil, 7, 0)
    finding = OpenCaptions.finding([trimmed, nil], Rational(24))
    assert_equal [3, 4], finding.values_at(:bracketed, :texts)
    assert_equal ['0/1', '1/1', '3/2'], finding[:samples].map { |sample| sample[:reel_seconds] }
    assert_includes finding[:message], 'Inspected 1 of 2 MainSubtitle references'
    assert_equal 1, finding[:untimed]
    finding = OpenCaptions.finding([track(2, [1, 2, 3], origin: nil)], Rational(24))
    assert_includes finding[:message], 'reel 2 at 00:00:01:00, composition timeline unavailable'
    assert_equal [nil], finding[:samples].map { |sample| sample[:seconds] }.uniq
  end

  def test_positions_name_the_frame_containing_time_in
    tracks = [track(1, ['2/5', 1, 2])]
    assert_includes OpenCaptions.finding(tracks, Rational(24))[:message], '25%: reel 1 at 00:00:00:09, composition position 00:00:00:09'
    assert_includes OpenCaptions.finding(tracks, Rational(24000, 1001))[:message], 'reel 1 at 1.000 s'
    assert_includes OpenCaptions.finding(tracks, nil)[:message], 'reel 1 at 0.400 s'
  end

  def test_sample_text_is_escaped_and_abbreviated
    tracks = [track(1, [2, 3])]
    tracks.first.record("[\e[31m#{'x' * 100}]", 1, 2, 0)
    finding = OpenCaptions.finding(tracks, Rational(24))
    assert_equal 60, finding[:samples].first[:text].size
    message = finding[:message]
    refute_includes message, "\e"
    assert_includes message, '…'
  end

  def test_share_of_four_percent_or_less_is_not_a_finding
    assert_nil OpenCaptions.finding([track(1, [1, 2, 3, 4], texts: 100)], Rational(24))
    assert_nil OpenCaptions.finding([track(1, [1, 2], texts: 50), track(2, [1, 2], texts: 50)], Rational(24))
    assert_equal 5, OpenCaptions.finding([track(1, [1, 2, 3, 4, 5], texts: 100)], Rational(24))[:bracketed]
  end
end
