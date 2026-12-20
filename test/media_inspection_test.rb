# frozen_string_literal: true
require 'minitest/autorun'
require_relative 'support/inspection_fixture'
require_relative 'support/media_fixture'

class MediaInspectionTest < Minitest::Test
  include InspectionFixture
  include MediaFixture
  Mxf = DcpInspect::Inspection::MxfEssence

  def setup
    @inspect_media = true
  end

  def picture_track(bad: false)
    frames = [jpeg2000] * 240
    frames[-1] = jpeg2000(block_style: 1) if bad
    File.binwrite(File.join(@directory, 'picture.mxf'), mxf(*frames.map { |frame| klv(Mxf::J2K + "\x01".b, frame) }))
  end

  def test_header_failure_reaches_composition_result_even_without_hashing
    with_inspection_fixture do
      picture_track(bad: true)
      write_package
      result = inspect_fixture
      assert result[:errors].any? { |message| message.include?('codeblocks') && message.include?('240') }
      composition = result[:inspection_run].compositions.values.first
      check = composition.checks.find { |entry| entry.kind == :jpeg2000 }
      assert_equal :error, check.status
      assert_equal 240, check.details[:data][:codestreams]
      assert_equal 'Composition complete ✅', composition.complete
      assert composition.checks.any? { |entry| entry.kind == :composition && entry.status == :error }
    end
  end

  def test_reels_are_compared_from_essence_without_optional_mxf_coding_style
    with_inspection_fixture do
      picture_track
      @metadata['picture.mxf'].delete('DecompositionLevels')
      @metadata['other.mxf'] = @metadata['picture.mxf'].merge('AssetUUID' => fixture_uuid(6))
      packet = klv(Mxf::J2K + "\x01".b, jpeg2000(levels: 4))
      File.binwrite(File.join(@directory, 'other.mxf'), mxf(*Array.new(240, packet)))
      write_cpl(reels: [4, 6].map { |id| reference('MainPicture', id) + reference('MainSound', 5) })
      write_package(assets: [[3, 'CPL.xml', 'text/xml;asdcpKind=CPL'], [5, 'sound.mxf', 'application/x-smpte-mxf;asdcpKind=Sound'],
        [4, 'picture.mxf', 'application/x-smpte-mxf;asdcpKind=Picture'], [6, 'other.mxf', 'application/x-smpte-mxf;asdcpKind=Picture']])
      result = inspect_fixture
      assert result[:errors].any? { |s| s.include?('Reel 1: 5 (observed), Reel 2: 4 (observed)') }
      skipped = inspect_fixture('--nj')
      assert_empty skipped[:errors]
      assert skipped[:hints].any? { |s| s.include?('decomposition levels unavailable') }
    end
  end

  def test_j2k_opt_out_bypasses_the_codestream_scanner
    with_inspection_fixture do
      picture_track(bad: true)
      write_package
      scanner = DcpInspect::Inspection::Jpeg2000Headers
      guard = TracePoint.new(:call) do |event|
        flunk 'J2K scanner called despite opt-out' if event.method_id == :inspect_track && scanner.equal?(event.self)
      end
      %w[--nj --no-j2k-headers].each do |flag|
        result = guard.enable { inspect_fixture(flag) }
        check = result[:inspection_run].compositions.values.first.checks.find { |entry| entry.kind == :jpeg2000 }
        assert_equal :skipped, check.status
        assert_includes result[:info], 'J2K header inspection skipped'
      end
    end
  end

  def test_j2k_configuration_reaches_both_engines
    config = DcpInspect::Configuration.new(j2k_headers: false)
    refute DcpInspect::CLI::Options.from_configuration(config).j2k_headers
    assert_includes config.cli_arguments, '--no-j2k-headers'
  end

  def test_quvis_style_descriptor_corruption_is_a_composition_error
    with_inspection_fixture do
      picture_track
      @metadata['picture.mxf'].merge!('Rsize' => '3', 'Xsize' => '409867776', 'Ysize' => '1',
        'XOsize' => '4102', 'YOsize' => '0', 'XTsize' => '560', 'YTsize' => '0', 'XTOsize' => '409867776', 'YTOsize' => '1')
      write_package
      result = inspect_fixture
      assert result[:errors].any? { |message| message.include?('Xsize="409867776"') && message.include?('Xsize=1998') }
      check = result[:inspection_run].compositions.values.first.checks.find { |entry| entry.kind == :jpeg2000 }
      assert_equal :error, check.status
      assert_empty check.details[:data][:unchecked_descriptor_fields]
      assert_equal :complete, result[:inspection_run].compositions.values.first.completeness_status
    end
  end

  def test_iab_counts_are_exported_as_actual_definitions_not_descriptor_capacity
    with_inspection_fixture do
      picture_track
      File.binwrite(File.join(@directory, 'iab.mxf'), mxf(*Array.new(240) { klv(Mxf::ATMOS + "\x01".b, iab_frame) }))
      @metadata['iab.mxf'] = { 'EssenceType' => V::Atmos, 'Label Set Type' => 'SMPTE', 'EncryptedEssence' => 'No', 'AssetUUID' => fixture_uuid(6), 'EditRate' => '24/1', 'ContainerDuration' => '240', 'MaxObjectCount' => '118' }
      write_cpl(reels: [reference('MainPicture', 4) + reference('MainSound', 5) + reference('AuxData', 6)])
      write_package(assets: [[3, 'CPL.xml', 'text/xml;asdcpKind=CPL'], [4, 'picture.mxf', 'application/x-smpte-mxf;asdcpKind=Picture'], [5, 'sound.mxf', 'application/x-smpte-mxf;asdcpKind=Sound'], [6, 'iab.mxf', 'application/mxf']])
      result = inspect_fixture('--nj')
      check = result[:inspection_run].compositions.values.first.checks.find { |entry| entry.kind == :iab }
      assert_equal :ok, check.status
      assert_equal({ min: 1, max: 1 }, check.details[:data][:objects])
      assert_equal({ min: 1, max: 1 }, check.details[:data][:beds])
      assert_includes check.message, 'audio payloads and profiles unchecked'
      refute result[:info].any? { |line| line.include?('IAB preambles') }
    end
  end

  def test_reference_info_counts_only_played_iab_frames_on_each_use_of_a_track
    with_inspection_fixture do
      picture_track
      packet = ->(payload) { klv(Mxf::ATMOS + "\x01".b, iab_frame(preamble: payload)) }
      match = packet.call("\x11\x01\x0e".b + "\0" * 1600)
      frames = Array.new(240, packet.call('unknown'))
      frames[24, 120] = [match] * 120
      File.binwrite(File.join(@directory, 'iab.mxf'), mxf(*frames))
      @metadata['iab.mxf'] = { 'EssenceType' => V::Atmos, 'Label Set Type' => 'SMPTE',
        'EncryptedEssence' => 'No', 'AssetUUID' => fixture_uuid(6), 'EditRate' => '24/1', 'ContainerDuration' => '240' }
      reel = lambda do |entry|
        reference('MainPicture', 4, duration: '120') + reference('MainSound', 5, duration: '120') +
          reference('AuxData', 6, duration: '120', entry: entry.to_s)
      end
      inspect_reels = lambda do |*entries|
        write_cpl(reels: entries.map(&reel))
        write_package(assets: [[3, 'CPL.xml', 'text/xml;asdcpKind=CPL'], [4, 'picture.mxf', 'application/x-smpte-mxf;asdcpKind=Picture'],
          [5, 'sound.mxf', 'application/x-smpte-mxf;asdcpKind=Sound'], [6, 'iab.mxf', 'application/mxf']])
        inspect_fixture('--nj')
      end
      result = inspect_reels.call(24, 72)
      composition = result[:inspection_run].compositions.values.first
      check = composition.checks.find { |entry| entry.kind == :iab_reference }
      assert_equal :info, check.status
      assert_includes check.message, '192 of 240 composition frames'
      assert_equal 192, composition.summary_details.dig(:sound, :iab_reference, :frames)
      assert_equal 19_200, check.details[:sample_rate]
      assert_equal check.message, result[:info][result[:info].index { |line| line.include?('Composition summary:') } + 1]
      refute (result[:errors] + result[:hints]).any? { |line| line.include?('IAB preambles') }
      assert inspect_reels.call(24)[:info].any? { |line| line.include?('all 120 composition frames') }
      @metadata['iab.mxf']['EncryptedEssence'] = 'Yes'
      refute inspect_reels.call(24)[:info].any? { |line| line.include?('IAB preambles') }
    end
  end

  def test_encrypted_media_is_explicitly_skipped
    with_inspection_fixture do
      @metadata['picture.mxf']['EncryptedEssence'] = 'Yes'
      result = inspect_fixture
      check = result[:inspection_run].compositions.values.first.checks.find { |entry| entry.kind == :jpeg2000 }
      assert_equal :skipped, check.status
      assert_includes check.message, 'without a key'
    end
  end

  def test_two_reel_cpl_maps_track_findings_through_each_reels_trim
    [1, 2].each do |eyes|
      with_inspection_fixture do
        kind = eyes == 2 ? 'MainStereoscopicPicture' : 'MainPicture'
        @metadata['picture.mxf'].merge!('EssenceType' => V::Stereoscopic_pictures, 'SampleRate' => '48/1') if eyes == 2
        # Both reels reference the same track. Flag the last eye of edit unit
        # 24 and the first eye of unit 47 (zero-based), plus a fault in unit 48.
        first = 25 * eyes
        last = 47 * eyes + 1
        outside = 48 * eyes + 1
        frames = Array.new(240 * eyes, jpeg2000)
        frames[first - 1] = frames[last - 1] = jpeg2000(block_style: 1)
        frames[outside - 1] = 'broken'
        File.binwrite(File.join(@directory, 'picture.mxf'), mxf(*frames.map { |f| klv(Mxf::J2K + "\x01".b, f) }))

        reels = [[0, 48], [24, 24]].map do |entry, duration|
          reference(kind, 4, "<FrameRate>#{24 * eyes} 1</FrameRate>", entry: entry, duration: duration) +
            reference('MainSound', 5, entry: entry, duration: duration)
        end
        write_cpl(reels: reels)
        write_package
        errors = inspect_fixture[:errors]
        expected_times = [%w[00:00:01:00 00:00:01:23], %w[00:00:02:00 00:00:02:23]]
        expected_times.each_with_index do |(start_tc, end_tc), index|
          findings = errors.select { |line| line.include?("Reel #{index + 1}: #{kind}") }
          repeated = findings.find { |line| line.include?('codeblocks') }
          assert_includes repeated.to_s,
            "2x; first MXF codestream #{first} at composition #{start_tc}, last #{last} at composition #{end_tc}"
          fault = findings.find { |line| line.include?('Missing JPEG2000 SOC') }
          assert_includes fault.to_s, "first MXF codestream #{outside} outside EntryPoint/Duration"
        end
      end
    end
  end

  def test_findings_report_occurrences_with_first_and_last_composition_positions
    host = Object.new.extend(DcpInspect::Inspection::Runtime::MediaInspection)
    line = lambda do |finding, timeline, kind = :jpeg2000|
      errors = []
      host.record_media_headers({ kind: kind, data: { errors: [finding] } }, 'p', errors, [], [], nil, nil, timeline)
      errors.first
    end
    finding = { message: 'm', count: 3, first_codestream: 25, last_codestream: 240 }
    reel = { start: Rational(3600), entry: 24, duration: 120, rate: Rational(24), per_unit: 1 }
    assert_equal 'p: jpeg2000: m (3x; first MXF codestream 25 at composition 01:00:00:00, last 240 outside EntryPoint/Duration)', line.call(finding, reel)
    assert_equal 'p: jpeg2000: m (3x; first MXF codestream 25 outside EntryPoint/Duration, last 240 at composition 01:00:03:23)', line.call(finding, reel.merge(duration: 96, per_unit: 2))
    assert_equal 'p: jpeg2000: m (3x; first MXF codestream 25, last 240)', line.call(finding, nil)
    assert_equal 'p: jpeg2000: m (1x)', line.call({ message: 'm', count: 1 }, reel)
    assert_equal 'p: jpeg2000: m; largest 110 bytes, 10 bytes over (1x; first MXF codestream 25 at composition 01:00:00:00)',
      line.call({ message: 'm', count: 1, first_codestream: 25, last_codestream: 25, max_bytes: 110, limit_bytes: 100 }, reel)
    assert_equal 'p: iab: m (2x; first MXF frame 25, last 26)', line.call({ message: 'm', count: 2, first_frame: 25, last_frame: 26 }, nil, :iab)
  end
end
