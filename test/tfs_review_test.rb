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

  def test_information_filters_keep_results_without_hash_noise
    @errors << 'bad metadata'
    @hints << 'review this'
    @siginfo << 'certificate dates'
    @ui.final_summary(['Hash value: OK: 123', 'Composition summary: Feature', 'J2K header inspection skipped'])
    @ui.result_path('logfile', '/tmp/report.log')
    @run.add_check(@cpl, :iab_reference, :info, 'mono reference PCM')
    %w[e h s i a].zip(['bad metadata', 'review this', 'certificate dates', 'mono reference PCM', nil]).each do |key, target|
      @ui.send(:handle_keypress, key)
      assert_equal :findings, @ui.send(:focused_panel)
      text = @ui.send(:findings_lines).join
      ['bad metadata', 'review this', 'certificate dates', 'mono reference PCM'].each do |entry|
        assert_equal(target.nil? || target == entry, text.include?(entry))
      end
      refute_includes text, 'Hash value: OK'
      if %w[a i].include?(key)
        assert_includes text, 'Composition summary: Feature'
        assert_includes text, '/tmp/report.log'
        assert_includes text, 'J2K header inspection skipped'
      end
    end
  end

  def test_composition_results_and_independent_sections
    @cpl.summary_details = { duration: '00:02:09:04 (2.15 min)', edit_rate: '24 fps', crypto: 'KDM required' }
    @run.add_check(@cpl, :markers, :ok, 'Markers', edit_rate: '24/1', markers: [{ label: 'FFOC', seconds: '1/24', offset: 1, reel: 1 }])
    @run.add_check(@cpl, :composition_audio, :info, 'Composition MainSound: -17.2 LUFS')
    @run.add_check(@cpl, :iab_reference, :info, 'Reference PCM in all 3100 frames')
    @run.add_check(@cpl, :jpeg2000, :ok, 'pic-id: JPEG2000: 3100 headers', reel: 1, asset_id: 'pic-id', summary: 'JPEG2000: 3100 headers')
    @run.add_check(@cpl, :subtitles, :ok, 'Subtitles', reel: 1, asset_id: 'sub-id',
      summary: { format: 'Interop', language: 'de', count: 28, resources: [{}], last_time_out: '713083/125' })
    @run.reel_asset(@cpl.id, 1, 'sub-id', kind: 'MainSubtitle', entry_point: 0, duration: 3100, edit_rate: 24)
    @ui.build_frame
    @ui.send(:focus_next_panel)
    lines = -> { @ui.send(:composition_lines, 10, 95) }
    lines.call
    @ui.send(:toggle_selected_composition)
    full = lines.call.join
    ['2.15 min', 'KDM required', 'FFOC  00:00:00:01', '-17.2 LUFS', 'Reference PCM', '3100 headers',
     '28 subtitles', '1 resource ', 'last TimeOut 5704.664 s', 'Entry 00:00:08:00'].each { |item| assert_includes full, item }
    @ui.send(:move_panel_row_selection, :compositions, lines.call.index { |line| line.include?('Markers') })
    @ui.send(:toggle_selected_composition)
    refute_includes lines.call.join, 'FFOC'
    assert_includes lines.call.join, 'MainPicture'
    @ui.instance_variable_get(:@panel_selected_rows)[:compositions] = lines.call.index { |line| line.include?('R01') }
    @ui.send(:toggle_selected_composition)
    refute_includes lines.call.join, 'MainPicture'
  end

  def test_progress_and_focus_end_with_their_pass
    @ui.asdcplib_version = '2.13.2'
    @ui.during('Media inspection', @picture) { @ui.progress('iab: 2000 frames checked') }
    assert_raises(Interrupt) do
      @ui.during('Reel loudness', @sound) do
        @ui.progress('CPL cpl-id R1 MainSound: Audio analysis: 50% 00:15/00:30')
        frame = @ui.build_frame.join
        assert_includes frame, 'MainSound snd-id'
        assert_includes frame, '50%'
        assert_includes frame, '2.13.2'
        refute_includes frame, '2000 frames checked'
        raise Interrupt
      end
    end
    refute_includes @ui.build_frame.join, '50%'
  end

  def test_adaptive_layout_gives_unused_space_to_busy_panels
    @ui.finish(7)
    assert_equal [3, 3, 16], @ui.send(:vertical_panel_heights, 22, [1, 1, 60], nil)
    assert_equal [5, 7, 5], @ui.send(:vertical_panel_heights, 17, [20, 20, 20], 1)
    [14, 16, 24].product([51, 80, 120]).each do |height, width|
      @ui.instance_variable_set(:@size, [height, width])
      frame = @ui.build_frame
      assert_equal height, frame.size
      assert frame.all? { |line| @ui.send(:display_width, line) == width - 1 }
      assert_includes frame.first, 'EXIT 7'
      assert_includes frame[2], 'errors 0'
    end
  end

  def test_cursor_survives_reflow_and_more_results_even_on_a_single_visible_row
    @ui.finish(0)
    @ui.send(:focus_next_panel)
    @ui.build_frame
    @ui.send(:toggle_selected_composition)
    lines = @ui.send(:composition_lines, 10, 117)
    @ui.send(:move_panel_row_selection, :compositions, lines.index { |line| line.include?('MainSound') })
    @ui.build_frame
    assert_same @sound, @ui.instance_variable_get(:@findings_subject)
    @run.add_check(@cpl, :composition_audio, :info, 'A very long result ' * 10)
    @run.composition('next', title: 'Second CPL')
    @ui.instance_variable_set(:@size, [3, 45])
    frame = @ui.build_frame
    assert_match(/●.*MainSound/, frame[1])
    assert_same @sound, @ui.instance_variable_get(:@findings_subject)
    @ui.send(:navigate_focused_panel, 1000)
    assert_includes @ui.build_frame[1], 'Second CPL'
    @ui.instance_variable_set(:@size, [14, 75])
    assert_match(/●.*Second CPL/, @ui.build_frame.join)
  end

  def test_small_audio_progress_includes_percentage
    @ui.instance_variable_set(:@size, [8, 36])
    @ui.progress('CPL cpl-id R1 MainSound: Audio analysis: 50% 00:15/00:30')
    assert_includes @ui.build_frame[1], '50%  00:15/00:30'
  end

  def test_timed_text_diagnostics_follow_the_subtitle_track_only
    subtitle = @run.reel_asset(@cpl.id, 1, 'sub-id', kind: 'MainSubtitle')
    @hints << 'CPL cpl-id: Reel 1: DCSubtitle sub-id: missing font'
    @hints << 'CPL cpl-id: Reel 1: SMPTE timed text sub-id: missing PNG'
    @ui.instance_variable_set(:@focused_panel_index, 2)
    [@sound, subtitle].each do |subject|
      @ui.instance_variable_set(:@findings_subject, subject)
      related = @ui.send(:findings_lines).take_while { |line| line != 'Other findings' }.join
      assert_equal(subject == subtitle, related.include?('missing font'))
      assert_equal(subject == subtitle, related.include?('missing PNG'))
    end
  end

  def test_expanded_tree_only_formats_visible_assets_and_keeps_hash_labels
    am = @run.assetmap('am', base: '/inspection', path: 'ASSETMAP')
    200.times do |index|
      asset = @run.asset("png-#{index}", assetmap_id: am.id, assetmap_path: format('%03d.png', index))
      asset.hash_status = 'skipped PNG (--np)'
    end
    calls = 0
    @ui.define_singleton_method(:hash_state_label) { |asset| calls += 1; super(asset) }
    @ui.finish(0)
    @ui.instance_variable_set(:@size, [12, 45])
    @ui.build_frame
    @ui.send(:toggle_selected_package_or_assetmap)
    assert_includes @ui.build_frame.join, 'skipped (--np)'
    @ui.send(:navigate_focused_panel, 1000)
    assert_match(/●.*png-199.*skipped \(--np\)/, @ui.build_frame.join)
    assert_operator calls, :<=, 18
  end

  def test_unavailable_hash_and_unresolved_mapping_are_counted_separately
    @picture.asset.hash_status = 'missing'
    @sound.asset.hash_status = 'unchecked (unresolved mapping)'
    assert_includes @ui.send(:metric_line), 'skipped 1  fail 1'
    assert_includes @ui.send(:hash_state_label, @picture.asset), 'missing hash'
    assert_includes @ui.send(:hash_state_label, @sound.asset), 'unchecked'
  end

  def panel_starts(frame)
    frame.each_index.select { |i| frame[i].start_with?('╭') }
  end

  def test_live_boundaries_hold_through_hashing_new_results_and_focus_changes
    sizes = [[21, 60], [24, 80], [40, 120]]
    starts = sizes.to_h { |size| [size, panel_starts(@ui.build_frame(size))] }
    assert_equal [3, 8, 13, 18], starts[[24, 80]]
    @picture.asset.hash_status = 'checking'
    @run.event(:asset, @picture.asset, hash_status: 'checking')
    @ui.progress('53% [====] ETA 00:01 Elapsed 00:02')
    frame = @ui.build_frame([24, 80])
    assert_equal starts[[24, 80]], panel_starts(frame)
    assert_includes frame[4], 'Hashing pic-id'
    assert_includes frame[5], 'CPL cpl-id R1 MainPicture'
    assert_includes frame[6], '53%'
    20.times do |index|
      @run.composition("cpl-#{index}", title: "Composition #{index}")
      @run.assetmap("am-#{index}", base: "/inspection/#{index}")
      @hints << "Hint #{index}"
    end
    @picture.asset.hash_status = 'OK'
    @run.add_check(@picture.asset, :hash, :ok)
    sizes.each do |size|
      ["\t", 'e', 'h', 'a', "\t"].each do |key|
        @ui.send(:handle_keypress, key)
        assert_equal starts[size], panel_starts(@ui.build_frame(size))
      end
    end
    @ui.finish(0)
    finished = panel_starts(@ui.build_frame([24, 80]))
    assert_equal 3, finished.length
    assert_equal 3, finished.first
    ["\t", 'e', 'h', 'a'].each do |key|
      @ui.send(:handle_keypress, key)
      assert_equal finished, panel_starts(@ui.build_frame([24, 80]))
    end
  end

  def test_explicit_reflow_and_maximized_navigation
    @ui.send(:handle_keypress, "\t")
    before = panel_starts(@ui.build_frame)
    @ui.send(:handle_keypress, "\r")
    expanded = panel_starts(@ui.build_frame)
    refute_equal before, expanded
    30.times { |index| @hints << "More hints #{index}" }
    assert_equal expanded, panel_starts(@ui.build_frame)
    @ui.send(:handle_keypress, ' ')
    large = @ui.build_frame
    assert_empty panel_starts(large)
    assert_includes large.first, 'Compositions (2/3)  [maximized]'
    assert_includes large.last, 'Space: restore'
    assert_includes large.join, 'MainPicture'
    @ui.send(:handle_keypress, "\t")
    assert_includes @ui.build_frame.first, 'Findings (3/3)  [maximized]'
    @ui.send(:handle_keypress, ' ')
    assert_equal expanded, panel_starts(@ui.build_frame)
    @ui.send(:focus_previous_panel)
    @ui.send(:handle_keypress, "\r")
    refute_includes @ui.build_frame.join, 'MainPicture'
  end

  def test_findings_scroll_survives_maximize_and_restore
    60.times { |i| @errors << "Issue #{i}" }
    @ui.finish(1)
    @ui.send(:handle_keypress, 'e')
    @ui.build_frame
    @ui.send(:navigate_focused_panel, 1000)
    before = @ui.build_frame
    @ui.send(:handle_keypress, ' ')
    @ui.build_frame
    @ui.send(:handle_keypress, ' ')
    assert_equal before, @ui.build_frame
    @ui.send(:handle_keypress, ' ')
    @ui.build_frame
    @ui.send(:navigate_focused_panel, -5)
    @ui.send(:handle_keypress, ' ')
    refute_equal before, @ui.build_frame
  end

  def test_structured_progress_and_findings_subject_attachment
    @picture.asset.hash_status = 'checking'
    @run.event(:asset, @picture.asset, hash_status: 'checking')
    @ui.report_hash_progress(percent: 42, eta: '00:00:05', elapsed: '00:00:03')
    frame = @ui.build_frame([24, 80]).join
    assert_includes frame, '42%'
    assert_includes frame, 'eta 00:00:05'

    @picture.asset.hash_status = 'OK'
    @run.add_check(@picture.asset, :hash, :ok)
    @ui.during('Reel loudness', @sound) do
      @ui.report_audio_progress(label: 'CPL cpl-id R1 MainSound', percent: 75, current: 15, total: 20)
      audio_frame = @ui.build_frame([24, 80]).join
      assert_includes audio_frame, '75%'
      assert_includes audio_frame, '00:15/00:20'
    end

    require 'dcp_inspect/inspection/findings'
    findings = DcpInspect::Inspection::Findings.new
    findings.error('Subject-bound error with no UUID in text', subject: @sound.asset)
    @ui.track_findings(findings)
    @ui.instance_variable_set(:@focused_panel_index, 2)
    @ui.instance_variable_set(:@findings_subject, @sound)
    related = @ui.send(:findings_lines).take_while { |line| line != 'Other findings' }.join
    assert_includes related, 'Subject-bound error with no UUID in text'
  end
end
