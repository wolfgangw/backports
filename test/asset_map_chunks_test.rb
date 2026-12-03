# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'support/inspection_fixture'

class AssetMapChunksTest < Minitest::Test
  include InspectionFixture

  def inspect_mapping(chunks, namespace: V::Smpte_am, count: '1')
    file = File.join(@directory, 'ASSETMAP')
    xml = File.read(file).sub(V::Interop_am, namespace)
    xml.sub!('<PackingList/>', '<PackingList>true</PackingList>') if namespace == V::Smpte_am
    xml.sub!('<VolumeCount>1</VolumeCount>', count.nil? ? '' : "<VolumeCount>#{count}</VolumeCount>")
    xml.sub!('<Chunk><Path>picture.mxf</Path></Chunk>', chunks)
    File.write(file, xml)
    File.rename(file, file + '.xml') if namespace == V::Smpte_am
    inspect_fixture(hashes: true)
  end

  def picture_hash_ok?(result)
    result[:info].any? { |s| s.include?("Hash value: OK: #{fixture_uuid(4)}") }
  end

  def test_multiple_chunks_never_resolve_to_the_concatenated_filename
    [V::Interop_am, V::Smpte_am].each do |ns|
      with_inspection_fixture do
        result = inspect_mapping('<Chunk><Path>picture.</Path></Chunk><Chunk><Path>mxf</Path></Chunk>', namespace: ns)
        assert result[:errors].any? { |s| s.include?('2 chunks') }
        assert result[:hints].any? { |s| s.include?('legacy segmented') }
        assert result[:info].any? { |s| s.include?("Hash value: OK: #{fixture_uuid(5)}") }
        refute picture_hash_ok?(result)
        refute result[:hints].any? { |s| s.include?('MainPicture') && s.include?('external dependency') }
      end
    end
  end

  def test_volume_and_offset_values_are_xml_integers
    with_inspection_fixture do
      fields = '<VolumeIndex>+001</VolumeIndex><Offset> -00 </Offset><Length>+013</Length>'
      result = inspect_mapping("<Chunk><Path>picture.mxf</Path>#{fields}</Chunk>", count: '+01')
      assert_empty result[:errors]
      assert picture_hash_ok?(result)
    end
    ['<VolumeIndex>2</VolumeIndex>', '<Offset></Offset>', '<Offset>0oops</Offset>', '<Offset>1</Offset>'].each do |field|
      with_inspection_fixture do
        result = inspect_mapping("<Chunk><Path>picture.mxf</Path>#{field}</Chunk>")
        refute_empty result[:errors]
        refute picture_hash_ok?(result)
      end
    end
    [nil, '2'].each do |count|
      with_inspection_fixture do
        result = inspect_mapping('<Chunk><Path>picture.mxf</Path></Chunk>', count: count)
        assert result[:errors].any? { |s| s.include?('VolumeCount') }
        refute picture_hash_ok?(result)
      end
    end
  end

  def test_invalid_length_still_allows_independent_hash_verification
    ['13oops', '0', '14'].each do |length|
      with_inspection_fixture do
        result = inspect_mapping("<Chunk><Path>picture.mxf</Path><Length>#{length}</Length></Chunk>")
        assert result[:errors].any? { |s| s.include?('Length') }
        assert picture_hash_ok?(result)
      end
    end
  end

  def test_only_assetmap_namespace_supplies_chunks
    with_inspection_fixture do
      result = inspect_mapping('<Chunk xmlns="urn:other"><Path>picture.mxf</Path></Chunk>')
      assert result[:errors].any? { |s| s.include?('0 chunks') }
      refute picture_hash_ok?(result)
    end
  end

  def test_relative_paths_checked_before_normalization
    with_inspection_fixture do
      Dir.mkdir(File.join(@directory, 'subdir'))
      result = inspect_mapping('<Chunk><Path>subdir/../picture.mxf</Path></Chunk>')
      assert_empty result[:errors]
      assert picture_hash_ok?(result)
    end
    with_inspection_fixture do
      path = "../#{File.basename(@directory)}/picture.mxf"
      result = inspect_mapping("<Chunk><Path>#{path}</Path></Chunk>")
      assert result[:errors].any? { |s| s.include?('leaves the AssetMap directory') }
      refute picture_hash_ok?(result)
    end
    with_inspection_fixture do
      result = inspect_mapping('<Chunk><Path>Sound.MXF</Path></Chunk>')
      assert result[:errors].any? { |s| s.include?('Path case differs') }
      assert result[:errors].any? { |s| s.include?('Duplicate Path') }
      refute picture_hash_ok?(result)
    end
    with_inspection_fixture do
      path = './' * 10 + 'picture.mxf'
      result = inspect_mapping("<Chunk><Path>#{path}</Path></Chunk>")
      assert result[:errors].any? { |s| s.include?('10 segments') }
    end
  end
end
