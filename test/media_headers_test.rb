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

  def test_jpeg2000_frame_and_component_sizes_are_limited_at_the_sample_rate
    errors = ->(bytes, meta) { J2k.inspect_frame(StringIO.new(bytes), 0, bytes.size, meta)[:errors] }
    frame = 'Cinema limits each frame to %d bytes (250 Mbit/s at %d fps)'
    component = 'Cinema limits each 2K component tile part to %d bytes (200 Mbit/s at %d fps)'
    ok, bad = [1_041_666, 1_041_667].map { |span| jpeg2000(payloads: ['x' * (span - 14), 'x', 'x']) }
    assert_empty errors.call(ok, { 'SampleRate' => '24/1' })
    assert_equal [format(component, 1_041_666, 24)], errors.call(bad, { 'SampleRate' => '24/1' })
    assert_equal [format(frame, 651_041, 48), format(component, 520_833, 48)], errors.call(ok, { 'EditRate' => '24/1', 'SampleRate' => '48/1' })
    assert_empty errors.call(bad, { 'SampleRate' => '96/1' })
    assert_empty errors.call(bad, {})
    empty = jpeg2000(payloads: ['', '', '']).bytesize
    ok, bad = [1_302_083, 1_302_084].map { |total| jpeg2000(payloads: ['x' * ((total - empty) / 2), 'x' * ((total - empty + 1) / 2), '']) }
    assert_empty errors.call(ok, { 'SampleRate' => '24/1' })
    assert_equal [format(frame, 1_302_083, 24)], errors.call(bad, { 'SampleRate' => '24/1' })
  end

  def test_jpeg2000_plt_is_optional_and_rgn_and_packed_headers_are_disallowed
    plt = jpeg2000(tile_header: [0xff58, 4, 0, 1].pack('nnCC'))
    assert_empty J2k.inspect_frame(StringIO.new(plt), 0, plt.size)[:errors]
    [[0xff5e, 5, 0, 0, 0].pack('nnC3'), [0xff60, 3, 0].pack('nnC')].each do |segment|
      bad = jpeg2000.insert(2, segment)
      assert_equal ['Cinema JPEG2000 disallows RGN and packed headers (PPM/PPT)'], J2k.inspect_frame(StringIO.new(bad), 0, bad.size)[:errors]
    end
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

  def test_jpeg2000_reports_style_and_profile_with_frame_evidence
    with_track(Mxf::J2K, [jpeg2000, jpeg2000(block_style: 1, profile: 2)]) do |path|
      result = J2k.inspect_track(path, { 'ContainerDuration' => '2' })
      assert_equal 2, result[:checked]
      assert_equal 2, result[:errors].size
      assert result[:errors].all? { |error| error[:first_codestream] == 2 }
    end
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
