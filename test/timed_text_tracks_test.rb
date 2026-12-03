# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/inspection_fixture"

class TimedTextTracksTest < Minitest::Test
  include InspectionFixture

  def subtitle_track_hints(namespace, subtitles = [reference("MainSubtitle", 6), ""])
    with_inspection_fixture do
      reel = reference("MainPicture", 4) + reference("MainSound", 5)
      write_cpl(reels: subtitles.map { |subtitle| reel + subtitle }, namespace: namespace)
      write_package
      inspect_fixture[:hints].select { |hint| hint.include?("RDD 52:2020 8.3.1") }
    end
  end

  def test_smpte_main_subtitle_missing_from_a_reel_is_a_hint
    hints = subtitle_track_hints(V::Smpte_cpl)
    assert_equal 1, hints.size
    assert_includes hints.first, "Reel 2"
  end

  def test_foreign_main_subtitle_neither_establishes_nor_satisfies_the_track
    foreign = reference("ext:MainSubtitle", 6).sub("<ext:MainSubtitle>", '<ext:MainSubtitle xmlns:ext="urn:example">')
    standard = reference("MainSubtitle", 6)
    assert_empty subtitle_track_hints(V::Smpte_cpl, [foreign, ""])
    hints = subtitle_track_hints(V::Smpte_cpl, [foreign, standard])
    assert_equal 1, hints.size
    assert_includes hints.first, "not referenced in Reel 1."
  end

  def test_interop_main_subtitle_may_be_absent_from_reels
    assert_empty subtitle_track_hints(V::Interop_cpl)
  end
end
