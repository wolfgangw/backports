# frozen_string_literal: true
require 'minitest/autorun'
require 'tmpdir'
require 'stringio'
require_relative 'support/media_fixture'
require_relative '../lib/dcp_inspect/inspection/iab'
require_relative '../lib/dcp_inspect/inspection/jpeg2000_headers'

class MediaHeadersTest < Minitest::Test
  include MediaFixture
  Iab = DcpInspect::Inspection::Iab
  J2k = DcpInspect::Inspection::Jpeg2000Headers
  Mxf = DcpInspect::Inspection::MxfEssence

  def with_track(key, values)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'track.mxf')
      File.binwrite(path, mxf(*values.map { |value| klv(key + "\x01".b, value) }))
      yield path
    end
  end

  def test_iab_reference_pcm_requires_known_prefix_and_exact_frame_length
    current = "\x11\x01\x0e".b
    legacy = "\x11\x01\x02".b
    pcm = "\0" * 1600
    parse = lambda do |payload, rate_code = 0|
      bytes = iab_frame([], preamble: payload, rate_code: rate_code)
      frame = Iab::Frame.new(StringIO.new(bytes), 0, bytes.size)
      assert_empty frame.errors
      frame.reference_pcm?
    end
    assert parse.call(current + pcm)
    assert parse.call(legacy + pcm)
    assert parse.call(current + "\0" * 800, 3) # 48 fps
    refute parse.call(current + pcm, 3)
    ['', 'X', 'XY', 'XYZ' + pcm, current, current + pcm.chop, current + pcm + 'X'].each do |payload|
      refute parse.call(payload)
    end
  end

  def test_iab_beds_objects_and_nested_definitions_are_distinct
    bytes = iab_frame([iab_bed, iab_object(1, children: [iab_object(2)])])
    frame = Iab::Frame.new(StringIO.new(bytes), 0, bytes.size)
    assert_empty frame.errors
    assert_equal 1, frame.beds.size
    assert_equal 2, frame.objects.size
    assert_equal 1, frame.objects.count { |object| object[:top_level] }
  end

  def test_iab_missing_audio_duplicate_ids_and_malformed_boundaries
    bytes = iab_frame([iab_object(2, audio_id: 7), iab_object(2)])
    frame = Iab::Frame.new(StringIO.new(bytes), 0, bytes.size)
    assert frame.errors.any? { |m| m.include?('AudioDataID 7') }
    assert frame.errors.any? { |m| m.include?('Duplicate MetaID') }
    bytes = bytes.byteslice(0...-1)
    assert_raises(Iab::Error) { Iab::Frame.new(StringIO.new(bytes), 0, bytes.size) }
  end

  def test_iab_track_reports_ranges_and_continues_after_bad_frame
    with_track(Mxf::ATMOS, [iab_frame, 'broken', iab_frame([iab_bed])]) do |path|
      result = Iab.inspect_track(path, { 'ContainerDuration' => '3', 'EditRate' => '24/1' })
      assert_equal 3, result[:frames]
      assert_equal 2, result[:parsed_frames]
      assert_equal({ min: 0, max: 1 }, result[:objects])
      assert_equal 1, result[:errors].size
    end
  end

  def test_jpeg2000_valid_cinema_headers_and_descriptor_comparison
    bytes = jpeg2000
    header = J2k.inspect_frame(StringIO.new(bytes), 0, bytes.size, { 'StoredWidth' => '1998', 'StoredHeight' => '1080' })
    assert_empty header[:errors]
    assert_equal 3, header[:tile_parts]
    bad = J2k.inspect_frame(StringIO.new(bytes), 0, bytes.size, { 'StoredWidth' => '2048', 'StoredHeight' => '1080' })
    assert_includes bad[:errors], 'SIZ dimensions differ from MXF picture descriptor'
  end

  def test_4k_cod_progression_must_be_cprl
    four_k = { width: 4096, height: 2160, profile: 4, payloads: Array.new(6, 'x') }
    check = ->(bytes) { J2k.inspect_frame(StringIO.new(bytes), 0, bytes.size)[:errors] }
    assert_empty check.call(jpeg2000(**four_k))
    assert_equal ['4K requires CPRL progression in COD'], check.call(jpeg2000(**four_k, progression: 0))
  end

  def test_4k_component_size_requires_both_cod_and_poc_progressions
    four_k = { width: 4096, height: 2160, profile: 4, levels: 6, payloads: ['x' * 1_302_084, '', '', '', '', ''] }
    frames = [jpeg2000(**four_k), jpeg2000(**four_k, progression: 0), jpeg2000(**four_k, include_poc: false)]
    with_track(Mxf::J2K, frames) do |path|
      errors = J2k.inspect_track(path, 'SampleRate' => '24/1')[:errors]
      assert_equal({
        'Codestream exceeds 1302083 bytes at 24 fps' => [3, 1, 3],
        '2K portion of component 0 exceeds 1041666 bytes at 24 fps' => [1, 1, 1],
        '4K requires CPRL progression in COD' => [1, 2, 2],
        '4K requires the two cinema CPRL progressions in one POC' => [1, 3, 3]
      }, errors.to_h { |f| [f[:message], f.values_at(:count, :first_codestream, :last_codestream)] })
    end
  end

  def test_track_wide_findings_have_no_essence_position
    [[J2k, Mxf::J2K, jpeg2000, 'codestreams', 'No plaintext JPEG2000 codestreams found'],
     [Iab, Mxf::IAB, iab_frame, 'frames', 'No plaintext IAB essence frames found']].each do |scanner, key, frame, units, missing|
      [[], [frame]].each do |frames|
        with_track(key, frames) do |path|
          findings = scanner.inspect_track(path, 'ContainerDuration' => '2', 'SampleRate' => '24/1')[:errors]
          expected = frames.empty? ? [{ message: missing, count: 1 }] : []
          expected << { message: "MXF declares 2 #{units}; found #{frames.size}", count: 1 }
          assert_equal expected, findings
        end
      end
    end
  end

  def test_frame_limit_at_24_fps_including_first_and_last_codestream
    overhead = jpeg2000(payloads: ['', '', '']).bytesize
    frames = [1_302_084, 1_302_083, 1_302_090].map do |size|
      payload = size - overhead
      jpeg2000(payloads: ['x' * (payload / 2), 'x' * (payload - payload / 2), ''])
    end
    with_track(Mxf::J2K, frames) do |path|
      errors = J2k.inspect_track(path, 'SampleRate' => '24/1')[:errors]
      assert_equal 1, errors.size
      assert_includes errors.first[:message], '1302083 bytes'
      assert_equal [2, 1, 3, 1_302_090, 1_302_083], errors.first.values_at(:count, :first_codestream, :last_codestream, :max_bytes, :limit_bytes)
    end
  end

  def test_stereo_component_cap_uses_both_eyes_and_reports_unchecked_rates
    frames = [520_833, 520_834].map { |size| jpeg2000(payloads: ['', 'x' * (size - 14), '']) }
    with_track(Mxf::J2K, frames) do |path|
      stereo = { 'EssenceType' => 'Stereoscopic pictures', 'EditRate' => '24/1' }
      [stereo, stereo.merge('SampleRate' => '48/1')].each do |descriptor|
        errors = J2k.inspect_track(path, descriptor)[:errors]
        assert_equal 1, errors.size
        assert_includes errors.first[:message], 'component 1 exceeds 520833 bytes'
        assert_equal [1, 2, 520_834, 520_833], errors.first.values_at(:count, :first_codestream, :max_bytes, :limit_bytes)
      end
      [{}, { 'SampleRate' => '96/1' }, stereo.merge('SampleRate' => '24/1')].each do |descriptor|
        result = J2k.inspect_track(path, descriptor)
        assert_empty result[:errors]
        refute_empty result[:unchecked_size_limits]
      end
    end
  end

  def test_phfr_budget_at_96_codestreams_per_second
    descriptor = { 'PictureEssenceCoding' => '060e2b34.0401010d.0e160202.03010103 (P-HFR-2K)',
      'EssenceType' => 'stereoscopic pictures', 'EditRate' => '48/1', 'SampleRate' => '96/1' }
    # Tile-part headers count towards the combined chroma budget.
    overhead = jpeg2000(payloads: ['', '', '']).bytesize
    frames = [[651_041, 325_520], [651_042, 325_521]].map do |total, chroma|
      payload = chroma - 28
      jpeg2000(payloads: ['x' * (total - overhead - payload), 'x' * (payload / 2), 'x' * (payload - payload / 2)])
    end
    with_track(Mxf::J2K, frames) do |path|
      result = J2k.inspect_track(path, descriptor)
      assert_empty result[:unchecked_size_limits]
      assert_equal [[325_521, 325_520], [651_042, 651_041]], result[:errors].map { |f| f.values_at(:max_bytes, :limit_bytes) }.sort
      assert result[:errors].all? { |f| f[:count] == 1 && f[:first_codestream] == 2 }
      assert result[:errors].any? { |f| f[:message].include?('combined chroma') }
      result = J2k.inspect_track(path, descriptor.merge('SampleRate' => '48/1'))
      assert_empty result[:errors]
      refute_empty result[:unchecked_size_limits]
    end
  end

  def test_phfr_ambiguous_component_layout_preserves_header_and_total_size_findings
    descriptor = { 'PictureEssenceCoding' => '060e2b34.0401010d.0e160202.03010103',
      'EssenceType' => 'stereoscopic pictures', 'EditRate' => '48/1', 'SampleRate' => '96/1' }
    cases = {
      { components: 4 } => 'Cinema JPEG2000 requires three unsigned 12-bit, unsubsampled components',
      { progression: 0 } => '2K requires CPRL progression and no POC',
      { include_poc: true } => '2K requires CPRL progression and no POC'
    }
    cases.each do |options, header_error|
      frame = jpeg2000(**options, payloads: ['', 'x' * 651_042, ''])
      with_track(Mxf::J2K, [frame]) do |path|
        result = J2k.inspect_track(path, descriptor)
        assert_equal ['P-HFR combined chroma allocation unavailable'], result[:unchecked_size_limits]
        assert_includes result[:errors].map { |finding| finding[:message] }, header_error
        size_findings = result[:errors].select { |finding| finding[:max_bytes] }
        assert_equal 1, size_findings.size
        assert_includes size_findings.first[:message], 'Codestream exceeds 651041 bytes'
        assert_equal frame.bytesize, size_findings.first[:max_bytes]
      end
    end
  end

  def test_4k_component_cap_applies_only_to_the_first_three_tile_parts
    payloads = Array.new(6, '')
    frames = [2, 5].map do |index|
      jpeg2000(width: 3996, height: 2160, profile: 4,
        payloads: payloads.dup.tap { |p| p[index] = 'x' * (1_041_667 - 14) })
    end
    with_track(Mxf::J2K, frames) do |path|
      errors = J2k.inspect_track(path, 'SampleRate' => '24/1')[:errors]
      assert_equal 1, errors.size
      assert_includes errors.first[:message], 'component 2 exceeds 1041666 bytes'
      assert_equal [1, 1, 1_041_667], errors.first.values_at(:count, :first_codestream, :max_bytes)
    end
  end

  def inspect_j2k_frame(frame)
    J2k.inspect_frame(StringIO.new(frame), 0, frame.bytesize)
  end

  def insert_main_marker(segment)
    frame = jpeg2000
    frame.insert(frame.index([0xff90].pack('n')), segment)
  end

  def test_forbidden_cinema_markers_name_the_marker_and_header
    { 0xff5e => 'RGN', 0xff60 => 'PPM', 0xff61 => 'PPT' }.each do |marker, name|
      segment = [marker, 5, 0, 0, 0].pack('nnC3')
      { 'main' => insert_main_marker(segment), 'tile-part' => jpeg2000(tile_header: segment) }.each do |where, frame|
        result = inspect_j2k_frame(frame)
        assert_equal ["Cinema JPEG2000 forbids #{name} in the #{where} header"], result[:errors].uniq
        assert_empty result[:unchecked_overrides]
      end
    end
  end

  def plt(index, *bytes)
    [0xff58, bytes.size + 3, index, *bytes].pack('nnC*')
  end

  def test_plt_is_optional_and_indices_are_local_to_each_tile_part
    assert_empty inspect_j2k_frame(jpeg2000)[:errors]
    frame = jpeg2000(tile_header: plt(1, 1) + plt(0, 0x81, 0), payloads: ['x' * 129] * 3)
    assert_empty inspect_j2k_frame(frame)[:errors]
    assert_includes inspect_j2k_frame(insert_main_marker(plt(0, 1)))[:errors], 'PLT is permitted only in a tile-part header'
  end

  def test_invalid_plt_headers_are_reported_and_next_codestream_is_checked
    cases = {
      plt(0) => /lacks a packet length/,
      plt(0, 1) * 2 => /Duplicate PLT index/,
      plt(0, 0x80) + plt(1, 1) => /incomplete packet length/,
      plt(0, 0xff, 0x7f) => /exceeds tile-part length/,
      plt(0, 1, 1) => /exceed tile-part payload/
    }
    cases.each do |segment, expected|
      with_track(Mxf::J2K, [jpeg2000(tile_header: segment), jpeg2000]) do |path|
        result = J2k.inspect_track(path)
        assert_equal 2, result[:codestreams]
        assert result[:errors].any? { |f| expected.match?(f[:message]) && f[:last_codestream] == 1 }
      end
    end
  end

  def test_siz_must_immediately_follow_soc
    frame = jpeg2000.insert(2, [0xff64, 4, 0].pack('nnn'))
    assert_match(/SIZ must immediately follow SOC/, assert_raises(J2k::Error) { inspect_j2k_frame(frame) }.message)
  end

  def test_tile_header_cannot_supply_main_header_coding_parameters
    cod = [0xff52, 2].pack('nn')
    findings = inspect_j2k_frame(jpeg2000(tile_header: cod))[:errors]
    assert_equal ['Cinema tile-part header contains main-header marker 0xff52'], findings.uniq
  end

  def test_every_siz_descriptor_field_is_compared_to_essence
    bytes = jpeg2000
    fields = { 'Rsize' => '3', 'Xsize' => '1998', 'Ysize' => '1080', 'XOsize' => '0', 'YOsize' => '0',
      'XTsize' => '1998', 'YTsize' => '1080', 'XTOsize' => '0', 'YTOsize' => '0' }
    assert_empty J2k.inspect_frame(StringIO.new(bytes), 0, bytes.size, fields)[:errors]
    fields.each do |field, value|
      [value.to_i + 1, 'broken'].each do |bad|
        header = J2k.inspect_frame(StringIO.new(bytes), 0, bytes.size, fields.merge(field => bad.to_s))
        assert header[:errors].any? { |m| m.include?("descriptor #{field}=") && m.include?('essence SIZ') }, field
      end
    end
    with_track(Mxf::J2K, [bytes, bytes]) do |path|
      result = J2k.inspect_track(path, fields.merge('Xsize' => '409867776', 'YTsize' => '0'))
      assert_equal 2, result[:errors].size
      assert result[:errors].all? { |finding| finding[:count] == 2 && finding[:first_codestream] == 1 }
      assert_equal 1998, result[:first_header][:siz]['Xsize']
      assert_empty result[:unchecked_descriptor_fields]
      assert_equal J2k::SIZ_FIELDS, result[:descriptor_fields_checked]
    end
  end

  def test_level_change_without_mxf_declaration_in_second_stereo_eye
    with_track(Mxf::J2K, [jpeg2000, jpeg2000(levels: 4)]) do |path|
      result = J2k.inspect_track(path, 'EssenceType' => 'Stereoscopic pictures', 'ContainerDuration' => '1')
      assert_equal [5, 4], result[:observed_decomposition_levels]
      assert_equal 1, result[:errors].size
      assert_equal [1, 2, 2], result[:errors].first.values_at(:count, :first_codestream, :last_codestream)
    end
  end

  def test_cod_decomposition_levels_are_compared_to_descriptor
    bytes = jpeg2000
    assert_empty J2k.inspect_frame(StringIO.new(bytes), 0, bytes.size, { 'DecompositionLevels' => '5' })[:errors]
    with_track(Mxf::J2K, [bytes, bytes]) do |path|
      errors = J2k.inspect_track(path, 'DecompositionLevels' => '6')[:errors]
      assert_equal ['MXF JPEG2000 descriptor DecompositionLevels="6" differs from essence COD levels=5'], errors.map { |finding| finding[:message] }
      assert_equal [2, 1, 2], errors.first.values_at(:count, :first_codestream, :last_codestream)
    end
  end

  def test_jpeg2000_reports_style_and_profile_with_frame_evidence
    with_track(Mxf::J2K, [jpeg2000, jpeg2000(block_style: 1, profile: 2)]) do |path|
      result = J2k.inspect_track(path, { 'ContainerDuration' => '2' })
      assert_equal 2, result[:checked]
      assert_equal 2, result[:errors].size
      assert result[:errors].all? { |error| error[:first_codestream] == 2 }
    end
  end

  def test_component_override_checks_level_count_and_wavelet_transform_independently
    level_error = 'JPEG2000 COC component 1 declares 4 decomposition levels; COD declares 5'
    filter_error = 'JPEG2000 COC component 1 must declare the 9-7 irreversible wavelet transform; found 1'
    { [5, 0] => [], [4, 0] => [level_error], [5, 1] => [filter_error],
      [4, 1] => [level_error, filter_error] }.each do |(levels, transform), expected|
      coc = [1, 1, levels, 3, 3, 0, transform, 0x77, *([0x88] * levels)].pack('C*')
      frame = insert_main_marker([0xff53, coc.bytesize + 2].pack('nn') + coc)
      assert_equal expected, inspect_j2k_frame(frame)[:errors]
    end
  end

  def test_smpte_requires_5_levels_for_2k_and_6_for_4k
    smpte = { 'Label Set Type' => 'SMPTE' }
    check = ->(bytes, descriptor) { J2k.inspect_frame(StringIO.new(bytes), 0, bytes.size, descriptor)[:errors] }
    four_k = { width: 4096, height: 2160, profile: 4, payloads: Array.new(6, 'x') }
    assert_empty check.call(jpeg2000, smpte)
    assert_empty check.call(jpeg2000(levels: 6, **four_k), smpte)
    assert_equal ['SMPTE ST 429-2:2023 §10.3.3 requires 5 decomposition levels for 2K; found 4'], check.call(jpeg2000(levels: 4), smpte)
    assert_equal ['SMPTE ST 429-2:2023 §10.3.3 requires 6 decomposition levels for 4K; found 5'], check.call(jpeg2000(**four_k), smpte)
    assert_empty check.call(jpeg2000(levels: 4), { 'Label Set Type' => 'MXF Interop' })
  end

  def test_jpeg2000_5_3_reversible_transform_is_rejected
    bytes = jpeg2000(transform: 1)
    assert_equal ['COD must declare the 9-7 irreversible wavelet transform'], J2k.inspect_frame(StringIO.new(bytes), 0, bytes.size)[:errors]
  end

  def test_klv_damage_stops_at_declared_boundary_without_resynchronizing
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'broken.mxf')
      File.binwrite(path, mxf(Mxf::J2K + "\x01\x84".b + [1000].pack('N') + jpeg2000))
      result = J2k.inspect_track(path)
      assert_equal 0, result[:checked]
      assert_match(/beyond the file/, result[:errors].first[:message])
    end
  end

  def test_iab_preserves_observed_counts_when_a_later_klv_is_truncated
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'truncated.mxf')
      File.binwrite(path, mxf(klv(Mxf::ATMOS + "\x01".b, iab_frame)) + 'truncated key')
      result = Iab.inspect_track(path)
      assert_equal 1, result[:parsed_frames]
      assert_equal({ min: 1, max: 1 }, result[:beds])
      assert_equal({ min: 1, max: 1 }, result[:objects])
      assert result[:errors].any? { |finding| finding[:message].include?('Truncated') }
    end
  end
end
