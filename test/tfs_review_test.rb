# frozen_string_literal: true

require 'minitest/autorun'
require 'dcp_inspect'

class TFSReviewTest < Minitest::Test
  def setup
    @ui = DcpInspect::UI::TFSRenderer.new(DcpInspect::CLI::Options.parse([]))
    @ui.instance_variable_set(:@color_enabled, false)
    @ui.define_singleton_method(:console_size) { @size || [36, 120] }
    @run = DcpInspect::Model::InspectionRun.new('/inspection')
    @ui.attach_run(@run)
    @cpl = @run.composition('cpl-id', title: 'Review')
    @picture = @run.reel_asset(@cpl.id, 1, 'pic-id', kind: 'MainPicture', duration: 3100, edit_rate: 24, entry_point: 192)
    @sound = @run.reel_asset(@cpl.id, 1, 'snd-id', kind: 'MainSound', duration: 3100, edit_rate: 24, entry_point: 192)
    @errors, @hints, @siginfo = [], [], []
    @ui.track_findings(errors: @errors, hints: @hints, siginfo: @siginfo)
  end

  def test_external_badge_is_independent_of_report_wording
    @cpl.record_completeness(:external, 'Requires OV')
    @run.add_check(@cpl, :composition, :ok, 'Requires OV')
    assert_equal 'EXT', @ui.send(:status_token, @cpl)
    @run.add_check(@cpl, :signature, :error, 'Bad signature')
    assert_equal 'ERR', @ui.send(:status_token, @cpl)
  end

  def test_selection_for_reused_mxf_and_multiple_track_kinds
    @run.reel_asset(@cpl.id, 2, 'pic-id', kind: 'MainPicture')
    @hints.push('CPL cpl-id: Reel 1: MainPicture pic-id: Rate', 'CPL cpl-id: Reel 2: MainPicture pic-id: Size')
    @errors << 'PKL: hash mismatch pic-id'
    @run.add_check(@picture.asset, :hash, :error, @errors.last)
    @ui.instance_variable_set(:@focused_panel_index, 2)
    related = lambda do |subject|
      @ui.instance_variable_set(:@findings_subject, subject)
      @ui.send(:findings_lines).take_while { |line| line != 'Other findings' }.join
    end
    refute_includes related.call(@sound), 'MainPicture'
    assert_includes related.call(@picture.reel), 'Rate'
    refute_includes related.call(@picture), 'Size'
    assert_includes related.call(@picture.asset), 'Size'
    assert_equal 1, @ui.send(:findings_lines).join.scan('hash mismatch').size
  end

  def test_skip_counts_and_timecode
    @picture.asset.hash_status = 'skipped PNG (--np)'
    @sound.asset.hash_status = 'skipped by size'
    assert_includes @ui.send(:metric_line), 'skipped 2'
    assert_includes @ui.send(:hash_state_label, @picture.asset), '--np)'
    assert_equal '00:02:09:04', @ui.send(:aligned_duration, 3100, 24.0)
    assert_includes @ui.send(:aligned_duration, 24000, Rational(24000, 1001)), '24000/1001'
  end

  def test_hash_starts_are_rate_limited_and_finished_checks_indexed_once
    forced = []
    @ui.define_singleton_method(:render) { |force = false| forced << force }
    10.times do
      @picture.asset.hash_status = 'checking'
      @run.event(:asset, @picture.asset, hash_status: 'checking')
      @picture.asset.hash_status = 'skipped'
      @run.add_check(@picture.asset, :hash, :skipped)
    end
    refute forced.any?
    2.times { assert_includes @ui.send(:findings_lines).join, '10 skipped checks' }
    @ui.finish(0)
    assert forced.last
  end
end
